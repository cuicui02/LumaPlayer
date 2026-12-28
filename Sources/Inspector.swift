import SwiftUI

struct Inspector: View {
  @ObservedObject var p: Playback
  let movie: Movie
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private let pageTitles = ["画面", "增强", "画幅", "声音", "信息"]

  func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(LumaTheme.inkSecondary)
      content()
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background {
      RoundedRectangle(cornerRadius: 13, style: .continuous)
        .fill(LumaTheme.surface)
        .overlay {
          RoundedRectangle(cornerRadius: 13, style: .continuous)
            .strokeBorder(Color.white.opacity(0.075), lineWidth: 0.75)
        }
    }
  }

  func slider(
    _ label: String, _ value: Double, _ range: ClosedRange<Double>, _ step: Double = 1,
    suffix: String = "", reset: Double = 0, _ apply: @escaping (Double) -> Void
  ) -> some View {
    let modified = abs(value - reset) > 0.001
    return HStack(spacing: 10) {
      Text(label)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(LumaTheme.inkPrimary.opacity(0.88))
        .frame(width: 56, alignment: .leading)

      CinemaSlider(
        value: value,
        range: range,
        step: step,
        resetValue: reset,
        onChange: apply
      )
      .accessibilityLabel(label)

      Button {
        apply(reset)
      } label: {
        Text(String(format: step >= 1 ? "%.0f" : "%.2f", value) + suffix)
          .font(.system(size: 12, weight: modified ? .semibold : .medium).monospacedDigit())
          .frame(width: 50, alignment: .trailing)
          .foregroundStyle(modified ? LumaTheme.crimsonBright : LumaTheme.inkMuted)
      }
      .buttonStyle(.plain)
      .help("点击恢复默认值")
    }
    .frame(height: 24)
  }

  func color(_ label: String, _ key: WritableKeyPath<Look, Int>) -> some View {
    slider(label, Double(p.look[keyPath: key]), -100...100) { v in
      p.adjust { $0[keyPath: key] = Int(v) }
    }
  }

  func menu<T: Hashable>(
    _ title: String, _ value: T, _ entries: [T], _ name: @escaping (T) -> String,
    _ set: @escaping (T) -> Void
  ) -> some View {
    HStack {
      Text(title)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(LumaTheme.inkPrimary.opacity(0.88))
        .fixedSize()
      Spacer()
      Menu {
        Picker(title, selection: Binding(get: { value }, set: set)) {
          ForEach(entries, id: \.self) { v in Text(name(v)).tag(v) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
      } label: {
        // One run of text. A menu label otherwise moves its symbol to the front.
        (Text(name(value) + "  ").font(.system(size: 13, weight: .medium))
          + Text(Image(systemName: "chevron.down")).font(.system(size: 9, weight: .bold)))
      }
      .modifier(CinemaMenuSurface())
      .accessibilityLabel(title)
      .accessibilityValue(name(value))
    }
  }

  func toggle(_ title: String, _ value: Bool, _ change: @escaping (Bool) -> Void) -> some View {
    Toggle(isOn: Binding(get: { value }, set: change)) {
      Text(title)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(LumaTheme.inkPrimary.opacity(0.90))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .toggleStyle(CinemaSwitchStyle())
  }

  func resetLink(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Image(systemName: "arrow.counterclockwise")
          .font(.system(size: 11, weight: .semibold))
        Text(title)
          .font(.system(size: 12, weight: .medium))
      }
      .foregroundStyle(LumaTheme.inkSecondary)
      .padding(.top, 2)
    }
    .buttonStyle(.plain)
  }

  var status: String {
    if !p.loaded { return "等待视频加载" }
    if p.display.error { return "HDR 输出配置失败，已请求 SDR" }
    if !p.display.isHDR { return "普通片源保持 SDR 显示" }
    if !p.hdr { return "已关闭 HDR 输出" }
    if !p.display.eligible { return "当前屏幕未提供 HDR 支持" }
    return p.display.transfer == "hlg" ? "HLG 片源以 PQ 输出" : "已开启 macOS 扩展动态范围"
  }

  var display: some View {
    section("显示与解码") {
      HStack(spacing: 8) {
        CinemaBadge(text: p.display.format)
        Image(systemName: "arrow.right")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(LumaTheme.inkMuted)
        CinemaBadge(text: p.display.output, gold: p.display.enabled)
        Spacer(minLength: 0)
      }

      toggle("HDR 自动输出", p.hdr, p.setHDR)
      Text(status)
        .font(.system(size: 12))
        .foregroundStyle(LumaTheme.inkMuted)
        .padding(.top, -6)

      Divider().overlay(LumaTheme.hairline)

      toggle("硬件解码", p.hardware, p.setHardware).disabled(!p.loaded)
      Text("当前使用  " + (p.stats.first { $0[0] == "解码" }?.last ?? "检测中"))
        .font(.system(size: 12))
        .foregroundStyle(LumaTheme.inkMuted)
        .padding(.top, -6)
    }
  }

  var colors: some View {
    section(p.display.enabled ? "HDR 调色" : "SDR 调色") {
      VStack(spacing: 9) {
        color("亮度", \.brightness)
        color("对比度", \.contrast)
        color("饱和度", \.saturation)
        color("色调", \.hue)
        color("伽马", \.gamma)
      }

      VStack(alignment: .leading, spacing: 6) {
        Text("色温")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(LumaTheme.inkSecondary)
        CinemaSegmentedPill(
          options: Temp.allCases,
          selection: Binding(get: { p.look.temp }, set: { t in p.adjust { $0.temp = t } }),
          label: \.rawValue,
          compact: true
        )
      }
      .padding(.top, 2)

      resetLink("重置调色") {
        p.adjust { l in
          let d = l.detail
          l = Look()
          l.detail = d
        }
      }
    }
  }

  var profiles: some View {
    section("画质预设") {
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 3), spacing: 7) {
        ForEach(Quality.allCases, id: \.self) { q in
          let on = p.look.detail == q.filter
          Button {
            withAnimation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion)) {
              p.apply(q)
            }
          } label: {
            Text(q.rawValue)
              .font(.system(size: 13, weight: on ? .semibold : .medium))
              .foregroundStyle(on ? LumaTheme.canvas : LumaTheme.inkPrimary.opacity(0.88))
              .frame(maxWidth: .infinity, minHeight: 31)
              .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                  .fill(on ? Color.white : Color.white.opacity(0.065))
                  .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                      .strokeBorder(
                        on ? Color.white : Color.white.opacity(0.09),
                        lineWidth: 0.75
                      )
                  }
              }
          }
          .buttonStyle(.plain)
        }
      }
      Text(detailHint)
        .font(.system(size: 12))
        .foregroundStyle(LumaTheme.inkMuted)
        .lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  var detailHint: String {
    guard let q = Quality.allCases.first(where: { $0.filter == p.look.detail }) else {
      return "自定义参数，点击数值可恢复单项默认值。"
    }
    switch q {
    case .original: return "标准缩放，不额外锐化，保留手动调色。"
    case .fine: return "高质量放大和局部细节增强，适合将高清片源放大到高分屏。"
    case .cinema: return "细致放大，轻度减少暗部和天空中的色带。"
    case .anime: return "保护线条边缘，轻度锐化。"
    case .soft: return "两次去色带，适度增强局部细节。"
    case .power: return "简化缩放并关闭细节增强，降低渲染负担。"
    }
  }

  var detail: some View {
    let d = p.look.detail
    return section("缩放与清晰度") {
      menu("放大", d.scale, Scaling.allCases, { $0.title }) { v in p.adjust { $0.detail.scale = v } }
      menu("缩小", d.down, [nil, .mitchell, .spline, .lanczos, .light], { $0?.title ?? "Hermite" }) {
        v in p.adjust { $0.detail.down = v }
      }
      menu("色度", d.chroma, [nil, .spline, .lanczos, .mitchell, .light], { $0?.title ?? "自动" }) {
        v in p.adjust { $0.detail.chroma = v }
      }
      slider("抗振铃", d.ring, 0...1, 0.05) { v in p.adjust { $0.detail.ring = v } }

      Divider().overlay(LumaTheme.hairline)

      toggle("自适应细节增强", d.adaptive) { v in
        p.adjust {
          $0.detail.adaptive = v
          if v { $0.detail.sharp = 0 }
        }
      }
      slider("锐化", d.sharp, 0...0.8, 0.02) { v in
        p.adjust {
          $0.detail.sharp = v
          if v > 0 { $0.detail.adaptive = false }
        }
      }
      slider("去色带", Double(d.band), 0...64) { v in p.adjust { $0.detail.band = Int(v) } }
      if d.band > 0 {
        slider("处理次数", Double(d.passes), 1...3, reset: 1) { v in
          p.adjust { $0.detail.passes = Int(v) }
        }
      }
    }
  }

  var composition: some View {
    section("画幅与构图") {
      menu("宽高比", p.geometry.aspect, Geometry.ratios, { $0 }) { v in p.transform { $0.aspect = v } }
      menu("居中裁剪", p.geometry.crop, ["无"] + Array(Geometry.ratios.dropFirst()), { $0 }) { v in
        p.transform { $0.crop = v }
      }
      menu("旋转", p.geometry.rotate, [0, 90, 180, 270], { "\($0)°" }) { v in
        p.transform { $0.rotate = v }
      }
      toggle("填满窗口", p.geometry.fill) { v in p.transform { $0.fill = v } }
      slider("缩放", p.geometry.zoom, 0.5...2, 0.05, suffix: "×", reset: 1) { v in
        p.transform { $0.zoom = v }
      }
      resetLink("恢复画幅") { p.transform { $0 = Geometry() } }
    }
  }

  var audio: some View {
    section("声音与均衡") {
      slider("音频延迟", p.sound.delay, -3...3, 0.05, suffix: "s") { v in p.mix { $0.delay = v } }
      Text("正值让声音晚一点播放。")
        .font(.system(size: 12))
        .foregroundStyle(LumaTheme.inkMuted)
        .padding(.top, -4)
      Divider().overlay(LumaTheme.hairline)
      slider("低频", Double(p.sound.bass), -10...10, suffix: " dB") { v in
        p.mix { $0.bass = Int(v) }
      }
      slider("人声", Double(p.sound.voice), -10...10, suffix: " dB") { v in
        p.mix { $0.voice = Int(v) }
      }
      slider("高频", Double(p.sound.treble), -10...10, suffix: " dB") { v in
        p.mix { $0.treble = Int(v) }
      }
      resetLink("恢复声音") { p.mix { $0 = Sound() } }
    }
  }

  var info: some View {
    section("播放诊断") {
      VStack(spacing: 8) {
        ForEach(Array(p.stats.enumerated()), id: \.offset) { idx, row in
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(row[0])
              .font(.system(size: 12))
              .foregroundStyle(LumaTheme.inkMuted)
            Spacer()
            Text(row[1].isEmpty ? "—" : row[1])
              .font(.system(size: 12, weight: .medium).monospacedDigit())
              .foregroundStyle(
                row[0] == "输出" && p.display.enabled ? LumaTheme.hdrGold : LumaTheme.inkPrimary
              )
              .multilineTextAlignment(.trailing)
          }
          if idx < p.stats.count - 1 {
            Rectangle().fill(Color.white.opacity(0.05)).frame(height: 0.75)
          }
        }
      }
      Divider().overlay(LumaTheme.hairline)
      Text(movie.url.lastPathComponent)
        .font(.system(size: 12))
        .foregroundStyle(LumaTheme.inkMuted)
        .textSelection(.enabled)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Text("画面与声音")
          .font(.system(size: 15, weight: .bold))
          .foregroundStyle(LumaTheme.inkPrimary)
        if p.display.enabled {
          CinemaBadge(text: "HDR", gold: true)
        }
        Spacer()
        Button {
          withAnimation(LumaMotion.adaptive(LumaMotion.panel, reduceMotion: reduceMotion)) {
            p.panel = false
          }
          p.reveal()
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 12, weight: .bold))
        }
        .buttonStyle(GlassCircleAction(size: 28))
        .help("收起")
        .accessibilityLabel("收起")
      }
      .padding(.horizontal, 16)
      .padding(.top, 22)
      .padding(.bottom, 12)

      CinemaSegmentedPill(
        options: Array(pageTitles.indices),
        selection: $p.page,
        label: { pageTitles[$0] },
        compact: true
      )
      .padding(.horizontal, 14)
      .padding(.bottom, 12)

      ScrollView {
        VStack(spacing: 12) {
          switch p.page {
          case 0:
            display
            colors
          case 1:
            profiles
            detail
          case 2:
            composition
          case 3:
            audio
          default:
            info
          }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 16)
      }
      .id(p.page)

      if p.page < 2 {
        Rectangle().fill(LumaTheme.hairline).frame(height: 0.75)
        HStack(spacing: 10) {
          Button {
            withAnimation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion)) {
              p.compare()
            }
          } label: {
            Label(
              p.comparing ? "返回调整后" : "对比原画",
              systemImage: "circle.lefthalf.filled"
            )
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(p.comparing ? LumaTheme.canvas : LumaTheme.inkPrimary)
            .padding(.horizontal, 13)
            .frame(height: 32)
            .background {
              Capsule()
                .fill(p.comparing ? LumaTheme.hdrGold : Color.white.opacity(0.11))
                .overlay {
                  Capsule().strokeBorder(
                    p.comparing ? LumaTheme.hdrGold : Color.white.opacity(0.14),
                    lineWidth: 0.75
                  )
                }
            }
          }
          .buttonStyle(.plain)

          Spacer()

          Button {
            p.adjust { $0 = Look() }
          } label: {
            Text("全部还原")
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(LumaTheme.inkSecondary)
              .padding(.horizontal, 11)
              .frame(height: 32)
              .background(Color.white.opacity(0.06), in: Capsule())
          }
          .buttonStyle(.plain)
          .help("还原此输出模式的调色和增强参数")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
      }
    }
    .font(.system(size: 13))
    .background(LumaTheme.dockSurface)
  }
}
