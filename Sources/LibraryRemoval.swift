import AppKit

// Snapshot only the files shown in the confirmation. Never follow a bookmark
// again after confirmation or fall back to permanently deleting an original.
struct TrashPlan {
  struct Target {
    let movie: Movie
    let identifier: Data
  }
  let targets: [Target]

  private static func identifier(_ movie: Movie, links: [String: FolderLink]) -> Data? {
    guard movie.demo == nil, kinds.contains(movie.url.pathExtension.lowercased()),
      !movie.url.pathComponents.contains(".Trash"), !movie.url.pathComponents.contains(".Trashes"),
      links[movie.folder]?.matches(movie.url.deletingLastPathComponent()) != false,
      let values = try? movie.url.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .fileResourceIdentifierKey,
      ]), values.isRegularFile == true, values.isSymbolicLink == false else { return nil }
    return values.fileResourceIdentifier as? Data
  }

  private let links: [String: FolderLink]
  init(_ movies: [Movie], links: [String: FolderLink]) {
    self.links = links
    targets = movies.compactMap { movie in
      Self.identifier(movie, links: links).map { Target(movie: movie, identifier: $0) }
    }
  }

  func perform(using trash: (URL) throws -> Void) -> (moved: [Movie], failures: [String]) {
    var moved = [Movie]()
    var failures = [String]()
    for target in targets {
      guard Self.identifier(target.movie, links: links) == target.identifier else {
        failures.append("「\(target.movie.fileName)」的位置或文件已变化。")
        continue
      }
      do {
        try trash(target.movie.url)
        moved.append(target.movie)
      } catch {
        failures.append("「\(target.movie.fileName)」\(error.localizedDescription)")
      }
    }
    return (moved, failures)
  }
}

extension Shelf {
  func confirmTrash(
    _ movies: [Movie], present: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() },
    trash: (URL) throws -> Void = { try fm.trashItem(at: $0, resultingItemURL: nil) }
  ) {
    let ids = Set(movies.map(\.id))
    let plan = TrashPlan(library.filter { ids.contains($0.id) }, links: data.folderLinks ?? [:])
    let count = plan.targets.count
    let alert = NSAlert()
    alert.alertStyle = .warning
    guard count > 0 else {
      alert.messageText = "没有可移到废纸篓的原文件"
      alert.informativeText = "请检查文件位置和磁盘连接，或先重新定位。片库记录已保留。"
      _ = present(alert)
      return
    }
    let skipped = movies.count - count
    alert.messageText = "将 \(count) 个原视频移到废纸篓？"
    alert.informativeText = "将移走以下原视频，并移除片库中的进度和收藏。视频可从 Finder 的废纸篓找回。"
      + (skipped > 0 ? "\n另有 \(skipped) 个文件无法确认，已跳过并保留记录。" : "")
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 410, height: min(170, 42 * count + 12)))
    scroll.hasVerticalScroller = true
    let list = NSTextView(frame: scroll.contentView.bounds)
    list.isEditable = false
    list.isVerticallyResizable = true
    list.maxSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
    list.textContainer?.widthTracksTextView = true
    list.font = .systemFont(ofSize: 12)
    list.string = plan.targets.map { $0.movie.path }.joined(separator: "\n\n")
    scroll.documentView = list
    alert.accessoryView = scroll
    alert.addButton(withTitle: "取消")
    alert.addButton(withTitle: "移到废纸篓").hasDestructiveAction = true
    guard present(alert) == .alertSecondButtonReturn else { return }
    let result = plan.perform(using: trash)
    if !result.moved.isEmpty {
      undoNote = nil
      remove(result.moved)
      flush()
    }
    if let first = result.failures.first {
      let warning = NSAlert()
      warning.messageText = "\(result.failures.count) 个文件未移到废纸篓"
      warning.informativeText = first + "\n这些文件的片库记录已保留。"
      _ = present(warning)
    }
  }
}
