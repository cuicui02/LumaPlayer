![LUMA · 暮色中的长夜灯塔](Preview/luma-cover.webp)

<h1 align="center">光影 Luma</h1>
<p align="center"><strong>在 Mac 上选片，到电视上接着看。</strong><br>
为 Apple Silicon 打造的本地视频播放器，支持 HDR、剧集管理和 DLNA 原画投屏。</p>

<p align="center">
  <strong><a href="https://github.com/cuicui02/LumaPlayer/releases/download/v2.5.0/Luma-2.5.0-arm64.dmg">下载 Luma 2.5.0 for Mac（DMG · 33 MB）</a></strong><br>
  Apple Silicon · macOS 15 或更高版本
</p>

<p align="center">
  <a href="#安装与校验">安装与校验</a> ·
  <a href="https://github.com/cuicui02/LumaPlayer/releases/tag/v2.5.0">发布说明</a> ·
  <a href="#从源码运行">从源码运行</a> ·
  <a href="GUIDE.md">使用指南</a> ·
  <a href="https://github.com/cuicui02/LumaPlayer/issues">反馈问题</a>
</p>

## 电视能播电影，却看不到字幕？

有些电视会列出 MKV 里的字幕轨，选中后却一个字也不显示。**Luma 2.5 在投屏时把内封字幕转成 SRT 文本**，让支持这种格式的电视也能读到台词。画面和声音直接取自原片，无需转码，也不用另存一份电影。

[![Mac 上播放《暮色山海》，字幕显示在画面下方](Preview/playback.webp)](Preview/播放.png)

- **图片字幕 PGS**　Mac 用系统自带的文字识别，边播边读，双语字幕可以保留两行。识别在本机完成。
- **特效字幕 ASS**　保留台词，去掉字体、位置和动画效果。磁盘上的原文件保持不变。

在一集 **8.96 GB 的 4K 样片**中，识别结果与另一条文本字幕逐句对照，860 句可比的中文里有 **854 句完全一致**。这是单片测试，识别可能出错。转换后的影片尚未在实体电视上验证。[查看测试记录](Tests/results.txt) · [字幕兼容范围](GUIDE.md#电视上看不到字幕时)

## 把下一集也投到电视上

按 <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>C</kbd>，找到电视就能点选，上次用过的设备排在最前。开启「连播下一集」，播完后可以直接在电视上接着看。临时换集或切回 Mac，也能用同一条播放栏。

| 在 Mac 上选片 | 投屏后用 Mac 控制 |
| :--- | :--- |
| [![首页的继续观看和最近添加](Preview/home.webp)](Preview/home.webp) | [![模拟客厅电视投屏界面](Preview/casting.webp)](Preview/投屏.png) |
| 从上次停下的地方续播，按季浏览整部剧。 | 换集、暂停，或在支持远程音量的电视上按 ↑ ↓ 调音量。 |

短暂断线时，Luma 会重试约 12 秒。仍未连上，就在 Mac 上保留电视最后回报的进度。投屏使用局域网 HTTP，请只在可信网络使用。设备的解码、跳转和进度回报能力各有不同。[投屏设置与排查](GUIDE.md#dlna-原画投屏)

## 找到那一集，保留上次看到的地方

| 文件只叫 `03.mp4`，也能搜到 | 文件夹换了位置，进度还在 |
| :--- | :--- |
| [![搜索长夜灯塔第二季第三集后打开选集页](Preview/episode.webp)](Preview/episode.webp) | [![管理文件夹中的重新定位操作](Preview/folders.webp)](Preview/folders.webp) |
| 按 <kbd>⌘</kbd> <kbd>F</kbd> 搜 `长夜灯塔 S2E3`。只匹配一集时，点开剧集就定位到那一集。 | 同一磁盘上的目录改名或移动后，Luma 会尝试跟随。换硬盘可按文件夹重新定位，保留进度和收藏。 |

想清理片库时，选「仅从片库移除」可保留原视频。选「移到废纸篓」则会先列出路径和数量，等你确认。[查看管理方法](GUIDE.md#移除与找回影片)

## 在 Mac 上看，画面也能细调

按 <kbd>⌘</kbd> <kbd>,</kbd> 打开侧栏。看夜景时可试试「电影」预设，减轻天空中的色带。点击「对比原画」查看差异。HDR 与 SDR 各自记住调色设置，换片时不用反复调回去。[六种画质预设](GUIDE.md#画面与声音)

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
