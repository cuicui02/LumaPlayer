![LUMA · 暮色中的长夜灯塔](Preview/luma-cover.webp)

<h1 align="center">光影 Luma</h1>
<p align="center"><strong>为 Apple Silicon 打造的 4K HDR 本地播放器</strong><br>
libmpv 播放引擎 · VideoToolbox 硬件解码 · 六种画质预设</p>

<p align="center">
  <strong><a href="https://github.com/cuicui02/LumaPlayer/releases/download/v2.5.0/Luma-2.5.0-arm64.dmg">下载 Luma 2.5.0 for Mac（DMG · 33 MB）</a></strong><br>
  Apple Silicon · macOS 15 或更高版本
</p>

<p align="center">
  <a href="#安装与校验">安装与校验</a> ·
  <a href="https://github.com/cuicui02/LumaPlayer/releases/tag/v2.5.0">发布说明</a> ·
  <a href="GUIDE.md">使用指南</a> ·
  <a href="GUIDE.md#dlna-原画投屏">原画投屏</a> ·
  <a href="#从源码运行">从源码运行</a> ·
  <a href="https://github.com/cuicui02/LumaPlayer/issues">反馈问题</a>
</p>

## 在 Mac 上看 4K HDR 电影

把一部 4K MKV 拖进窗口，Luma 会优先尝试硬件解码。播放期间，片库会暂停生成封面，把解码资源留给正在看的电影。

Luma 和 [IINA](https://github.com/iina/iina) 都使用 **libmpv** 播放引擎。这个版本内置了来自 [IINA 1.5.2](Resources/NOTICE.txt) 的 libmpv 和 FFmpeg 动态库，安装后可独立运行。

[![Luma 在 Mac 上播放《暮色山海》，字幕和播放条各有位置](Preview/playback.webp)](Preview/播放.png)

**4K 硬解实测**　在搭载 M1 Pro 的 Mac 上，Luma 2.5.0 通过 VideoToolbox 硬解了 **3840 × 2160、24 fps 的 HEVC 10-bit** 测试片，播放器输出为 HDR · PQ。[查看测试条件与丢帧记录](Tests/results.txt)

**HDR 输出**　播放 PQ 或 HLG 片源时，如果屏幕支持扩展动态范围且高精度渲染可用，Luma 会以 PQ 输出。换到普通屏幕，libmpv 会将画面转为 SDR。两种输出各自记住调色设置。

**播放诊断**　按 <kbd>⌘</kbd> <kbd>,</kbd> 打开「画面与声音」，选「信息」就能看到片源、输出、帧率和丢帧数。「解码」一行显示 `videotoolbox`，就说明这部电影用上了 Mac 的硬件解码。

## 同一段画面，随时对比原画

[![在「增强」里选择精细预设，调整缩放、锐化和去色带](Preview/settings.webp)](Preview/settings.webp)

| 片源 | 推荐预设 | 画面处理 |
| :--- | :--- | :--- |
| 高码率 4K、HDR 电影 | **原画** | 默认使用 Lanczos 放大，不额外锐化 |
| 1080p 视频放到高分屏 | **精细** | EWA Lanczos Sharp 放大，配合自适应细节增强 |
| 暗部或天空出现一圈圈色带 | **电影** | 轻度去色带，让渐变更自然 |

还有「动画」「低清」「节能」三种预设。点「对比原画」暂时关掉调色和增强，再点「返回调整后」切回来。[查看六种预设与声音设置](GUIDE.md#画面与声音)

## 从一句对白，接着看完一季

- **看字幕**　把鼠标移到窗口底边，播放条淡入，画面和字幕留在原位。点对话框图标切换音轨和字幕。
- **快进一段**　长按空格临时 2×，长按右箭头临时 3×，松开回到原速。按 <kbd>⌘</kbd> <kbd>P</kbd> 可切到迷你置顶窗口。
- **接着看**　续播时默认往回退 3 秒，方便接上刚才的对白。也可以按季选集、自动连播，或跳过有明确章节标记的片头。

| 从上次停下的地方继续 | 文件只叫 `03.mp4`，也能搜到 |
| :--- | :--- |
| [![首页的继续观看和最近添加](Preview/home.webp)](Preview/home.webp) | [![搜索长夜灯塔第二季第三集后打开选集页](Preview/episode.webp)](Preview/episode.webp) |
| 同一磁盘上的目录改名或移动后，Luma 会尝试跟随。换硬盘也能[重新定位文件夹](GUIDE.md#移除与找回影片)，保留进度和收藏。 | 按 <kbd>⌘</kbd> <kbd>F</kbd> 搜 `长夜灯塔 S2E3`。只匹配一集时，点开剧集就定位到那一集。 |

## 想换到大屏？用 DLNA 原画投屏

按 <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>C</kbd> 选择同一局域网里的电视。**视频和音频不转码**，可以用 Mac 换集、连播，在支持远程音量的电视上还能用方向键调音量。短暂断线时，Luma 会重试约 12 秒。切回 Mac 时，从电视最后回报的进度继续。

[![在 Mac 上控制模拟客厅电视的播放、换集和音量](Preview/casting.webp)](Preview/投屏.png)

**2.5 新增投屏字幕转换。** 有些电视能播 MKV，却显示不出内封字幕。Luma 可以在 Mac 上把 PGS 图片字幕识别成 SRT 文本，也能提取 ASS 字幕的台词。原文件保持不变，字幕特效会被省略。

<details>
<summary>查看字幕实测和电视兼容性</summary>

在一集 8.96 GB 的 4K 样片中，860 句可对照的中文里有 **854 句完全一致**。这是单片测试，识别可能出错。电视需要支持 MKV 内封 SRT，转换后的影片尚未在实体电视上验证。

投屏使用局域网 HTTP，请只在可信网络使用。设备的解码、跳转和进度回报能力各有不同。[投屏设置与排查](GUIDE.md#dlna-原画投屏) · [字幕兼容范围](GUIDE.md#电视上看不到字幕时) · [测试记录](Tests/results.txt)

</details>

## 安装与校验

打开 [Luma 2.5.0 安装包](https://github.com/cuicui02/LumaPlayer/releases/download/v2.5.0/Luma-2.5.0-arm64.dmg)，把 **Luma** 拖到「应用程序」，然后从那里启动。播放组件已内置，无需另装 IINA、Xcode 或 Go。

应用仅在本机签名，未经 Apple 公证。首次打开时，macOS 可能会拦截。请先确认下载来源并校验文件，再查看 [Apple 的安全提示说明](https://support.apple.com/zh-cn/102445)。

<details>
<summary>校验安装包 · 2.5.0（构建 14）</summary>

将 [SHA-256 校验文件](https://github.com/cuicui02/LumaPlayer/releases/download/v2.5.0/Luma-2.5.0-arm64.dmg.sha256) 与 DMG 存到同一文件夹，在该目录打开终端运行以下命令。

```sh
shasum -a 256 -c Luma-2.5.0-arm64.dmg.sha256
```

显示 `Luma-2.5.0-arm64.dmg: OK` 表示校验通过。

[本版源码](https://github.com/cuicui02/LumaPlayer/tree/v2.5.0) · [播放库源码清单与构建脚本](https://github.com/iina/deps-buildscripts/tree/253bbaab26b0404a954d3caf70423c24245165e5)

</details>

## 从源码运行

自行构建需要 **Apple Silicon Mac、macOS 15 或更高版本、Xcode、Go 1.26**（工具链 1.26.12），以及安装在 `/Applications/IINA.app` 的 [IINA 1.5.2](https://github.com/iina/iina/releases/tag/v1.5.2)。

在空目录中执行以下命令。构建脚本会将 IINA 的播放库打包到仓库上一级的 `Luma.app`，请避开已有同名应用的目录。

```sh
git clone https://github.com/cuicui02/LumaPlayer.git
cd LumaPlayer
./build.sh
open ../Luma.app
```

启动后可以先点内置短片试播，或把一个剧集文件夹拖进窗口。按 <kbd>⌘</kbd> <kbd>/</kbd> 查看[全部快捷操作](Preview/shortcuts.webp)。应用在本机签名，未经 Apple 公证，构建后可独立运行。

<details>
<summary><strong>开发与测试</strong></summary>

- [Sources](Sources) 包含 SwiftUI、AppKit 界面和 libmpv 播放逻辑。[Cast](Cast) 负责 DLNA、媒体传输与字幕处理。
- 投屏测试使用模拟接收端。完整测试另需 FFmpeg，会在仓库上两级的 `work/native` 下生成测试应用和片源，并短暂打开窗口。请使用独立工作目录。

```sh
(cd Cast && go test -mod=vendor -race -count=1 ./...)
./Tests/run.sh
```

[测试记录](Tests/results.txt) · [构建脚本](build.sh) · [投屏字幕实现](Cast/subtitles.go)

</details>

---

[使用指南](GUIDE.md) · [画质与 HDR](GUIDE.md#画面与声音) · [第三方依赖](Resources/NOTICE.txt) · [GPLv3](LICENSE)
