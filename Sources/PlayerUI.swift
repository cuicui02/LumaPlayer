import SwiftUI

struct Picture: NSViewRepresentable {
  let view: FilmView
  func makeNSView(context: Context) -> FilmView { view }
  func updateNSView(_ nsView: FilmView, context: Context) {}
}

struct PlayTime: View {
  @ObservedObject var clock: PlayClock

  var body: some View {
    HStack(spacing: 4) {
      Text(stamp(clock.elapsed))
        .foregroundStyle(LumaTheme.inkPrimary)
      Text("/")
        .foregroundStyle(LumaTheme.inkMuted)
      Text(stamp(clock.duration))
        .foregroundStyle(LumaTheme.inkSecondary)
    }
    .font(.system(size: 12, weight: .medium).monospacedDigit())
  }
}

private struct MiniPlayTime: View {
  @ObservedObject var clock: PlayClock

  var body: some View {
    Text(stamp(clock.elapsed))
      .font(.system(size: 11.5, weight: .medium).monospacedDigit())
      .foregroundStyle(LumaTheme.inkSecondary)
  }
}

struct Timeline: View {
  @ObservedObject var p: Playback
  @ObservedObject var clock: PlayClock
  @State private var hover: CGFloat?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var active: Bool { hover != nil || p.dragging }

  var body: some View {
    GeometryReader { g in
      let width = max(1, g.size.width)
      let ratio = min(1, max(0, p.elapsed / max(0.1, p.duration)))
      let x = ratio * width
      let trackHeight: CGFloat = active ? 5.5 : 3.5
      let thumbSize: CGFloat = p.dragging ? 14 : (hover != nil ? 12.5 : 9)

      ZStack(alignment: .leading) {
        Capsule()
          .fill(Color.white.opacity(0.20))
          .frame(height: trackHeight)

        if let hoverX = hover {
          let clamped = min(width, max(0, hoverX))
          Capsule()
            .fill(Color.white.opacity(0.18))
            .frame(width: clamped, height: trackHeight)
        }

        Capsule()
          .fill(
            LinearGradient(
              colors: [LumaTheme.crimson, LumaTheme.crimsonBright],
              startPoint: .leading,
              endPoint: .trailing
            )
          )
          .frame(width: x, height: trackHeight)

        Circle()
          .fill(Color.white)
          .frame(width: thumbSize, height: thumbSize)
          .shadow(color: Color.black.opacity(0.55), radius: 4, y: 1)
          .offset(x: min(max(0, x - thumbSize / 2), width - thumbSize))
      }
      .frame(width: width, height: g.size.height)
      .contentShape(Rectangle())
      .animation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion), value: active)
      .onContinuousHover { phase in
        if case .active(let pt) = phase { hover = pt.x } else { hover = nil }
      }
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { d in
            p.dragging = true
            p.elapsed = p.duration * max(0, min(1, d.location.x / width))
          }
          .onEnded { d in
            p.dragging = false
            p.seek(p.duration * d.location.x / width)
            p.reveal()
          }
      )
      .overlay(alignment: .top) {
        if let mark = p.dragging ? x : hover {
          let clampedX = max(48, min(width - 48, mark))
          Text(stamp(max(0, min(1, mark / width)) * p.duration))
            .lineLimit(1)
            .fixedSize()
            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(LumaTheme.inkPrimary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background {
              Capsule()
                .fill(LumaTheme.surface.opacity(0.95))
                .overlay { Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75) }
                .shadow(color: .black.opacity(0.5), radius: 8, y: 3)
            }
            .offset(x: clampedX - width / 2, y: -27)
            .allowsHitTesting(false)
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
        }
      }
    }
    .frame(height: 20)
    .accessibilityElement()
    .accessibilityLabel("播放进度")
    .accessibilityValue(stamp(p.elapsed) + "，共 " + stamp(p.duration))
    .accessibilityAdjustableAction { p.seek(p.elapsed + ($0 == .increment ? 10 : -10)) }
  }
}

// Appears only when opening takes long enough to notice, such as from a network drive.
private struct OpeningIndicator: View {
  @State private var shown = false

  var body: some View {
    ProgressView()
      .controlSize(.large)
      .opacity(shown ? 1 : 0)
      .accessibilityLabel("正在打开")
      .task {
        try? await Task.sleep(for: .seconds(0.6))
        if !Task.isCancelled { withAnimation(.easeOut(duration: 0.2)) { shown = true } }
      }
  }
}

private struct ToastView: View {
  let toast: Toast

  var body: some View {
    HStack(spacing: 9) {
      if let symbol = toast.symbol {
        Image(systemName: symbol)
          .font(.system(size: 13.5, weight: .semibold))
          .frame(width: 18)
          .contentTransition(.symbolEffect(.replace))
      }
      if let level = toast.level {
        Capsule()
          .fill(Color.white.opacity(0.22))
          .frame(width: 84, height: 4)
          .overlay(alignment: .leading) {
            Capsule()
              .fill(Color.white)
              .frame(width: 84 * min(1, max(0, level)), height: 4)
          }
      }
      Text(toast.text)
        .font(.system(size: 14, weight: .semibold).monospacedDigit())
        .contentTransition(.numericText())
    }
    .foregroundStyle(LumaTheme.inkPrimary)
    .padding(.horizontal, 16)
    .padding(.vertical, 9)
    .background {
      Capsule()
        .fill(.ultraThinMaterial)
        .overlay { Capsule().fill(Color.black.opacity(0.56)) }
        .shadow(color: .black.opacity(0.45), radius: 14, y: 5)
    }
    .accessibilityElement(children: .combine)
  }
}

private struct CinemaVolumeSlider: View {
  let volume: Double
  let onChange: (Double) -> Void
  @State private var hover = false
  @State private var dragging = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    GeometryReader { g in
      let width = max(1, g.size.width)
      let frac = min(1, max(0, volume / 100.0))
      let trackHeight: CGFloat = (hover || dragging) ? 4.5 : 3
      let thumbSize: CGFloat = (hover || dragging) ? 11 : 8.5
      let pos = CGFloat(frac) * width

      ZStack(alignment: .leading) {
        Capsule()
          .fill(Color.white.opacity(0.22))
          .frame(height: trackHeight)
        Capsule()
          .fill(Color.white.opacity(0.92))
          .frame(width: pos, height: trackHeight)
        Circle()
          .fill(Color.white)
          .frame(width: thumbSize, height: thumbSize)
          .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
          .offset(x: min(max(0, pos - thumbSize / 2), width - thumbSize))
      }
      .frame(width: width, height: g.size.height)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { d in
            dragging = true
            onChange(Double(min(1, max(0, d.location.x / width))) * 100.0)
          }
          .onEnded { _ in dragging = false }
      )
      .onHover { hover = $0 }
      .animation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion), value: hover)
      .animation(
        LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion), value: dragging)
    }
    .frame(width: 74, height: 18)
    .accessibilityElement()
    .accessibilityLabel("音量")
    .accessibilityValue("\(Int(volume))%")
    .accessibilityAdjustableAction { onChange(volume + ($0 == .increment ? 5 : -5)) }
  }
}

private struct PopoverOptionRow: View {
  let title: String
  var subtitle: String? = nil
  let active: Bool
  let action: () -> Void
  @State private var hover = false

  static func height(_ subtitle: String?) -> CGFloat { subtitle == nil ? 30 : 44 }

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          Text(title)
            .font(.system(size: 13, weight: active ? .semibold : .regular))
            .foregroundStyle(active ? LumaTheme.inkPrimary : LumaTheme.inkPrimary.opacity(0.86))
            .lineLimit(1)
          if let subtitle, !subtitle.isEmpty {
            Text(subtitle)
              .font(.system(size: 11))
              .foregroundStyle(LumaTheme.inkMuted)
              .lineLimit(1)
          }
        }
        Spacer(minLength: 8)
        if active {
          Image(systemName: "checkmark")
            .font(.system(size: 11.5, weight: .bold))
            .foregroundStyle(LumaTheme.crimsonBright)
        }
      }
      .padding(.horizontal, 10)
      .frame(height: Self.height(subtitle))
      .background {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(
            Color.white.opacity(active ? 0.10 : (hover ? 0.07 : 0))
          )
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .animation(.easeOut(duration: 0.12), value: hover)
    .accessibilityAddTraits(active ? .isSelected : [])
  }
}

extension View {
  // Reaches past the content so the popover's arrow has the same color.
  fileprivate func popoverSurface() -> some View { background(LumaTheme.surface.padding(-80)) }
}

private struct CastPicker: View {
  @ObservedObject var p: Playback
  @State private var scan: CastProcess?
  @State private var devices: [CastDevice] = []
  @State private var error: String?

  private func refresh() {
    scan?.close()
    devices = []
    error = nil
    let search = CastProcess(discovery: true)
    scan = search
    do {
      try search.start { source, event in
        guard scan === source else { return }
        devices = event.devices ?? []
        error = event.error
        source.close()
        scan = nil
      }
    } catch {
      scan = nil
      self.error = "无法启动投屏服务，请重新打开 Luma。"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        Image(systemName: "tv").foregroundStyle(LumaTheme.crimsonBright)
        Text("原画投屏").font(.system(size: 14, weight: .semibold))
        Spacer()
        Button(action: refresh) {
          Label("重新搜索", systemImage: "arrow.clockwise").font(.system(size: 12))
        }
        .buttonStyle(.plain)
        .disabled(scan != nil)
      }
      Divider().overlay(LumaTheme.hairline)
      if scan != nil {
        HStack(spacing: 9) {
          ProgressView().controlSize(.small)
          Text("正在查找附近的 DLNA 设备…")
        }
        .frame(maxWidth: .infinity, minHeight: 64)
      } else if devices.isEmpty {
        Text(error ?? "未找到设备。请确认电视与 Mac 在同一局域网，电视已开启 DLNA，并允许 Luma 访问本地网络。")
          .lineSpacing(4)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        ScrollView {
          VStack(spacing: 2) {
            ForEach(devices) { device in
              PopoverOptionRow(title: device.name, subtitle: device.address, active: false) {
                p.startCast(device)
              }
            }
          }
        }
        .frame(height: min(230, CGFloat(devices.count) * 46))
      }
      Text("仅投送当前影片。画质、音轨和字幕取决于电视的解码能力。")
        .font(.system(size: 11.5))
        .foregroundStyle(LumaTheme.inkMuted)
        .fixedSize(horizontal: false, vertical: true)
    }
    .font(.system(size: 13))
    .foregroundStyle(LumaTheme.inkPrimary)
    .padding(16)
    .frame(width: 304)
    .popoverSurface()
    .onAppear(perform: refresh)
    .onDisappear { scan?.close(); scan = nil }
  }
}

struct Cinema: View {
  @ObservedObject var p: Playback
  @ObservedObject var shelf: Shelf
  let m: Movie
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func icon(
    _ name: String, _ help: String, key: String? = nil, size: CGFloat = 15.5,
    active: Bool = false, tint: Color? = nil, _ call: @escaping () -> Void
  ) -> some View {
    Button(action: call) {
      Image(systemName: name)
        .font(.system(size: size, weight: .medium))
        .foregroundStyle(tint ?? (active ? LumaTheme.crimsonBright : LumaTheme.inkPrimary))
        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
        .animation(LumaMotion.snappy, value: name)
    }
    .buttonStyle(TransportButtonStyle(isActive: active))
    .help(key.map { help + "（" + $0 + "）" } ?? help)
    .accessibilityLabel(help)
  }

  func pop(_ id: String) -> Binding<Bool> {
    Binding(
      get: { p.popup == id },
      set: { v in
        p.popup = v ? id : nil
        p.hideAt = Date().addingTimeInterval(1.5)
      }
    )
  }

  var speedPanel: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("播放速度")
        .font(.system(size: 13.5, weight: .semibold))
        .foregroundStyle(LumaTheme.inkPrimary)
        .padding(.horizontal, 6)
        .padding(.bottom, 4)

      ForEach([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3], id: \.self) { v in
        PopoverOptionRow(title: String(format: "%g×", v), active: p.speed == v) { p.rate(v) }
      }

      if m.demo == nil {
        Divider().overlay(LumaTheme.hairline).padding(.vertical, 4)
        Toggle(
          "记住此文件夹的倍速",
          isOn: Binding(
            get: { shelf.data.rates[m.folder] != nil },
            set: { value in
              shelf.data.rates[m.folder] = value ? p.speed : nil
              shelf.save()
            }
          )
        )
        .toggleStyle(CinemaSwitchStyle())
        .font(.system(size: 12.5))
        .padding(.horizontal, 6)
      }
    }
    .padding(14)
    .frame(width: 214)
    .popoverSurface()
  }

  func flag(_ label: String, _ key: WritableKeyPath<Catalog, Bool>) -> some View {
    Toggle(
      isOn: Binding(
        get: { shelf.data[keyPath: key] },
        set: { v in
          shelf.data[keyPath: key] = v
          shelf.save()
        }
      )
    ) {
      Text(label)
        .font(.system(size: 13))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  var settings: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("播放偏好")
        .font(.system(size: 13.5, weight: .semibold))
        .foregroundStyle(LumaTheme.inkPrimary)

      VStack(spacing: 8) {
        flag("续播回看 3 秒", \.rewind)
        flag("连播下一集", \.autoplay)
        flag("跳过标记的片头", \.intro)
        flag("跳过标记的片尾", \.outro)
      }

      if p.lastSkip != nil {
        Button {
          p.undo()
        } label: {
          Label("撤回上次自动跳过", systemImage: "arrow.uturn.backward")
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(LumaTheme.crimsonBright)
        }
        .buttonStyle(.plain)
      }

      Divider().overlay(LumaTheme.hairline)

      Text(m.url.lastPathComponent)
        .font(.system(size: 11.5))
        .foregroundStyle(LumaTheme.inkMuted)
        .lineLimit(3)
        .textSelection(.enabled)
    }
    .toggleStyle(CinemaSwitchStyle())
    .padding(16)
    .frame(width: 262)
    .popoverSurface()
  }

  private var tracksHeight: CGFloat {
    let rows = max(1, p.audio.count) + p.subs.count + 1
    return min(340, CGFloat(rows) * 35 + 101)
  }

  var tracks: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 5) {
        Text("音轨")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(LumaTheme.inkSecondary)
          .padding(.horizontal, 8)
          .padding(.bottom, 2)

        if p.audio.isEmpty {
          Text("无可用音轨")
            .font(.system(size: 12.5))
            .foregroundStyle(LumaTheme.inkMuted)
            .padding(.horizontal, 8)
        }
        ForEach(p.audio) { a in
          PopoverOptionRow(title: a.name, active: p.aid == a.id) {
            if p.set("aid", a.id) { p.aid = a.id }
          }
        }

        Divider().overlay(LumaTheme.hairline).padding(.vertical, 6)

        Text("字幕")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(LumaTheme.inkSecondary)
          .padding(.horizontal, 8)
          .padding(.bottom, 2)

        PopoverOptionRow(title: "关闭字幕", active: p.sid == "no" || p.subs.isEmpty) {
          if p.set("sid", "no") { p.sid = "no" }
        }
        ForEach(p.subs) { s in
          PopoverOptionRow(title: s.name, active: p.sid == s.id) {
            if p.set("sid", s.id) { p.sid = s.id }
          }
        }
      }
      .padding(14)
    }
    .frame(width: 286, height: tracksHeight)
    .popoverSurface()
  }

  var episodes: some View {
    let list = shelf.episodes(m)
    func status(_ e: Movie) -> String? {
      if e.id == m.id { return "正在播放" }
      return e.watched ? "已看完" : (e.ongoing ? "观看至 " + stamp(e.progress) : nil)
    }
    let height = list.reduce(60) { $0 + PopoverOptionRow.height(status($1)) + 4 }
    return ScrollViewReader { reader in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 4) {
          Text(m.title)
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(LumaTheme.inkPrimary)
            .lineLimit(1)
            .frame(height: 24)
            .padding(.horizontal, 10)

          ForEach(list) { e in
            PopoverOptionRow(title: e.number, subtitle: status(e), active: m.id == e.id) {
              p.popup = nil
              if e.id != m.id { p.start(e) }
            }
          }
        }
        .padding(14)
      }
      .onAppear { reader.scrollTo(m.id, anchor: .center) }
    }
    .frame(width: 256, height: min(340, height))
    .popoverSurface()
  }

  // Separates volume and speed, content, and window controls.
  private func gap(_ w: CGFloat) -> some View {
    Color.clear.frame(width: w > 920 ? 10 : 3, height: 1)
  }

  func bar(_ w: CGFloat) -> some View {
    VStack(spacing: 1) {
      Timeline(p: p, clock: p.clock)
        .allowsHitTesting(p.cast == nil || p.castReady)

      HStack(spacing: w > 920 ? 8 : 5) {
        icon("chevron.left", "返回片库", key: "⌘L", size: 15, p.back)

        icon(
          p.paused ? "play.fill" : "pause.fill",
          p.paused ? "播放" : "暂停",
          key: "空格",
          size: 17.5,
          p.toggle
        )
        .disabled(p.cast != nil && !p.castReady)

        if w > 955 && (p.cast == nil || p.castReady) {
          icon("gobackward.10", "后退 10 秒", size: 15) { p.seek(p.elapsed - 10) }
          icon("goforward.10", "前进 10 秒", size: 15) { p.seek(p.elapsed + 10) }
        }

        if let next = p.next, p.cast == nil {
          icon("forward.end.fill", "下一集", size: 14.5) { p.start(next) }
        }

        PlayTime(clock: p.clock)
          .padding(.leading, 6)

        Spacer(minLength: 8)

        if w > 840 {
          HStack(spacing: 8) {
            Text(m.label)
              .lineLimit(1)
              .help(m.label)
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(LumaTheme.inkSecondary)
            if p.display.enabled && p.cast == nil {
              CinemaBadge(text: "HDR", gold: true)
            }
          }
          Spacer(minLength: 8)
        }

        if let session = p.cast {
          Label(session.device.name, systemImage: "tv.fill")
            .lineLimit(1)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(LumaTheme.crimsonBright)
          Button(p.castReady ? "停止投屏并切回本机" : "取消连接") { p.finishCast() }
            .controlSize(.regular)
            .fixedSize()
        } else {
          localControls(w)
        }
      }
      .frame(height: 36)
    }
    .padding(.horizontal, 20)
    .padding(.top, 4)
    .padding(.bottom, 6)
    .background(barBackground)
  }

  @ViewBuilder private func localControls(_ w: CGFloat) -> some View {
    icon(
      p.volume == 0
        ? "speaker.slash.fill"
        : (p.volume < 45 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"),
      p.volume == 0 ? "恢复音量" : "静音",
      key: "M",
      size: 14.5,
      p.mute
    )

    if w >= 900 {
      CinemaVolumeSlider(volume: p.volume, onChange: p.setVolume)
        .padding(.trailing, 4)
    }

    Button {
      p.popup = "speed"
    } label: {
      Text(String(format: "%g×", p.speed))
        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
        .foregroundStyle(p.speed != 1.0 ? LumaTheme.crimsonBright : LumaTheme.inkPrimary)
        .padding(.horizontal, 7)
    }
    .buttonStyle(TransportButtonStyle(width: 40, height: 30, isActive: p.speed != 1.0))
    .popover(isPresented: pop("speed"), arrowEdge: .top) { speedPanel }
    .help("播放速度（[ 和 ] 调整，\\ 恢复）")
    .accessibilityLabel("播放速度")

    gap(w)

    icon("tv", "DLNA 原画投屏", key: "⇧⌘C", size: 15, active: p.popup == "cast") {
      p.popup = "cast"
    }
    .disabled(!p.loaded)
    .popover(isPresented: pop("cast"), arrowEdge: .top) { CastPicker(p: p) }

    if m.series {
      icon("rectangle.stack", "选集", size: 15, active: p.popup == "episodes") {
        p.popup = "episodes"
      }
      .popover(isPresented: pop("episodes"), arrowEdge: .top) { episodes }
    }

    if m.demo == nil {
      let fav = shelf.current(m).favorite
      icon(
        fav ? "heart.fill" : "heart",
        fav ? "取消收藏" : "收藏",
        size: 15,
        tint: fav ? LumaTheme.crimsonBright : LumaTheme.inkPrimary
      ) {
        shelf.edit(m) { $0.favorite.toggle() }
      }
    }

    icon("captions.bubble", "音轨与字幕", size: 15, active: p.popup == "tracks") {
      p.popup = "tracks"
    }
    .popover(isPresented: pop("tracks"), arrowEdge: .top) { tracks }

    gap(w)

    icon("slider.horizontal.3", "画面与声音设置", key: "⌘,", size: 15, active: p.panel) {
      withAnimation(LumaMotion.adaptive(LumaMotion.panel, reduceMotion: reduceMotion)) {
        p.panel.toggle()
      }
      p.diagnostics()
      p.reveal()
    }

    if !p.fullscreen {
      icon("pip.enter", "迷你置顶窗口", key: "⌘P", size: 15, p.floatWindow)
    }

    icon("gearshape", "播放和连播", size: 15, active: p.popup == "settings") {
      p.popup = "settings"
    }
    .popover(isPresented: pop("settings"), arrowEdge: .top) { settings }

    icon(
      p.fullscreen
        ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
      p.fullscreen ? "退出全屏" : "全屏", key: "F", size: 14.5
    ) {
      p.window?.toggleFullScreen(nil)
    }
  }

  private var barBackground: some View {
    LinearGradient(
      colors: [
        Color(red: 0.068, green: 0.070, blue: 0.086),
        Color(red: 0.036, green: 0.038, blue: 0.048),
      ],
      startPoint: .top,
      endPoint: .bottom
    )
    .overlay(alignment: .top) {
      Rectangle().fill(Color.white.opacity(0.11)).frame(height: 0.75)
    }
  }

  // Use existing letterboxing first. Only the window and video geometry can
  // change the viewport, never a control visibility change.
  private func topInset(_ size: CGSize) -> CGFloat {
    guard p.videoAspect > 0, !p.geometry.fill, p.geometry.zoom == 1,
      p.geometry.rotate == 0, p.geometry.crop == "无", p.geometry.aspect == "默认"
    else { return 0 }
    let width = size.width - (p.panel ? p.sideWidth : 0)
    let spare = size.height - width / p.videoAspect
    return min(p.barHeight, max(0, spare - p.barHeight))
  }

  @ViewBuilder private func transport(_ width: CGFloat) -> some View {
    if p.normalFrame != nil {
      HStack(spacing: 10) {
        icon(p.paused ? "play.fill" : "pause.fill", "播放或暂停", size: 14, p.toggle)
        Timeline(p: p, clock: p.clock)
        MiniPlayTime(clock: p.clock)
        icon("pip.exit", "返回普通窗口", size: 14, p.floatWindow)
      }
      .padding(.horizontal, 12)
      .frame(maxHeight: .infinity)
      .background {
        Color(red: 0.055, green: 0.058, blue: 0.072)
          .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 0.75)
          }
      }
    } else {
      bar(width)
    }
  }

  var body: some View {
    GeometryReader { g in
      HStack(spacing: 0) {
        Picture(view: p.video)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .clipped()
          .padding(.top, topInset(g.size))
          .overlay { if !p.loaded { OpeningIndicator() } }
          .overlay {
            if let session = p.cast {
              ZStack {
                Color.black.opacity(0.78)
                VStack(spacing: 13) {
                  if p.castReady {
                    Image(systemName: "tv.fill")
                      .font(.system(size: 36))
                      .foregroundStyle(LumaTheme.crimsonBright)
                  } else {
                    ProgressView().controlSize(.large)
                  }
                  Text((p.castReady ? (p.paused ? "已暂停 · " : "正在投屏 · ") : "正在连接 · ")
                       + session.device.name)
                    .font(.system(size: 21, weight: .semibold))
                    .lineLimit(2)
                  Text(m.label).lineLimit(1)
                  Text("DLNA 原画直投　·　音量、音轨和字幕请在电视上调整")
                    .font(.system(size: 12))
                    .foregroundStyle(LumaTheme.inkSecondary)
                }
                .padding(.horizontal, 32)
              }
            }
          }
          .overlay(alignment: .top) {
            if let toast = p.toast {
              ToastView(toast: toast)
                .padding(.top, 34)
                .transition(
                  reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
            }
          }
          .animation(
            LumaMotion.adaptive(LumaMotion.toast, reduceMotion: reduceMotion), value: p.toast)

        if p.panel {
          Inspector(p: p, movie: m)
            .frame(width: p.sideWidth)
            .overlay(alignment: .leading) {
              Rectangle().fill(LumaTheme.hairline).frame(width: 0.75)
            }
            .transition(
              reduceMotion
                ? .opacity
                : .move(edge: .trailing).combined(with: .opacity)
            )
        }
      }
      .animation(LumaMotion.adaptive(LumaMotion.panel, reduceMotion: reduceMotion), value: p.panel)
      .padding(.bottom, p.barHeight)
      .overlay(alignment: .bottom) {
        ZStack {
          if p.controls {
            transport(g.size.width)
              .frame(height: p.barHeight)
              .transition(
                reduceMotion
                  ? .opacity
                  : .opacity.combined(with: .offset(y: 6))
              )
          }
        }
        .animation(
          LumaMotion.adaptive(
            p.controls ? LumaMotion.overlayIn : LumaMotion.overlayOut,
            reduceMotion: reduceMotion
          ),
          value: p.controls
        )
      }
    }
    .background(.black)
    .onHover { inside in if !inside { p.leftWindow() } }
  }
}

struct Root: View {
  @ObservedObject var shelf: Shelf
  @ObservedObject var p: Playback
  @State private var dropping = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      Group {
        if let m = p.movie {
          Cinema(p: p, shelf: shelf, m: m)
            .transition(.opacity)
        } else {
          Gallery(shelf: shelf, p: p)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 1.03)))
        }
      }
      .animation(
        LumaMotion.adaptive(LumaMotion.curtain, reduceMotion: reduceMotion),
        value: p.movie == nil
      )

      if dropping {
        CinemaDropVeil()
          .transition(.opacity)
      }
    }
    .animation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion), value: dropping)
    .ignoresSafeArea()
    .preferredColorScheme(.dark)
    .onDrop(of: ["public.file-url"], isTargeted: $dropping) { items in
      let batch = DispatchGroup()
      var files = [URL]()
      for provider in items {
        batch.enter()
        provider.loadDataRepresentation(forTypeIdentifier: "public.file-url") { d, _ in
          DispatchQueue.main.async {
            if let d, let u = URL(dataRepresentation: d, relativeTo: nil), u.isFileURL {
              files.append(u)
            }
            batch.leave()
          }
        }
      }
      batch.notify(queue: .main) { shelf.add(files, play: p.start) }
      return true
    }
    .alert(
      "LUMA",
      isPresented: Binding(get: { shelf.message != nil }, set: { _ in shelf.message = nil })
    ) {
      Button("好") { shelf.message = nil }
    } message: {
      Text(shelf.message ?? "")
    }
  }
}
