import Cocoa

// Runs without activating the app.
func runBenchmark(_ app: AppDelegate) {
  precondition(Bundle.main.bundleIdentifier == "local.luma.cinematest")
  let p = app.p
  let shelf = app.shelf
  let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("fixtures")

  func cpu() -> Double {
    var u = rusage()
    getrusage(RUSAGE_SELF, &u)
    return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec)
      + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
  }
  func report(_ name: String, _ value: Double, _ unit: String) {
    print("BENCH", name, String(format: "%.2f", value), unit)
    fflush(stdout)
  }
  func timed(_ task: () -> Void) -> Double {
    let start = CACurrentMediaTime()
    task()
    return (CACurrentMediaTime() - start) * 1000
  }
  func pause(_ seconds: Double) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
  }

  // Longest interval during which the main run loop could not service a timer.
  var worst = 0.0
  var last = CACurrentMediaTime()
  let probe = Timer(timeInterval: 0.004, repeats: true) { _ in
    let now = CACurrentMediaTime()
    worst = max(worst, now - last)
    last = now
  }
  RunLoop.main.add(probe, forMode: .common)
  @MainActor func sample(_ name: String, _ seconds: Double) async {
    worst = 0
    last = CACurrentMediaTime()
    let before = cpu()
    let start = CACurrentMediaTime()
    await pause(seconds)
    report(name + " CPU", (cpu() - before) / (CACurrentMediaTime() - start) * 100, "%")
    report(name + " worst main stall", worst * 1000, "ms")
    print("window visible", app.win.occlusionState.contains(.visible), "drops", p.number("frame-drop-count"))
  }

  // With --shots DIR, also saves pictures of the window.
  let args = CommandLine.arguments
  let shots = args.firstIndex(of: "--shots").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
  @MainActor func shot(_ name: String) {
    if let shots { capture(app.win, shots, name) }
  }

  Task { @MainActor in
    p.setVolume(0)
    app.win.setContentSize(NSSize(width: 1140, height: 738))
    shelf.data = Catalog()

    let clip = folder.appendingPathComponent("暮色山海.S01E01.1080p.mkv")
    let target = NSTemporaryDirectory() + UUID().uuidString + ".jpg"
    let hdr = folder.deletingLastPathComponent().appendingPathComponent("smpte2084.mkv")
    report("4K thumbnail", timed { _ = FilmThumbnail(hdr.path, target) }, "ms")
    try? fm.removeItem(atPath: target)

    // Playback, with and without the control bar.
    p.isFocused = { true }
    p.start(Movie(clip))
    await pause(4)
    p.controls = true
    // Real pointer movement over the test window must not hide the bar.
    p.hideAt = .distantFuture
    await sample("playback with controls", 8)
    shot("play")
    print("bar shown", p.controls)
    p.hideAt = .distantPast
    p.controls = false
    await pause(0.5)
    await sample("playback without controls", 8)
    p.back()
    await pause(1)

    // A large library: 2400 episodes in 100 shows and 600 single films.
    guard let scene = Movie.demos.first?.artURL else { return }
    var films = [Movie]()
    var art = [URL]()
    for i in 0..<3000 {
      let path =
        i < 2400
        ? "/tmp/luma-bench/Show \(i / 24)/Season 1/Show.\(i / 24).S01E\(i % 24 + 1).mkv"
        : "/tmp/luma-bench/Film \(i).2160p.mkv"
      var m = Movie(URL(fileURLWithPath: path))
      if i % 24 == 0 || i >= 2400, art.count < 700 {
        let name = "bench-\(i).jpg"
        let copy = cache.appendingPathComponent(name)
        try? fm.copyItem(at: scene, to: copy)
        art.append(copy)
        m.art = name
      }
      m.duration = 3000
      if i % 7 == 0 {
        m.progress = 900
        m.touched = Double(i)
      }
      films.append(m)
    }
    worst = 0
    shelf.data.films = films
    await sample("home, 3000 files", 10)
    shot("home")

    worst = 0
    shelf.browser.show(.library)
    await sample("open library, 3000 files", 3)
    shot("library")

    var view = shelf.browser
    view.query = "Show 4"
    // What one refresh of the library page computes. Best of ten to reduce noise.
    let refresh = (0..<10).map { _ in
      timed {
        _ = view.filter(shelf.entries())
        _ = shelf.folders
      }
    }
    report("library page data", refresh.min() ?? 0, "ms")

    var edits = [Double]()
    for i in 0..<20 {
      edits.append(timed { shelf.edit(films[i * 24]) { $0.favorite.toggle() } })
      await pause(0.05)
    }
    report("single edit on main thread", edits.reduce(0, +) / Double(edits.count), "ms")

    worst = 0
    let before = cpu()
    for text in ["S", "Sh", "Sho", "Show", "Show 4", "Show 42"] {
      shelf.browser.query = text
      await pause(0.15)
    }
    report("search typing CPU time", (cpu() - before) * 1000, "ms")
    report("search typing worst main stall", worst * 1000, "ms")

    for file in art { try? fm.removeItem(at: file) }
    shelf.browser.show(.home)
    shelf.data = Catalog()
    shelf.save()
    await pause(1)
    NSApp.terminate(nil)
  }
}
