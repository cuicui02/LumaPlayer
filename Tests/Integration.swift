import Cocoa
import SwiftUI

func runTest(_ app: AppDelegate) {
  if CommandLine.arguments.contains("--benchmark") {
    runBenchmark(app)
    return
  }
  if let i = CommandLine.arguments.firstIndex(of: "--tour"), i + 1 < CommandLine.arguments.count {
    runTour(app, CommandLine.arguments[i + 1])
    return
  }
  if let i = CommandLine.arguments.firstIndex(of: "--focus"), i + 1 < CommandLine.arguments.count {
    runFocusTour(app, CommandLine.arguments[i + 1])
    return
  }
  let p = app.p
  let shelf = app.shelf
  if let i = CommandLine.arguments.firstIndex(of: "--cast-test"), i + 1 < CommandLine.arguments.count {
    precondition(Bundle.main.bundleIdentifier == "local.luma.cinematest")
    let url = CommandLine.arguments[i + 1]
    let device = CastDevice(
      name: "客厅电视", address: "127.0.0.1", local: "127.0.0.1",
      control: url, service: "urn:schemas-upnp-org:service:AVTransport:1",
      volume: CastService(
        type: "urn:schemas-upnp-org:service:RenderingControl:1", control: url,
        info: url + "/volume.xml"))
    Task { @MainActor in
      func wait(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<120 {
          if condition() { return true }
          try? await Task.sleep(for: .milliseconds(75))
        }
        return false
      }
      defer {
        fflush(stdout)
        p.back()
        NSApp.terminate(nil)
      }
      p.setVolume(0)
      p.isFocused = { true }
      let shots = ProcessInfo.processInfo.environment["LUMA_CAST_SHOTS"]
      let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("fixtures")
      let clip = Movie(folder.appendingPathComponent("暮色山海.S01E01.1080p.mkv"))
      let second = Movie(folder.appendingPathComponent("暮色山海.S01E02.mp4"))
      shelf.data = Catalog()
      shelf.data.films = [clip, second]
      if let shots {
        app.win.setContentSize(NSSize(width: 1140, height: 738))
        p.start(clip)
        p.hideAt = .distantFuture
        try? await Task.sleep(for: .seconds(3))
        capture(app.win, shots, "player")
        app.win.setContentSize(NSSize(width: 690, height: 430))
        try? await Task.sleep(for: .milliseconds(500))
        capture(app.win, shots, "small")
        app.showCast()
        try? await Task.sleep(for: .milliseconds(550))
        if let picker = NSApp.windows.first(where: { $0 != app.win && $0.isVisible && $0.frame.width > 190 }) {
          capture(picker, shots, "picker")
        }
        p.popup = nil
      } else {
        p.start(clip)
      }
      guard await wait({ p.loaded }) else { print("FAIL local playback"); return }
      print("PASS local playback")
      fflush(stdout)
      p.seek(3)
      p.startCast(device)
      guard await wait({ p.castReady && !p.paused && p.elapsed == 3 && p.read("pause") == "yes" })
      else { print("FAIL cast start", shelf.message ?? ""); return }
      guard await wait({ p.castLevel == CastLevel(value: 20, max: 50, muted: false) })
      else { print("FAIL TV volume"); return }
      if let shots {
        for (name, size) in [
          ("cast-small", NSSize(width: 690, height: 430)), ("cast", NSSize(width: 1140, height: 738)),
        ] {
          app.win.setContentSize(size)
          try? await Task.sleep(for: .milliseconds(500))
          capture(app.win, shots, name)
        }
      }
      p.muteTV()
      guard p.castLevel?.muted == true else { print("FAIL TV mute"); return }
      for value in 21...26 { p.setTVVolume(Double(value)) }
      try? await Task.sleep(for: .milliseconds(1500))
      guard p.castLevel == CastLevel(value: 26, max: 50, muted: false), p.volume == 0
      else { print("FAIL TV volume change", p.castLevel as Any); return }
      print("PASS TV volume and mute")
      p.toggle()
      guard p.paused else { print("FAIL immediate pause"); return }
      try? await Task.sleep(for: .milliseconds(1500))
      guard p.paused else { print("FAIL remote pause"); return }
      for seconds in 4...7 { p.seek(Double(seconds)) }
      guard await wait({ p.cast?.pendingSeek == nil }) else { print("FAIL seek queue"); return }
      p.toggle()
      guard await wait({ !p.paused && p.elapsed == 7 }) else { print("FAIL remote seek"); return }
      p.seek(p.duration - 0.5)
      guard await wait({ p.movie?.id == second.id && p.castReady && !p.paused }),
        p.cast != nil, p.read("pause") == "yes", shelf.current(clip).watched
      else { print("FAIL next episode on TV", p.movie?.fileName ?? "", shelf.message ?? ""); return }
      print("PASS next episode on TV")
      p.seek(7)
      try? await Task.sleep(for: .milliseconds(1300))
      p.finishCast()
      guard await wait({ p.cast == nil && p.read("pause") == "no" && p.number("time-pos") >= 6.9 })
      else { print("FAIL local resume"); return }
      try? await Task.sleep(for: .milliseconds(300))
      print("PASS cast handoff")
    }
    return
  }
  var steps = [(Double, () -> Void)]()
  func later(_ seconds: Double, _ task: @escaping () -> Void) {
    steps.append((seconds, task))
  }
  func check(_ ok: Bool, _ label: String) {
    print(ok ? "PASS" : "FAIL", label)
    fflush(stdout)
  }
  func checkDisplay(_ enabled: Bool, _ label: String) {
    let task = Process()
    let pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
    task.arguments = ["-g", "assertions"]
    task.standardOutput = pipe
    do {
      try task.run()
      let log = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      task.waitUntilExit()
      let assertions = log.split(separator: "\n").filter {
        $0.contains("pid \(getpid())(") && $0.contains("PreventUserIdleDisplaySleep")
          && $0.contains("Luma video playback")
      }
      check(task.terminationStatus == 0 && assertions.count == (enabled ? 1 : 0), label)
    } catch {
      check(false, label)
    }
  }
  checkDisplay(false, "library allows display sleep")
  print("window", app.win.windowNumber, "demos", Movie.demos.count)
  fflush(stdout)
  check(Movie.demos.count == 3, "bundled shorts")
  let markVisible = MainActor.assumeIsolated {
    let renderer = ImageRenderer(content: LumaBrandMark(size: 24, showWordmark: false))
    renderer.scale = 2
    guard let image = renderer.cgImage, image.width == 48, image.height == 48 else { return false }
    let bitmap = NSBitmapImageRep(cgImage: image)
    guard let fold = bitmap.colorAt(x: 8, y: 24)?.usingColorSpace(.sRGB),
      let center = bitmap.colorAt(x: 24, y: 24) else { return false }
    return fold.alphaComponent > 0.9 && fold.redComponent > 0.6 && center.alphaComponent < 0.1
  }
  check(markVisible, "rendered transparent Retina brand mark")
  let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("fixtures")
  guard fm.fileExists(atPath: folder.path) else {
    NSApp.terminate(nil)
    return
  }
  precondition(Bundle.main.bundleIdentifier == "local.luma.cinematest")
  for key in ["hardware", "enableHDR", "image.hdr", "image.sdr"] {
    UserDefaults.standard.removeObject(forKey: key)
  }
  p.hdr = true
  p.hardware = true
  shelf.data = Catalog()
  app.win.setContentSize(NSSize(width: 1140, height: 738))
  // A fully covered CAOpenGLLayer can stop drawing while the player clock advances.
  if CommandLine.arguments.contains("--check-visible") {
    p.setVolume(0)
    p.start(Movie(folder.deletingLastPathComponent().appendingPathComponent("smpte2084.mkv")))
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
      print("Background visible", app.win.occlusionState.contains(.visible), "drops", p.number("frame-drop-count"))
      app.win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
      app.win.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
        let drops = p.number("frame-drop-count")
        let start = p.elapsed
        print("visible", app.win.occlusionState.contains(.visible), app.win.isVisible, app.win.isOnActiveSpace, NSApp.isActive, p.video.surfaceBits)
        check(app.win.occlusionState.contains(.visible) && p.video.surfaceBits >= 10, "visible video surface")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.8) {
          let delta = p.number("frame-drop-count") - drops
          print("Visible 4K sample", p.elapsed - start, "seconds", delta, "new drops")
          check(app.win.occlusionState.contains(.visible) && p.number("width") == 3840
            && p.elapsed - start > 3 && delta < 3, "visible 4K playback")
          p.back()
          NSApp.terminate(nil)
        }
      }
    }
    return
  }
  // Optional long run across the two-minute display timeout on battery.
  if CommandLine.arguments.contains("--check-display-idle") {
    let movie = Movie(folder.appendingPathComponent("暮色山海.S01E01.1080p.mkv"))
    p.setVolume(0)
    p.start(movie)
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
      p.rate(0.25, remember: false)
      let start = p.elapsed
      checkDisplay(true, "awake at start")
      for seconds in [30, 60, 90, 125] {
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) {
          checkDisplay(true, "awake after \(seconds)s")
          if seconds == 125 {
            check(p.elapsed - start > 28 && !p.atEnd, "video advanced beyond idle timeout")
            p.toggle()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
              checkDisplay(false, "pause releases display after long playback")
              p.back()
              NSApp.terminate(nil)
            }
          }
        }
      }
    }
    return
  }
  func key(_ down: Bool, _ code: UInt16) {
    if let e = NSEvent.keyEvent(
      with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: app.win.windowNumber, context: nil, characters: " ",
      charactersIgnoringModifiers: " ", isARepeat: false, keyCode: code)
    {
      _ = p.key(e)
    }
  }
  let windowButtons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
  func buttonsShown(_ shown: Bool) -> Bool {
    windowButtons.allSatisfy { kind in
      guard let button = app.win.standardWindowButton(kind) else { return false }
      return shown ? !button.isHiddenOrHasHiddenAncestor && button.isEnabled : button.isHidden
    }
  }
  @discardableResult func pointer(_ x: CGFloat, _ fromTop: CGFloat,
                                 _ type: NSEvent.EventType = .mouseMoved) -> Bool {
    guard let event = NSEvent.mouseEvent(
      with: type, location: NSPoint(x: x, y: app.win.frame.height - fromTop),
      modifierFlags: [], timestamp: 0, windowNumber: app.win.windowNumber,
      context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
    else { return true }
    return app.handle(event)
  }
  func trackingCoversButtons() -> Bool {
    guard let root = app.win.contentView else { return false }
    return root.trackingAreas.contains { area in
      guard area.owner === app, area.options.contains(.activeAlways) else { return false }
      return windowButtons.allSatisfy { kind in
        guard let button = app.win.standardWindowButton(kind) else { return false }
        return area.rect.contains(button.convert(button.bounds, to: root))
      }
    }
  }
  check(buttonsShown(true), "library window buttons visible")
  // The titlebar is as tall as the navigation row and lies above it.
  if let root = app.win.contentView, let frame = root.superview {
    root.layoutSubtreeIfNeeded()
    let center = app.win.frame.height - LumaTheme.navHeight / 2
    check(
      windowButtons.allSatisfy { kind in
        guard let button = app.win.standardWindowButton(kind) else { return false }
        return abs(button.convert(button.bounds, to: nil).midY - center) <= 1
      }, "window buttons line up with navigation")
    check(
      [app.win.frame.width / 2, app.win.frame.width - 57].allSatisfy { x in
        frame.hitTest(NSPoint(x: x, y: center))?.isDescendant(of: root) == true
      }, "navigation under the titlebar receives clicks")
  }
  func videoRect() -> NSRect {
    app.win.contentView?.layoutSubtreeIfNeeded()
    return p.video.convert(p.video.bounds, to: nil)
  }
  var hiddenRect = NSRect.zero
  var shownRect = NSRect.zero
  func checkStable(_ reference: NSRect, _ label: String) {
    let current = videoRect()
    print("viewport", label, reference, current)
    check(reference == current && current.width > 0 && current.height > 0
      && current.minY >= p.barHeight, label)
  }
  later(5.25) { key(true, 49) }
  later(5.8) {
    check(p.speed == 2, "hold speed")
    key(false, 49)
    check(p.speed == 1, "release speed")
  }

  func sample(_ path: String) -> Movie { Movie(folder.appendingPathComponent(path)) }
  var e1 = sample("星云/Season 1/02.mp4")
  let e2 = sample("星云.S01E10.mkv")
  var e3 = sample("星云.第2季第3集.mp4")
  let movie = sample("银河.2026.2160p.mkv")
  check(e1.title == "星云" && e1.season == 1 && e1.episode == 2, "season folder fallback")
  check(e3.season == 2 && e3.episode == 3 && e3.group == e1.group, "Chinese season and episode")
  check(sample("星云/第2季/EP04.mkv").season == 2 && sample("星云.2x04.mkv").episode == 4
    && sample("星云.S00E01.mp4").season == 0, "folder hints, alternate names and specials")
  check(!movie.series && !sample("2025.mp4").series, "years and resolution are not episodes")
  e1.markedWatched = true
  e3.favorite = true
  e3.touched = 10
  e3.progress = 25
  e3.duration = 50
  let films = [movie, e3, e2, e1]
  var view = LibraryBrowser(tab: .library)
  check(view.entries(films).count == 2, "all includes single and series")
  view.kind = .shows
  let show = view.entries(films).first
  check(show?.items == [e1, e2, e3] && show?.seasons == [1, 2], "natural episode order")
  check(show?.next == e3 && show?.completed == 1 && show?.state == .watching, "resume and totals")
  check(LibraryEntry([e1, e2]).next == e2, "advance after watched episode")
  view.show(.favorites)
  check(view.entries(films).first?.items.count == 3, "favorite retains series context")
  view.byFile = true
  check(view.entries(films).map(\.first) == [e3], "individual favorites")
  view.show(.library)
  view.sort = .played
  check(view.entries(films).first?.grouped == true, "last played uses all episodes")
  view.sort = .count
  view.reverse = true
  check(view.entries(films).first?.first == movie, "reverse episode count")
  view.status = .new
  check(view.entries(films).map(\.first) == [movie], "watch status filter")
  view.show(.library)
  view.query = "S01E10"
  check(view.entries(films).first?.items.count == 3, "episode filename search")
  view.byFile = true
  check(view.entries(films).map(\.first) == [e2], "file search")
  view.query = ""
  view.folder = e1.folder
  check(view.entries(films).map(\.first) == [e1], "folder filter")
  do {
    var search = LibraryBrowser(tab: .library)
    shelf.data.films = films
    for query in ["星云 S1E2", "  星云 s01e02  ", "Ｓ０１Ｅ０２", "第1季第2集", "02.mp4"] {
      search.query = query
      let rows = shelf.rows(for: search)
      check(rows.count == 1 && rows.first?.items.count == 3
        && rows.first.flatMap(search.searchTarget) == e1, "locate a single episode for \(query)")
    }
    search.query = "星云"
    check(shelf.rows(for: search).first.flatMap(search.searchTarget) == nil,
      "whole series search keeps default resume episode")
    search.folder = e1.folder
    check(shelf.rows(for: search).first.flatMap(search.searchTarget) == e1,
      "folder still narrows a whole series search")
    search.folder = nil
    search.query = "S1E1"
    check(shelf.rows(for: search).isEmpty, "episode 1 does not match episode 10")
    search.query = "S00E00"
    check(shelf.rows(for: search).isEmpty, "season zero excludes standalone movies")
    search.query = "S0E1"
    let special = sample("星云.S00E01.mp4")
    check(search.entries([movie, special]).map(\.first) == [special], "season zero finds specials")
    search.query = "S01E10"
    search.tab = .favorites
    check(shelf.rows(for: search).isEmpty, "favorite and search must match the same episode")
    shelf.edit(e2) { $0.favorite = true }
    check(shelf.rows(for: search).first.flatMap(search.searchTarget) == shelf.current(e2),
      "favorites refresh the cached search")
    search.show(.library)
    search.reverse = true
    check(shelf.rows(for: search).map(\.first) == [e1, movie], "reverse insertion order")
    search.sort = .count
    search.byFile = true
    let files = shelf.rows(for: search).map(\.id)
    check(search.effectiveSort == .name && files == films.sorted(by: Movie.order).reversed().map(\.id),
      "file view falls back to name when sorting by count")
    search.byFile = false
    check(search.effectiveSort == .count && search.reverse && shelf.rows(for: search).first?.first == movie,
      "grid preserves episode count sorting")
    let folders = shelf.folders
    shelf.edit(e1) { $0.path = e2.folder + "/moved.mp4" }
    check(folders.contains(e1.folder) && !shelf.folders.contains(e1.folder),
      "path change refreshes the folder filter")
  }
  var legacy = e3
  legacy.edited = nil
  legacy.title = "旧的识别结果"
  legacy.season = 1
  do {
    let bytes = try JSONEncoder().encode(Catalog(films: [legacy]))
    var restored = try JSONDecoder().decode(Catalog.self, from: bytes)
    restored.upgradeMetadata()
    check(restored.films == [e3], "legacy upgrade preserves favorites and progress")
    shelf.data = restored
    shelf.rename(LibraryEntry([e3]), to: "新剧名")
    shelf.flush()
    var saved = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: db))
    saved.upgradeMetadata()
    check(saved.films.first?.title == "新剧名" && saved.films.first?.progress == 25
      && saved.showNames?[e3.group] == "新剧名", "rename survives reload")
  } catch {
    check(false, "catalog round trip")
  }
  shelf.data = Catalog()
  shelf.data.showNames = [sample("暮色山海.S01E01.mkv").group: "测试剧名"]
  shelf.browser = view
  later(1.5) { shelf.add([folder], play: p.start) }
  later(2.5) {
    check(shelf.browser.tab == .library && shelf.browser.folder == nil
      && shelf.report?.ids.count == 3 && shelf.report?.summary.contains("2 集") == true,
      "import reveals all with breakdown")
    check(shelf.library.filter(\.series).map(\.title) == ["测试剧名", "测试剧名"],
      "apply renamed show to new episodes")
    shelf.add([folder], play: p.start)
  }
  later(3.5) {
    check(shelf.library.count == 3 && shelf.browser.entries(shelf.library).count == 2, "catalog groups")
    check(shelf.report?.summary.contains("已在库中 3") == true, "duplicate import feedback")
    check(shelf.library.allSatisfy { $0.art != nil }, "decoded artwork")
    let first = shelf.library[0]
    shelf.edit(first) { $0.favorite.toggle() }
    check(shelf.entries().flatMap(\.items).first { $0.id == first.id }?.favorite == !first.favorite
      && shelf.folders == [first.folder], "cached groups follow edits")
    shelf.edit(first) { $0.favorite.toggle() }
    check(!shelf.thumbs.isSuspended, "covers load in library")
    let order = shelf.library.map(\.id)
    let middle = shelf.library[1]
    shelf.undoable("", [middle]) { shelf.remove(middle) }
    let removed = shelf.library.count == 2
    shelf.undoNote?.revert()
    check(removed && shelf.library.map(\.id) == order && shelf.undoNote == nil, "undo removal")
    shelf.undoable("", [first]) {
      shelf.update([first]) {
        $0.markedWatched = nil
        $0.progress = 0
      }
    }
    shelf.undoNote?.revert()
    check(shelf.library[0].progress == first.progress
      && shelf.library[0].markedWatched == first.markedWatched, "undo progress reset")
    do {
      let file = fm.temporaryDirectory.appendingPathComponent("\(UUID()).json")
      defer { try? fm.removeItem(at: file) }
      let isolated = Shelf(catalogURL: file)
      isolated.data.films = [e3]
      isolated.undoable("", [e3]) { isolated.edit(e3) { $0.progress = 0 } }
      isolated.edit(e3) {
        $0.title = "保留新名称"
        $0.favorite.toggle()
      }
      isolated.undoNote?.revert()
      let edited = isolated.current(e3)
      check(edited.progress == e3.progress && edited.title == "保留新名称"
        && edited.favorite != e3.favorite, "undo preserves later metadata and favorites")
      isolated.undoable("", [e3]) { isolated.edit(e3) { $0.markedWatched = true } }
      let stale = isolated.undoNote
      isolated.undoable("", [e3]) { isolated.edit(e3) { $0.progress = 0 } }
      stale?.revert()
      check(isolated.undoNote != nil && isolated.current(e3).progress == 0, "ignore superseded undo")
      isolated.edit(e3) {
        $0.markedWatched = nil
        $0.touched += 1
        $0.progress = 18
      }
      isolated.undoNote?.revert()
      check(isolated.current(e3).progress == 18 && !isolated.current(e3).watched,
        "undo preserves later playback")
      isolated.undoable("", [e3]) { isolated.remove(e3) }
      isolated.data.films = [e3]
      isolated.undoNote?.revert()
      check(isolated.library == [e3], "undo preserves reimported file")
      isolated.flush()
      let saved = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: file))
      check(saved.films == [e3], "first save creates a new catalog")
      let broken = Data("{".utf8)
      try broken.write(to: file)
      let unreadable = Shelf(catalogURL: file)
      unreadable.save()
      unreadable.flush()
      let original = try Data(contentsOf: file)
      check(unreadable.message != nil && original == broken, "protect unreadable catalog from writes")
    } catch {
      check(false, "isolated catalog and undo checks")
    }
    shelf.browser.show(.home)
    shelf.search()
    shelf.browser.query = "不存在"
    check(shelf.browser.tab == .library && shelf.searching, "search opens library")
    shelf.endSearch()
    check(!shelf.searching && shelf.browser.query.isEmpty, "search closes clean")
    if let m = shelf.library.first(where: { $0.episode == 1 }) { p.start(m) }
  }
  later(5) {
    check(
      p.loaded && p.duration > 55 && !p.subs.isEmpty && !p.audio.isEmpty, "video, audio, subtitles")
    checkDisplay(true, "video prevents idle dimming")
    check(p.elapsed >= 3.9, "chapter skip")
    check(p.next?.episode == 2, "episode order")
    check(shelf.thumbs.isSuspended, "covers wait during playback")
    p.apply(.anime)
    check(p.look.detail == Quality.anime.filter && p.number("sharpen") > 0.2, "quality")
    let volume = p.volume
    p.setVolume(35)
    p.mute()
    let silent = p.volume == 0
    p.mute()
    check(silent && p.volume == 35, "mute restores volume")
    p.setVolume(volume)
    p.apply(.original)
  }
  // Exercise the same dwell timer without taking focus from other applications.
  var foreground = false
  p.isFocused = { foreground }
  later(6.3) {
    foreground = true
    p.moved(215)
    check(!p.controls, "no center reveal")
    hiddenRect = videoRect()
    pointer(400, 24)
    check(buttonsShown(false), "middle of titlebar leaves buttons hidden")
    pointer(165, 56)
    check(buttonsShown(true) && !p.controls, "corner shows all three buttons immediately without bar")
    check(trackingCoversButtons(), "window tracking covers native buttons even when inactive")
    var passed = true
    for kind in windowButtons {
      guard let button = app.win.standardWindowButton(kind) else { passed = false; continue }
      let rect = button.convert(button.bounds, to: nil)
      passed = !pointer(rect.midX, app.win.frame.height - rect.midY, .leftMouseDown) && passed
    }
    check(passed && !p.controls, "native button clicks bypass movie handling")
    pointer(450, 280)
    check(buttonsShown(true), "grace period when leaving corner")
    check(abs(p.videoAspect - 16.0 / 9) < 0.01, "display aspect available")
  }
  later(6.9) {
    check(buttonsShown(false) && !p.controls, "window buttons hide independently after exit")
    app.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification, object: app.win))
    check(buttonsShown(true) && !p.controls && p.fullscreen, "fullscreen handoff restores native titlebar controls")
    app.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: app.win))
    check(buttonsShown(false) && !p.fullscreen, "windowed auto hide restored after fullscreen")
  }
  later(7) {
    p.moved(10)
    p.moved(215)
    check(p.edgeEntered == nil && !p.controls, "passing edge ignored")
    p.moved(10)
  }
  later(7.8) {
    check(p.controls, "edge reveal")
    checkStable(hiddenRect, "show bar keeps subtitled viewport fixed")
    p.toggle()
    p.seek(25)
  }
  later(9.1) {
    checkDisplay(false, "pause releases display")
    shownRect = videoRect()
    foreground = false
    app.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: app.win))
    check(!p.controls, "focus loss")
    pointer(50, 16)
    check(buttonsShown(true) && !p.controls, "inactive corner reveals only window buttons")
    pointer(320, 170)
    p.moved(10)
    check(p.edgeEntered == nil, "inactive hover ignored")
    p.toggle()
  }
  later(9.7) {
    checkDisplay(true, "resume while unfocused keeps display awake")
    checkStable(shownRect, "focus loss keeps video fixed")
    foreground = true
    p.toggle()
    p.seek(25)
  }
  later(10.5) { p.back() }
  later(11) {
    checkDisplay(false, "return to library releases display")
    guard let m = shelf.library.first(where: { $0.episode == 1 }) else { return }
    check(m.progress > 24 && m.progress < 26, "remember playhead")
    p.start(m)
  }
  later(12.6) {
    check(p.elapsed >= 21 && p.elapsed < 25, "resume with rewind")
    app.win.setContentSize(NSSize(width: 900, height: 505))
  }
  later(13.3) {
    p.toggle()
    p.reveal()
  }
  func status(_ label: String) {
    print(
      label, p.display, p.video.surfaceBits,
      p.window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 0,
      p.read("target-trc"), p.read("target-prim"), p.read("hwdec-current"), p.read("glsl-shaders"))
    fflush(stdout)
  }
  func testClip(_ name: String) {
    p.start(Movie(folder.deletingLastPathComponent().appendingPathComponent(name + ".mkv")))
  }
  later(13.7) {
    shownRect = videoRect()
    p.controls = false
    pointer(8, 8)
    pointer(370, 150)
    pointer(60, 15)
  }
  later(14.2) {
    check(buttonsShown(true) && !p.controls && trackingCoversButtons(), "corner reentry cancels pending hide")
    pointer(320, 125)
    checkStable(shownRect, "16:9 window keeps video fixed")
    status("SDR")
    check(!p.video.extendedOutput && !p.display.isHDR, "SDR no EDR")
    p.adjust {
      $0.brightness = 13
      $0.contrast = 8
      $0.saturation = 14
      $0.gamma = 2
      $0.hue = 3
      $0.temp = .warm
    }
    check(
      p.number("brightness") == 13 && p.number("contrast") == 8 && p.number("saturation") == 14
        && p.number("hue") == 3 && p.number("gamma") == 2, "color controls")
    p.apply(.fine)
    check(
      p.read("scale") == "ewa_lanczossharp" && p.read("glsl-shaders").contains("Detail"),
      "EWA and detail")
    p.mix {
      $0.bass = 2
      $0.voice = 3
      $0.treble = -1
      $0.delay = 0.1
    }
    print("AF", p.read("af"))
    check(
      p.read("af").contains("equalizer") && abs(p.number("audio-delay") - 0.1) < 0.01,
      "audio EQ and sync")
  }
  later(15.3) {
    status("fine")
    p.compare()
    check(p.number("brightness") == 0 && p.read("glsl-shaders").isEmpty, "compare original")
    p.compare()
    check(p.number("brightness") == 13, "compare restore")
    p.transform {
      $0.aspect = "4:3"
      $0.fill = true
      $0.rotate = 90
      $0.zoom = 1.2
      $0.crop = "16:9"
    }
    print("aspect", p.read("video-aspect-override"), p.read("video-crop"), p.read("video-rotate"))
    check(
      p.number("video-rotate") == 90 && p.number("video-zoom") > 0 && !p.read("video-crop").isEmpty,
      "crop, zoom and rotation")
  }
  later(16.3) {
    p.back()
    app.win.setContentSize(NSSize(width: 1140, height: 738))
    testClip("smpte2084")
  }
  later(18.6) {
    status("PQ")
    checkDisplay(true, "HDR keeps display awake")
    check(p.video.surfaceBits >= 10, "high precision buffer")
    check(p.display.isHDR && p.display.transfer == "pq", "detect PQ")
    check(
      p.loaded && p.display.isHDR && p.video.extendedOutput == p.display.eligible
        && p.read("target-trc") == (p.display.eligible ? "pq" : "srgb"), "PQ layer")
    check(!p.display.eligible || p.number("brightness") == 0, "separate HDR adjustments")
    check(
      p.number("width") == 3840 && p.number("height") == 2160
        && p.read("hwdec-current").hasPrefix("videotoolbox"), "4K HEVC hardware decode")
  }
  var dropped = 0.0
  var started = 0.0
  later(19.3) {
    dropped = p.number("frame-drop-count")
    started = p.elapsed
  }
  later(22.9) {
    print(
      "4K sample", p.elapsed - started, "seconds", p.number("frame-drop-count") - dropped,
      "new drops", p.read("video-params/hw-pixelformat"))
    check(
      p.elapsed - started > 2.5 && p.video.extendedOutput == p.display.eligible,
      "4K sustained playback")
    p.setHDR(false)
  }
  var pausedAt = 0.0
  later(23.9) {
    status("off")
    check(!p.video.extendedOutput && p.read("target-trc") == "srgb", "HDR switch off")
    p.setHDR(true)
    p.toggle()
    pausedAt = p.elapsed
    p.setHardware(false)
  }
  later(25.3) {
    status("on")
    checkDisplay(false, "paused decoder reload allows display sleep")
    check(
      p.video.extendedOutput == p.display.eligible && p.read("hwdec-current") == "no",
      "HDR switch on and software decode")
    check(
      p.paused && p.read("pause") == "yes" && abs(p.elapsed - pausedAt) < 0.35,
      "decoder keeps pause and position")
    p.setHardware(true)
  }
  later(26.3) {
    check(p.loaded && p.read("hwdec-current").hasPrefix("videotoolbox"), "restore hardware")
    p.toggle()
    testClip("arib-std-b67")
  }
  later(27.8) {
    status("hlg")
    check(p.display.transfer == "hlg" && p.video.extendedOutput == p.display.eligible, "HLG")
    p.start(Movie.demos[1])
  }
  later(29.8) {
    status("return")
    check(p.loaded && !p.video.extendedOutput && p.number("brightness") == 13, "SDR restored")
    app.showVideo()
    check(p.panel && p.controls, "settings menu")
    p.page = 0
    p.toggle()
    status("panel")
  }
  later(30.5) {
    shownRect = videoRect()
    p.controls = false
  }
  later(31.2) {
    checkStable(shownRect, "sidebar keeps video fixed")
    p.reveal()
  }
  later(32.1) {
    p.page = 1
    status("details")
  }
  later(34.4) {
    p.page = 2
    status("sound")
  }
  later(36.7) {
    p.page = 3
    status("info")
  }
  later(39.0) {
    p.adjust { $0.detail.adaptive = false }
    status("disabled")
  }
  later(41.3) {
    p.adjust { $0.detail.adaptive = true }
    status("restored")
  }
  later(43.6) {
    p.toggle()
    p.floatWindow()
    check(p.normalFrame != nil && app.win.level == .floating, "float")
  }
  later(44.0) {
    shownRect = videoRect()
    p.controls = false
  }
  later(44.5) {
    checkStable(shownRect, "mini player keeps video fixed")
    pointer(78, 40)
    check(buttonsShown(true) && !p.controls && trackingCoversButtons(), "mini window corner after resize")
    pointer(222, 151)
    checkDisplay(true, "floating playback keeps display awake")
    p.floatWindow()
    check(p.normalFrame == nil && app.win.level == .normal, "restore window")
    app.win.orderOut(nil)
  }
  later(45.3) {
    checkDisplay(false, "hidden window releases display")
    app.win.order(.below, relativeTo: 0)
  }
  later(46.1) {
    checkDisplay(true, "restored playback keeps display awake")
    p.seek(p.duration - 0.4)
  }
  later(47.5) {
    check(p.atEnd, "natural end")
    checkDisplay(false, "end releases display")
    p.toggle()
  }
  later(48.5) {
    checkDisplay(true, "replay keeps display awake")
    app.win.setContentSize(NSSize(width: 1200, height: 812))
    p.controls = false
  }
  later(49.1) {
    hiddenRect = videoRect()
    check(abs(hiddenRect.midY - 406) <= 1 && hiddenRect.width == 1200, "letterbox centered at full width")
    p.reveal()
  }
  later(49.7) {
    checkStable(hiddenRect, "letterbox keeps video fixed")
    p.back()
  }
  later(50.3) {
    check(buttonsShown(true), "library restores standard window buttons")
    shelf.data.outro = true
    shelf.data.autoplay = false
    if let first = shelf.library.first(where: { $0.episode == 1 }) { p.start(first) }
  }
  later(51.8) {
    let before = p.elapsed
    p.previewSeek(48)
    p.record()
    check(p.dragging && p.clock.position == 48 && p.elapsed == before
      && shelf.library.first(where: { $0.episode == 1 })?.progress == before,
      "timeline preview never saves an uncommitted position")
    p.resign()
    p.commitSeek(48)
    check(!p.dragging && p.clock.position == before && p.elapsed == before,
      "focus loss cancels timeline drag and ignores a late release")
    p.previewSeek(51)
    p.commitSeek(52.2)
    check(!p.dragging && p.elapsed == 52.2, "timeline release seeks to final position")
  }
  later(53) {
    check(p.atEnd && p.paused && p.read("pause") == "yes" && p.elapsed == p.duration
      && p.lastSkip == 52 && shelf.library.first(where: { $0.episode == 1 })?.watched == true,
      "skipping terminal credits without autoplay pauses and completes episode")
    checkDisplay(false, "skipped credits release display")
    p.undo()
  }
  later(54) {
    check(!p.atEnd && !p.paused && p.lastSkip == nil && (52..<56).contains(p.elapsed)
      && shelf.library.first(where: { $0.episode == 1 })?.ongoing == true,
      "undo resumes credits without skipping again")
    shelf.data.autoplay = true
    if let first = shelf.library.first(where: { $0.episode == 1 }) { p.start(first) }
  }
  later(55.5) { p.seek(52.2) }
  later(57) {
    check(p.loaded && p.movie?.episode == 2 && !p.paused && p.lastSkip == nil
      && shelf.library.first(where: { $0.episode == 1 })?.watched == true,
      "autoplay marks the preceding episode watched when skipping credits")
    p.back()
    checkDisplay(false, "stop during playback releases display")
    NSApp.terminate(nil)
  }

  // Each step gets its own delay after prior work, including shader compilation.
  steps.sort { $0.0 < $1.0 }
  func runNext(_ previous: Double) {
    guard !steps.isEmpty else { return }
    let (stamp, task) = steps.removeFirst()
    DispatchQueue.main.asyncAfter(deadline: .now() + (stamp - previous)) {
      task()
      runNext(stamp)
    }
  }
  Task { @MainActor in
    do { try await testLibraryLocations(app, check) }
    catch { check(false, "library location checks \(error.localizedDescription)") }
    if CommandLine.arguments.contains("--check-library") { NSApp.terminate(nil) }
    else { runNext(0) }
  }
}

@MainActor private func testLibraryLocations(_ app: AppDelegate, _ check: @escaping (Bool, String) -> Void) async throws {
  let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
  let before = root.appendingPathComponent("原目录")
  let after = root.appendingPathComponent("第一次改名")
  let folder = before.appendingPathComponent("第一层")
  let file = root.appendingPathComponent("catalog.json")
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  func waitFor(_ condition: () -> Bool) async throws {
    for _ in 0..<150 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(40))
    }
    throw CocoaError(.fileReadUnknown)
  }
  let names = ["测试剧.S01E01.mp4", "测试剧.S01E02.mp4", "单片.mp4"]
  for name in names { try fm.copyItem(at: Movie.demos[0].url, to: folder.appendingPathComponent(name)) }
  let legacyURL = root.appendingPathComponent("legacy.json")
  var legacy = Movie(folder.appendingPathComponent(names[0]))
  legacy.progress = 4
  legacy.favorite = true
  try JSONEncoder().encode(Catalog(films: [legacy])).write(to: legacyURL)
  let upgraded = Shelf(catalogURL: legacyURL)
  upgraded.thumbs.isSuspended = true
  defer { upgraded.thumbs.cancelAllOperations(); upgraded.thumbs.isSuspended = false }
  try await waitFor { !upgraded.checkingLocations }
  upgraded.flush()
  let upgradedData = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: legacyURL))
  check(upgradedData.films.first?.libraryID != nil && upgradedData.folderLinks?[folder.path] != nil
    && upgradedData.films.first?.progress == 4 && upgradedData.films.first?.favorite == true,
    "upgrade accessible legacy folder persists bookmark identity progress and favorite")
  let shelf = Shelf(catalogURL: file)
  shelf.thumbs.isSuspended = true
  defer { shelf.thumbs.cancelAllOperations(); shelf.thumbs.isSuspended = false; shelf.flush() }
  shelf.add([before]) { _ in check(false, "folder import must not autoplay") }
  try await waitFor { !shelf.importing }
  guard let first = shelf.library.first(where: { $0.episode == 1 }) else {
    check(false, "fixture folder imported"); return
  }
  let ids = shelf.library.map(\.id)
  check(shelf.library.count == 3 && shelf.data.folderLinks?.count == 1 && first.libraryID != nil,
        "one folder bookmark covers recursive import")
  shelf.edit(first) {
    $0.favorite = true
    $0.progress = 5
    $0.duration = 10
    $0.art = "test-\(UUID()).jpg"
  }
  let cover = shelf.current(first).art
  shelf.data.rates[first.folder] = 1.25
  shelf.browser.folder = first.folder
  shelf.browser.imported = shelf.report?.ids
  try fm.moveItem(at: before, to: after)
  let original = app.shelf.data
  let previousVolume = app.p.volume
  do {
    defer {
      if app.p.movie != nil { app.p.back() }
      app.p.setVolume(previousVolume)
      app.shelf.missingMovie = nil
      app.shelf.data = original
    }
    app.shelf.data = shelf.data
    app.p.setVolume(0)
    app.p.start(first)
    try await waitFor { app.p.loaded || app.shelf.missingMovie != nil }
    check(app.p.loaded && app.p.read("path") == app.shelf.current(first).path
      && app.p.next?.episode == 2 && app.p.speed == 1.25, "play immediately after parent folder rename")
  }
  let moved = shelf.playable(first)
  check(moved?.favorite == true && moved?.progress == 5 && moved?.art == cover && moved?.id == first.id,
        "auto relink preserves identity progress favorite and artwork")
  let destination = after.appendingPathComponent("第一层")
  check(shelf.folders == [destination.path] && shelf.browser.folder == destination.path
    && shelf.rows(for: shelf.browser).count == 2 && shelf.data.rates[destination.path] == 1.25,
    "move remaps sibling files folder filter import filter and speed")
  shelf.flush()
  let next = root.appendingPathComponent("第二次改名")
  try fm.moveItem(at: after, to: next)
  let reload = Shelf(catalogURL: file)
  reload.thumbs.isSuspended = true
  defer { reload.thumbs.cancelAllOperations(); reload.thumbs.isSuspended = false; reload.flush() }
  try await waitFor { !reload.checkingLocations }
  let currentFolder = next.appendingPathComponent("第一层")
  check(reload.folders == [currentFolder.path] && reload.library.map(\.id) == ids
    && reload.current(first).progress == 5, "bookmark survives restart and another move")
  let renamed = root.appendingPathComponent("重新导入")
  try fm.moveItem(at: currentFolder, to: renamed)
  reload.add([renamed]) { _ in check(false, "directory triggered playback") }
  try await waitFor { !reload.importing }
  check(reload.library.map(\.id) == ids && reload.report?.ids == Set(ids)
    && reload.report?.summary.contains("已在库中 3") == true, "reimport moved folder does not duplicate records")
  let occupied = renamed.appendingPathComponent(names[1])
  check(reload.apply(LocationScan(relinking: [reload.current(first)], to: occupied, directory: false)) == 0
    && reload.missingIDs.isEmpty, "conflict leaves the playable source available")

  let episodes = reload.episodes(first)
  reload.removeFromLibrary(episodes)
  check(reload.library.count == 1 && episodes.allSatisfy { fm.fileExists(atPath: $0.path) },
        "remove a series leaves its files and unrelated movies intact")
  reload.undoNote?.revert()
  check(reload.library.map(\.id) == ids && reload.current(first).favorite && reload.current(first).progress == 5,
        "undo restores series order favorites and progress")
  let one = reload.current(first)
  reload.removeFromLibrary([one])
  reload.add([renamed]) { _ in }
  try await waitFor { !reload.importing }
  reload.undoNote?.revert()
  check(reload.library.count == 3 && Set(reload.library.map(\.path)).count == 3,
        "reimport before undo does not duplicate a path with a new id")
  reload.removeFromLibrary(reload.library)
  let removedAll = reload.library.isEmpty && reload.data.folderLinks?.isEmpty == true
  reload.undoNote?.revert()
  check(removedAll && reload.library.count == 3 && reload.data.folderLinks?[renamed.path] != nil,
        "undo folder removal restores its bookmark")

  let unavailable = root.appendingPathComponent("旧版失联")
  try fm.moveItem(at: renamed, to: unavailable)
  try fm.createDirectory(at: renamed, withIntermediateDirectories: false)
  try Data("unrelated".utf8).write(to: renamed.appendingPathComponent(names[0]))
  guard let oldMovie = reload.library.first(where: { $0.episode == 1 }) else {
    check(false, "first episode available after reimport"); return
  }
  let reused = LocationScan(reload.data)
  check(reused.results[oldMovie.id]?.found != oldMovie.path
    && TrashPlan([oldMovie], links: reload.data.folderLinks ?? [:]).targets.isEmpty,
    "do not link or trash a namesake in a replacement directory")
  try fm.removeItem(at: renamed)
  reload.data.folderLinks = nil
  reload.apply(LocationScan(reload.data))
  check(reload.missingIDs.count == 3 && reload.library.count == 3,
        "unavailable legacy files remain in library")
  let absent = unavailable.appendingPathComponent(names[1])
  let alternative = root.appendingPathComponent("文件也改名了.mp4")
  try fm.moveItem(at: absent, to: alternative)
  let partial = LocationScan(relinking: reload.library, to: unavailable, directory: true)
  check(reload.apply(partial) == 2 && reload.missingIDs.count == 1, "manual folder repair skips unmatched files")
  guard let missing = reload.library.first(where: { $0.episode == 2 }) else {
    check(false, "unmatched episode still present"); return
  }
  check(reload.apply(LocationScan(relinking: [missing], to: unavailable.appendingPathComponent(names[0]),
    directory: false)) == 0 && reload.current(missing).path == missing.path, "reject occupied destination")
  check(reload.apply(LocationScan(relinking: [missing], to: alternative, directory: false)) == 1
    && reload.missingIDs.isEmpty && reload.current(missing).episode == 2, "locate a single renamed episode")

  let alias = root.appendingPathComponent("link.mp4")
  try fm.createSymbolicLink(at: alias, withDestinationURL: alternative)
  check(TrashPlan([Movie(alias), Movie.demos[0], Movie(absent)], links: [:]).targets.isEmpty,
    "trash excludes symlinks demos and missing videos")
  let movies = reload.library
  var presented = false
  var attempts = [URL]()
  reload.confirmTrash(movies, present: { alert in
    presented = true
    let list = (alert.accessoryView as? NSScrollView)?.documentView as? NSTextView
    check(alert.buttons.map(\.title) == ["取消", "移到废纸篓"] && alert.buttons.last?.hasDestructiveAction == true
      && alert.messageText.contains("3 个") && movies.allSatisfy { list?.string.contains($0.path) == true },
      "trash confirmation lists count paths cancel and destructive action")
    return .alertFirstButtonReturn
  }, trash: { attempts.append($0) })
  check(presented && attempts.isEmpty && reload.library == movies, "cancel keeps all files and records")
  let replaced = unavailable.appendingPathComponent(names[0])
  var warned = false
  reload.confirmTrash(movies, present: { alert in
    if alert.accessoryView == nil {
      warned = alert.messageText.contains("2 个")
      return .alertFirstButtonReturn
    }
    do {
      try fm.moveItem(at: replaced, to: root.appendingPathComponent("保留原片.mp4"))
      try Data("replacement".utf8).write(to: replaced)
    } catch {
      check(false, "prepare replacement during confirmation")
      return .alertFirstButtonReturn
    }
    return .alertSecondButtonReturn
  }, trash: { video in
    attempts.append(video)
    if video == alternative { throw CocoaError(.fileWriteNoPermission) }
    try fm.moveItem(at: video, to: root.appendingPathComponent("模拟废纸篓.mp4"))
  })
  let saved = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: file))
  check(warned && attempts.count == 2 && reload.library.count == 2 && saved.films == reload.library
    && Set(reload.library.map(\.path)) == [replaced.path, alternative.path]
    && fm.fileExists(atPath: replaced.path) && fm.fileExists(atPath: alternative.path),
    "only successfully trashed records are removed and replacements are protected")
  reload.flush()
}
