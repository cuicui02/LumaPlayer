import SwiftUI

struct Track: Identifiable { var id: String, name: String }
struct Chapter { var start: Double, title: String }
// Brief feedback over the picture. `level` from 0 to 1 draws a meter.
struct Toast: Equatable { var text: String, symbol: String?, level: Double? }
// Changes five times a second. Kept apart from Playback so that only the views
// showing the position refresh, not the whole player.
final class PlayClock: ObservableObject {
  @Published var elapsed = 0.0
  @Published var duration = 0.0
}
final class Playback: ObservableObject {
  let clock = PlayClock()
  var elapsed: Double {
    get { clock.elapsed }
    set { if clock.elapsed != newValue { clock.elapsed = newValue } }
  }
  var duration: Double {
    get { clock.duration }
    set { if clock.duration != newValue { clock.duration = newValue } }
  }
  let shelf: Shelf
  lazy var video = FilmView()
  weak var window: NSWindow?
  lazy var isFocused: () -> Bool = { [weak self] in
    NSApp.isActive && self?.window?.isKeyWindow == true
  }
  @Published var movie: Movie?
  @Published var cast: CastSession?
  @Published var castReady = false
  @Published var controls = false
  @Published private(set) var videoAspect: CGFloat = 0
  var barHeight: CGFloat { normalFrame == nil ? 66 : 40 }
  @Published var paused = false
  @Published var fullscreen = false
  @Published var speed = 1.0
  @Published var volume = 80.0
  @Published var panel = false
  @Published var page = 0
  @Published var hdr = (UserDefaults.standard.object(forKey: "enableHDR") as? Bool) ?? true
  @Published var hardware = (UserDefaults.standard.object(forKey: "hardware") as? Bool) ?? true
  @Published var display = DisplayState()
  @Published var look = Look()
  @Published var comparing = false
  @Published var geometry = Geometry()
  @Published var sound = Sound()
  @Published var stats = [[String]]()
  @Published var normalFrame: NSRect?
  var previousBehavior: NSWindow.CollectionBehavior = []
  var lastDiagnostics = Date.distantPast
  var madeVideo = false
  var switchingDecoder = false
  var sideWidth: CGFloat { min(338, max(300, (window?.frame.width ?? 1000) * 0.31)) }
  @Published var audio = [Track]()
  @Published var subs = [Track]()
  @Published var aid = ""
  @Published var sid = ""
  @Published var toast: Toast?
  @Published var chapters = [Chapter]()
  @Published var popup: String?
  @Published var next: Movie?
  @Published var loaded = false
  @Published var dragging = false
  @Published var lastSkip: Double?
  var atEnd = false
  var hideAt = Date.distantPast, toastUntil = Date.distantPast, lastSave = Date()
  var edgeEntered: Date?, pointerInBar = false
  var timer: Timer?
  private var displayActivity: NSObjectProtocol?
  private var hasVideo = false

  private func updateDisplaySleep() {
    // Switching to another app should not interrupt a movie still on screen.
    guard cast == nil, loaded, hasVideo, !paused, !atEnd, let window, window.isVisible,
      !window.isMiniaturized, !NSApp.isHidden
    else {
      allowDisplaySleep()
      return
    }
    if displayActivity == nil {
      displayActivity = ProcessInfo.processInfo.beginActivity(
        options: .idleDisplaySleepDisabled, reason: "Luma video playback")
    }
  }

  func allowDisplaySleep() {
    guard let displayActivity else { return }
    ProcessInfo.processInfo.endActivity(displayActivity)
    self.displayActivity = nil
  }

  var volumeBeforeMute = 80.0
  var skipped = Set<Int>()
  var held: UInt16?, boost: Double?, wasPaused = false, press: DispatchWorkItem?
  init(_ shelf: Shelf) { self.shelf = shelf }
  func read(_ name: String) -> String { video.read(name) ?? "" }
  func number(_ name: String) -> Double {
    guard let x = Double(read(name)), x.isFinite else { return 0 }
    return x
  }
  @discardableResult func set(_ key: String, _ value: String) -> Bool {
    video.write(key, value: value)
  }
  func message(_ text: String, _ symbol: String? = nil, level: Double? = nil) {
    guard NSApp.isActive else { return }
    toast = Toast(text: text, symbol: symbol, level: level)
    toastUntil = Date().addingTimeInterval(1.0)
  }
  func showVolume() {
    message(
      volume == 0 ? "已静音" : "音量 \(Int(volume))%",
      volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", level: volume / 100)
  }
  // The bar already shows the position when it is visible.
  func showPosition(_ symbol: String) {
    guard !controls, duration > 0 else { return }
    message(stamp(elapsed) + " / " + stamp(duration), symbol, level: elapsed / duration)
  }
  func jump(_ seconds: Double) {
    seek(elapsed + seconds)
    showPosition(seconds < 0 ? "gobackward" : "goforward")
  }
  func mute() {
    if volume == 0 {
      setVolume(volumeBeforeMute)
    } else {
      volumeBeforeMute = volume
      setVolume(0)
    }
  }
  func start(_ m: Movie) {
    guard fm.isReadableFile(atPath: m.path) else {
      shelf.message = "找不到影片，请确认文件位置或外接磁盘。"
      return
    }
    madeVideo = true
    guard video.available else {
      shelf.message = "视频渲染初始化失败。"
      return
    }
    release(false)
    record()
    endSharing()
    _ = video.poll()
    if loaded {
      if geometry.crop != "无" || geometry.fill || geometry.rotate != 0 || geometry.zoom != 1
        || geometry.aspect != "默认"
      {
        transform { $0 = Geometry() }
      }
      mix { $0 = Sound() }
      _ = video.configureOutput("")
    }
    display = DisplayState()
    stats = []
    switchingDecoder = false
    loaded = false
    atEnd = false
    paused = false
    dragging = false
    toast = nil
    popup = nil
    elapsed = 0
    duration = m.duration
    skipped = []
    lastSkip = nil
    chapters = []
    subs = []
    audio = []
    movie = shelf.current(m)
    // Decoding covers would compete with the movie. They resume in the library.
    shelf.thumbs.isSuspended = true
    let sequence = shelf.episodes(m)
    if m.series, let i = sequence.firstIndex(where: { $0.id == m.id }), i + 1 < sequence.count {
      next = sequence[i + 1]
    } else {
      next = nil
    }
    speed = shelf.data.rates[m.folder] ?? 1
    set("pause", "no")
    set("speed", String(speed))
    set("volume", String(volume))
    set("aid", "auto")
    set("sid", "auto")
    guard video.send(["loadfile", m.path, "replace", "-1", "hwdec=" + hwMode]) else {
      back()
      shelf.message = "文件无法打开。"
      return
    }
    lastSave = Date()
    timer?.invalidate()
    let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
    RunLoop.main.add(t, forMode: .common)
    timer = t
    reveal(2.2)
  }
  private func updateVideoAspect() {
    let aspect = CGFloat(number("video-out-params/aspect"))
    if aspect > 0 && aspect != videoAspect { videoAspect = aspect }
  }

  private static func language(_ code: String) -> String {
    if code.isEmpty || code == "und" { return "" }
    return Locale(identifier: "zh-Hans").localizedString(forIdentifier: code) ?? code.uppercased()
  }

  func onLoad() {
    guard let m = movie, read("path") == m.path else { return }
    loaded = true
    updateVideoAspect()
    duration = number("duration")
    updateDisplay(force: true)
    if !switchingDecoder && m.ongoing { seek(max(0, m.progress - (shelf.data.rewind ? 3 : 0))) }
    switchingDecoder = false
    hasVideo = false
    var a = [Track]()
    var s = [Track]()
    for i in 0..<Int(number("track-list/count")) {
      let key = "track-list/\(i)/"
      let id = read(key + "id")
      let type = read(key + "type")
      if type == "video" && read(key + "albumart") != "yes" { hasVideo = true }
      let info = [Self.language(read(key + "lang")), read(key + "title")].filter { !$0.isEmpty }
        .joined(separator: " · ")
      let t = Track(id: id, name: info.isEmpty ? (type == "audio" ? "音轨 " : "字幕 ") + id : info)
      if type == "audio" { a.append(t) } else if type == "sub" { s.append(t) }
    }
    audio = a
    subs = s
    aid = read("aid")
    sid = read("sid")
    chapters = (0..<Int(number("chapter-list/count"))).map {
      Chapter(start: number("chapter-list/\($0)/time"), title: read("chapter-list/\($0)/title"))
    }
  }
  func tick() {
    guard movie != nil else { return }
    defer { updateDisplaySleep() }
    for e in video.poll() {
      if e == "error" || (e == "commandError" && !loaded) {
        back()
        shelf.message = "这个文件无法解码，或已失去读取权限。"
        return
      }
      if e == "loaded" { onLoad() }
      if e == "video" && loaded {
        updateVideoAspect()
        updateDisplay()
      }
    }
    let now = Date()
    if loaded && now.timeIntervalSince(lastDiagnostics) > 1 {
      lastDiagnostics = now
      updateDisplay()
      if panel { diagnostics() }
    }
    if toast != nil && now > toastUntil { toast = nil }
    if let t = edgeEntered, now.timeIntervalSince(t) > 0.14, isFocused() {
      reveal(1.6)
      pointerInBar = true
      edgeEntered = nil
    }
    if cast != nil {
      if !controls && isFocused() { controls = true }
      return
    }
    if controls && !panel && !dragging && !pointerInBar && !paused && popup == nil && now > hideAt {
      controls = false
      if window?.isKeyWindow == true && window?.styleMask.contains(.fullScreen) == true {
        NSCursor.setHiddenUntilMouseMoves(true)
      }
    }
    guard loaded, !dragging else { return }
    if read("seeking") == "yes" { return }
    elapsed = number("time-pos")
    if duration <= 0 { duration = number("duration") }
    if read("eof-reached") == "yes" {
      if !atEnd {
        atEnd = true
        paused = true
        record()
        if let next, shelf.data.autoplay {
          start(next)
          message("正在播放 " + next.number, "forward.end.fill")
          return
        }
        reveal(2)
      }
      return
    }
    if !paused {
      if now.timeIntervalSince(lastSave) > 8 { record() }
      skipChapter()
    }
  }
  func skipChapter() {
    guard duration > 0 else { return }
    for (i, c) in chapters.enumerated()
    where !skipped.contains(i) && elapsed >= c.start && elapsed - c.start < 2 {
      let end = i + 1 < chapters.count ? chapters[i + 1].start : duration
      guard (3...180).contains(end - c.start) else { continue }
      let s = c.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let intro =
        shelf.data.intro && c.start < 600 && end < duration
        && ["intro", "op", "opening", "片头", "片頭", "片头曲"].contains(s)
      let outro =
        shelf.data.outro && c.start > duration * 0.55 && duration - c.start < 600
        && ["ed", "outro", "ending", "片尾", "片尾曲"].contains(s)
      if intro || outro {
        skipped.insert(i)
        if end >= duration {
          if let next, shelf.data.autoplay { start(next) }
          return
        }
        lastSkip = c.start
        seek(end)
        message(intro ? "已跳过片头，按 U 撤回" : "已跳过片尾，按 U 撤回", "forward.end.fill")
        return
      }
    }
  }
  func undo() {
    if let lastSkip {
      seek(lastSkip)
      self.lastSkip = nil
    }
  }
  func record() {
    guard let m = movie, m.demo == nil, loaded else { return }
    lastSave = Date()
    shelf.edit(m) {
      $0.markedWatched = nil
      $0.progress = atEnd ? duration : elapsed
      $0.duration = duration
      $0.touched = Date().timeIntervalSince1970
    }
  }
  func back() {
    release(false)
    record()
    endSharing()
    timer?.invalidate()
    timer = nil
    allowDisplaySleep()
    if normalFrame != nil { floatWindow() }
    panel = false
    transform { $0 = Geometry() }
    mix { $0 = Sound() }
    _ = video.configureOutput("")
    loaded = false
    popup = nil
    movie = nil
    shelf.thumbs.isSuspended = false
    controls = false
    edgeEntered = nil
    pointerInBar = false
    _ = video.send(["stop"])
  }
  func reveal(_ seconds: Double = 1.6) {
    guard isFocused() else { return }
    if !controls { controls = true }
    hideAt = Date().addingTimeInterval(seconds)
  }
  func resign() {
    release(false)
    pointerInBar = false
    edgeEntered = nil
    if !NSApp.isActive || popup == nil {
      controls = false
      popup = nil
      toast = nil
      dragging = false
    }
  }
  func leftWindow() {
    pointerInBar = false
    edgeEntered = nil
  }
  func moved(_ y: CGFloat) {
    guard isFocused() else { return }
    let was = pointerInBar
    pointerInBar = controls && y >= 0 && y < barHeight + 12
    if pointerInBar || was { hideAt = Date().addingTimeInterval(1.45) }
    if y >= 0 && y < 32 && !controls {
      if edgeEntered == nil { edgeEntered = Date() }
    } else {
      edgeEntered = nil
    }
  }
  func toggle() {
    if cast != nil {
      castCommand(paused ? "play" : "pause")
      return
    }
    if atEnd {
      seek(0)
      paused = true
    }
    paused.toggle()
    set("pause", paused ? "yes" : "no")
    updateDisplaySleep()
    if paused {
      record()
      reveal()
    } else {
      hideAt = Date().addingTimeInterval(0.65)
    }
  }
  func seek(_ t: Double) {
    guard loaded, duration > 0 else { return }
    guard cast == nil || castReady else { return }
    elapsed = max(0, min(duration - 0.05, t))
    atEnd = false
    if cast != nil {
      seekOnTV(elapsed)
      return
    }
    _ = video.send(["seek", String(elapsed), "absolute+exact"])
  }
  func setVolume(_ v: Double) {
    volume = min(100, max(0, v))
    set("volume", String(volume))
  }
  func rate(_ s: Double, remember: Bool = true) {
    speed = min(4, max(0.25, s))
    set("speed", String(speed))
    if let m = movie, remember, shelf.data.rates[m.folder] != nil {
      shelf.data.rates[m.folder] = speed
      shelf.save()
    }
  }
  func release(_ tap: Bool) {
    press?.cancel()
    press = nil
    guard let key = held else { return }
    held = nil
    if let saved = boost {
      boost = nil
      rate(saved, remember: false)
      if wasPaused && !paused { toggle() }
      toast = nil
    } else if tap {
      if key == 49 { toggle() } else { jump(5) }
    }
  }
  func key(_ e: NSEvent) -> Bool {
    guard movie != nil else { return false }
    let k = e.keyCode
    if e.type == .keyUp {
      if held == k {
        release(true)
        return true
      }
      return false
    }
    guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
    if cast != nil {
      switch k {
      case 49:
        if !e.isARepeat { toggle() }
        return true
      case 124: jump(5); return true
      case 125, 126, 46:
        message("请使用电视遥控器调整音量", "tv")
        return true
      case 30, 33, 42, 32: return true
      default: break
      }
    }
    if k == 49 || k == 124 {
      if !e.isARepeat {
        release(false)
        held = k
        let work = DispatchWorkItem { [weak self] in
          guard let self, self.held == k else { return }
          self.boost = self.speed
          self.wasPaused = self.paused
          self.rate(max(self.speed, k == 49 ? 2 : 3), remember: false)
          if self.paused { self.toggle() }
          self.message(String(format: "快放 %g×", self.speed), "forward.fill")
        }
        press = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: work)
      }
      return true
    }
    if let i = ([29, 18, 19, 20, 21, 23, 22, 26, 28, 25] as [UInt16]).firstIndex(of: k) {
      seek(Double(i) * duration / 10)
      showPosition("timer")
      return true
    }
    switch k {
    case 53:
      if normalFrame != nil {
        floatWindow()
      } else if popup != nil {
        popup = nil
      } else if panel {
        panel = false
      } else if window?.styleMask.contains(.fullScreen) == true {
        window?.toggleFullScreen(nil)
      } else {
        back()
      }
    case 123: jump(-5)
    case 125, 126:
      setVolume(volume + (k == 125 ? -5 : 5))
      showVolume()
    case 30, 33, 42:
      rate(k == 42 ? 1 : speed + (k == 30 ? 0.25 : -0.25))
      message(String(format: "%g×", speed), "gauge.with.needle")
    case 46:
      if !e.isARepeat {
        mute()
        showVolume()
      }
    case 3: if !e.isARepeat && normalFrame == nil { window?.toggleFullScreen(nil) }
    case 32: undo()
    default: return false
    }
    return true
  }
}
