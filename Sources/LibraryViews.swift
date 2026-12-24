import SwiftUI

struct LibraryView: View {
  @ObservedObject var shelf: Shelf
  @Binding var browser: LibraryBrowser
  let open: (LibraryEntry) -> Void
  let add: () -> Void
  @Namespace private var modeNS
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var filtered: Bool {
    browser.kind != .all || browser.status != .all || browser.folder != nil
      || browser.imported != nil || !browser.query.isEmpty
  }

  private struct Arrangement: Equatable {
    let kind: LibraryKind, status: WatchState, sort: LibrarySort, reverse: Bool, folder: String?
    init(_ b: LibraryBrowser) {
      (kind, status, sort, reverse, folder) = (b.kind, b.status, b.sort, b.reverse, b.folder)
    }
  }

  private var clearButton: some View {
    Button {
      withAnimation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion)) {
        shelf.searching = false
        browser.show(browser.tab)
      }
    } label: {
      Text("清除筛选")
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(LumaTheme.crimsonBright)
        .fixedSize()
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  var controls: some View {
    HStack(spacing: 10) {
      CinemaSegmentedPill(
        options: LibraryKind.allCases,
        selection: $browser.kind,
        label: \.rawValue
      )
      .fixedSize()
      .help("单片包括电影和独立视频，剧集按剧名合并")

      Spacer(minLength: 8)

      HStack(spacing: 8) {
        Menu {
          Picker("观看状态", selection: $browser.status) {
            ForEach(WatchState.allCases, id: \.self) { Text($0.rawValue) }
          }.pickerStyle(.inline)
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "line.3.horizontal.decrease.circle")
              .font(.system(size: 12, weight: .medium))
            Text(browser.status.rawValue)
              .font(.system(size: 12.5, weight: browser.status != .all ? .semibold : .medium))
          }
        }
        .modifier(CinemaMenuSurface(active: browser.status != .all))

        Menu {
          Picker("所在文件夹", selection: $browser.folder) {
            Text("所有文件夹").tag(String?.none)
            ForEach(shelf.folders, id: \.self) { folder in
              Text((folder as NSString).abbreviatingWithTildeInPath).tag(Optional(folder))
            }
          }.pickerStyle(.inline)
        } label: {
          Image(systemName: browser.folder == nil ? "folder" : "folder.fill")
            .font(.system(size: 12.5, weight: .medium))
        }
        .modifier(CinemaMenuSurface(active: browser.folder != nil))
        .help("按所在文件夹筛选")

        Rectangle()
          .fill(LumaTheme.hairline)
          .frame(width: 1, height: 16)
          .padding(.horizontal, 2)

        Menu {
          Picker("排序", selection: $browser.sort) {
            ForEach(LibrarySort.allCases, id: \.self) { option in
              Text(option.rawValue).disabled(option == .count && browser.byFile)
            }
          }.pickerStyle(.inline)
          Divider()
          Toggle("反向排列", isOn: $browser.reverse)
        } label: {
          HStack(spacing: 5) {
            Image(
              systemName: browser.reverse == (browser.sort == .name) ? "arrow.down" : "arrow.up"
            )
            .font(.system(size: 11.5, weight: .semibold))
            Text(browser.sort.rawValue)
              .font(.system(size: 12.5, weight: .medium))
          }
        }
        .modifier(CinemaMenuSurface())
        .help("排序方式")

        // Grid / List segmented pill toggle
        HStack(spacing: 2) {
          viewModeButton(icon: "rectangle.grid.2x2", active: !browser.byFile, help: "按剧名合并") {
            withAnimation(LumaMotion.adaptive(LumaMotion.pill, reduceMotion: reduceMotion)) {
              browser.byFile = false
            }
          }
          viewModeButton(icon: "list.bullet", active: browser.byFile, help: "逐个文件查看") {
            withAnimation(LumaMotion.adaptive(LumaMotion.pill, reduceMotion: reduceMotion)) {
              browser.byFile = true
              if browser.sort == .count {
                browser.sort = .name
                browser.reverse = false
              }
            }
          }
        }
        .padding(3)
        .background {
          Capsule()
            .fill(Color.white.opacity(0.06))
            .overlay { Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75) }
        }
      }
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize(horizontal: false, vertical: true)
  }

  private func viewModeButton(
    icon: String, active: Bool, help: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(active ? LumaTheme.inkPrimary : LumaTheme.inkSecondary)
        .frame(width: 30, height: 24)
        .background {
          if active {
            Capsule()
              .fill(Color.white.opacity(0.17))
              .overlay { Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75) }
              .matchedGeometryEffect(id: "view-mode-pill", in: modeNS)
          }
        }
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .contentShape(.focusEffect, Capsule())
    .help(help)
    .accessibilityLabel(help)
    .accessibilityAddTraits(active ? .isSelected : [])
  }

  var body: some View {
    let rows = browser.filter(shelf.entries(byFile: browser.byFile))
    VStack(alignment: .leading, spacing: 16) {
      if let report = shelf.report {
        HStack(spacing: 12) {
          ZStack {
            Circle()
              .fill(LumaTheme.crimson.opacity(0.18))
              .frame(width: 26, height: 26)
            Image(systemName: "checkmark")
              .font(.system(size: 11, weight: .bold))
              .foregroundStyle(LumaTheme.crimsonBright)
          }

          Text(report.summary)
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(LumaTheme.inkPrimary)

          Spacer()

          Button {
            withAnimation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion)) {
              browser.show(.library)
              browser.byFile = true
              browser.imported = report.ids
              shelf.report = nil
            }
          } label: {
            Text("查看本次文件")
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundStyle(LumaTheme.canvas)
              .padding(.horizontal, 12)
              .padding(.vertical, 5)
              .background(Color.white.opacity(0.94), in: Capsule())
          }
          .buttonStyle(.plain)

          Button {
            withAnimation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion)) {
              shelf.report = nil
            }
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(LumaTheme.inkSecondary)
              .frame(width: 26, height: 26)
              .background(Color.white.opacity(0.06), in: Circle())
          }
          .buttonStyle(.plain)
          .help("关闭")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(LumaTheme.surface)
            .overlay {
              RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(LumaTheme.specularStroke, lineWidth: 0.75)
            }
        }
        .transition(.move(edge: .top).combined(with: .opacity))
      }

      HStack(alignment: .center, spacing: 12) {
        Text(browser.tab.rawValue)
          .font(.system(size: 30, weight: .bold))
          .tracking(-0.5)
          .foregroundStyle(LumaTheme.inkPrimary)

        Text(browser.byFile ? "\(rows.count) 个文件" : "\(rows.count) 部")
          .font(.system(size: 13, weight: .semibold).monospacedDigit())
          .foregroundStyle(LumaTheme.inkSecondary)
          .padding(.horizontal, 10)
          .padding(.vertical, 4)
          .background(Color.white.opacity(0.07), in: Capsule())
          .contentTransition(.numericText())

        // Kept on the title line so that filtering doesn't move the page.
        if filtered {
          HStack(spacing: 8) {
            if browser.imported != nil { CinemaBadge(text: "本次导入", accent: true) }
            if let folder = browser.folder {
              CinemaBadge(text: (folder as NSString).lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 180, alignment: .leading)
                .help((folder as NSString).abbreviatingWithTildeInPath)
            }
            if !rows.isEmpty { clearButton }
          }
          .transition(.opacity)
        }

        Spacer()

        if !shelf.library.isEmpty {
          Button(action: add) {
            HStack(spacing: 6) {
              Image(systemName: "folder.badge.plus")
                .font(.system(size: 13, weight: .semibold))
              Text("添加文件夹")
                .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(LumaTheme.inkPrimary)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background {
              Capsule()
                .fill(Color.white.opacity(0.10))
                .overlay { Capsule().strokeBorder(LumaTheme.specularStroke, lineWidth: 0.75) }
            }
          }
          .buttonStyle(.plain)
        }
      }

      if !shelf.library.isEmpty { controls }

      if rows.isEmpty {
        VStack(spacing: 16) {
          Image(
            systemName: filtered
              ? "magnifyingglass" : browser.tab == .favorites ? "heart" : "film.stack"
          )
          .font(.system(size: 34, weight: .light))
          .foregroundStyle(LumaTheme.inkMuted)
          .accessibilityHidden(true)

          VStack(spacing: 6) {
            Text(
              filtered
                ? "没有符合条件的视频" : browser.tab == .favorites ? "还没有收藏内容" : "片库还是空的"
            )
            .font(.system(size: 20, weight: .bold))
            .foregroundStyle(LumaTheme.inkPrimary)

            Text(
              filtered
                ? "试试其他关键词，或清除筛选查看全部内容。"
                : browser.tab == .favorites
                  ? "播放时点心形按钮，或在片库里右键点击影片，选择「加入收藏」。"
                  : "添加文件夹后，带季集编号的视频会按剧名合并，其余归入单片。"
            )
            .font(.system(size: 13.5))
            .foregroundStyle(LumaTheme.inkSecondary)
            .lineSpacing(3)
            .frame(maxWidth: 420)
          }

          if filtered { clearButton }

          if !filtered && browser.tab == .library {
            Button {
              add()
            } label: {
              Label("添加文件夹", systemImage: "folder.badge.plus")
            }
            .buttonStyle(CapsuleAction(primary: true))
            .padding(.top, 4)
          }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
      } else if browser.byFile {
        LazyVStack(spacing: 4) {
          ForEach(rows) { entry in
            FileRow(shelf: shelf, entry: entry) { open(entry) }
          }
        }
        .padding(.top, 2)
      } else {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 222), spacing: 20)], spacing: 26) {
          ForEach(rows) { entry in
            Tile(shelf: shelf, entry: entry) { open(entry) }
          }
        }
        .padding(.top, 4)
        // Cards glide to their new places. Skipped for big libraries, where it would stutter.
        .animation(
          rows.count > 200 ? nil : LumaMotion.adaptive(LumaMotion.pill, reduceMotion: reduceMotion),
          value: Arrangement(browser))
      }
    }
    .animation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion), value: filtered)
    .padding(.horizontal, 36)
    .padding(.top, 14)
    .padding(.bottom, 32)
  }
}

struct FileRow: View {
  @ObservedObject var shelf: Shelf
  let entry: LibraryEntry
  // Inside a show's own page the show name goes without saying.
  var inShow = false
  var current = false
  let play: () -> Void
  var m: Movie { entry.first }

  @State private var hover = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var progress: Double { m.watched ? 0 : m.ratio }

  private var statusText: String {
    if m.ongoing { return "观看至 " + stamp(m.progress) }
    return entry.state.rawValue
  }

  var body: some View {
    HStack(spacing: 14) {
      Button(action: play) {
        HStack(spacing: 14) {
          ZStack {
            Art(m: m, size: 320)

            if hover {
              Color.black.opacity(0.32)
              Image(systemName: "play.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(.ultraThinMaterial, in: Circle())
                .transition(.scale(scale: 0.85).combined(with: .opacity))
            }

            if progress > 0 {
              VStack {
                Spacer()
                GeometryReader { g in
                  ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.24))
                    Rectangle()
                      .fill(LumaTheme.crimson)
                      .frame(width: g.size.width * min(1, max(0, progress)))
                  }
                }
                .frame(height: 2.5)
              }
            }
          }
          .frame(width: 112, height: 63)
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
          .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .strokeBorder(Color.white.opacity(hover ? 0.28 : 0.10), lineWidth: 0.75)
          }

          VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
              Text(inShow ? "第 \(m.episode) 集" : m.label)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(LumaTheme.inkPrimary)
              if m.duration > 0 {
                Text(stamp(m.duration))
                  .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                  .foregroundStyle(LumaTheme.inkMuted)
              }
            }

            Text(m.url.lastPathComponent)
              .font(.system(size: 12))
              .foregroundStyle(LumaTheme.inkSecondary)
              .truncationMode(.middle)
          }
          .lineLimit(1)

          Spacer(minLength: 12)

          if m.favorite {
            Image(systemName: "heart.fill")
              .font(.system(size: 12))
              .foregroundStyle(LumaTheme.crimsonBright)
          }

          HStack(spacing: 5) {
            if entry.state == .done {
              Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
            }
            Text(statusText)
              .font(.system(size: 12, weight: .medium).monospacedDigit())
          }
          .foregroundStyle(m.ongoing ? LumaTheme.crimsonBright : LumaTheme.inkMuted)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(PressableSurface())

      EntryMenu(shelf: shelf, entry: entry)
        .opacity(hover ? 1.0 : 0.55)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
    .background {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(Color.white.opacity(hover ? 0.09 : (current ? 0.055 : 0)))
    }
    .animation(.easeOut(duration: 0.14), value: hover)
    .onHover { hover = $0 }
    .help(m.path)
    .modifier(EntryActions(shelf: shelf, entry: entry))
  }
}

struct EntryMenu: View {
  let shelf: Shelf
  let entry: LibraryEntry
  @State private var editing = false
  @State private var hover = false

  var body: some View {
    Menu {
      MediaCommands(shelf: shelf, entry: entry, editing: $editing)
    } label: {
      Image(systemName: "ellipsis")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(hover ? LumaTheme.inkPrimary : LumaTheme.inkSecondary)
        .frame(width: 28, height: 24)
        .background(hover ? Color.white.opacity(0.12) : .clear, in: Capsule())
        .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .onHover { hover = $0 }
    .help("管理")
    .sheet(isPresented: $editing) { MetadataEditor(shelf: shelf, entry: entry) }
  }
}

struct EntryActions: ViewModifier {
  let shelf: Shelf
  let entry: LibraryEntry
  @State private var editing = false

  func body(content: Content) -> some View {
    content
      .contextMenu {
        if entry.first.demo == nil { MediaCommands(shelf: shelf, entry: entry, editing: $editing) }
      }
      .sheet(isPresented: $editing) { MetadataEditor(shelf: shelf, entry: entry) }
  }
}

struct MediaCommands: View {
  let shelf: Shelf
  let entry: LibraryEntry
  @Binding var editing: Bool

  var body: some View {
    let all = entry.items.allSatisfy(\.favorite)
    Button(all ? "取消收藏" : "加入收藏") { shelf.update(entry.items) { $0.favorite = !all } }
    Button(entry.grouped ? "修改剧名…" : "编辑分类与名称…") { editing = true }
    Divider()
    if entry.state != .done {
      Button(entry.grouped ? "整部标为已看完" : "标为已看完") {
        shelf.undoable("已将「\(entry.first.title)」标为看完", entry.items) {
          shelf.update(entry.items) { $0.markedWatched = true }
        }
      }
    }
    Button(entry.grouped ? "重置整部进度" : "重置进度") {
      shelf.undoable("已重置「\(entry.first.title)」的进度", entry.items) {
        shelf.update(entry.items) {
          $0.markedWatched = nil
          $0.progress = 0
        }
      }
    }
    Divider()
    Button("在 Finder 中显示") {
      NSWorkspace.shared.activateFileViewerSelecting(entry.items.map(\.url))
    }
    if !entry.grouped {
      Button("从片库移出（保留文件）") {
        shelf.undoable("已移出「\(entry.first.label)」", entry.items) { shelf.remove(entry.first) }
      }
    }
  }
}

struct MetadataEditor: View {
  let shelf: Shelf
  let entry: LibraryEntry
  @Environment(\.dismiss) var dismiss
  @State private var title: String
  @State private var series: Bool
  @State private var season: String
  @State private var episode: String

  init(shelf: Shelf, entry: LibraryEntry) {
    self.shelf = shelf
    self.entry = entry
    let m = entry.first
    _title = State(initialValue: m.title)
    _series = State(initialValue: m.series)
    _season = State(initialValue: String(m.series ? m.season : 1))
    _episode = State(initialValue: String(max(1, m.episode)))
  }

  var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

  var valid: Bool {
    !name.isEmpty
      && (entry.grouped || !series
        || ((0...99).contains(Int(season) ?? -1) && (1...9999).contains(Int(episode) ?? 0)))
  }

  private func fieldBox(_ placeholder: String, text: Binding<String>) -> some View {
    TextField(placeholder, text: text)
      .textFieldStyle(.plain)
      .font(.system(size: 14))
      .foregroundStyle(LumaTheme.inkPrimary)
      .padding(.horizontal, 12)
      .frame(height: 36)
      .background {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .fill(LumaTheme.canvas.opacity(0.85))
          .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
              .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
          }
      }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text(entry.grouped ? "修改剧名 · 共 \(entry.items.count) 集" : "编辑视频信息")
            .font(.system(size: 19, weight: .bold))
            .foregroundStyle(LumaTheme.inkPrimary)
          if !entry.grouped {
            Text(entry.first.url.lastPathComponent)
              .font(.system(size: 12))
              .foregroundStyle(LumaTheme.inkSecondary)
              .lineLimit(2)
          }
        }
        Spacer()
      }

      if !entry.grouped {
        CinemaSegmentedPill(
          options: [false, true],
          selection: $series,
          label: { $0 ? "剧集" : "单片" },
          compact: true
        )
      }

      VStack(alignment: .leading, spacing: 6) {
        Text(series ? "剧名" : "片名")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(LumaTheme.inkSecondary)
        fieldBox(series ? "输入剧集名称" : "输入影片名称", text: $title)
      }

      if series && !entry.grouped {
        HStack(spacing: 12) {
          VStack(alignment: .leading, spacing: 6) {
            Text("季（0 为特别篇）")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(LumaTheme.inkSecondary)
            fieldBox("1", text: $season)
          }
          VStack(alignment: .leading, spacing: 6) {
            Text("集（1–9999）")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(LumaTheme.inkSecondary)
            fieldBox("1", text: $episode)
          }
        }
      }

      Text("仅修改片库记录，保留原文件和播放进度。同名剧集将自动合并。")
        .font(.system(size: 12))
        .foregroundStyle(LumaTheme.inkMuted)

      HStack(spacing: 10) {
        Spacer()
        Button("取消") { dismiss() }
          .buttonStyle(CapsuleAction())
          .keyboardShortcut(.cancelAction)

        Button("保存") {
          dismiss()
          if entry.grouped {
            shelf.rename(entry, to: name)
            return
          }
          shelf.update(entry.items) { m in
            m.title = name
            m.edited = true
            m.season = series ? Int(season) ?? 1 : 0
            m.episode = series ? Int(episode) ?? 1 : 0
          }
        }
        .buttonStyle(CapsuleAction(primary: true))
        .keyboardShortcut(.defaultAction)
        .disabled(!valid)
        .opacity(valid ? 1.0 : 0.45)
      }
      .padding(.top, 4)
    }
    .padding(24)
    .frame(width: 430)
    .background(LumaTheme.surface)
  }
}

struct SeriesView: View {
  @ObservedObject var shelf: Shelf
  let show: Movie
  let play: (Movie) -> Void

  @State private var season: Int?
  @State private var descending = false
  @State private var unfinished = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let items = shelf.episodes(show)
    if !items.isEmpty {
      let entry = LibraryEntry(items)
      let active = season.flatMap { entry.seasons.contains($0) ? $0 : nil } ?? entry.next.season
      let episodes = items.filter { $0.season == active && (!unfinished || !$0.watched) }
      let ratio =
        items.isEmpty
        ? 0.0
        : items.reduce(0.0) { $0 + ($1.watched ? 1.0 : $1.ratio) } / Double(items.count)

      VStack(spacing: 0) {
        // Apple TV+ Atmospheric Show Detail Header
        ZStack(alignment: .bottomLeading) {
          Art(m: entry.next, size: 320)
            .blur(radius: 18)
            .scaleEffect(1.12)
            .opacity(0.55)

          LinearGradient(
            stops: [
              .init(color: LumaTheme.canvas.opacity(0.35), location: 0.0),
              .init(color: LumaTheme.canvas.opacity(0.84), location: 0.65),
              .init(color: LumaTheme.canvas, location: 1.0),
            ],
            startPoint: .top,
            endPoint: .bottom
          )

          VStack(alignment: .leading, spacing: 14) {
            HStack {
              Spacer()
              Button {
                shelf.selection = nil
              } label: {
                Image(systemName: "xmark")
                  .font(.system(size: 13, weight: .bold))
              }
              .buttonStyle(GlassCircleAction(size: 32))
              .keyboardShortcut(.cancelAction)
              .help("完成")
              .accessibilityLabel("完成")
            }

            Spacer(minLength: 0)

            HStack(alignment: .bottom, spacing: 18) {
              VStack(alignment: .leading, spacing: 7) {
                Text(show.title)
                  .font(.system(size: 28, weight: .bold))
                  .tracking(-0.5)
                  .foregroundStyle(LumaTheme.inkPrimary)
                  .lineLimit(1)

                HStack(spacing: 8) {
                  CinemaBadge(text: entry.subtitle)
                  Text("已看完 \(entry.completed) / \(entry.items.count) 集")
                    .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(LumaTheme.inkSecondary)
                }

                if ratio > 0 {
                  GeometryReader { g in
                    ZStack(alignment: .leading) {
                      Capsule().fill(Color.white.opacity(0.16))
                      Capsule()
                        .fill(LumaTheme.crimson)
                        .frame(width: g.size.width * min(1, ratio))
                    }
                  }
                  .frame(width: 170, height: 3)
                  .padding(.top, 2)
                }
              }

              Spacer(minLength: 12)

              Button {
                play(entry.next)
              } label: {
                Label(
                  (entry.next.ongoing ? "续播 " : entry.state == .done ? "重看 " : "播放 ")
                    + entry.next.number,
                  systemImage: "play.fill"
                )
              }
              .buttonStyle(CapsuleAction(primary: true))
            }
          }
          .padding(.horizontal, 26)
          .padding(.top, 18)
          .padding(.bottom, 20)
        }
        .frame(height: 176)
        .clipped()

        // Season Selector + Filter Controls
        HStack(spacing: 12) {
          if entry.seasons.count <= 4 {
            CinemaSegmentedPill(
              options: entry.seasons,
              selection: Binding(get: { active }, set: { season = $0 }),
              label: { $0 == 0 ? "特别篇" : "第 \($0) 季" }
            )
            .fixedSize()
          } else {
            Menu {
              Picker("选择季", selection: Binding(get: { active }, set: { season = $0 })) {
                ForEach(entry.seasons, id: \.self) { n in
                  Text(n == 0 ? "特别篇" : "第 \(n) 季").tag(n)
                }
              }.pickerStyle(.inline)
            } label: {
              HStack(spacing: 5) {
                Text(active == 0 ? "特别篇" : "第 \(active) 季")
                  .font(.system(size: 12.5, weight: .medium))
                Image(systemName: "chevron.up.chevron.down")
                  .font(.system(size: 10.5, weight: .semibold))
              }
            }
            .modifier(CinemaMenuSurface())
          }

          Text(unfinished ? "剩余 \(episodes.count) 集" : "本季 \(episodes.count) 集")
            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
            .foregroundStyle(LumaTheme.inkSecondary)

          Spacer()

          Button {
            withAnimation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion)) {
              unfinished.toggle()
            }
          } label: {
            CinemaFilterPill(
              title: "只看未完成",
              icon: unfinished ? "checkmark.circle.fill" : "circle",
              active: unfinished
            )
          }
          .buttonStyle(.plain)

          Button {
            withAnimation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion)) {
              descending.toggle()
            }
          } label: {
            CinemaFilterPill(
              title: descending ? "倒序" : "正序",
              icon: descending ? "arrow.down" : "arrow.up",
              active: false
            )
          }
          .buttonStyle(.plain)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 12)

        Rectangle()
          .fill(LumaTheme.hairline)
          .frame(height: 0.75)
          .padding(.horizontal, 26)

        ScrollViewReader { reader in
          ScrollView {
            if episodes.isEmpty {
              VStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                  .font(.system(size: 28))
                  .foregroundStyle(LumaTheme.crimsonBright)
                Text("本季已全部看完")
                  .font(.system(size: 15, weight: .semibold))
                  .foregroundStyle(LumaTheme.inkPrimary)
              }
              .frame(maxWidth: .infinity)
              .padding(.vertical, 48)
            } else {
              LazyVStack(spacing: 5) {
                ForEach(descending ? Array(episodes.reversed()) : episodes) { e in
                  FileRow(
                    shelf: shelf, entry: LibraryEntry([e], group: false), inShow: true,
                    current: e.id == entry.next.id && entry.state != .done
                  ) { play(e) }
                }
              }
              .padding(.horizontal, 22)
              .padding(.vertical, 14)
            }
          }
          .id(active)
          // Long seasons open at the episode to watch next.
          .onAppear { reader.scrollTo(entry.next.id, anchor: .center) }
        }
      }
      .modifier(UndoBar(shelf: shelf))
      .frame(width: 700, height: 480)
      .background(LumaTheme.canvas)
      .onAppear { season = active }
    } else {
      Color.clear.frame(width: 1, height: 1).onAppear { shelf.selection = nil }
    }
  }
}
