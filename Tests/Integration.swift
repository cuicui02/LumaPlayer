import Cocoa

func runTest(_ app: AppDelegate) {
  if CommandLine.arguments.contains("--benchmark") {
    runBenchmark(app)
    return
  }
  if let i = CommandLine.arguments.firstIndex(of: "--tour"), i + 1 < CommandLine.arguments.count {
    runTour(app, CommandLine.arguments[i + 1])
    return
  }
  let p = app.p
  let shelf = app.shelf
  if let i = CommandLine.arguments.firstIndex(of: "--cast-test"), i + 1 < CommandLine.arguments.count {
    precondition(Bundle.main.bundleIdentifier == "local.luma.cinematest")
    let device = CastDevice(
      name: "客厅电视", address: "127.0.0.1", local: "127.0.0.1",
      control: CommandLine.arguments[i + 1], service: "urn:schemas-upnp-org:service:AVTransport:1")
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
      if let shots {
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("fixtures")
        let clip = Movie(folder.appendingPathComponent("暮色山海.S01E01.1080p.mkv"))
        shelf.data = Catalog()
        shelf.data.films = [clip, Movie(folder.appendingPathComponent("暮色山海.S01E02.mp4"))]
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
        p.start(Movie.demos[0])
      }
      guard await wait({ p.loaded }) else { print("FAIL local playback"); return }
      print("PASS local playback")
      fflush(stdout)
      p.seek(3)
      p.startCast(device)
      guard await wait({ p.castReady && !p.paused && p.elapsed == 3 && p.read("pause") == "yes" })
      else { print("FAIL cast start", shelf.message ?? ""); return }
      if let shots {
        try? await Task.sleep(for: .milliseconds(400))
        capture(app.win, shots, "cast")
      }
      p.toggle()
      guard await wait({ p.paused }) else { print("FAIL remote pause"); return }
      for seconds in 4...7 { p.seek(Double(seconds)) }
      guard await wait({ p.cast?.pendingSeek == nil }) else { print("FAIL seek queue"); return }
      p.toggle()
      guard await wait({ !p.paused && p.elapsed == 7 }) else { print("FAIL remote seek"); return }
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
  runNext(0)
}
