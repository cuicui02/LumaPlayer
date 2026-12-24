import Foundation

enum LibraryTab: String, CaseIterable {
  case home = "首页"
  case library = "片库"
  case favorites = "收藏"
}

enum LibraryKind: String, CaseIterable {
  case all = "全部"
  case movies = "单片"
  case shows = "剧集"
}

enum WatchState: String, CaseIterable {
  case all = "全部状态"
  case new = "未观看"
  case watching = "观看中"
  case done = "已看完"
}

enum LibrarySort: String, CaseIterable {
  case added = "最近添加"
  case played = "最近播放"
  case name = "名称"
  case count = "集数"
}

struct ImportReport {
  let ids: Set<String>
  let summary: String

  init(files: [Movie], fresh: [Movie]) {
    ids = Set(files.map(\.id))
    let episodes = fresh.filter(\.series)
    let singles = fresh.count - episodes.count
    var parts = [String]()
    if singles > 0 { parts.append("单片 \(singles) 部") }
    if !episodes.isEmpty {
      parts.append("剧集 \(Set(episodes.map(\.group)).count) 部（\(episodes.count) 集）")
    }
    if ids.count > fresh.count { parts.append("已在库中 \(ids.count - fresh.count) 个文件") }
    summary = (fresh.isEmpty ? "没有新增 · " : "已添加 · ") + parts.joined(separator: "，")
  }
}

// A group always owns its full membership, even when a search matches only one episode.
struct LibraryEntry: Identifiable {
  let items: [Movie]
  let first: Movie
  let addedIndex: Int
  let lastPlayed: Double
  let completed: Int
  let seasons: [Int]
  let next: Movie
  let grouped: Bool
  var id: String { grouped ? first.group : first.id }
  var state: WatchState {
    if completed == items.count { return .done }
    return completed > 0 || items.contains(where: \.ongoing) ? .watching : .new
  }
  var subtitle: String {
    if !grouped { return first.series ? first.number : first.badge }
    return "\(seasons.count) 季 · \(items.count) 集"
  }

  init(_ movies: [Movie], index: Int = 0, group: Bool = true) {
    let sorted = movies.count > 1 ? movies.sorted(by: Movie.episodeOrder) : movies
    items = sorted
    first = sorted[0]
    grouped = group && sorted[0].series
    addedIndex = index
    seasons = Set(sorted.map(\.season)).sorted()
    lastPlayed = sorted.map(\.touched).max() ?? 0
    completed = sorted.filter(\.watched).count
    let latest = sorted.filter { $0.ongoing || $0.watched }.max { $0.touched < $1.touched }
    if let latest, latest.ongoing {
      next = latest
    } else if let latest, let i = sorted.firstIndex(of: latest),
      let following = sorted.dropFirst(i + 1).first(where: { !$0.watched })
    {
      next = following
    } else {
      next = sorted.first(where: { !$0.watched }) ?? sorted[0]
    }
  }

  static func collect(_ films: [Movie], byFile: Bool = false) -> [LibraryEntry] {
    if byFile {
      return films.enumerated().map { LibraryEntry([$0.element], index: $0.offset, group: false) }
    }
    var groups = [String: [Movie]]()
    var keys = [String]()
    for m in films {
      let key = m.group
      if groups[key] == nil { keys.append(key) }
      groups[key, default: []].append(m)
    }
    return keys.enumerated().compactMap { index, key in
      groups[key].map { LibraryEntry($0, index: index) }
    }
  }
}

struct LibraryBrowser {
  var tab: LibraryTab = .home
  var kind: LibraryKind = .all
  var status: WatchState = .all
  var folder: String?
  var query = ""
  var byFile = false
  var imported: Set<String>?
  var sort: LibrarySort = .added
  var reverse = false

  mutating func show(_ page: LibraryTab) {
    self = LibraryBrowser(tab: page, sort: sort, reverse: reverse)
  }

  func entries(_ films: [Movie]) -> [LibraryEntry] {
    filter(LibraryEntry.collect(films, byFile: byFile))
  }

  // `all` must have been collected with this browser's `byFile` setting.
  func filter(_ all: [LibraryEntry]) -> [LibraryEntry] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let matches = all.filter { entry in
      if kind != .all && (kind == .shows) != entry.first.series { return false }
      if status != .all && status != entry.state { return false }
      return entry.items.contains { m in
        if tab == .favorites && !m.favorite { return false }
        if let folder, m.folder != folder { return false }
        if let imported, !imported.contains(m.id) { return false }
        return term.isEmpty || m.label.localizedStandardContains(term)
          || m.fileName.localizedStandardContains(term)
      }
    }
    let rows = matches.sorted { a, b in
      switch sort {
      case .added: return a.addedIndex < b.addedIndex
      case .played where a.lastPlayed != b.lastPlayed: return a.lastPlayed > b.lastPlayed
      case .count where a.items.count != b.items.count: return a.items.count > b.items.count
      default: return Movie.order(a.first, b.first)
      }
    }
    return reverse ? rows.reversed() : rows
  }
}
