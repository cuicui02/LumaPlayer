import SwiftUI

struct CastDevice: Codable, Identifiable {
  let name, address, local, control, service: String
  var id: String { control }
  enum CodingKeys: String, CodingKey {
    case name = "Name", address = "Address", local = "Local", control = "Control", service = "Service"
  }
}

private struct CastRequest: Encodable {
  let device: CastDevice
  let file, title: String
  let position, duration: Double
}

struct CastEvent: Decodable {
  var devices: [CastDevice]?
  var state: String?
  var position: Double?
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
      self?.reportFailure("投屏服务已退出，请重试。")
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
    paused = true
    dragging = false
    set("pause", "yes")
    allowDisplaySleep()
    controls = true
  }

  private func castUpdate(_ event: CastEvent) {
    if let error = event.error {
      finishCast(pause: castReady)
      shelf.message = error
      return
    }
    if let notice = event.notice {
      message(notice, "tv")
      toastUntil = Date().addingTimeInterval(3.5)
    }
    guard let state = event.state else { return }
    if state == "ended" || state == "stopped" {
      if state == "ended" { elapsed = duration }
      finishCast(pause: true)
      message(state == "ended" ? "投屏播放完毕" : "电视已停止播放", "tv")
      return
    }
    if !castReady { castReady = true }
    atEnd = false
    if paused != (state == "paused") { paused = state == "paused" }
    if !dragging, cast?.pendingSeek == nil, let position = event.position,
      position.isFinite, position >= 0
    {
      elapsed = duration > 0 ? min(duration, position) : position
      if Date().timeIntervalSince(lastSave) > 8 { record() }
    }
  }

  func castCommand(_ action: String, value: Double = 0) {
    struct Command: Encodable { let action: String, value: Double }
    guard let cast, castReady else { return }
    do {
      try cast.helper.send(Command(action: action, value: value))
    } catch {
      finishCast(pause: true)
      shelf.message = "投屏连接已中断。"
    }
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
    dragging = false
  }
}
