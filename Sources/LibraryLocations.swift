import AppKit
import UniformTypeIdentifiers

// One bookmark per containing directory, shared by every episode in it.
struct FolderLink: Codable, Equatable {
  let bookmark: Data
  let volume: String?
  let fileID: UInt64?

  private static let keys: Set<URLResourceKey> = [
    .fileIdentifierKey, .volumeUUIDStringKey, .isDirectoryKey,
  ]

  init?(_ path: String) {
    let url = URL(fileURLWithPath: path, isDirectory: true)
    guard let info = try? url.resourceValues(forKeys: Self.keys), info.isDirectory == true,
      let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    else { return nil }
    bookmark = data
    volume = info.volumeUUIDString
    fileID = info.fileIdentifier
  }

  static func capture(_ folders: Set<String>) -> [String: FolderLink] {
    var result = [String: FolderLink]()
    for folder in folders { result[folder] = FolderLink(folder) }
    return result
  }

  func matches(_ url: URL) -> Bool {
    guard let info = try? url.resourceValues(forKeys: Self.keys), info.isDirectory == true else {
      return false
    }
    return (volume == nil || volume == info.volumeUUIDString)
      && (fileID == nil || fileID == info.fileIdentifier)
  }

  func resolve(_ old: String) -> String? {
    // A bookmark can fall back to a different folder recreated at the original path.
    if fileID != nil, matches(URL(fileURLWithPath: old, isDirectory: true)) { return old }
    var stale = false
    guard let resolved = try? URL(
      resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
      relativeTo: nil, bookmarkDataIsStale: &stale),
      resolved.isFileURL, matches(resolved),
      !resolved.pathComponents.contains(".Trash"), !resolved.pathComponents.contains(".Trashes")
    else { return nil }
    return resolved.standardizedFileURL.path
  }
}

// Only observed paths cross back to the UI. An edit, removal or second scan in the
// meantime must not be overwritten by an older copy of a Movie.
struct LocationScan {
  struct Result {
    let original: String
    let found: String?
  }
  var results = [String: Result]()
  var links = [String: FolderLink]()
  private(set) var manual = false

  static func readable(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
      && fm.isReadableFile(atPath: url.path)
  }

  init(_ catalog: Catalog, checkFiles: Bool = true, folder: String? = nil) {
    let films = folder.map { path in catalog.films.filter { $0.folder == path } } ?? catalog.films
    for (old, items) in Dictionary(grouping: films, by: \.folder) {
      let link = catalog.folderLinks?[old]
      let resolved = link == nil ? old : link?.resolve(old)
      if let resolved, link == nil || resolved != old {
        links[resolved] = FolderLink(resolved)
      }
      if !checkFiles && resolved == old { continue }
      let dir = resolved.map { URL(fileURLWithPath: $0, isDirectory: true) }
      for movie in items {
        let file = dir?.appendingPathComponent(movie.fileName, isDirectory: false)
        let found = file.flatMap { Self.readable($0) ? $0.path : nil }
        results[movie.id] = Result(original: movie.path, found: found)
      }
    }
  }

  // A manual choice is explicit. Match exact filenames inside the selected
  // directory only, never guess between same-named episodes in subdirectories.
  init(relinking movies: [Movie], to url: URL, directory: Bool) {
    manual = true
    let url = url.standardizedFileURL
    for movie in movies {
      let file = directory ? url.appendingPathComponent(movie.fileName, isDirectory: false) : url
      guard Self.readable(file), kinds.contains(file.pathExtension.lowercased()) else { continue }
      results[movie.id] = Result(original: movie.path, found: file.path)
    }
    if !results.isEmpty {
      let path = directory ? url.path : url.deletingLastPathComponent().path
      links[path] = FolderLink(path)
    }
  }
}

extension Shelf {
  @discardableResult
  func apply(_ scan: LocationScan) -> Int {
    guard !scan.results.isEmpty || !scan.links.isEmpty else { return 0 }
    var catalog = data
    var unavailable = missingIDs
    var occupied = Set(library.map(\.path))
    var changed = false
    var matched = 0
    var moved = [String: String]()
    var retry = [Movie]()
    for i in catalog.films.indices {
      let movie = catalog.films[i]
      guard let result = scan.results[movie.id], movie.path == result.original else { continue }
      guard let path = result.found else {
        unavailable.insert(movie.id)
        continue
      }
      if path != movie.path {
        guard occupied.insert(path).inserted else {
          if !scan.manual { unavailable.insert(movie.id) }
          continue
        }
        catalog.films[i].path = path
        let newFolder = catalog.films[i].folder
        if newFolder != movie.folder { moved[movie.folder] = newFolder }
        changed = true
      }
      if movie.art == nil && (path != movie.path || unavailable.contains(movie.id)) {
        retry.append(catalog.films[i])
      }
      unavailable.remove(movie.id)
      matched += 1
    }
    if scan.manual && matched == 0 { return 0 }
    let active = Set(catalog.films.map(\.folder))
    var links = catalog.folderLinks ?? [:]
    for (folder, link) in scan.links where active.contains(folder) && link != links[folder] {
      links[folder] = link
      changed = true
    }
    for (old, new) in moved {
      if catalog.rates[new] == nil { catalog.rates[new] = catalog.rates[old] }
      if !active.contains(old) {
        links[old] = nil
        catalog.rates[old] = nil
      }
      if browser.folder == old { browser.folder = new }
    }
    if changed {
      catalog.folderLinks = links
      data = catalog
      if let selection { self.selection = current(selection) }
      save()
    }
    if unavailable != missingIDs { missingIDs = unavailable }
    queueArt(retry)
    return matched
  }

  func checkLocations(initial: Bool = false) {
    guard !checkingLocations, !library.isEmpty else { return }
    checkingLocations = true
    let snapshot = data
    DispatchQueue.global(qos: .utility).async {
      let scan = LocationScan(snapshot)
      DispatchQueue.main.async {
        self.apply(scan)
        self.checkingLocations = false
        if initial {
          self.queueArt(self.library.filter {
            $0.art == nil && !self.missingIDs.contains($0.id) && scan.results[$0.id]?.original == $0.path
          })
        }
      }
    }
  }

  func playable(_ requested: Movie) -> Movie? {
    let movie = current(requested)
    guard movie.demo == nil, library.contains(where: { $0.id == movie.id }) else {
      return LocationScan.readable(movie.url) ? movie : nil
    }
    if LocationScan.readable(movie.url),
      data.folderLinks?[movie.folder]?.matches(movie.url.deletingLastPathComponent()) != false
    {
      if missingIDs.contains(movie.id) { missingIDs.remove(movie.id) }
      return movie
    }
    apply(LocationScan(data, folder: movie.folder))
    return missingIDs.contains(movie.id) ? nil : current(movie)
  }

  func chooseLocation(for movie: Movie, directory: Bool, play: ((Movie) -> Void)? = nil,
                      feedback: ((String) -> Void)? = nil) {
    let old = current(movie)
    let panel = NSOpenPanel()
    panel.canChooseDirectories = directory
    panel.canChooseFiles = !directory
    panel.allowsMultipleSelection = false
    if !directory { panel.allowedContentTypes = kinds.compactMap { UTType(filenameExtension: $0) } }
    panel.prompt = "重新关联"
    panel.message = directory
      ? "选择现在存放「\(old.fileName)」的文件夹。同一目录下的其他视频会按原文件名一起关联。"
      : "为「\(old.label)」选择对应的视频文件，将保留原有观看记录。"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let items = directory ? library.filter { $0.folder == old.folder } : [old]
    DispatchQueue.global(qos: .userInitiated).async {
      let scan = LocationScan(relinking: items, to: url, directory: directory)
      DispatchQueue.main.async {
        let count = self.apply(scan)
        let note = "已关联 \(count) / \(items.count) 个视频。"
          + (count < items.count ? "其余文件未找到、无法读取或已在片库中，原记录已保留。" : "")
        if let feedback { feedback(note) }
        else if count < items.count || play == nil { self.message = note }
        if let play, let found = scan.results[old.id]?.found, self.current(old).path == found {
          play(self.current(old))
        }
      }
    }
  }
}
