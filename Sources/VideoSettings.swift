import AppKit

enum Scaling: String, CaseIterable, Codable {
  case lanczos = "lanczos"
  case spline = "spline36"
  case ewa = "ewa_lanczossharp"
  case mitchell = "mitchell"
  case light = "bilinear"
  var title: String {
    switch self {
    case .lanczos: return "Lanczos"
    case .spline: return "Spline36"
    case .ewa: return "EWA Lanczos Sharp"
    case .mitchell: return "Mitchell"
    case .light: return "双线性"
    }
  }
}
enum Quality: String, CaseIterable, Codable {
  case original = "原画"
  case fine = "精细"
  case cinema = "电影"
  case anime = "动画"
  case soft = "低清"
  case power = "节能"
  var filter: Detail {
    switch self {
    case .original: return Detail()
    case .fine:
      return Detail(scale: .ewa, chroma: .spline, down: .mitchell, ring: 0.65, adaptive: true)
    case .cinema: return Detail(scale: .ewa, chroma: .spline, down: .mitchell, ring: 0.5, band: 24)
    case .anime:
      return Detail(
        scale: .lanczos, chroma: .spline, down: .mitchell, ring: 0.7, band: 20, sharp: 0.24)
    case .soft:
      return Detail(
        scale: .spline, chroma: .spline, down: .mitchell, ring: 0.65, band: 28, passes: 2,
        adaptive: true)
    case .power: return Detail(scale: .light, chroma: .light, down: .light)
    }
  }
}
struct Detail: Codable, Equatable {
  var scale: Scaling = .lanczos
  var chroma: Scaling?
  var down: Scaling?
  var ring = 0.0
  var band = 0
  var passes = 1
  var sharp = 0.0
  var adaptive = false
}
enum Temp: String, Codable, CaseIterable {
  case cool = "偏冷"
  case neutral = "标准"
  case warm = "偏暖"
}
struct Look: Codable, Equatable {
  var detail = Detail()
  var brightness = 0, contrast = 0, saturation = 0, gamma = 0, hue = 0
  var temp: Temp = .neutral
  var parameters: [String: String] {
    let d = detail
    var files = [String]()
    if d.adaptive { files.append("Detail") }
    if temp != .neutral { files.append(temp == .warm ? "Warm" : "Cool") }
    let shaders = files.compactMap { Bundle.main.path(forResource: $0, ofType: "glsl") }
    return [
      "brightness": String(brightness), "contrast": String(contrast),
      "saturation": String(saturation),
      "gamma": String(gamma), "hue": String(hue),
      "scale": d.scale.rawValue, "cscale": d.chroma?.rawValue ?? "",
      "dscale": d.down?.rawValue ?? "hermite",
      "scale-antiring": String(d.ring), "cscale-antiring": String(d.ring),
      "deband": d.band > 0 ? "yes" : "no", "deband-threshold": String(d.band > 0 ? d.band : 48),
      "deband-iterations": String(d.passes), "sharpen": String(d.sharp),
      "glsl-shaders": shaders.joined(separator: ":"),
    ]
  }
}
struct DisplayState: Equatable {
  var transfer = "", primaries = "", eligible = false, enabled = false, error = false
  var isHDR: Bool {
    ["pq", "hlg"].contains(transfer) && ["bt.2020", "display-p3"].contains(primaries)
  }
  var format: String {
    transfer.isEmpty
      ? "检测中" : isHDR ? "HDR · " + transfer.uppercased() : "SDR · " + transfer.uppercased()
  }
  var output: String { enabled ? "HDR · PQ" : "SDR" }
  var key: String { enabled ? "image.hdr" : "image.sdr" }
}
struct Geometry {
  var aspect = "默认"
  var rotate = 0
  var zoom = 1.0
  var fill = false
  var crop = "无"
  static let ratios = ["默认", "16:9", "4:3", "2.35:1", "2.39:1", "1:1"]
}
struct Sound {
  var delay = 0.0
  var bass = 0, voice = 0, treble = 0
  var filters: String {
    [(100, bass), (1800, voice), (8800, treble)].compactMap { f, g in
      g == 0 ? nil : "lavfi=[equalizer=f=\(f):t=q:w=0.8:g=\(g)]"
    }.joined(separator: ",")
  }
}

extension Playback {
  var defaults: UserDefaults { UserDefaults.standard }
  var hwMode: String { hardware ? "auto-safe" : "no" }
  var activeLook: Look { comparing ? Look() : look }

  func updateDisplay(force: Bool = false) {
    guard loaded else { return }
    let transfer = read("video-params/gamma")
    let prim = read("video-params/primaries")
    let eligible =
      (window?.screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) > 1
    var state = DisplayState(transfer: transfer, primaries: prim, eligible: eligible)
    if !force && transfer == display.transfer && prim == display.primaries
      && eligible == display.eligible
    {
      return
    }
    let request = hdr && state.isHDR && eligible
    if request && video.configureOutput(prim) && video.extendedOutput && read("target-trc") == "pq"
      && read("target-prim") == prim
    {
      state.enabled = true
    } else {
      let reset = video.configureOutput("")
      state.error = request || !reset
    }
    let changed = state.key != display.key || force
    display = state
    if changed {
      var saved = Look()
      if let raw = defaults.data(forKey: state.key),
        let preset = try? JSONDecoder().decode(Look.self, from: raw)
      {
        saved = preset
      }
      comparing = false
      if commit(saved, force: true) { look = saved }
    }
    diagnostics()
  }
  func setHDR(_ enabled: Bool) {
    hdr = enabled
    defaults.set(enabled, forKey: "enableHDR")
    updateDisplay(force: true)
  }
  func setHardware(_ enabled: Bool) {
    guard let m = movie, loaded, enabled != hardware else { return }
    // Open at the existing time with a fresh decoder so HEVC reference frames
    // are decoded from the preceding keyframe instead of switching mid-GOP.
    let mode = enabled ? "auto-safe" : "no"
    let opts =
      "hwdec=" + mode + ",start=" + String(max(0, elapsed)) + ",pause=" + (paused ? "yes" : "no")
    guard video.send(["loadfile", m.path, "replace", "-1", opts]) else {
      message("无法切换解码器")
      return
    }
    hardware = enabled
    defaults.set(enabled, forKey: "hardware")
    switchingDecoder = true
    loaded = false
  }
  @discardableResult func commit(_ proposed: Look, force: Bool = false) -> Bool {
    let old = activeLook.parameters
    let values = proposed.parameters
    var changed = [String]()
    for k in values.keys.sorted() where force || old[k] != values[k] {
      if force, let v = values[k], let current = video.read(k),
        current == v || (Double(current) != nil && Double(current) == Double(v))
      {
        continue
      }
      guard let v = values[k], set(k, v) else {
        for prev in changed { if let last = old[prev] { set(prev, last) } }
        message("未能设置 \(k)，已还原")
        return false
      }
      changed.append(k)
    }
    return true
  }
  func adjust(_ change: (inout Look) -> Void) {
    var proposed = look
    change(&proposed)
    guard commit(proposed) else { return }
    comparing = false
    look = proposed
    if let data = try? JSONEncoder().encode(proposed) { defaults.set(data, forKey: display.key) }
  }
  func apply(_ q: Quality) { adjust { $0.detail = q.filter } }
  func compare() {
    if commit(comparing ? look : Look()) { comparing.toggle() }
  }
  func transform(_ change: (inout Geometry) -> Void) {
    var g = geometry
    change(&g)
    func applyGeometry(_ value: Geometry) -> Bool {
      var crop = ""
      if value.crop != "无" {
        let dims = value.crop.split(separator: ":").compactMap { Double($0) }
        let w = number("video-params/w")
        let h = number("video-params/h")
        guard dims.count == 2, w > 0, h > 0 else { return false }
        let aspect =
          dims[0] / dims[1]
          / max(0.01, number("video-params/par") == 0 ? 1 : number("video-params/par"))
        let cw = Int(min(w, h * aspect) / 2) * 2
        let ch = Int(min(h, w / aspect) / 2) * 2
        crop = "\(cw)x\(ch)+\(Int(w-Double(cw))/2)+\(Int(h-Double(ch))/2)"
      }
      return set("video-aspect-override", value.aspect == "默认" ? "-2" : value.aspect)
        && set("video-rotate", String(value.rotate))
        && set("video-zoom", String(log2(value.zoom)))
        && set("panscan", value.fill ? "1" : "0")
        && set("video-crop", crop)
    }
    if applyGeometry(g) {
      geometry = g
    } else {
      _ = applyGeometry(geometry)
      message("此片源不支持该画幅")
    }
  }
  func mix(_ change: (inout Sound) -> Void) {
    var s = sound
    change(&s)
    if s.delay != sound.delay && !set("audio-delay", String(s.delay)) {
      message("音频延迟设置失败")
      return
    }
    if s.filters != sound.filters && !set("af", s.filters) {
      set("audio-delay", String(sound.delay))
      message("均衡器不可用")
      return
    }
    sound = s
  }
  func diagnostics() {
    guard loaded else { return }
    let fmt = read("video-format")
    let fps = number("container-fps")
    let mac = window?.screen
    let hw = read("hwdec-current")
    let hwFormat = read("video-params/hw-pixelformat")
    let headroom = mac?.maximumExtendedDynamicRangeColorComponentValue ?? 1
    let rows = [
      ["视频", fmt.uppercased() + " · " + read("width") + " × " + read("height")],
      ["帧率", String(format: "%.3f fps", fps)],
      ["像素格式", hwFormat.isEmpty ? read("video-params/pixelformat") : hwFormat],
      ["片源", display.format], ["色域", display.primaries.uppercased()],
      ["输出", display.output + " · " + read("target-prim").uppercased()],
      ["解码", hw == "no" || hw.isEmpty ? "软件解码" : hw],
      ["屏幕", mac?.localizedName ?? "—"],
      ["EDR 余量", String(format: "%.2f×", Double(headroom))],
      ["渲染缓冲", video.surfaceBits > 0 ? "\(video.surfaceBits) bit / 通道" : "—"],
      ["丢帧", read("frame-drop-count")], ["音频", read("audio-codec-name").uppercased()],
      ["声道", read("audio-params/channels")],
    ]
    if rows != stats { stats = rows }
  }
  func floatWindow() {
    guard let win = window, !win.styleMask.contains(.fullScreen) else { return }
    if let restore = normalFrame {
      normalFrame = nil
      win.level = .normal
      win.collectionBehavior = previousBehavior
      win.minSize = NSSize(width: 690, height: 430)
      win.setFrame(restore, display: true)
      win.setFrameAutosaveName("Cinema")
    } else {
      guard let area = win.screen?.visibleFrame else { return }
      panel = false
      popup = nil
      normalFrame = win.frame
      previousBehavior = win.collectionBehavior
      win.setFrameAutosaveName("")
      win.level = .floating
      win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      win.minSize = NSSize(width: 340, height: 210)
      win.setFrame(
        NSRect(x: area.maxX - 484, y: area.minY + 24, width: 460, height: 276), display: true)
    }
    reveal()
  }
}
