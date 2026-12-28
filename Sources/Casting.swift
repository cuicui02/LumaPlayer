import SwiftUI

struct CastService: Codable {
  let type, control, info: String
  enum CodingKeys: String, CodingKey { case type = "Type", control = "Control", info = "Info" }
}

struct CastDevice: Codable, Identifiable {
  var udn = ""
  let name, address, local, control, service: String
  var volume, formats: CastService?
  var id: String { control }
  // The address and port can change between sessions.
  var identity: String { udn.isEmpty ? name : udn }
  enum CodingKeys: String, CodingKey {
    case udn = "ID", name = "Name", address = "Address", local = "Local", control = "Control"
    case service = "Service", volume = "Volume", formats = "Formats"
  }
}

private struct CastRequest: Encodable {
  let device: CastDevice
  let file, title: String
  let position, duration: Double
}

private struct CastCommand: Encodable {
  let action: String
  var value = 0.0
  let seq: Int
  var file, title: String?
  var position, duration: Double?
}

// The TV's own scale, often 0 to 100.
struct CastLevel: Decodable, Equatable {
  var value, max: Int
  var muted: Bool
}

struct CastEvent: Decodable {
  var devices: [CastDevice]?
  var state: String?
  var position: Double?
  var volume: CastLevel?
  var seq: Int?
  var notice, error: String?
}

// The helper speaks newline-delimited JSON over private pipes. Closing stdin
// cancels an in-flight request and revokes the media URL, even on app exit.
final class CastProcess {
  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private let io = DispatchQueue(label: "local.luma.cinema.cast", qos: .userInitiated)
  private let discovery: Bool
  private var receive: ((CastProcess, CastEvent) -> Void)?

  init(discovery: Bool = false) { self.discovery = discovery }

  func start(_ receive: @escaping (CastProcess, CastEvent) -> Void) throws {
    guard let url = Bundle.main.url(forAuxiliaryExecutable: "LumaCast") else {
      throw CocoaError(.fileNoSuchFile)
    }
    self.receive = receive
    process.executableURL = url
    process.arguments = discovery ? ["--discover"] : []
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    io.async { [weak self] in
      guard let self else { return }
      do {
        try self.process.run()
        self.readUpdates()
      } catch {
        self.reportFailure("无法启动投屏服务，请重新打开 Luma。")
      }
    }
  }

  private func readUpdates() {
    let reader = output.fileHandleForReading
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      var pending = Data()
      let decoder = JSONDecoder()
      while true {
        let data = reader.availableData
        if data.isEmpty { break }
        pending.append(data)
        while let end = pending.firstIndex(of: 10) {
          let update = try? decoder.decode(CastEvent.self, from: pending[..<end])
          pending.removeSubrange(...end)
          if let update {
            DispatchQueue.main.async { [weak self] in self?.deliver(update) }
          }
        }
      }
      if self?.discovery == true {
        // A search simply ends. Its last event carries nothing.
        DispatchQueue.main.async { [weak self] in self?.deliver(CastEvent()) }
      } else {
        self?.reportFailure("投屏服务已退出，请重试。")
      }
    }
  }

  private func reportFailure(_ message: String) {
    DispatchQueue.main.async { [weak self] in
      self?.deliver(CastEvent(error: message))
    }
  }

  private func deliver(_ event: CastEvent) { receive?(self, event) }

  func send<T: Encodable>(_ value: T) throws {
    var data = try JSONEncoder().encode(value)
    data.append(10)
    io.async { [weak self, data] in
      guard let self, self.process.isRunning else { return }
      do {
        try self.input.fileHandleForWriting.write(contentsOf: data)
      } catch {
        self.reportFailure("投屏连接已中断。")
      }
    }
  }

  func close() {
    guard receive != nil else { return }
    receive = nil
    io.async { [input, process, discovery] in
      try? input.fileHandleForWriting.close()
      if discovery && process.isRunning { process.terminate() }
    }
  }

  deinit { close() }
}

final class CastSession {
  let device: CastDevice
  let helper = CastProcess()
  let startedPaused: Bool
  var pendingSeek: DispatchWorkItem?
  var pendingVolume = false
  var scrolled = 0.0
  // Numbers the commands. Reports that predate the latest one are out of date.
  var seq = 0, volumeSeq = 0, fileSeq = 0
  private let activity: NSObjectProtocol

  init(device: CastDevice, paused: Bool) {
    self.device = device
    startedPaused = paused
    activity = ProcessInfo.processInfo.beginActivity(
      options: .idleSystemSleepDisabled, reason: "Luma DLNA playback")
  }

  deinit {
    pendingSeek?.cancel()
    ProcessInfo.processInfo.endActivity(activity)
  }
}

extension Playback {
  func startCast(_ device: CastDevice) {
    guard loaded, let movie, cast == nil else { return }
    release(false)
    panel = false
    popup = nil
    let session = CastSession(device: device, paused: paused)
    let request = CastRequest(
      device: device, file: movie.path, title: movie.label,
      position: atEnd ? 0 : elapsed, duration: duration)
    do {
      try session.helper.start { [weak self] helper, event in
        guard let self, self.cast?.helper === helper else { return }
        self.castUpdate(event)
      }
      try session.helper.send(request)
    } catch {
      shelf.message = "无法启动投屏服务，请重新打开 Luma。"
      return
    }
    cast = session
    castReady = false
    UserDefaults.standard.set(device.identity, forKey: "castDevice")
    paused = true
    dragging = false
    set("pause", "yes")
    allowDisplaySleep()
    controls = true
  }

  // Hands the next episode to the same TV once this Mac knows its length.
  func castEpisode(_ m: Movie, from position: Double) {
    elapsed = position
    if position > 0 { _ = video.send(["seek", String(position), "absolute+exact"]) }
    send("load") {
      CastCommand(
        action: $0, seq: $1, file: m.path, title: m.label, position: position, duration: duration)
    }
    cast?.fileSeq = cast?.seq ?? 0
  }

  func pauseSharing() {
    cast?.pendingSeek?.cancel()
    cast?.pendingSeek = nil
    castReady = false
    castTrouble = nil
  }

  private func castUpdate(_ event: CastEvent) {
    guard let cast else { return }
    if let error = event.error {
      finishCast(pause: castReady)
      shelf.message = error
      return
    }
    if let notice = event.notice {
      message(notice, "tv")
      toastUntil = Date().addingTimeInterval(3.5)
    }
    let seq = event.seq ?? 0
    if let level = event.volume, seq >= cast.volumeSeq, !cast.pendingVolume, castLevel != level {
      castLevel = level
    }
    guard let state = event.state, seq >= cast.fileSeq, loaded else { return }
    switch state {
    case "ended":
      let ended = movie?.id
      finishEpisode()
      if movie?.id == ended {
        finishCast(pause: true)
        message("投屏播放完毕", "tv")
      }
      return
    case "stopped":
      finishCast(pause: true)
      message("电视已停止播放", "tv")
      return
    case "buffering", "reconnecting":
      let trouble = state == "buffering" ? "正在缓冲" : "正在重新连接"
      if castTrouble != trouble { castTrouble = trouble }
      return
    default: break
    }
    if castTrouble != nil { castTrouble = nil }
    guard seq == cast.seq else { return }
    if !castReady { castReady = true }
    atEnd = false
    if paused != (state == "paused") { paused = state == "paused" }
    if !dragging, cast.pendingSeek == nil, let position = event.position,
      position.isFinite, position >= 0
    {
      elapsed = duration > 0 ? min(duration, position) : position
      if Date().timeIntervalSince(lastSave) > 8 { record() }
    }
  }

  private func send(_ action: String, _ command: (String, Int) -> CastCommand) {
    guard let cast else { return }
    cast.seq += 1
    do {
      try cast.helper.send(command(action, cast.seq))
    } catch {
      finishCast(pause: true)
      shelf.message = "投屏连接已中断。"
    }
  }

  func castCommand(_ action: String, value: Double = 0) {
    guard castReady else { return }
    send(action) { CastCommand(action: $0, value: value, seq: $1) }
  }

  func toggleTV() {
    guard castReady else { return }
    castCommand(paused ? "play" : "pause")
    paused.toggle()
  }

  func setTVVolume(_ value: Double) {
    guard let cast, castReady, var level = castLevel else { return }
    let target = Int(min(Double(level.max), max(0, value)).rounded())
    guard target != level.value || level.muted else { return }
    if level.muted { muteTV() }
    level.muted = false
    level.value = target
    castLevel = level
    guard !cast.pendingVolume else { return }
    // Sends the newest value of a drag a few times a second.
    cast.pendingVolume = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak cast] in
      guard let self, let cast, self.cast === cast else { return }
      cast.pendingVolume = false
      guard let level = self.castLevel else { return }
      self.castCommand("volume", value: Double(level.value))
      cast.volumeSeq = cast.seq
    }
  }

  func muteTV() {
    guard let cast, castReady, let level = castLevel else { return }
    castCommand("mute", value: level.muted ? 0 : 1)
    cast.volumeSeq = cast.seq
    castLevel?.muted.toggle()
  }

  // `amount` is a share of the TV's scale. Small scroll steps add up.
  func nudgeTVVolume(_ amount: Double) {
    guard let cast, castReady, let level = castLevel else {
      showTVVolume()
      return
    }
    cast.scrolled += amount * Double(level.max)
    let steps = cast.scrolled.rounded(.towardZero)
    guard steps != 0 else { return }
    cast.scrolled -= steps
    setTVVolume(Double(level.value) + steps)
    showTVVolume()
  }

  func showTVVolume() {
    guard castReady, let level = castLevel else {
      message(castReady ? "请使用电视遥控器调整音量" : "正在连接电视", "tv")
      return
    }
    message(
      level.muted ? "电视已静音" : "电视音量 \(level.value)",
      level.muted || level.value == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
      level: level.muted ? 0 : Double(level.value) / Double(level.max))
  }

  // A single trackpad swipe can otherwise enqueue dozens of SOAP requests.
  func seekOnTV(_ time: Double) {
    guard let cast, castReady else { return }
    cast.pendingSeek?.cancel()
    let work = DispatchWorkItem { [weak self, weak cast] in
      guard let self, let cast, self.cast === cast else { return }
      cast.pendingSeek = nil
      self.castCommand("seek", value: time)
    }
    cast.pendingSeek = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
  }

  func finishCast(pause: Bool = false) {
    guard let session = cast else { return }
    let resume = !pause && !(castReady ? paused : session.startedPaused)
    let sync = castReady
    endSharing()
    if sync { seek(elapsed) }
    paused = !resume
    set("pause", paused ? "yes" : "no")
    record()
    reveal(2.2)
  }

  func endSharing() {
    guard let cast else { return }
    cast.helper.close()
    self.cast = nil
    castReady = false
    castTrouble = nil
    castLevel = nil
    dragging = false
  }
}
