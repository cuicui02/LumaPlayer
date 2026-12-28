import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
  let shelf = Shelf()
  lazy var p = Playback(shelf)
  var win: NSWindow!
  var monitor: Any?, observer: AnyCancellable?, click: DispatchWorkItem?
  var waiting = [URL]()
  private var cornerTracking: NSTrackingArea?
  private var hideCorner: DispatchWorkItem?
  @Published private var cornerActive = false
  private var systemTitlebar = false
  private var chromeObservers = [NSObjectProtocol]()

  private var inPlayer = false

  // Centers the window buttons on the navigation row. Over a movie they stay in the corner,
  // inside the black band above the picture. AppKit puts them back whenever it
  // lays out the titlebar, so this also runs after each of those layouts.
  private func placeWindowButtons() {
    guard let win, !systemTitlebar, !win.styleMask.contains(.fullScreen),
      let bar = win.standardWindowButton(.closeButton)?.superview?.superview
    else { return }
    let height: CGFloat = inPlayer ? 32 : LumaTheme.navHeight
    let left: CGFloat = inPlayer ? 12 : 20
    let frame = NSRect(x: 0, y: win.frame.height - height, width: win.frame.width, height: height)
    if bar.frame != frame { bar.frame = frame }
    let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    for (i, kind) in kinds.enumerated() {
      guard let button = win.standardWindowButton(kind) else { continue }
      let origin = NSPoint(
        x: left + CGFloat(i) * 20, y: ((height - button.frame.height) / 2).rounded())
      if button.frame.origin != origin { button.setFrameOrigin(origin) }
    }
  }

  private func watchTitlebar() {
    guard let close = win.standardWindowButton(.closeButton),
      let bar = close.superview?.superview
    else { return }
    for view in [bar, close] {
      view.postsFrameChangedNotifications = true
      chromeObservers.append(
        NotificationCenter.default.addObserver(
          forName: NSView.frameDidChangeNotification, object: view, queue: nil
        ) { [weak self] _ in self?.placeWindowButtons() })
    }
    placeWindowButtons()
  }

  private var buttonRegion: NSRect {
    NSRect(x: 0, y: win.frame.height - 64, width: 180, height: 64)
  }

  private func trackWindowButtons() {
    guard let view = win?.contentView else { return }
    let rect = view.convert(buttonRegion, from: nil)
    if cornerTracking?.rect == rect { return }
    if let area = cornerTracking { view.removeTrackingArea(area) }
    // Track entry from outside even when this window isn't key.
    let area = NSTrackingArea(
      rect: rect, options: [.activeAlways, .mouseEnteredAndExited],
      owner: self, userInfo: nil)
    view.addTrackingArea(area)
    cornerTracking = area
  }

  @objc func mouseEntered(_ event: NSEvent) {
    if event.trackingArea === cornerTracking { hoverCorner(true) }
  }

  @objc func mouseExited(_ event: NSEvent) {
    if event.trackingArea === cornerTracking { hoverCorner(false) }
  }

  private func hoverCorner(_ inside: Bool) {
    if inside {
      hideCorner?.cancel()
      hideCorner = nil
      if !cornerActive { cornerActive = true }
    } else if cornerActive && hideCorner == nil {
      let hide = DispatchWorkItem { [weak self] in self?.resetCorner() }
      hideCorner = hide
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: hide)
    }
  }

  private func resetCorner() {
    hideCorner?.cancel()
    hideCorner = nil
    cornerActive = false
  }

  private func showWindowButtons(_ visible: Bool) {
    for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      win.standardWindowButton(button)?.isHidden = !visible
    }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.appearance = NSAppearance(named: .darkAqua)
    photos.totalCostLimit = 128 << 20
    let root = NSHostingView(rootView: Root(shelf: shelf, p: p))
    win = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1140, height: 738),
      styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    win.delegate = self
    win.title = "LUMA"
    win.titleVisibility = .hidden
    win.titlebarAppearsTransparent = true
    win.titlebarSeparatorStyle = .none
    win.backgroundColor = .black
    win.acceptsMouseMovedEvents = true
    root.sizingOptions = []
    win.contentView = root
    win.minSize = NSSize(width: 690, height: 430)
    win.center()
    win.setFrameAutosaveName("Cinema")
    p.window = win
    menu()
    watchTitlebar()
    trackWindowButtons()
    observer = p.$movie.combineLatest(p.$controls, $cornerActive).sink {
      [weak self] movie, controls, nearButtons in
      guard let self else { return }
      let title = movie?.label ?? "LUMA"
      if self.win.title != title { self.win.title = title }
      self.inPlayer = movie != nil
      if !self.systemTitlebar {
        self.showWindowButtons(movie == nil || controls || nearButtons)
        self.placeWindowButtons()
      }
    }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [
      .keyDown, .keyUp, .mouseMoved, .leftMouseDown, .scrollWheel,
    ]) { [weak self] e in
      guard let self, e.window == self.win else { return e }
      return self.handle(e) ? nil : e
    }
    #if TEST
      win.order(.below, relativeTo: 0)
    #else
      win.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    #endif
    if !waiting.isEmpty {
      shelf.add(waiting, play: p.start)
      waiting = []
    }
    #if TEST
      runTest(self)
    #endif
  }
  func handle(_ e: NSEvent) -> Bool {
    guard p.movie != nil, win.attachedSheet == nil else { return false }
    if e.type == .keyUp || e.type == .keyDown { return p.key(e) }
    let y = e.locationInWindow.y
    let barTop = p.controls ? p.barHeight : 0
    if e.type == .mouseMoved || e.type == .leftMouseDown {
      hoverCorner(buttonRegion.contains(e.locationInWindow))
    }
    if e.type == .mouseMoved {
      if p.panel && y > barTop
        && e.locationInWindow.x >= win.frame.width - p.sideWidth
      {
        p.leftWindow()
        return false
      }
      p.moved(y)
      return false
    }
    if p.panel && y > barTop && e.locationInWindow.x >= win.frame.width - p.sideWidth {
      return false
    }
    guard y < win.frame.height - 34, y > barTop,
      win.isKeyWindow, p.popup == nil
    else { return false }
    if e.type == .leftMouseDown {
      click?.cancel()
      if e.clickCount == 2 {
        if p.normalFrame != nil { p.floatWindow() } else { win.toggleFullScreen(nil) }
      } else {
        let work = DispatchWorkItem { [weak self] in
          if let self, self.win.isKeyWindow, self.p.movie != nil { self.p.toggle() }
        }
        click = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24, execute: work)
      }
      return true
    }
    if e.type == .scrollWheel {
      if !e.momentumPhase.isEmpty { return true }
      if abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) {
        p.seek(p.elapsed + e.scrollingDeltaX * (e.hasPreciseScrollingDeltas ? 0.09 : 1))
        p.showPosition(e.scrollingDeltaX < 0 ? "gobackward" : "goforward")
      } else if p.cast != nil {
        // Gentler than on this Mac. The living room hears every step.
        p.nudgeTVVolume(e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.0012 : 0.01))
      } else {
        p.setVolume(p.volume + e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.42 : 2))
        p.showVolume()
      }
      return true
    }
    return false
  }
  func menu() {
    let main = NSMenu()
    func section(_ name: String) -> NSMenu {
      let menu = NSMenu(title: name)
      let item = NSMenuItem()
      item.submenu = menu
      main.addItem(item)
      return menu
    }
    let app = section("LUMA")
    app.addItem(
      withTitle: "关于 LUMA", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
      keyEquivalent: "")
    app.addItem(.separator())
    app.addItem(withTitle: "隐藏 LUMA", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    app.addItem(
      withTitle: "退出 LUMA", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let file = section("文件")
    file.addItem(withTitle: "打开视频…", action: #selector(openFile), keyEquivalent: "o").target = self
    file.addItem(withTitle: "添加文件夹…", action: #selector(openFolder), keyEquivalent: "O").target =
      self
    file.addItem(withTitle: "管理文件夹…", action: #selector(manageFolders), keyEquivalent: "")
      .target = self
    file.addItem(withTitle: "返回片库", action: #selector(library), keyEquivalent: "l").target = self
    file.addItem(
      withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    let edit = section("编辑")
    for (name, sel, key) in [
      ("剪切", "cut:", "x"), ("拷贝", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a"),
    ] {
      edit.addItem(withTitle: name, action: NSSelectorFromString(sel), keyEquivalent: key)
    }
    edit.addItem(.separator())
    edit.addItem(withTitle: "搜索片库", action: #selector(search), keyEquivalent: "f").target = self
    let view = section("显示")
    for (i, tab) in LibraryTab.allCases.enumerated() {
      let item = view.addItem(
        withTitle: tab.rawValue, action: #selector(showTab), keyEquivalent: String(i + 1))
      item.target = self
      item.tag = i
    }
    let videoMenu = section("播放")
    let cast = videoMenu.addItem(withTitle: "投屏到电视…", action: #selector(showCast), keyEquivalent: "C")
    cast.target = self
    videoMenu.addItem(withTitle: "画面与声音设置", action: #selector(showVideo), keyEquivalent: ",")
      .target = self
    videoMenu.addItem(withTitle: "切换迷你窗口", action: #selector(smallWindow), keyEquivalent: "p")
      .target = self
    let window = section("窗口")
    window.addItem(
      withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    window.addItem(
      withTitle: "切换全屏", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f"
    ).keyEquivalentModifierMask = [.control, .command]
    let help = section("帮助")
    help.addItem(withTitle: "快捷操作", action: #selector(showShortcuts), keyEquivalent: "/")
      .target = self
    NSApp.mainMenu = main
    NSApp.helpMenu = help
  }
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(showCast):
      menuItem.title = p.cast == nil ? "投屏到电视…" : (p.castReady ? "停止投屏并切回本机" : "取消连接")
      return p.loaded
    case #selector(showVideo): return p.movie != nil && p.cast == nil
    case #selector(showShortcuts): return win.attachedSheet == nil
    case #selector(manageFolders):
      return p.movie == nil && win.attachedSheet == nil && !shelf.library.isEmpty
    case #selector(library): return p.movie != nil
    case #selector(search), #selector(showTab): return p.movie == nil && win.attachedSheet == nil
    case #selector(smallWindow): return p.movie != nil && p.cast == nil && !win.styleMask.contains(.fullScreen)
    default: return true
    }
  }
  @objc func showCast() {
    guard p.loaded else { return }
    if p.cast != nil { p.finishCast(); return }
    if p.normalFrame != nil { p.floatWindow() }
    p.reveal()
    p.popup = "cast"
  }
  @objc func showVideo() {
    guard p.movie != nil, p.cast == nil else { return }
    if p.normalFrame != nil { p.floatWindow() }
    p.panel.toggle()
    p.diagnostics()
    p.reveal()
  }
  @objc func search() { shelf.search() }
  @objc func manageFolders() { shelf.showFolders() }
  @objc func showShortcuts() {
    if p.normalFrame != nil { p.floatWindow() }
    p.popup = nil
    shelf.showingShortcuts = true
  }
  @objc func showTab(_ sender: NSMenuItem) {
    shelf.endSearch()
    shelf.report = nil
    shelf.browser.show(LibraryTab.allCases[sender.tag])
  }
  @objc func smallWindow() { if p.movie != nil { p.floatWindow() } }
  @objc func openFile() { shelf.choose(false, play: p.start) }
  @objc func openFolder() { shelf.choose(true, play: p.start) }
  @objc func library() { if p.movie != nil { p.back() } }
  func application(_ application: NSApplication, open urls: [URL]) {
    if win == nil {
      waiting += urls
    } else {
      win.makeKeyAndOrderFront(nil)
      shelf.add(urls, play: p.start)
    }
  }
  func applicationDidBecomeActive(_ n: Notification) {
    #if !TEST
      if win != nil && p.movie == nil { shelf.checkLocations() }
    #endif
  }
  func applicationDidResignActive(_ n: Notification) {
    p.popup = nil
    p.resign()
  }
  func windowDidResignKey(_ n: Notification) {
    click?.cancel()
    resetCorner()
    p.resign()
  }
  func windowDidChangeScreen(_ notification: Notification) { if p.loaded { p.updateDisplay() } }
  // Runs once per event that touches the window, after any titlebar layout it caused.
  func windowDidUpdate(_ notification: Notification) { placeWindowButtons() }
  func windowDidResize(_ notification: Notification) {
    placeWindowButtons()
    trackWindowButtons()
  }
  func windowWillEnterFullScreen(_ notification: Notification) {
    systemTitlebar = true
    p.fullscreen = true
    showWindowButtons(true)
    if p.normalFrame != nil { p.floatWindow() }
  }
  func windowDidExitFullScreen(_ notification: Notification) {
    systemTitlebar = false
    p.fullscreen = false
    resetCorner()
    placeWindowButtons()
    trackWindowButtons()
  }
  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    systemTitlebar = false
    p.fullscreen = false
    resetCorner()
    placeWindowButtons()
  }
  func windowDidMiniaturize(_ n: Notification) {
    resetCorner()
    p.resign()
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    #if TEST
      // The integration test orders the sole window out and then back in.
      return false
    #else
      return true
    #endif
  }
  func applicationWillTerminate(_ notification: Notification) {
    if let monitor { NSEvent.removeMonitor(monitor) }
    if p.normalFrame != nil { p.floatWindow() }
    if p.movie != nil { p.record() }
    p.endSharing()
    p.timer?.invalidate()
    p.allowDisplaySleep()
    if p.madeVideo { p.video.shutdown() }
    shelf.thumbs.cancelAllOperations()
    shelf.flush()
  }
}
let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
