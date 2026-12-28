import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

let fm = FileManager.default
let home = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
  .appendingPathComponent(Bundle.main.bundleIdentifier!)
let cache = home.appendingPathComponent("Art")
let db = home.appendingPathComponent("Library.json")
let kinds = Set(
  "mp4 mkv avi mov m4v webm ts m2ts mts flv mpg mpeg wmv rmvb vob ogv 3gp mxf".split(separator: " ")
    .map(String.init))

func stamp(_ n: Double) -> String {
  let n = Int(max(0, n.isFinite ? n : 0))
  return (n >= 3600 ? "\(n/3600):" : "") + String(format: "%02d:%02d", n / 60 % 60, n % 60)
}

// For covers and summaries, where seconds are noise.
func span(_ seconds: Double) -> String {
  let seconds = max(0, seconds.isFinite ? seconds : 0)
  if seconds < 60 { return "\(Int(seconds)) 秒" }
  let minutes = Int((seconds / 60).rounded())
  if minutes < 60 { return "\(minutes) 分钟" }
  return "\(minutes / 60) 小时" + (minutes % 60 == 0 ? "" : " \(minutes % 60) 分")
}

struct Movie: Codable, Identifiable, Equatable {
  var path: String
  // Library records retain their identity across folder moves. Transient clips use the path.
  var libraryID: String?
  var id: String { libraryID ?? path }
  // Saying "not a directory" avoids a disk lookup, which can block on a sleeping drive.
  var url: URL { URL(fileURLWithPath: path, isDirectory: false) }
  var title: String
  var season = 0, episode = 0
  var favorite = false, progress = 0.0, duration = 0.0, touched = 0.0
  var markedWatched: Bool?
  var edited: Bool? = false
  var demo: Int?
  var art: String?
  var folder: String { (path as NSString).deletingLastPathComponent }
  var fileName: String { (path as NSString).lastPathComponent }
  var series: Bool { episode > 0 }
  var number: String { series ? "\(seasonName) · 第 \(episode) 集" : "" }
  var label: String { title + (series ? "　" + number : "") }
  var ratio: Double { duration > 0 ? min(1, progress / duration) : 0 }
  var watched: Bool { markedWatched == true || ratio >= 0.98 }
  var ongoing: Bool { progress > 2 && !watched }
  var seasonName: String { season == 0 ? "特别篇" : "第 \(season) 季" }
  var group: String { series ? "show:" + title.lowercased() : id }
  var badge: String {
    let file = url.lastPathComponent.lowercased()
    if demo != nil { return "光影短片" }
    return [
      file.contains("2160") || file.contains("4k") ? "4K" : file.contains("1080") ? "1080p" : "",
      file.contains("hdr") ? "HDR" : "", url.pathExtension.uppercased(),
    ].filter { !$0.isEmpty }.joined(separator: " · ")
  }
  var artURL: URL? {
    if let demo { return Bundle.main.url(forResource: "Scene\(demo)", withExtension: "jpg") }
    return art.map { cache.appendingPathComponent($0, isDirectory: false) }
  }
  init(_ file: URL, sample: Int? = nil) {
    path = file.standardizedFileURL.path
    // Strings bridged from Foundation compare and hash far more slowly.
    path.makeContiguousUTF8()
    demo = sample
    if let sample {
      title = ["暮色山海", "极光之境", "绯色回声"][sample]
      duration = 10
      return
    }
    let base = file.deletingPathExtension().lastPathComponent
    let dir = file.deletingLastPathComponent()
    let folderName = dir.lastPathComponent
    let folderSeason = Self.seasonPattern.firstMatch(
      in: folderName, range: NSRange(folderName.startIndex..., in: folderName))
    func value(_ m: NSTextCheckingResult, in text: String, _ indices: [Int]) -> Int? {
      for i in indices {
        if let r = Range(m.range(at: i), in: text), let n = Int(text[r]) { return n }
      }
      return nil
    }
    let seasonHint = folderSeason.flatMap { value($0, in: folderName, [1, 2]) }
    var name = base
    if let m = Self.episodePattern.firstMatch(
      in: base, range: NSRange(base.startIndex..., in: base)),
      let r = Range(m.range, in: base), let n = value(m, in: base, [2, 4, 5, 7]), n > 0
    {
      season = value(m, in: base, [1, 3, 6]) ?? seasonHint ?? 1
      episode = n
      name = String(base[..<r.lowerBound])
    } else if let seasonHint, base.count <= 3, let n = Int(base), n > 0 {
      season = seasonHint
      episode = n
      name = ""
    }
    name = Self.clean(name)
    if name.isEmpty && episode > 0 {
      var parent = folderName
      if let folderSeason, let r = Range(folderSeason.range, in: folderName) {
        parent = String(folderName[..<r.lowerBound])
        if Self.clean(parent).isEmpty { parent = dir.deletingLastPathComponent().lastPathComponent }
      }
      name = Self.clean(parent)
    }
    title = name.isEmpty ? base : name
    title.makeContiguousUTF8()
  }
  private static func clean(_ text: String) -> String {
    text.replacingOccurrences(
      of: #"(?i)[ ._-]+(?:2160p|1080p|720p|4K|WEB[-.]?DL|BluRay|HDR10?|x26[45]|HEVC)\b.*"#,
      with: "", options: .regularExpression
    )
    .replacingOccurrences(of: #"[._\s]+"#, with: " ", options: .regularExpression)
    .trimmingCharacters(in: CharacterSet(charactersIn: " -[]"))
  }
  static let seasonPattern = try! NSRegularExpression(
    pattern: #"(?i)(?:^|[ ._-])S(?:eason)?[ ._-]*(\d{1,2})(?!\d)|第\s*(\d{1,2})\s*季"#)
  static let episodePattern = try! NSRegularExpression(
    pattern:
      #"(?i)S(\d{1,2})[ ._-]*EP?(\d{1,4})(?!\d)|(?:第\s*(\d{1,2})\s*季[ ._-]*)?第\s*(\d{1,4})\s*[集话話]|(?:^|[ ._\[-])EP?[ ._-]*(\d{1,4})(?!\d)|(?:^|[ ._-])(\d{1,2})x(\d{1,3})(?!\d)"#
  )
  static let demos: [Movie] = (0...2).compactMap { (i: Int) in
    Bundle.main.url(forResource: "Scene\(i)", withExtension: "mp4").map { Movie($0, sample: i) }
  }
  static func order(_ a: Movie, _ b: Movie) -> Bool {
    if a.group != b.group {
      let order = a.title.localizedStandardCompare(b.title)
      if order != .orderedSame { return order == .orderedAscending }
      return a.series == b.series ? a.path < b.path : !a.series
    }
    return episodeOrder(a, b)
  }
  static func episodeOrder(_ a: Movie, _ b: Movie) -> Bool {
    (a.season, a.episode, a.path) < (b.season, b.episode, b.path)
  }
}
struct Catalog: Codable {
  var films: [Movie] = []
  var folderLinks: [String: FolderLink]?
  var showNames: [String: String]?
  var rates: [String: Double] = [:]
  var intro = true, outro = false, rewind = true, autoplay = true

  mutating func upgradeMetadata() {
    for i in films.indices where films[i].edited == nil {
      let detected = Movie(films[i].url)
      if detected.series {
        films[i].title = detected.title
        films[i].season = detected.season
        films[i].episode = detected.episode
      }
      films[i].edited = false
    }
  }
}

struct UndoNote: Identifiable {
  let id: UUID
  let text: String
  let revert: () -> Void
}

final class Shelf: ObservableObject {
  @Published var data = Catalog() {
    didSet {
      groupCache = nil
      fileCache = nil
      rowCache = nil
      folderCache = nil
    }
  }
  // Views ask for these on every refresh, so rebuild them only after a change.
  private var groupCache: [LibraryEntry]?
  private var fileCache: [LibraryEntry]?
  private var rowCache: (browser: LibraryBrowser, ordered: [LibraryEntry], rows: [LibraryEntry])?
  private var folderCache: [String]?
  private let catalogURL: URL
  private var canSave = true
  private var saveTask: DispatchWorkItem?
  private let writer = DispatchQueue(label: "local.luma.catalog", qos: .utility)
  private var readyArt = [String: String]()
  @Published var message: String?
  @Published var missingMovie: Movie?
  @Published var missingIDs = Set<String>()
  @Published var checkingLocations = false
  @Published var managingFolders = false
  @Published var browser = LibraryBrowser() {
    didSet {
      if browser.sort != oldValue.sort {
        UserDefaults.standard.set(browser.sort.rawValue, forKey: "librarySort")
      }
      if browser.reverse != oldValue.reverse {
        UserDefaults.standard.set(browser.reverse, forKey: "libraryReverse")
      }
    }
  }
  @Published var report: ImportReport?
  @Published private var pending = 0
  var importing: Bool { pending > 0 }
  @Published var selection: Movie?
  @Published var undoNote: UndoNote?
  @Published var showingShortcuts = false
  @Published var searching = false
  // Bumped to move the keyboard to the search field.
  @Published var searchRequest = 0
  // Where the library was scrolled to when a movie opened.
  var returnOffset: CGFloat?
  let thumbs = OperationQueue()
  var library: [Movie] { data.films }
  var recent: [Movie] { library.filter { $0.ongoing }.sorted { $0.touched > $1.touched } }
  func entries(byFile: Bool = false) -> [LibraryEntry] {
    if let hit = byFile ? fileCache : groupCache { return hit }
    let result = LibraryEntry.collect(library, byFile: byFile)
    if byFile { fileCache = result } else { groupCache = result }
    return result
  }
  func rows(for view: LibraryBrowser) -> [LibraryEntry] {
    let ordered: [LibraryEntry]
    if let cached = rowCache, cached.browser.byFile == view.byFile,
      cached.browser.effectiveSort == view.effectiveSort, cached.browser.reverse == view.reverse
    {
      if cached.browser == view { return cached.rows }
      ordered = cached.ordered
    } else {
      ordered = view.ordered(entries(byFile: view.byFile))
    }
    let rows = view.matching(ordered)
    rowCache = (view, ordered, rows)
    return rows
  }
  var folders: [String] {
    if let folderCache { return folderCache }
    let result = Set(library.map(\.folder)).sorted {
      $0.localizedStandardCompare($1) == .orderedAscending
    }
    folderCache = result
    return result
  }
  func entry(for m: Movie) -> LibraryEntry? {
    let group = m.group
    return entries().first { $0.id == group }
  }
  func episodes(_ m: Movie) -> [Movie] { entry(for: m)?.items ?? [] }
  func current(_ m: Movie) -> Movie { library.first { $0.id == m.id } ?? m }
  init(catalogURL: URL = db) {
    self.catalogURL = catalogURL
    let defaults = UserDefaults.standard
    browser.sort = LibrarySort(rawValue: defaults.string(forKey: "librarySort") ?? "") ?? .added
    browser.reverse = defaults.bool(forKey: "libraryReverse")
    thumbs.maxConcurrentOperationCount = 2
    thumbs.qualityOfService = .utility
    do {
      var catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: catalogURL))
      catalog.upgradeMetadata()
      for i in catalog.films.indices where catalog.films[i].libraryID == nil {
        catalog.films[i].libraryID = UUID().uuidString
      }
      data = catalog
    } catch CocoaError.fileReadNoSuchFile {
      // A new installation has no catalog yet.
    } catch {
      canSave = false
      message = "无法读取片库，已保留原文件。本次更改不会保存，请检查片库文件后重新启动。\n\(error.localizedDescription)"
      return
    }
    do {
      try fm.createDirectory(at: cache, withIntermediateDirectories: true)
    } catch {
      message = "无法创建封面缓存。\(error.localizedDescription)"
    }
    checkLocations(initial: true)
  }
  // Changes within 0.4 s share one background write. Call on the main thread.
  func save() {
    guard canSave, saveTask == nil else { return }
    let task = DispatchWorkItem { [weak self] in self?.write() }
    saveTask = task
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: task)
  }
  private func write() {
    saveTask = nil
    let snapshot = data
    writer.async { [weak self, catalogURL] in
      var catalog = snapshot
      if let links = catalog.folderLinks {
        let folders = Set(catalog.films.map(\.folder))
        catalog.folderLinks = links.filter { folders.contains($0.key) }
      }
      do { try JSONEncoder().encode(catalog).write(to: catalogURL, options: .atomic) } catch {
        let text = "无法保存片库。\(error.localizedDescription)"
        DispatchQueue.main.async { self?.message = text }
      }
    }
  }
  // Finishes any pending write before returning. Used when quitting.
  func flush() {
    if let saveTask {
      saveTask.cancel()
      write()
    }
    writer.sync {}
  }
  func edit(_ movie: Movie, _ change: (inout Movie) -> Void) {
    guard let i = library.firstIndex(where: { $0.id == movie.id }) else { return }
    let folders = folderCache
    change(&data.films[i])
    if library[i].path == movie.path { folderCache = folders }
    save()
  }
  func update(_ items: [Movie], _ change: (inout Movie) -> Void) {
    if items.count == 1 { edit(items[0], change); return }
    let ids = Set(items.map(\.id))
    var films = library
    for i in films.indices where ids.contains(films[i].id) { change(&films[i]) }
    data.films = films
    save()
  }
  func rename(_ entry: LibraryEntry, to name: String) {
    var names = data.showNames ?? [:]
    for m in entry.items {
      let source = Movie(m.url)
      if source.series { names[source.group] = name }
    }
    data.showNames = names
    update(entry.items) {
      $0.title = name
      $0.edited = true
    }
  }
  func search() {
    if browser.tab == .home { browser.show(.library) }
    searching = true
    searchRequest += 1
  }
  func endSearch() {
    searching = false
    browser.query = ""
  }
  // Runs a change that loses information and offers to take it back.
  func undoable(_ text: String, _ items: [Movie], _ change: () -> Void) {
    let ids = Set(items.map(\.id))
    let before = library.enumerated().filter { ids.contains($0.element.id) }
    let unavailable = missingIDs.intersection(ids)
    let links = data.folderLinks
    change()
    var after = [String: Movie]()
    for movie in library where ids.contains(movie.id) { after[movie.id] = movie }
    let id = UUID()
    let deadline = DispatchTime.now() + 6
    undoNote = UndoNote(id: id, text: text) { [weak self] in
      guard let self, self.undoNote?.id == id else { return }
      self.undoNote = nil
      guard DispatchTime.now() < deadline else { return }
      var films = self.library
      var indices = [String: Int]()
      for i in films.indices where ids.contains(films[i].id) { indices[films[i].id] = i }
      // Restore only watch state, and leave later playback and metadata edits intact.
      var restored = false
      for (_, movie) in before {
        guard let expected = after[movie.id], let i = indices[movie.id],
          films[i].touched == expected.touched, films[i].progress == expected.progress,
          films[i].markedWatched == expected.markedWatched
        else { continue }
        films[i].progress = movie.progress
        films[i].markedWatched = movie.markedWatched
        restored = true
      }
      var returned = [Movie]()
      var paths = Set(films.map(\.path))
      for (offset, movie) in before where after[movie.id] == nil && indices[movie.id] == nil
        && paths.insert(movie.path).inserted {
        // Its cover was deleted with it.
        var movie = movie
        movie.art = nil
        films.insert(movie, at: min(offset, films.count))
        returned.append(movie)
      }
      guard restored || !returned.isEmpty else { return }
      self.data.films = films
      for folder in Set(returned.map(\.folder)) where self.data.folderLinks?[folder] == nil {
        if let link = links?[folder] {
          if self.data.folderLinks == nil { self.data.folderLinks = [:] }
          self.data.folderLinks?[folder] = link
        }
      }
      self.missingIDs.formUnion(returned.map(\.id).filter { unavailable.contains($0) })
      self.save()
      self.queueArt(returned)
    }
    DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
      if self?.undoNote?.id == id { self?.undoNote = nil }
    }
  }
  func remove(_ m: Movie) {
    remove([m])
  }
  func remove(_ movies: [Movie]) {
    let ids = Set(movies.map(\.id))
    let removed = library.filter { ids.contains($0.id) && $0.demo == nil }
    guard !removed.isEmpty else { return }
    data.films.removeAll { ids.contains($0.id) && $0.demo == nil }
    let remaining = Set(library.map(\.folder))
    data.folderLinks = data.folderLinks?.filter { remaining.contains($0.key) }
    missingIDs.subtract(ids)
    for movie in removed {
      readyArt[movie.id] = nil
      guard let a = movie.artURL, a.deletingLastPathComponent().standardizedFileURL.path == cache.path
      else { continue }
      try? fm.removeItem(at: a)
      ArtStore.evict(a)
    }
    if let selection, episodes(selection).isEmpty { self.selection = nil }
    if let folder = browser.folder, !remaining.contains(folder) {
      browser.folder = nil
    }
    if let imported = browser.imported, !library.contains(where: { imported.contains($0.id) }) {
      browser.imported = nil
    }
    report = nil
    save()
  }
  func removeFromLibrary(_ movies: [Movie]) {
    let items = movies.filter { $0.demo == nil }
    guard let first = items.first else { return }
    let label = items.count == 1 ? "「\(first.label)」" : "\(items.count) 个视频"
    undoable("已移出\(label)，原文件已保留", items) { remove(items) }
  }
  func choose(_ folder: Bool, play: @escaping (Movie) -> Void) {
    let dialog = NSOpenPanel()
    dialog.canChooseDirectories = folder
    dialog.canChooseFiles = !folder
    dialog.allowsMultipleSelection = true
    dialog.prompt = folder ? "添加到片库" : "打开"
    if !folder { dialog.allowedContentTypes = kinds.compactMap { UTType(filenameExtension: $0) } }
    if dialog.runModal() == .OK { add(dialog.urls, play: play) }
  }
  func add(_ urls: [URL], play: @escaping (Movie) -> Void) {
    let files = urls.filter { $0.isFileURL }
    guard !files.isEmpty else { return }
    let names = data.showNames ?? [:]
    let snapshot = data
    pending += 1
    DispatchQueue.global(qos: .userInitiated).async {
      var found = [Movie]()
      var single = false
      for url in files {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
          let iter = fm.enumerator(
            at: url, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
          while let f = iter?.nextObject() as? URL {
            if kinds.contains(f.pathExtension.lowercased()),
              (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            {
              found.append(Movie(f))
            }
          }
        } else if kinds.contains(url.pathExtension.lowercased()) {
          found.append(Movie(url))
          single = files.count == 1
        }
      }
      for i in found.indices {
        if let title = names[found[i].group] {
          found[i].title = title
          found[i].edited = true
        }
      }
      let list = found.sorted(by: Movie.order)
      // Resolve moved folders before deduplication, including a reimport immediately after a rename.
      let scan = LocationScan(snapshot, checkFiles: false)
      let links = FolderLink.capture(Set(list.map(\.folder)))
      let open = single
      DispatchQueue.main.async {
        self.pending -= 1
        guard let first = list.first else {
          self.message = "未找到可播放的视频，请检查格式和访问权限。"
          return
        }
        self.apply(scan)
        var known = [String: Movie]()
        for movie in self.library { known[movie.path] = movie }
        var fresh = [Movie]()
        for var movie in list where known[movie.path] == nil {
          movie.libraryID = UUID().uuidString
          known[movie.path] = movie
          fresh.append(movie)
        }
        let imported = list.compactMap { known[$0.path] }
        // A re-created directory can contain an unrelated file at the same path.
        let accessible = imported.filter { movie in
          guard let result = scan.results[movie.id] else { return true }
          return result.found == movie.path
        }
        self.missingIDs.subtract(accessible.map(\.id))
        let additions = links.filter { self.data.folderLinks?[$0.key] == nil }
        if !additions.isEmpty {
          self.data.folderLinks = (self.data.folderLinks ?? [:]).merging(additions) { old, _ in old }
          self.save()
        }
        if !fresh.isEmpty {
          self.data.films.insert(contentsOf: fresh, at: 0)
          self.save()
          self.queueArt(fresh)
        }
        self.selection = nil
        if open {
          if let movie = known[first.path] { play(movie) }
        } else {
          self.searching = false
          self.returnOffset = nil
          self.browser.show(.library)
          self.report = ImportReport(files: imported, fresh: fresh)
        }
      }
    }
  }
  func queueArt(_ items: [Movie]) {
    for m in items {
      thumbs.addOperation { [weak self] in
        let key =
          SHA256.hash(data: Data(m.id.utf8)).map { String(format: "%02x", $0) }.joined() + ".jpg"
        let target = cache.appendingPathComponent(key)
        guard fm.fileExists(atPath: m.path) else { return }
        if !fm.fileExists(atPath: target.path) {
          let base = m.url.deletingPathExtension()
          let dir = m.url.deletingLastPathComponent()
          let candidates = [
            base.appendingPathExtension("jpg"), dir.appendingPathComponent("poster.jpg"),
            dir.appendingPathComponent("folder.jpg"),
          ]
          if let local = candidates.first(where: { fm.fileExists(atPath: $0.path) }),
            let src = CGImageSourceCreateWithURL(local as CFURL, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(
              src, 0,
              [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1200,
                kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary)
          {
            try? NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [:])?
              .write(to: target)
          }
          if !fm.fileExists(atPath: target.path), !FilmThumbnail(m.path, target.path) { return }
        }
        DispatchQueue.main.async { self?.artReady(m.id, key) }
      }
    }
  }
  // Covers finish one by one. Apply them in batches so a big import refreshes less.
  private func artReady(_ id: String, _ key: String) {
    readyArt[id] = key
    guard readyArt.count == 1 else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
      guard let self else { return }
      let ready = self.readyArt
      self.readyArt = [:]
      var films = self.library
      for i in films.indices { if let key = ready[films[i].id] { films[i].art = key } }
      let folders = self.folderCache
      self.data.films = films
      self.folderCache = folders
      self.save()
    }
  }
}
