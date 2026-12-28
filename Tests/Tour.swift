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
    // A real click on the middle tab, through the window.
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      if let e = NSEvent.mouseEvent(
        with: type, location: NSPoint(x: 570, y: app.win.frame.height - LumaTheme.navHeight / 2),
        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: app.win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
      { app.win.sendEvent(e) }
    }
    await pause(0.3)
    print(shelf.browser.tab == .library ? "PASS" : "FAIL", "tab click")
    fflush(stdout)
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
    shelf.missingIDs = []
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
    shelf.missingIDs = [films[1].id, films[3].id]
    await pause(0.5)
    shot("06h-missing")
    shelf.managingFolders = true
    await pause(1.1)
    if let sheet = app.win.attachedSheet { capture(sheet, out, "06i-folders") }
    shelf.managingFolders = false
    await pause(0.6)
    shelf.missingIDs = []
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
    shelf.browser.query = "长夜灯塔 S2E3"
    await pause(0.5)
    shot("06f-episode-search")
    shelf.selection = films[0]
    await pause(0.9)
    if let sheet = app.win.attachedSheet { capture(sheet, out, "06g-episode-target") }
    shelf.selection = nil
    await pause(0.5)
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
    for page in 0..<5 {
      p.page = page
      p.controls = true
      p.hideAt = .distantFuture
      await pause(1.3)
      shot("14-panel-\(page)")
    }
    p.panel = false
    shelf.showingShortcuts = true
    await pause(1)
    if let sheet = app.win.attachedSheet { capture(sheet, out, "18-shortcuts") }
    shelf.showingShortcuts = false
    await pause(0.6)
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

    p.start(shelf.library[shelf.library.count - 2])
    await pause(1.5)
    // A floating window can't enter full screen.
    app.win.level = .normal
    app.win.collectionBehavior.insert(.fullScreenPrimary)
    app.win.makeKeyAndOrderFront(nil)
    app.win.toggleFullScreen(nil)
    await pause(2.5)
    print(app.win.styleMask.contains(.fullScreen) ? "PASS" : "FAIL", "entered full screen")
    p.controls = true
    p.hideAt = .distantFuture
    await pause(0.6)
    shot("19-fullscreen")
    app.win.toggleFullScreen(nil)
    await pause(2.5)
    p.back()
    await pause(1)
    shot("20-after-fullscreen")
    print(app.win.styleMask.contains(.fullScreen) ? "FAIL" : "PASS", "left full screen")
    fflush(stdout)

    for file in art { try? fm.removeItem(at: file) }
    shelf.browser.show(.home)
    shelf.data = Catalog()
    shelf.flush()
    NSApp.terminate(nil)
  }
}

// Checks that the blue focus ring never shows: Luma --focus DIR
// Needs keyboard navigation turned on in System Settings, and takes focus for a few seconds.
// Start it with open, which activates it: open -n -W TestCinema.app --args --focus DIR
func runFocusTour(_ app: AppDelegate, _ out: String) {
  precondition(Bundle.main.bundleIdentifier == "local.luma.cinematest")
  let shelf = app.shelf
  Task { @MainActor in
    func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    @MainActor func activate() async {
      for _ in 0..<6 where !NSApp.isActive {
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        await pause(0.5)
      }
      await pause(0.5)
    }
    // Posted, so it takes the same path as a real key press.
    @MainActor func tab(_ window: NSWindow) async {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false,
          keyCode: 48)
        {
          NSApp.postEvent(event, atStart: false)
        }
      }
      await pause(0.5)
    }
    // Nothing else on these screens is blue.
    @MainActor func blue(_ window: NSWindow, _ name: String) -> Int {
      capture(window, out, name)
      let file = URL(fileURLWithPath: out).appendingPathComponent(name + ".png")
      guard let data = try? Data(contentsOf: file), let image = NSBitmapImageRep(data: data) else {
        return -1
      }
      var count = 0
      for y in 0..<image.pixelsHigh {
        for x in 0..<image.pixelsWide {
          guard let c = image.colorAt(x: x, y: y) else { continue }
          if c.blueComponent - c.redComponent > 0.2 { count += 1 }
        }
      }
      return count
    }
    @MainActor func check(_ window: NSWindow, _ name: String) async {
      for step in 0...10 {
        // An inactive window can hide the ring, so say which it was.
        let active = NSApp.isActive && window.isKeyWindow
        // Menus are AppKit buttons, which draw a ring of their own.
        let view = window.firstResponder as? NSView
        let menu = view is NSPopUpButton
        let off = !menu || view?.focusRingType == NSFocusRingType.none
        let count = blue(window, "\(name)-\(step)")
        print(
          count >= 0 && count < 20 && off ? "PASS" : "FAIL", name, "no ring after", step, "tabs,",
          active ? "active," : "inactive,", menu ? "menu," : "control,", count, "blue pixels")
        fflush(stdout)
        await tab(window)
      }
    }
    // Menus are left out of Tab navigation. They must still open with the mouse.
    @MainActor func clickMenus(_ window: NSWindow, _ name: String) async {
      func find(_ view: NSView) -> [NSPopUpButton] {
        ((view as? NSPopUpButton).map { [$0] } ?? []) + view.subviews.flatMap(find)
      }
      func middle(_ view: NSView) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
      }
      // Cards keep a menu that takes clicks only while the pointer is over them.
      let root = window.contentView?.superview
      guard let button = root.map(find)?.first(where: { root?.hitTest(middle($0)) === $0 }) else {
        return print("FAIL", name, "has a menu under the pointer")
      }
      var opened = 0
      let token = NotificationCenter.default.addObserver(
        forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
      ) { note in
        opened += 1
        let menu = note.object as? NSMenu
        RunLoop.main.perform(inModes: [.eventTracking]) { menu?.cancelTrackingWithoutAnimation() }
      }
      let spot = middle(button)
      // Straight to the view under the pointer: an inactive window ignores its first click.
      let now = ProcessInfo.processInfo.systemUptime
      if let down = NSEvent.mouseEvent(
        with: .leftMouseDown, location: spot, modifierFlags: [], timestamp: now,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
      {
        button.mouseDown(with: down)
      }
      await pause(0.5)
      NotificationCenter.default.removeObserver(token)
      print(opened > 0 ? "PASS" : "FAIL", name, "menu opens with a click")
      fflush(stdout)
    }
    shelf.data = Catalog()
    shelf.data.films = (1...4).map { Movie(URL(fileURLWithPath: "/tmp/luma-tour/长夜灯塔.S01E0\($0).mkv")) }
    shelf.browser.show(.home)
    app.win.setContentSize(NSSize(width: 1140, height: 738))
    app.win.makeKeyAndOrderFront(nil)
    await activate()
    await pause(1)
    await check(app.win, "home")
    await clickMenus(app.win, "home")
    shelf.browser.show(.library)
    await pause(1)
    await clickMenus(app.win, "library")
    shelf.browser.show(.home)
    shelf.selection = shelf.library[0]
    await pause(1.2)
    await activate()
    if let sheet = app.win.attachedSheet { await check(sheet, "series") }
    shelf.selection = nil
    await pause(0.6)
    shelf.data = Catalog()
    shelf.flush()
    NSApp.terminate(nil)
  }
}
