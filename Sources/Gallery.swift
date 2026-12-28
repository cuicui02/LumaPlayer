import SwiftUI

// Serialize thumbnail decoding off the main actor. Fast scrolling can enqueue many
// requests at once, most of which are already cancelled by the time they run.
actor ArtStore {
  static let shared = ArtStore()
  private static func key(_ url: URL, _ size: Int) -> NSString { "\(size) \(url.path)" as NSString }

  static func cached(_ url: URL, _ size: Int) -> NSImage? { photos.object(forKey: key(url, size)) }
  static func evict(_ url: URL) {
    for size in [320, 720, 1200] { photos.removeObject(forKey: key(url, size)) }
  }

  func load(_ url: URL, _ size: Int) -> NSImage? {
    if let hit = Self.cached(url, size) { return hit }
    guard !Task.isCancelled,
      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: size,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    else { return nil }
    let result = NSImage(cgImage: image, size: .zero)
    photos.setObject(result, forKey: Self.key(url, size), cost: image.bytesPerRow * image.height)
    return result
  }
}

// The slow zoom runs in the window server, so the app does no work per frame.
final class DriftView: NSView {
  private let picture = CALayer()
  private var moving = false

  init(_ image: NSImage) {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    picture.contents = image
    picture.contentsGravity = .resizeAspectFill
    picture.masksToBounds = true
    layer?.addSublayer(picture)
  }
  required init?(coder: NSCoder) { nil }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    picture.bounds = bounds
    picture.position = CGPoint(x: bounds.midX, y: bounds.midY)
    CATransaction.commit()
  }

  func drift(_ on: Bool) {
    guard on != moving else { return }
    moving = on
    let path = "transform.scale"
    let now = (picture.presentation()?.value(forKeyPath: path) as? CGFloat) ?? 1
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    picture.setValue(on ? 1.045 : now, forKeyPath: path)
    CATransaction.commit()
    picture.removeAnimation(forKey: "drift")
    guard on, now < 1.045 else { return }
    let zoom = CABasicAnimation(keyPath: path)
    zoom.fromValue = now
    zoom.toValue = 1.045
    zoom.duration = 16
    zoom.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    picture.add(zoom, forKey: "drift")
  }
}

private struct DriftingPicture: NSViewRepresentable {
  let image: NSImage
  let moving: Bool
  func makeNSView(context: Context) -> DriftView {
    let view = DriftView(image)
    view.drift(moving)
    return view
  }
  func updateNSView(_ view: DriftView, context: Context) { view.drift(moving) }
}

struct Art: View {
  let m: Movie
  var size = 720
  // nil shows a still picture.
  var drift: Bool?
  @State private var loaded: (path: String, image: NSImage?)?

  private var picture: NSImage? {
    guard let url = m.artURL else { return nil }
    return ArtStore.cached(url, size) ?? (loaded?.path == url.path ? loaded?.image : nil)
  }
  private var missing: Bool {
    guard let url = m.artURL else { return true }
    return loaded?.path == url.path && loaded?.image == nil
  }

  var body: some View {
    GeometryReader { g in
      ZStack {
        LinearGradient(
          colors: [
            Color(red: 0.12, green: 0.13, blue: 0.17),
            Color(red: 0.055, green: 0.058, blue: 0.075),
          ],
          startPoint: .topTrailing,
          endPoint: .bottomLeading
        )
        if let image = picture, let drift {
          DriftingPicture(image: image, moving: drift)
        } else if let image = picture {
          Image(nsImage: image)
            .resizable()
            .scaledToFill()
        } else if missing {
          VStack(spacing: 8) {
            Image(systemName: "film")
              .font(.system(size: 28, weight: .light))
              .foregroundStyle(LumaTheme.inkMuted)
          }
        }
      }
      .frame(width: g.size.width, height: g.size.height)
      .clipped()
    }
    .task(id: m.artURL) {
      guard let url = m.artURL else { return }
      let image = await ArtStore.shared.load(url, size)
      if !Task.isCancelled { loaded = (url.path, image) }
    }
  }
}

struct ProgressTrack: View {
  let ratio: Double

  var body: some View {
    GeometryReader { g in
      ZStack(alignment: .leading) {
        Capsule().fill(Color.white.opacity(0.28))
        Capsule()
          .fill(LumaTheme.crimsonBright)
          .frame(width: max(g.size.height, g.size.width * min(1, max(0, ratio))))
      }
    }
    .accessibilityHidden(true)
  }
}

struct Tile: View, Equatable {
  let shelf: Shelf
  let entry: LibraryEntry
  var match: Movie?
  var missingCount = 0
  // The action always opens the displayed entry on this shelf.
  static func == (lhs: Tile, rhs: Tile) -> Bool {
    lhs.shelf === rhs.shelf && lhs.match == rhs.match && lhs.missingCount == rhs.missingCount
      && lhs.entry.grouped == rhs.entry.grouped
      && (lhs.entry === rhs.entry || lhs.entry.items == rhs.entry.items)
  }
  var m: Movie { entry.first }
  var progress: Double {
    // Finished items carry a label. A full bar would outshine those still in progress.
    if entry.state == .done { return 0 }
    if !entry.grouped { return m.ratio }
    return entry.items.reduce(0) { $0 + ($1.watched ? 1 : $1.ratio) } / Double(entry.items.count)
  }
  var open: () -> Void

  @State private var hover = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var cornerLabel: String? {
    if entry.state == .done { return "已看完" }
    if entry.grouped { return entry.subtitle }
    if m.ongoing { return "剩余 " + span(m.duration - m.progress) }
    if m.duration > 0 { return span(m.duration) }
    return nil
  }

  private var subtitleText: String {
    if let match { return "匹配 " + match.number }
    if entry.grouped {
      if entry.state == .done { return entry.subtitle }
      let verb = entry.next.ongoing ? "续播" : "播放"
      return
        "已看 \(entry.completed)/\(entry.items.count) 集 · \(verb) S\(entry.next.season)E\(entry.next.episode)"
    }
    return m.demo != nil ? LumaTheme.displayBadge(for: m) : entry.subtitle
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button(action: open) {
        VStack(alignment: .leading, spacing: 9) {
          ZStack {
            Art(m: match ?? m)

            // Only as much shade as the label needs, so the cover keeps its own colors.
            LinearGradient(
              stops: [
                .init(color: .clear, location: 0.52),
                .init(color: .black.opacity(0.56), location: 1),
              ],
              startPoint: .top,
              endPoint: .bottom
            )

            // Built only on hover. A blur material on every card is costly to scroll.
            ZStack {
              if hover {
                ZStack {
                  Circle()
                    .fill(.ultraThinMaterial)
                    .overlay { Circle().fill(Color.black.opacity(0.28)) }
                    .overlay {
                      Circle().strokeBorder(Color.white.opacity(0.32), lineWidth: 1)
                    }
                    .frame(width: 46, height: 46)
                    .shadow(color: .black.opacity(0.45), radius: 12, y: 4)

                  Image(systemName: entry.grouped ? "rectangle.stack.fill" : "play.fill")
                    .font(.system(size: entry.grouped ? 16 : 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .offset(x: entry.grouped ? 0 : 1.5)
                }
                .transition(
                  reduceMotion ? .opacity : .scale(scale: 0.80).combined(with: .opacity))
              }
            }
            .animation(
              LumaMotion.adaptive(LumaMotion.card, reduceMotion: reduceMotion), value: hover)

            VStack(alignment: .trailing, spacing: 8) {
              Spacer(minLength: 0)
              if let label = cornerLabel {
                HStack(spacing: 4) {
                  if entry.state == .done {
                    Image(systemName: "checkmark")
                      .font(.system(size: 9, weight: .bold))
                  }
                  Text(label)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                }
                .foregroundStyle(.white.opacity(0.94))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.black.opacity(0.62), in: Capsule())
              }
              // Inset, so the rounded corners don't cut off either end.
              if progress > 0 { ProgressTrack(ratio: progress).frame(height: 3.5) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(10)
          }
          .aspectRatio(16 / 9, contentMode: .fit)
          .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
          .overlay(alignment: .topLeading) {
            if missingCount > 0 {
              Label(entry.grouped ? "\(missingCount) 集待定位" : "待定位", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LumaTheme.warning)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.black.opacity(0.82), in: Capsule())
                .padding(9)
            }
          }
          .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .strokeBorder(
                hover ? LumaTheme.cardHoverStroke : LumaTheme.cardRestStroke,
                lineWidth: hover ? 1.5 : 0.75
              )
          }
          .shadow(
            color: Color.black.opacity(hover ? 0.6 : 0),
            radius: hover ? 18 : 0,
            y: hover ? 10 : 0
          )
          .scaleEffect(hover && !reduceMotion ? 1.03 : 1.0)
          .animation(LumaMotion.adaptive(LumaMotion.card, reduceMotion: reduceMotion), value: hover)

          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
              Text(m.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(hover ? Color.white : LumaTheme.inkPrimary)
                .lineLimit(1)
              if entry.items.contains(where: \.favorite) {
                Image(systemName: "heart.fill")
                  .foregroundStyle(LumaTheme.crimsonBright)
                  .font(.system(size: 11))
              }
            }
            Text(subtitleText)
              .font(.system(size: 12, weight: .regular))
              .foregroundStyle(LumaTheme.inkSecondary)
              .lineLimit(1)
          }
          .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(PressableSurface())
      // Shown for the card under the pointer. The context menu always has the same commands.
      .overlay(alignment: .topTrailing) {
        if m.demo == nil {
          HStack(spacing: 0) {
            RemoveButton(shelf: shelf, entry: entry)
            EntryMenu(shelf: shelf, entry: entry)
          }
          .padding(3)
          .background(.black.opacity(0.66), in: Capsule())
          .padding(8)
          .opacity(hover ? 1 : 0)
          .animation(.easeOut(duration: 0.14), value: hover)
        }
      }
    }
    .zIndex(hover ? 20 : 0)
    .onHover { hover = $0 }
    .modifier(EntryActions(shelf: shelf, entry: entry))
    .help(match?.label ?? (entry.grouped ? m.title : m.fileName))
  }
}

// Offers to take back the last change that lost information.
struct UndoBar: ViewModifier {
  @ObservedObject var shelf: Shelf
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .bottom) {
        if let note = shelf.undoNote {
          HStack(spacing: 14) {
            Text(note.text)
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(LumaTheme.inkPrimary)
              .lineLimit(1)
            Button("撤销", action: note.revert)
              .buttonStyle(.plain)
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(.white)
              .underline()
              .padding(.vertical, 8)
              .contentShape(Rectangle())
          }
          .padding(.horizontal, 18)
          .background {
            Capsule()
              .fill(LumaTheme.surfaceRaised)
              .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
          }
          .frame(maxWidth: 460)
          .padding(.bottom, 22)
          .transition(
            reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
          )
        }
      }
      .animation(
        LumaMotion.adaptive(LumaMotion.panel, reduceMotion: reduceMotion), value: shelf.undoNote?.id
      )
  }
}

// One shelf on the home page. The arrows are for a mouse without horizontal scrolling.
private struct ShelfRow<Content: View>: View {
  let name: String
  let count: Int
  let step: CGFloat
  let artHeight: CGFloat
  let margin: CGFloat
  let all: (() -> Void)?
  @ViewBuilder let content: () -> Content

  private struct Edges: Equatable { var before = false, after = false }
  private final class Metrics { var x: CGFloat = 0, room: CGFloat = 0, width: CGFloat = 0 }

  @State private var position = ScrollPosition(edge: .leading)
  @State private var metrics = Metrics()
  @State private var edges = Edges()
  @State private var hover = false
  @State private var headerHover = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private func page(_ direction: CGFloat) {
    // Whole cards only, so a row never stops with one cut in half.
    let cards = max(1, ((metrics.width - margin * 2) / step).rounded(.down))
    let x = min(metrics.room, max(0, metrics.x + direction * cards * step))
    withAnimation(LumaMotion.adaptive(LumaMotion.panel, reduceMotion: reduceMotion)) {
      position.scrollTo(x: x)
    }
  }

  private func arrow(_ symbol: String, _ label: String, _ direction: CGFloat) -> some View {
    Button {
      page(direction)
    } label: {
      Image(systemName: symbol)
        .font(.system(size: 14, weight: .bold))
        .foregroundStyle(LumaTheme.inkPrimary)
        .frame(width: 38, height: 38)
        .background(LumaTheme.surfaceRaised.opacity(0.96), in: Circle())
        .overlay { Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75) }
        .shadow(color: .black.opacity(0.5), radius: 10, y: 3)
        .contentShape(Circle())
    }
    .buttonStyle(PressableSurface())
    .help(label)
    .accessibilityLabel(label)
    .padding(.horizontal, max(4, margin - 19))
    .padding(.top, 10 + artHeight / 2 - 19)
    .transition(.opacity)
  }

  private var title: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(name)
        .font(.system(size: 20, weight: .bold))
        .foregroundStyle(LumaTheme.inkPrimary)
      Text("\(count)")
        .font(.system(size: 13, weight: .semibold).monospacedDigit())
        .foregroundStyle(LumaTheme.inkMuted)
      if all != nil {
        Image(systemName: "chevron.right")
          .font(.system(size: 12, weight: .bold))
          .foregroundStyle(headerHover ? LumaTheme.inkPrimary : LumaTheme.inkMuted)
          .offset(x: headerHover && !reduceMotion ? 3 : 0)
      }
    }
    .contentShape(Rectangle())
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Group {
        if let all {
          Button(action: all) { title }
            .buttonStyle(.plain)
            .onHover { headerHover = $0 }
            .animation(.easeOut(duration: 0.14), value: headerHover)
            .help("在片库中查看")
        } else {
          title
        }
      }
      .padding(.horizontal, margin)

      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(alignment: .top, spacing: 18, content: content)
          .padding(.top, 10)
          .padding(.bottom, 18)
          .padding(.horizontal, margin)
      }
      .fixedSize(horizontal: false, vertical: true)
      .scrollPosition($position)
      .onScrollGeometryChange(for: [CGFloat].self) {
        [$0.contentOffset.x, $0.contentSize.width - $0.containerSize.width, $0.containerSize.width]
      } action: { _, now in
        (metrics.x, metrics.room, metrics.width) = (now[0], now[1], now[2])
        let next = Edges(before: now[0] > 4, after: now[0] < now[1] - 4)
        if next != edges { edges = next }
      }
      .overlay(alignment: .topLeading) {
        if hover && edges.before { arrow("chevron.left", "向前翻页", -1) }
      }
      .overlay(alignment: .topTrailing) {
        if hover && edges.after { arrow("chevron.right", "向后翻页", 1) }
      }
      .animation(.easeOut(duration: 0.16), value: hover)
      .animation(.easeOut(duration: 0.16), value: edges)
      .onHover { hover = $0 }
    }
    .padding(.bottom, 14)
  }
}

struct Gallery: View {
  @ObservedObject var shelf: Shelf
  let p: Playback
  var tab: LibraryTab { shelf.browser.tab }

  @State private var scene = 0
  @State private var turned = Date.distantPast
  @State private var scrolled = false
  @State private var position = ScrollPosition(edge: .top)
  @State private var offset = OffsetBox()
  @State private var heroHover = false
  @State private var live = Gallery.isLive
  @FocusState private var focus: Bool
  @Namespace private var navNS
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private let heroTicker = Timer.publish(every: 8.5, on: .main, in: .common).autoconnect()

  // The showcase only moves while someone can be looking at it.
  private static var isLive: Bool {
    #if TEST
      if CommandLine.arguments.contains("--benchmark") { return true }
    #endif
    return NSApp.isActive
  }
  private let activity = NotificationCenter.default
    .publisher(for: NSApplication.didBecomeActiveNotification)
    .merge(
      with: NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification))

  var demos: Bool { shelf.library.isEmpty }

  var highlights: [Movie] {
    if demos { return Movie.demos }
    let shows = shelf.entries()
    let watching = shows.filter { $0.state == .watching }.sorted { $0.lastPlayed > $1.lastPlayed }
    return (watching + shows.filter { $0.state != .watching }).prefix(6).map(\.next)
  }

  func choose(_ folder: Bool) { shelf.choose(folder, play: p.start) }

  // Not observed, so scrolling doesn't refresh the page.
  private final class OffsetBox { var y: CGFloat = 0 }

  private func turn(_ index: Int) {
    turned = Date()
    withAnimation(LumaMotion.adaptive(LumaMotion.hero, reduceMotion: reduceMotion)) {
      scene = index
    }
  }

  func play(_ m: Movie) {
    shelf.selection = nil
    shelf.searching = false
    p.start(m)
  }

  func openEntry(_ entry: LibraryEntry) {
    if entry.grouped { open(entry.next) } else { play(entry.first) }
  }

  func open(_ m: Movie) { if m.series { shelf.selection = m } else { play(m) } }

  private var glassNavActive: Bool {
    tab != .home || scrolled
  }

  private var searchOpen: Bool { shelf.searching || !shelf.browser.query.isEmpty }

  // Grows out of the magnifier, so searching never pushes the page down.
  private func searchField(_ width: CGFloat) -> some View {
    HStack(spacing: 0) {
      Button {
        withAnimation(LumaMotion.adaptive(LumaMotion.pill, reduceMotion: reduceMotion)) {
          shelf.search()
        }
      } label: {
        Image(systemName: "magnifyingglass")
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(LumaTheme.inkPrimary)
          .frame(width: 34, height: 34)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .help("搜索片库（⌘F）")
      .accessibilityLabel("搜索片库")

      if searchOpen {
        TextField("片名、季集或文件名", text: $shelf.browser.query)
          .textFieldStyle(.plain)
          .font(.system(size: 13))
          .foregroundStyle(LumaTheme.inkPrimary)
          .focused($focus)
          .onAppear { if shelf.searching { focus = true } }
          .onExitCommand { closeSearch() }

        Button(action: closeSearch) {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 13))
            .foregroundStyle(LumaTheme.inkSecondary)
            .frame(width: 32, height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("结束搜索（Esc）")
        .accessibilityLabel("结束搜索")
      }
    }
    .frame(width: searchOpen ? width : 34, height: 34, alignment: .leading)
    .background {
      Capsule()
        .fill(.ultraThinMaterial)
        .overlay { Capsule().fill(Color.white.opacity(0.10)) }
        .overlay {
          Capsule().strokeBorder(Color.white.opacity(focus ? 0.38 : 0.12), lineWidth: 1)
        }
    }
    .clipShape(Capsule())
    .onChange(of: shelf.searchRequest) { focus = true }
  }

  private func closeSearch() {
    focus = false
    withAnimation(LumaMotion.adaptive(LumaMotion.pill, reduceMotion: reduceMotion)) {
      shelf.endSearch()
    }
  }

  func nav(_ width: CGFloat) -> some View {
    // The tabs stay centered whatever the two sides hold.
    ZStack {
      // Apple TV+ floating smoked-glass tab pill bar
      HStack(spacing: 2) {
        ForEach(LibraryTab.allCases, id: \.self) { i in
          let active = i == tab
          Button {
            withAnimation(LumaMotion.adaptive(LumaMotion.pill, reduceMotion: reduceMotion)) {
              shelf.browser.show(i)
              shelf.report = nil
              shelf.searching = false
              scene = 0
              scrolled = false
            }
          } label: {
            Text(i.rawValue)
              .font(.system(size: 13, weight: active ? .semibold : .medium))
              .foregroundStyle(active ? LumaTheme.inkPrimary : LumaTheme.inkSecondary)
              .padding(.vertical, 7)
              .padding(.horizontal, 16)
              .background {
                if active {
                  Capsule()
                    .fill(Color.white.opacity(0.18))
                    .overlay {
                      Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75)
                    }
                    .matchedGeometryEffect(id: "top-nav-pill", in: navNS)
                }
              }
              .contentShape(Capsule())
              .contentShape(.focusEffect, Capsule())
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(active ? .isSelected : [])
        }
      }
      .padding(3.5)
      .background {
        Capsule()
          .fill(.ultraThinMaterial)
          .overlay { Capsule().fill(Color.black.opacity(0.32)) }
          .overlay { Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75) }
      }

      HStack(spacing: 10) {
        LumaBrandMark(size: 24, showWordmark: true)
          .padding(.leading, 96)

        Spacer(minLength: 12)

        if shelf.importing && !(searchOpen && width < 860) {
          ProgressView()
            .controlSize(.small)
            .padding(.trailing, 2)
            .accessibilityLabel("正在导入")
        }

        searchField(width < 860 ? 168 : 240)

        Menu {
          Button {
            choose(false)
          } label: {
            Label("打开视频…", systemImage: "play.rectangle")
          }
          Button {
            choose(true)
          } label: {
            Label("添加文件夹…", systemImage: "folder.badge.plus")
          }
          if !shelf.library.isEmpty {
            Divider()
            Button {
              shelf.showFolders()
            } label: {
              Label("管理文件夹…", systemImage: "folder.badge.gearshape")
            }
          }
        } label: {
          Image(systemName: "plus")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(LumaTheme.inkPrimary)
        }
        .modifier(CinemaMenuSurface(circular: true, size: 34))
        .help("添加视频或管理文件夹")
      }
      .padding(.trailing, LumaTheme.margin(width))
    }
    .frame(height: LumaTheme.navHeight)
    .background {
      if glassNavActive {
        Rectangle()
          .fill(.ultraThinMaterial)
          .overlay { LumaTheme.canvas.opacity(0.74) }
          .overlay(alignment: .bottom) {
            Rectangle().fill(LumaTheme.hairline).frame(height: 0.75)
          }
          .transition(.opacity)
      } else {
        LinearGradient(
          colors: [
            Color.black.opacity(0.68),
            Color.black.opacity(0.28),
            .clear,
          ],
          startPoint: .top,
          endPoint: .bottom
        )
        .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.22), value: glassNavActive)
  }

  func hero(_ m: Movie, _ count: Int, _ height: CGFloat, _ margin: CGFloat) -> some View {
    let activeIdx = count > 0 ? scene % count : 0
    let tokens = LumaTheme.badgeTokens(for: m)

    return ZStack(alignment: .bottomLeading) {
      // Full-bleed widescreen frame with subtle Ken Burns cinema drift
      Art(m: m, size: 1200, drift: live && !reduceMotion)
        .id(m.id)
        .transition(.opacity)
        .animation(LumaMotion.adaptive(LumaMotion.hero, reduceMotion: reduceMotion), value: m.id)

      // Atmospheric filmic left vignette for crisp copy legibility
      LinearGradient(
        stops: [
          .init(color: LumaTheme.canvas.opacity(0.94), location: 0.0),
          .init(color: LumaTheme.canvas.opacity(0.72), location: 0.30),
          .init(color: LumaTheme.canvas.opacity(0.24), location: 0.60),
          .init(color: .clear, location: 1.0),
        ],
        startPoint: .leading,
        endPoint: .trailing
      )

      // Bottom cinema melt seamlessly dissolving into the obsidian body
      LinearGradient(
        stops: [
          .init(color: LumaTheme.canvas, location: 0.0),
          .init(color: LumaTheme.canvas.opacity(0.84), location: 0.16),
          .init(color: LumaTheme.canvas.opacity(0.32), location: 0.42),
          .init(color: .clear, location: 0.72),
        ],
        startPoint: .bottom,
        endPoint: .top
      )

      // Hero editorial stage content
      HStack(alignment: .bottom, spacing: 24) {
        VStack(alignment: .leading, spacing: 14) {
          if demos {
            Text("你的私人放映厅")
              .font(.system(size: 44, weight: .bold))
              .tracking(-0.8)
              .foregroundStyle(LumaTheme.inkPrimary)
              .shadow(color: .black.opacity(0.45), radius: 14, y: 4)

            Text("拖入本地影片或文件夹，自动归类电影与剧集，享受影院级 HDR 观影体验。")
              .font(.system(size: 15, weight: .regular))
              .foregroundStyle(LumaTheme.inkSecondary)
              .lineSpacing(3)
              .frame(maxWidth: 560, alignment: .leading)
          } else {
            Text(m.title)
              .font(.system(size: 42, weight: .bold))
              .tracking(-0.7)
              .foregroundStyle(LumaTheme.inkPrimary)
              .lineLimit(2)
              .minimumScaleFactor(0.68)
              .frame(maxWidth: 560, alignment: .leading)
              .shadow(color: .black.opacity(0.48), radius: 14, y: 4)

            HStack(spacing: 8) {
              ForEach(tokens, id: \.self) { token in
                CinemaBadge(text: token, gold: token == "HDR")
              }
              if !m.number.isEmpty {
                Text(m.number)
                  .font(.system(size: 13, weight: .medium))
                  .foregroundStyle(LumaTheme.inkPrimary.opacity(0.84))
              }
            }

            if m.ongoing && m.ratio > 0 {
              HStack(spacing: 12) {
                ProgressTrack(ratio: m.ratio).frame(width: 180, height: 4)
                Text("剩余 " + span(m.duration - m.progress))
                  .font(.system(size: 13, weight: .medium).monospacedDigit())
                  .foregroundStyle(LumaTheme.inkSecondary)
              }
            }
          }

          HStack(spacing: 12) {
            if demos {
              Button {
                choose(true)
              } label: {
                Label("添加文件夹", systemImage: "folder.badge.plus")
              }
              .buttonStyle(CapsuleAction(primary: true))

              Button {
                choose(false)
              } label: {
                Label("打开视频", systemImage: "play.fill")
              }
              .buttonStyle(CapsuleAction())

            } else {
              Button {
                play(m)
              } label: {
                Label(m.ongoing ? "继续播放" : "播放", systemImage: "play.fill")
              }
              .buttonStyle(CapsuleAction(primary: true))

              if m.series {
                Button {
                  open(m)
                } label: {
                  Label("选集", systemImage: "rectangle.stack")
                }
                .buttonStyle(CapsuleAction())
              }

              Button {
                withAnimation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion)) {
                  shelf.edit(m) { $0.favorite.toggle() }
                }
              } label: {
                Image(systemName: m.favorite ? "heart.fill" : "heart")
                  .font(.system(size: 16, weight: .semibold))
              }
              .buttonStyle(GlassCircleAction(size: 44, active: m.favorite))
              .help(m.favorite ? "取消收藏" : "加入收藏")
              .accessibilityLabel(m.favorite ? "取消收藏" : "加入收藏")
            }
          }
          .padding(.top, 6)
        }
        .id(demos ? "demo-copy" : m.id)
        .transition(.opacity)

        Spacer(minLength: 16)

        if count > 1 {
          HStack(spacing: 0) {
            pageArrow("chevron.left", "上一个") { turn((activeIdx - 1 + count) % count) }
            ForEach(0..<count, id: \.self) { i in
              let selected = i == activeIdx
              Button {
                turn(i)
              } label: {
                Capsule()
                  .fill(selected ? Color.white : Color.white.opacity(0.35))
                  .frame(width: selected ? 24 : 7, height: 6)
                  .frame(width: selected ? 32 : 15, height: 30)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityLabel("第 \(i + 1) 张，共 \(count) 张")
              .accessibilityAddTraits(selected ? .isSelected : [])
            }
            pageArrow("chevron.right", "下一个") { turn((activeIdx + 1) % count) }
          }
          .background {
            Capsule()
              .fill(.ultraThinMaterial)
              .overlay { Capsule().fill(Color.black.opacity(0.34)) }
              .overlay { Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75) }
          }
          .animation(
            LumaMotion.adaptive(LumaMotion.pill, reduceMotion: reduceMotion), value: activeIdx)
        }
      }
      .padding(.horizontal, margin)
      .padding(.bottom, 34)
    }
    .frame(height: height)
    .clipped()
    .onHover { heroHover = $0 }
    .onReceive(activity) { _ in live = Gallery.isLive }
    .accessibilityElement(children: .contain)
  }

  private func pageArrow(_ symbol: String, _ label: String, _ action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 11, weight: .bold))
        .foregroundStyle(LumaTheme.inkSecondary)
        .frame(width: 30, height: 30)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(label)
    .accessibilityLabel(label)
  }

  private func row(
    _ name: String, _ items: [LibraryEntry], _ w: CGFloat, _ margin: CGFloat,
    all: (() -> Void)? = nil
  ) -> some View {
    ShelfRow(name: name, count: items.count, step: w + 18, artHeight: w * 9 / 16, margin: margin,
             all: all) {
      ForEach(items) { m in
        Tile(shelf: shelf, entry: m, missingCount: shelf.missingCount(in: m)) { openEntry(m) }
          .equatable()
          .frame(width: w)
      }
    }
  }

  private func showLibrary(_ change: (inout LibraryBrowser) -> Void) {
    withAnimation(LumaMotion.adaptive(LumaMotion.pill, reduceMotion: reduceMotion)) {
      shelf.browser.show(.library)
      change(&shelf.browser)
    }
  }

  var body: some View {
    GeometryReader { g in
      let margin = LumaTheme.margin(g.size.width)
      ZStack(alignment: .top) {
        ScrollView {
          VStack(spacing: 0) {
            if tab == .home {
              let h = highlights
              if !h.isEmpty {
                let heroHeight = max(320, min(g.size.height * 0.55, g.size.width * 0.44))
                hero(h[scene % h.count], h.count, heroHeight, margin)
                  // Decode the other slides early so each crossfade has its picture.
                  .task(id: h.map(\.artURL)) {
                    for url in h.compactMap(\.artURL) { _ = await ArtStore.shared.load(url, 1200) }
                  }
              }
              VStack(spacing: 0) {
                if demos {
                  row("体验短片", LibraryEntry.collect(Movie.demos),
                      max(210, (g.size.width - margin * 2 - 36) / 3), margin)
                } else {
                  let w = max(226, (g.size.width - margin * 2 - 54) / 4)
                  let recent = LibraryEntry.collect(shelf.recent, byFile: true)
                  if recent.count > 1 {
                    row("继续观看", recent, w, margin) {
                      showLibrary {
                        $0.byFile = true
                        $0.status = .watching
                      }
                    }
                  }
                  let entries = shelf.entries()
                  row("最近添加", Array(entries.prefix(16)), w, margin) { showLibrary { _ in } }
                }
              }
              .padding(.top, 8)
              .padding(.bottom, 24)
            } else {
              VStack(spacing: 0) {
                LibraryView(shelf: shelf, browser: $shelf.browser, width: g.size.width,
                            open: openEntry) { choose(true) }
              }
              .padding(.top, LumaTheme.navHeight)
            }
          }
        }
        .id(tab)
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self) {
          $0.contentOffset.y
        } action: { _, y in
          offset.y = y
        }
        .onScrollGeometryChange(for: Bool.self) { geo in
          geo.contentOffset.y > 24
        } action: { _, isScrolled in
          if scrolled != isScrolled { scrolled = isScrolled }
        }
        .onChange(of: shelf.searchRequest) { position.scrollTo(edge: .top) }
        .onChange(of: shelf.browser.query) {
          if offset.y > 0 { position.scrollTo(edge: .top) }
        }
        .onChange(of: shelf.report?.id) { _, id in
          if id != nil { position.scrollTo(edge: .top) }
        }
        .onChange(of: tab) { position = ScrollPosition(edge: .top) }
        .onAppear {
          if let y = shelf.returnOffset, y > 0 { position.scrollTo(y: y) }
          shelf.returnOffset = nil
        }
        .onDisappear { shelf.returnOffset = offset.y }
        .onReceive(heroTicker) { _ in
          guard tab == .home, live, !heroHover, !reduceMotion, Date().timeIntervalSince(turned) > 8,
            highlights.count > 1, shelf.selection == nil
          else {
            return
          }
          withAnimation(LumaMotion.adaptive(LumaMotion.hero, reduceMotion: reduceMotion)) {
            scene = (scene + 1) % highlights.count
          }
        }

        nav(g.size.width)
      }
    }
    .modifier(UndoBar(shelf: shelf))
    .background(LumaTheme.canvas)
    .sheet(item: $shelf.selection) { m in
      SeriesView(shelf: shelf, show: m, play: play).focusEffectDisabled()
    }
    .sheet(isPresented: $shelf.managingFolders) { LibraryFolders(shelf: shelf).focusEffectDisabled() }
  }
}
