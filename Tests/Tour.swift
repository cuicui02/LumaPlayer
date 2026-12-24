import Cocoa

// Saves a picture of every window. An app may capture its own windows without the
// screen recording permission.
@MainActor func capture(_ window: NSWindow, _ folder: String, _ name: String) {
  typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
  guard let call = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
    let image = unsafeBitCast(call, to: Capture.self)(
      .null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue()
  else { return }
  try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
    .write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
}

// Walks through the screens and saves pictures: Luma --tour DIR
func runTour(_ app: AppDelegate, _ out: String) {
  precondition(Bundle.main.bundleIdentifier == "local.luma.cinematest")
  let p = app.p
  let shelf = app.shelf
  let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("fixtures")

  Task { @MainActor in
    func pause(_ seconds: Double) async {
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
    }
    @MainActor func shot(_ name: String) {
      capture(app.win, out, name)
    }
    @MainActor func size(_ w: CGFloat, _ h: CGFloat) { app.win.setContentSize(NSSize(width: w, height: h)) }

    // A covered window stops redrawing video, so keep this one in front without focus.
    app.win.level = .floating
    app.win.orderFrontRegardless()
    app.win.ignoresMouseEvents = true
    p.setVolume(0)
    p.isFocused = { true }
    shelf.data = Catalog()
    shelf.browser.show(.home)
    size(1140, 738)
    await pause(1.2)
    shot("01-welcome")
    shelf.browser.show(.library)
    await pause(0.8)
    shot("02-library-empty")

    var films = [Movie]()
    var art = [URL]()
    func add(_ path: String, _ scene: Int?, _ change: (inout Movie) -> Void = { _ in }) {
      var m = Movie(URL(fileURLWithPath: "/tmp/luma-tour/" + path))
      if let scene, let source = Movie.demos[scene].artURL {
        let name = "tour-\(films.count).jpg"
        let copy = cache.appendingPathComponent(name)
        try? fm.removeItem(at: copy)
        try? fm.copyItem(at: source, to: copy)
        art.append(copy)
        m.art = name
      }
      m.duration = 2880
      change(&m)
      films.append(m)
    }
    for e in 1...12 {
      add("长夜灯塔/Season 1/长夜灯塔.S01E\(e).2160p.HDR.mkv", e % 3) {
        if e < 5 { $0.progress = 2880; $0.touched = Double(e) }
        if e == 5 { $0.progress = 1210; $0.touched = 90 }
      }
    }
    for e in 1...8 { add("长夜灯塔/Season 2/长夜灯塔.S02E\(e).2160p.HDR.mkv", (e + 1) % 3) }
    add("极光来信.2025.2160p.HDR.mkv", 1) { $0.progress = 3100; $0.duration = 6900; $0.touched = 80 }
    add("The Long Way Home Across the Northern Mountains.1080p.mkv", 0) { $0.favorite = true; $0.duration = 7420 }
    for e in 1...6 { add("雾港/雾港.S01E0\(e).1080p.mp4", 2) { $0.progress = 2880; $0.touched = 5 } }
    add("家庭录像 2024 夏.mov", nil) { $0.duration = 312 }
    add("山中来客.1080p.mkv", 0) { $0.progress = 900; $0.duration = 5400; $0.touched = 70 }
    add("绯色回声.720p.mp4", 2) { $0.favorite = true; $0.duration = 5800 }
    add("海岸线.2160p.mkv", 1) { $0.duration = 6100 }
    shelf.data.films = films
    shelf.browser.show(.home)
    await pause(1.5)
    shot("03-home")
    size(690, 430)
    await pause(1)
    shot("04-home-small")
    shelf.browser.show(.library)
    await pause(0.8)
    shot("05-library-small")
    size(1140, 738)
    await pause(0.8)
    shot("06-library")
    shelf.search()
    await pause(0.7)
    shot("06b-search")
    shelf.browser.query = "长夜"
    await pause(0.7)
    shot("06c-search-results")
    size(690, 430)
    await pause(0.8)
    shot("06d-search-small")
    size(1140, 738)
    shelf.endSearch()
    let gone = shelf.library.last!
    shelf.undoable("已移出「\(gone.label)」", [gone]) { shelf.data.films.removeLast() }
    await pause(0.8)
    shot("06e-undo")
    shelf.undoNote?.revert()
    await pause(0.6)
    shelf.report = ImportReport(files: films, fresh: Array(films.prefix(21)))
    await pause(0.6)
    shot("07-library-report")
    shelf.report = nil
    shelf.browser.byFile = true
    shelf.browser.status = .watching
    await pause(0.8)
    shot("08-files-filtered")
    shelf.browser.query = "不存在"
    await pause(0.6)
    shot("09-no-results")
    shelf.browser.show(.favorites)
    await pause(0.8)
    shot("10-favorites")
    shelf.browser.show(.home)
    shelf.selection = films[0]
    await pause(1.2)
    if let sheet = app.win.attachedSheet { capture(sheet, out, "11-series") }
    shelf.selection = nil
    await pause(0.8)

    shelf.data.films += [
      Movie(folder.appendingPathComponent("暮色山海.S01E01.1080p.mkv")),
      Movie(folder.appendingPathComponent("暮色山海.S01E02.mp4")),
    ]
    p.start(shelf.library[shelf.library.count - 2])
    await pause(3)
    p.controls = true
    p.hideAt = .distantFuture
    await pause(0.6)
    shot("12-player")
    for id in ["speed", "episodes", "tracks", "settings"] {
      p.popup = id
      await pause(0.9)
      if let pop = NSApp.windows.first(where: { $0 != app.win && $0.isVisible && $0.frame.width > 100 }) {
        capture(pop, out, "13-popover-" + id)
      }
      p.popup = nil
      await pause(0.6)
    }
    p.panel = true
    for page in 0..<4 {
      p.page = page
      p.controls = true
      p.hideAt = .distantFuture
      await pause(1.3)
      shot("14-panel-\(page)")
    }
    p.panel = false
    size(690, 430)
    p.hideAt = .distantFuture
    p.controls = true
    p.toast = Toast(text: "音量 60%", symbol: "speaker.wave.2.fill", level: 0.6)
    p.toastUntil = .distantFuture
    await pause(0.8)
    shot("15-player-small")
    p.toast = nil
    p.floatWindow()
    p.hideAt = .distantFuture
    p.controls = true
    await pause(0.8)
    shot("16-mini")
    p.floatWindow()
    app.win.level = .floating
    shelf.browser.show(.library)
    size(1140, 738)
    shelf.returnOffset = 150
    p.back()
    await pause(1.2)
    shot("17-library-return")

    for file in art { try? fm.removeItem(at: file) }
    shelf.browser.show(.home)
    shelf.data = Catalog()
    shelf.flush()
    NSApp.terminate(nil)
  }
}
