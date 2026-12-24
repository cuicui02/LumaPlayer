import SwiftUI

let photos = NSCache<NSString, NSImage>()

enum LumaTheme {
  static let canvas = Color(red: 0.031, green: 0.033, blue: 0.041)
  static let surface = Color(red: 0.075, green: 0.078, blue: 0.094)
  static let surfaceRaised = Color(red: 0.114, green: 0.118, blue: 0.141)
  static let dockSurface = Color(red: 0.044, green: 0.046, blue: 0.056)

  static let crimson = Color(red: 0.898, green: 0.098, blue: 0.176)
  static let crimsonBright = Color(red: 1.0, green: 0.275, blue: 0.345)
  static let hdrGold = Color(red: 0.961, green: 0.725, blue: 0.259)

  static let inkPrimary = Color.white.opacity(0.96)
  static let inkSecondary = Color.white.opacity(0.66)
  static let inkMuted = Color.white.opacity(0.54)
  static let hairline = Color.white.opacity(0.09)

  static let specularStroke = LinearGradient(
    colors: [Color.white.opacity(0.22), Color.white.opacity(0.06), Color.white.opacity(0.03)],
    startPoint: .top,
    endPoint: .bottom
  )

  static let cardHoverStroke = LinearGradient(
    colors: [Color.white.opacity(0.58), Color.white.opacity(0.22), Color.white.opacity(0.10)],
    startPoint: .topLeading,
    endPoint: .bottomTrailing
  )

  static let cardRestStroke = LinearGradient(
    colors: [Color.white.opacity(0.14), Color.white.opacity(0.05)],
    startPoint: .top,
    endPoint: .bottom
  )

  static func displayBadge(for movie: Movie) -> String {
    movie.demo != nil ? "LUMA 精选" : movie.badge
  }

  static func badgeTokens(for movie: Movie) -> [String] {
    if movie.demo != nil { return ["LUMA 精选", "短片"] }
    let file = movie.url.lastPathComponent.lowercased()
    var tokens = [String]()
    if file.contains("2160") || file.contains("4k") {
      tokens.append("4K")
    } else if file.contains("1080") {
      tokens.append("1080P")
    }
    if file.contains("hdr") {
      tokens.append("HDR")
    }
    let ext = movie.url.pathExtension.uppercased()
    if !ext.isEmpty { tokens.append(ext) }
    return tokens
  }
}

enum LumaMotion {
  static let snappy = Animation.spring(response: 0.24, dampingFraction: 0.84)
  static let pill = Animation.spring(response: 0.32, dampingFraction: 0.86)
  static let card = Animation.spring(response: 0.30, dampingFraction: 0.80)
  static let toast = Animation.spring(response: 0.30, dampingFraction: 0.82)
  static let hero = Animation.timingCurve(0.16, 1.0, 0.30, 1.0, duration: 0.62)
  static let overlayIn = Animation.timingCurve(0.16, 1.0, 0.30, 1.0, duration: 0.22)
  static let overlayOut = Animation.easeIn(duration: 0.15)
  static let panel = Animation.timingCurve(0.16, 1.0, 0.30, 1.0, duration: 0.28)
  // Between the library and a movie. The library comes forward as the lights go down.
  static let curtain = Animation.timingCurve(0.16, 1.0, 0.30, 1.0, duration: 0.42)

  static func adaptive(_ normal: Animation, reduceMotion: Bool) -> Animation {
    reduceMotion ? .easeOut(duration: 0.14) : normal
  }
}

struct LumaBrandMark: View {
  var size: CGFloat = 24
  var showWordmark: Bool = true

  var body: some View {
    HStack(spacing: 9) {
      ZStack {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
          .fill(
            LinearGradient(
              colors: [
                Color(red: 0.14, green: 0.15, blue: 0.19),
                Color(red: 0.06, green: 0.06, blue: 0.08),
              ],
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            )
          )
          .overlay {
            RadialGradient(
              colors: [LumaTheme.crimson.opacity(0.45), .clear],
              center: UnitPoint(x: 0.32, y: 0.72),
              startRadius: 1,
              endRadius: size * 0.65
            )
            .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
          }
          .overlay {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
              .strokeBorder(LumaTheme.specularStroke, lineWidth: 1)
          }

        HStack(spacing: size * 0.08) {
          Capsule()
            .fill(
              LinearGradient(
                colors: [LumaTheme.crimsonBright, LumaTheme.crimson],
                startPoint: .top,
                endPoint: .bottom
              )
            )
            .frame(width: max(2.4, size * 0.115), height: size * 0.44)
          LumaPrismTriangle()
            .fill(
              LinearGradient(
                colors: [Color.white, Color.white.opacity(0.84)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
              )
            )
            .frame(width: size * 0.32, height: size * 0.38)
        }
        .offset(x: size * 0.02)
      }
      .frame(width: size, height: size)
      .shadow(color: LumaTheme.crimson.opacity(0.24), radius: 6, y: 2)

      if showWordmark {
        Text("LUMA")
          .font(.system(size: 15.5, weight: .bold, design: .default))
          .tracking(3.4)
          .foregroundStyle(LumaTheme.inkPrimary)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("LUMA")
  }
}

struct LumaPrismTriangle: Shape {
  func path(in rect: CGRect) -> Path {
    let w = rect.width
    let h = rect.height
    let r = min(w, h) * 0.18
    let p1 = CGPoint(x: rect.minX, y: rect.minY)
    let p2 = CGPoint(x: rect.maxX, y: rect.midY)
    let p3 = CGPoint(x: rect.minX, y: rect.maxY)
    var path = Path()
    path.move(to: CGPoint(x: p1.x, y: p1.y + r))
    path.addArc(tangent1End: p1, tangent2End: p2, radius: r)
    path.addArc(tangent1End: p2, tangent2End: p3, radius: r)
    path.addArc(tangent1End: p3, tangent2End: p1, radius: r)
    path.closeSubpath()
    return path
  }
}

// Large clickable surfaces such as covers and rows.
struct PressableSurface: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1.0)
      .opacity(configuration.isPressed ? 0.88 : 1.0)
      .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
  }
}

struct CapsuleAction: ButtonStyle {
  var primary = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hover = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 14, weight: .semibold))
      .padding(.horizontal, primary ? 24 : 20)
      .frame(height: 44)
      .background {
        if primary {
          Capsule()
            .fill(hover ? Color.white : Color.white.opacity(0.95))
            .shadow(
              color: Color.black.opacity(hover ? 0.42 : 0.28),
              radius: hover ? 16 : 10,
              y: hover ? 6 : 4
            )
        } else {
          Capsule()
            .fill(.ultraThinMaterial)
            .overlay {
              Capsule()
                .fill(Color.white.opacity(hover ? 0.18 : 0.10))
            }
            .overlay {
              Capsule()
                .strokeBorder(LumaTheme.specularStroke, lineWidth: 1)
            }
        }
      }
      .foregroundStyle(primary ? LumaTheme.canvas : LumaTheme.inkPrimary)
      .scaleEffect(
        reduceMotion
          ? 1.0
          : (configuration.isPressed ? 0.965 : (hover ? 1.02 : 1.0))
      )
      .opacity(configuration.isPressed ? 0.92 : 1.0)
      .animation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion), value: hover)
      .animation(
        LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion),
        value: configuration.isPressed
      )
      .onHover { hover = $0 }
  }
}

struct GlassCircleAction: ButtonStyle {
  var size: CGFloat = 42
  var active: Bool = false
  var activeTint: Color = LumaTheme.crimsonBright
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hover = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .frame(width: size, height: size)
      .background {
        Circle()
          .fill(.ultraThinMaterial)
          .overlay {
            Circle()
              .fill(
                active
                  ? activeTint.opacity(hover ? 0.26 : 0.18)
                  : Color.white.opacity(hover ? 0.18 : 0.10)
              )
          }
          .overlay {
            Circle()
              .strokeBorder(
                active ? activeTint.opacity(0.45) : Color.white.opacity(hover ? 0.24 : 0.12),
                lineWidth: 1
              )
          }
      }
      .foregroundStyle(active ? activeTint : LumaTheme.inkPrimary)
      .scaleEffect(
        reduceMotion
          ? 1.0
          : (configuration.isPressed ? 0.92 : (hover ? 1.04 : 1.0))
      )
      .animation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion), value: hover)
      .animation(
        LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion),
        value: configuration.isPressed
      )
      .onHover { hover = $0 }
  }
}

struct TransportButtonStyle: ButtonStyle {
  var width: CGFloat = 32
  var height: CGFloat = 32
  var isActive: Bool = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hover = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .frame(width: width, height: height)
      .background {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(
            isActive
              ? LumaTheme.crimson.opacity(hover ? 0.24 : 0.16)
              : Color.white.opacity(hover ? 0.13 : 0.0)
          )
      }
      .scaleEffect(
        reduceMotion
          ? 1.0
          : (configuration.isPressed ? 0.90 : 1.0)
      )
      .animation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion), value: hover)
      .animation(
        LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion),
        value: configuration.isPressed
      )
      .onHover { hover = $0 }
  }
}

struct CinemaBadge: View {
  let text: String
  var accent: Bool = false
  var gold: Bool = false

  var body: some View {
    Text(text)
      .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
      .tracking(0.4)
      .padding(.horizontal, 7)
      .padding(.vertical, 3)
      .foregroundStyle(
        gold
          ? LumaTheme.hdrGold
          : (accent ? LumaTheme.crimsonBright : LumaTheme.inkPrimary.opacity(0.9))
      )
      .background {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .fill(
            gold
              ? LumaTheme.hdrGold.opacity(0.14)
              : (accent ? LumaTheme.crimson.opacity(0.18) : Color.white.opacity(0.10))
          )
          .overlay {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
              .strokeBorder(
                gold
                  ? LumaTheme.hdrGold.opacity(0.32)
                  : (accent ? LumaTheme.crimsonBright.opacity(0.32) : Color.white.opacity(0.12)),
                lineWidth: 0.75
              )
          }
      }
  }
}

struct CinemaSegmentedPill<Option: Hashable>: View {
  let options: [Option]
  @Binding var selection: Option
  let label: (Option) -> String
  var compact: Bool = false
  @Namespace private var pillNS
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 2) {
      ForEach(options, id: \.self) { option in
        let isSelected = selection == option
        Button {
          withAnimation(LumaMotion.adaptive(LumaMotion.pill, reduceMotion: reduceMotion)) {
            selection = option
          }
        } label: {
          Text(label(option))
            .font(.system(size: compact ? 12.5 : 13, weight: isSelected ? .semibold : .medium))
            .foregroundStyle(isSelected ? LumaTheme.inkPrimary : LumaTheme.inkSecondary)
            .padding(.horizontal, compact ? 11 : 14)
            .frame(height: compact ? 27 : 30)
            .frame(maxWidth: compact ? .infinity : nil)
            .background {
              if isSelected {
                Capsule()
                  .fill(Color.white.opacity(0.16))
                  .overlay {
                    Capsule()
                      .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
                  }
                  .matchedGeometryEffect(id: "active-pill", in: pillNS)
              }
            }
            .contentShape(Capsule())
            .contentShape(.focusEffect, Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
    }
    .padding(3)
    .background {
      Capsule()
        .fill(Color.white.opacity(0.06))
        .overlay {
          Capsule()
            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
        }
    }
  }
}

struct CinemaFilterPill: View {
  let title: String
  let icon: String
  var active: Bool = false

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: icon)
        .font(.system(size: 12, weight: .medium))
      if !title.isEmpty {
        Text(title)
          .font(.system(size: 12.5, weight: active ? .semibold : .medium))
          .lineLimit(1)
      }
    }
    .foregroundStyle(active ? LumaTheme.crimsonBright : LumaTheme.inkSecondary)
    .padding(.horizontal, title.isEmpty ? 10 : 12)
    .frame(height: 30)
    .background {
      Capsule()
        .fill(active ? LumaTheme.crimson.opacity(0.16) : Color.white.opacity(0.06))
        .overlay {
          Capsule()
            .strokeBorder(
              active ? LumaTheme.crimsonBright.opacity(0.36) : Color.white.opacity(0.09),
              lineWidth: 0.75
            )
        }
    }
  }
}

struct CinemaMenuSurface: ViewModifier {
  var active: Bool = false
  var circular: Bool = false
  var size: CGFloat = 34
  @State private var hover = false

  func body(content: Content) -> some View {
    content
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .padding(.horizontal, circular ? 0 : 11)
      .frame(width: circular ? size : nil, height: circular ? size : 30)
      .background {
        if circular {
          Circle()
            .fill(.ultraThinMaterial)
            .overlay {
              Circle().fill(Color.white.opacity(hover ? 0.18 : 0.10))
            }
            .overlay {
              Circle().strokeBorder(Color.white.opacity(hover ? 0.24 : 0.14), lineWidth: 0.75)
            }
        } else {
          Capsule()
            .fill(
              active
                ? LumaTheme.crimson.opacity(hover ? 0.24 : 0.16)
                : Color.white.opacity(hover ? 0.12 : 0.065)
            )
            .overlay {
              Capsule()
                .strokeBorder(
                  active
                    ? LumaTheme.crimsonBright.opacity(0.38)
                    : Color.white.opacity(hover ? 0.18 : 0.09),
                  lineWidth: 0.75
                )
            }
        }
      }
      .foregroundStyle(
        active ? LumaTheme.crimsonBright : (hover ? LumaTheme.inkPrimary : LumaTheme.inkSecondary)
      )
      .animation(.easeOut(duration: 0.14), value: hover)
      .onHover { hover = $0 }
  }
}

struct CinemaSwitchStyle: ToggleStyle {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    // The whole row is the target, as with a system switch and its label.
    Button {
      withAnimation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion)) {
        configuration.isOn.toggle()
      }
    } label: {
      HStack(spacing: 10) {
        configuration.label
        Spacer(minLength: 8)
        ZStack(alignment: configuration.isOn ? .trailing : .leading) {
          Capsule()
            .fill(configuration.isOn ? LumaTheme.crimson : Color.white.opacity(0.16))
            .overlay {
              Capsule()
                .strokeBorder(
                  configuration.isOn
                    ? LumaTheme.crimsonBright.opacity(0.45) : Color.white.opacity(0.12),
                  lineWidth: 0.75
                )
            }
            .frame(width: 34, height: 19)

          Circle()
            .fill(Color.white)
            .frame(width: 15, height: 15)
            .shadow(color: Color.black.opacity(0.35), radius: 2, y: 1)
            .padding(2)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .opacity(isEnabled ? 1.0 : 0.45)
    .accessibilityRepresentation {
      Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
    }
  }
}

struct CinemaSlider: View {
  let value: Double
  let range: ClosedRange<Double>
  let step: Double
  let resetValue: Double
  let onChange: (Double) -> Void

  @State private var hover = false
  @State private var dragging = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var isBipolar: Bool { range.lowerBound < 0 && range.upperBound > 0 }
  private var span: Double { max(0.0001, range.upperBound - range.lowerBound) }
  private var normalized: Double { min(1, max(0, (value - range.lowerBound) / span)) }
  private var zeroNorm: Double { min(1, max(0, (0 - range.lowerBound) / span)) }
  private var isModified: Bool { abs(value - resetValue) > 0.001 }

  var body: some View {
    GeometryReader { g in
      let width = max(1, g.size.width)
      let trackHeight: CGFloat = (hover || dragging) ? 5 : 3.5
      let thumbSize: CGFloat = dragging ? 13 : (hover ? 12 : 10)
      let pos = CGFloat(normalized) * width
      let zeroX = CGFloat(zeroNorm) * width

      ZStack(alignment: .leading) {
        Capsule()
          .fill(Color.white.opacity(0.14))
          .frame(height: trackHeight)

        if isBipolar {
          let startX = min(zeroX, pos)
          let fillWidth = abs(pos - zeroX)
          Capsule()
            .fill(isModified ? LumaTheme.crimsonBright : Color.white.opacity(0.6))
            .frame(width: max(0, fillWidth), height: trackHeight)
            .offset(x: startX)

          Rectangle()
            .fill(Color.white.opacity(0.35))
            .frame(width: 1.5, height: 8)
            .offset(x: zeroX - 0.75)
        } else {
          Capsule()
            .fill(isModified ? LumaTheme.crimsonBright : Color.white.opacity(0.75))
            .frame(width: max(0, pos), height: trackHeight)
        }

        Circle()
          .fill(Color.white)
          .frame(width: thumbSize, height: thumbSize)
          .shadow(color: Color.black.opacity(0.45), radius: 3, y: 1)
          .offset(x: min(max(0, pos - thumbSize / 2), width - thumbSize))
      }
      .frame(width: width, height: g.size.height)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { drag in
            dragging = true
            let frac = min(1, max(0, Double(drag.location.x / width)))
            let raw = range.lowerBound + frac * span
            let snapped = min(
              range.upperBound, max(range.lowerBound, (raw / step).rounded() * step))
            onChange(snapped)
          }
          .onEnded { _ in
            dragging = false
          }
      )
      .onHover { hover = $0 }
      .animation(LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion), value: hover)
      .animation(
        LumaMotion.adaptive(LumaMotion.snappy, reduceMotion: reduceMotion), value: dragging)
    }
    .frame(height: 18)
    .accessibilityElement()
    .accessibilityValue(String(format: "%g", value))
    .accessibilityAdjustableAction { direction in
      let delta = direction == .increment ? step : -step
      onChange(min(range.upperBound, max(range.lowerBound, value + delta)))
    }
  }
}

struct CinemaDropVeil: View {
  var body: some View {
    ZStack {
      Color.black.opacity(0.72)
        .background(.ultraThinMaterial)

      RoundedRectangle(cornerRadius: 24, style: .continuous)
        .strokeBorder(
          LinearGradient(
            colors: [LumaTheme.crimsonBright.opacity(0.85), Color.white.opacity(0.35)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          ),
          style: StrokeStyle(lineWidth: 2, dash: [10, 7])
        )
        .padding(28)

      VStack(spacing: 14) {
        ZStack {
          Circle()
            .fill(LumaTheme.crimson.opacity(0.18))
            .frame(width: 72, height: 72)
          Image(systemName: "film.stack")
            .font(.system(size: 30, weight: .medium))
            .foregroundStyle(LumaTheme.inkPrimary)
        }
        Text("松开以添加到 LUMA")
          .font(.system(size: 20, weight: .bold))
          .foregroundStyle(LumaTheme.inkPrimary)
        Text("支持单个视频直接播放，或拖入文件夹自动归类电影与剧集")
          .font(.system(size: 13.5))
          .foregroundStyle(LumaTheme.inkSecondary)
      }
      .padding(.horizontal, 36)
      .padding(.vertical, 28)
      .background {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
          .fill(LumaTheme.surface.opacity(0.92))
          .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
              .strokeBorder(LumaTheme.specularStroke, lineWidth: 1)
          }
          .shadow(color: .black.opacity(0.55), radius: 32, y: 12)
      }
    }
    .allowsHitTesting(false)
  }
}
