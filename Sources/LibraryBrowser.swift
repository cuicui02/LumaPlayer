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
  let id = UUID()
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

private struct LibraryQuery {
  private static let episodePattern = #/(?:^|\s)s([0-9]{1,2})e([0-9]{1,4})$/#
  let text: String
  var season: Int?
  var episode: Int?

  static func fold(_ text: String) -> String {
    var result = text.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    result.makeContiguousUTF8()
    return result
  }

  init(_ query: String) {
    let term = Self.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
    // Resolve a separate season/episode token against edited metadata, even for "03.mp4".
    if let match = term.firstMatch(of: Self.episodePattern) {
      season = Int(match.1)
      episode = Int(match.2)
      text = term[..<match.range.lowerBound].trimmingCharacters(in: .whitespaces)
    } else {
      text = term
    }
  }
}

// A group always owns its full membership, even when a search matches only one episode.
final class LibraryEntry: Identifiable {
  let items: [Movie]
  let first: Movie
  let id: String
  let lastPlayed: Double
  let completed: Int
  let seasons: [Int]
  let next: Movie
  let grouped: Bool
  let state: WatchState
  // Entries are immutable snapshots. Build search strings only when someone searches.
  fileprivate lazy var searchTitle = LibraryQuery.fold(first.title)
  fileprivate lazy var searchText = items.map { movie in
    let compact = movie.series ? "\n第\(movie.season)季第\(movie.episode)集" : ""
    return LibraryQuery.fold(movie.label + "\n" + movie.fileName + compact)
  }
  var subtitle: String {
    if !grouped { return first.series ? first.number : first.badge }
    return "\(seasons.count) 季 · \(items.count) 集"
  }

  init(_ movies: [Movie], group: Bool = true) {
    let sorted = movies.count > 1 ? movies.sorted(by: Movie.episodeOrder) : movies
    items = sorted
    first = sorted[0]
    grouped = group && sorted[0].series
    id = grouped ? first.group : first.id
    if sorted.count == 1 {
      seasons = [first.season]
      lastPlayed = first.touched
      completed = first.watched ? 1 : 0
      state = first.watched ? .done : first.ongoing ? .watching : .new
      next = first
      return
    }
    seasons = Set(sorted.map(\.season)).sorted()
    lastPlayed = sorted.map(\.touched).max() ?? 0
    completed = sorted.filter(\.watched).count
    let latest = sorted.filter { $0.ongoing || $0.watched }.max { $0.touched < $1.touched }
    state = completed == sorted.count ? .done : latest == nil ? .new : .watching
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
      return films.map { LibraryEntry([$0], group: false) }
    }
    var groups = [String: [Movie]]()
    var keys = [String]()
    for m in films {
      let key = m.group
      if groups[key] == nil { keys.append(key) }
      groups[key, default: []].append(m)
    }
    return keys.compactMap { key in groups[key].map { LibraryEntry($0) } }
  }
}

struct LibraryBrowser: Equatable {
  var tab: LibraryTab = .home
  var kind: LibraryKind = .all
  var status: WatchState = .all
  var folder: String?
  var query = ""
  var byFile = false
  var imported: Set<String>?
  var sort: LibrarySort = .added
  var reverse = false
  var effectiveSort: LibrarySort { byFile && sort == .count ? .name : sort }

  mutating func show(_ page: LibraryTab) {
    self = LibraryBrowser(tab: page, sort: sort, reverse: reverse)
  }

  func entries(_ films: [Movie]) -> [LibraryEntry] {
    filter(LibraryEntry.collect(films, byFile: byFile))
  }

  private func matches(_ entry: LibraryEntry, at index: Int, _ term: LibraryQuery) -> Bool {
    let m = entry.items[index]
    if tab == .favorites && !m.favorite { return false }
    if let folder, m.folder != folder { return false }
    if let imported, !imported.contains(m.id) { return false }
    if let episode = term.episode, !m.series || m.episode != episode || m.season != term.season {
      return false
    }
    return term.text.isEmpty || entry.searchText[index].contains(term.text)
  }

  // A title hit needs no filename index unless another filter narrows the episodes.
  private func matchesShow(_ entry: LibraryEntry, _ term: LibraryQuery) -> Bool {
    entry.grouped && tab != .favorites && folder == nil && imported == nil && term.episode == nil
      && !term.text.isEmpty && entry.searchTitle.contains(term.text)
  }

  func searchTarget(in entry: LibraryEntry) -> Movie? {
    guard entry.grouped, !query.isEmpty else { return nil }
    let term = LibraryQuery(query)
    if entry.items.count > 1 && matchesShow(entry, term) { return nil }
    let hits = entry.items.indices.lazy.filter { matches(entry, at: $0, term) }.prefix(2)
    return hits.count == 1 ? hits.first.map { entry.items[$0] } : nil
  }

  func ordered(_ all: [LibraryEntry]) -> [LibraryEntry] {
    let order = effectiveSort
    // collect preserves insertion order in both views.
    let rows = order == .added ? all : all.sorted { a, b in
      switch order {
      case .played where a.lastPlayed != b.lastPlayed: return a.lastPlayed > b.lastPlayed
      case .count where a.items.count != b.items.count: return a.items.count > b.items.count
      default: return Movie.order(a.first, b.first)
      }
    }
    return reverse ? rows.reversed() : rows
  }

  func filter(_ all: [LibraryEntry]) -> [LibraryEntry] {
    ordered(matching(all))
  }

  func matching(_ rows: [LibraryEntry]) -> [LibraryEntry] {
    let term = LibraryQuery(query)
    let checkFiles = tab == .favorites || folder != nil || imported != nil
      || !term.text.isEmpty || term.episode != nil
    if !checkFiles && kind == .all && status == .all { return rows }
    return rows.filter { entry in
      if kind != .all && (kind == .shows) != entry.first.series { return false }
      if status != .all && status != entry.state { return false }
      return !checkFiles || matchesShow(entry, term)
        || entry.items.indices.contains { matches(entry, at: $0, term) }
    }
  }
}
