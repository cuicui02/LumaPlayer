import SwiftUI

// Everything the keyboard, mouse and trackpad can do, in one place (⌘/).
struct ShortcutGuide: View {
  @Environment(\.dismiss) private var dismiss

  // Keys in one string are pressed together. Separate strings are alternatives.
  private struct Item: Identifiable {
    let keys: [String], action: String
    var id: String { action }
    init(_ action: String, _ keys: String...) { (self.action, self.keys) = (action, keys) }
  }

  private let playback = [
    Item("播放或暂停", "空格"),
    Item("按住快放 2× / 3×", "空格", "→"),
    Item("后退或前进 5 秒", "←", "→"),
    Item("跳到 0% 至 90%", "0 – 9"),
    Item("减速或加速", "[", "]"),
    Item("恢复原速", "\\"),
    Item("撤回自动跳过", "U"),
  ]
  private let sound = [
    Item("调整音量", "↑", "↓"),
    Item("静音", "M"),
  ]
  private let window = [
    Item("全屏", "F", "双击画面"),
    Item("迷你置顶窗口", "⌘ P"),
    Item("画面与声音设置", "⌘ ,"),
    Item("投屏到电视", "⇧ ⌘ C"),
    Item("收起、退出或返回", "Esc"),
  ]
  private let library = [
    Item("首页、片库、收藏", "⌘ 1", "⌘ 2", "⌘ 3"),
    Item("搜索片库", "⌘ F"),
    Item("打开视频", "⌘ O"),
    Item("添加文件夹", "⇧ ⌘ O"),
    Item("从影片回到片库", "⌘ L"),
  ]
  private let trackpad = [
    Item("快速定位", "横向滚动"),
    Item("调整音量 ", "纵向滚动"),
  ]

  private func cap(_ key: String) -> some View {
    Text(key)
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(LumaTheme.inkPrimary)
      .padding(.horizontal, 8)
      .frame(minWidth: 26, minHeight: 24)
      .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
      }
  }

  private func group(_ title: String, _ items: [Item]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(LumaTheme.inkMuted)
      ForEach(items) { item in
        HStack(spacing: 5) {
          Text(item.action)
            .font(.system(size: 13))
            .foregroundStyle(LumaTheme.inkPrimary.opacity(0.88))
          Spacer(minLength: 8)
          ForEach(item.keys, id: \.self, content: cap)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack {
        Text("快捷操作")
          .font(.system(size: 20, weight: .bold))
          .foregroundStyle(LumaTheme.inkPrimary)
        Spacer()
        Button { dismiss() } label: {
          Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
        }
        .buttonStyle(GlassCircleAction(size: 30))
        .keyboardShortcut(.cancelAction)
        .help("关闭")
        .accessibilityLabel("关闭")
      }
      HStack(alignment: .top, spacing: 36) {
        VStack(alignment: .leading, spacing: 22) {
          group("播放", playback)
          group("声音", sound)
          group("在画面上滚动", trackpad)
        }
        VStack(alignment: .leading, spacing: 22) {
          group("窗口与画面", window)
          group("片库", library)
        }
      }
    }
    .padding(24)
    .frame(width: 660)
    .background(LumaTheme.canvas)
  }
}
