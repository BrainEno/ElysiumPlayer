<div align="center">

# Elysium Player

**本地优先音乐播放器、键盘驱动歌词校对工坊、内置 MCP AI 工作台、双引擎本地 ASR + KTV 练唱工坊，以及加密局域网 Media Hub —— 基于 Flutter 构建。**

<p>
  <a href="https://github.com/BrainEno/ElysiumPlayer/releases"><img src="https://img.shields.io/github/v/release/BrainEno/ElysiumPlayer?include_prereleases&style=flat-square&color=0F766E" alt="最新发布" /></a>
  <img src="https://img.shields.io/badge/Flutter-3.47.7-02569B?style=flat-square&logo=flutter&logoColor=white" alt="Flutter 3.47.7" />
  <img src="https://img.shields.io/badge/Platform-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android%20%7C%20iOS-4B5563?style=flat-square" alt="跨平台" />
  <img src="https://img.shields.io/badge/MCP-Streamable%20HTTP-7C3AED?style=flat-square" alt="MCP Streamable HTTP" />
  <img src="https://img.shields.io/badge/ASR-Whisper.cpp%20%2B%20Qwen3--ASR-412991?style=flat-square" alt="Whisper.cpp + Qwen3-ASR" />
  <a href="LICENSE"><img src="https://img.shields.io/github/license/BrainEno/ElysiumPlayer?style=flat-square&color=181717" alt="开源协议" /></a>
</p>

<p>
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p>
  <a href="#为什么选择-elysium-player">核心特性</a> ·
  <a href="#内置-mcp-ai-校对工作台">MCP 工作台</a> ·
  <a href="#键盘优先的歌词工坊">歌词工坊</a> ·
  <a href="#下载与支持平台">下载安装</a> ·
  <a href="#从源码构建">源码构建</a> ·
  <a href="#安全与信任边界">安全边界</a> ·
  <a href="#开发与测试">开发与测试</a>
</p>

</div>

Elysium Player 专为个人音乐收藏者与歌词细节控打造，让你完全掌控自己的本地音频库、时间轴同步歌词与人声/伴奏分轨。它将离线优先的跨平台播放器与桌面级歌词制作套件合二为一：支持双引擎本地 ASR（Whisper.cpp + Qwen3-ASR + ForcedAligner）、内置 **MCP（Model Context Protocol）** AI 辅助校对服务、键盘优先的逐行试听校对、KTV 练唱与录音，以及基于证书指纹绑定的局域网桌面-移动端同步。

## 产品界面预览

<p align="center">
  <img src="docs/images/elysium-player-overview.png" alt="Elysium Player 桌面音乐播放器与 iPhone Media Hub 配对界面" width="100%" />
</p>

<p align="center"><em>实际运行画面（调试 / 演示截图）：展示桌面端音乐播放、同步歌词，以及移动端 Media Hub。</em></p>

---

## 为什么选择 Elysium Player

- **本地优先的音乐库与播放体验** — 导入本地音频（FLAC、MP3、WAV、M4A、AAC、OGG），浏览元数据与封面，管理播放队列、收藏、歌单与断点续播，无需云端账号或订阅服务。
- **键盘优先的歌词工坊与即时试听** — 通过风险排序审校队列、单行循环试听、±100 ms 起止时间微调、人声/原唱一键切换以及人工编辑保护机制，大幅提升同步歌词校对效率。
- **内置本地 MCP AI 校对工作台** — 通过本机回环 Streamable HTTP（`127.0.0.1`）将 OpenCode、Cursor、Claude Desktop 或 Claude Code 直接接入 Elysium Player。AI Agent 可查看风险队列、检索与评估在线歌词、预览字符级差异、在版本校验保护下应用文本与行结构修正，并支持单槽位撤销回滚，全程不破坏音频时间轴与人工编辑内容。
- **双引擎本地 ASR 与人声分离** — 桌面端结合 Whisper.cpp 与 Qwen3-ASR 双引擎及 Qwen ForcedAligner 强制对齐，底层辅以 FFmpeg 音频归一化，并在 Windows x64 上提供 `htdemucs` 自动人声/伴奏分离。
- **KTV 练唱与录音工坊** — 在原唱混音与伴奏轨道之间无缝切换，在受支持的桌面环境中监听并录制麦克风输入，管理多轨录音历史并导出混音/工程。
- **加密桌面-移动端 Media Hub** — 通过私有局域网或 Tailscale 与手机配对，借助 HTTPS 证书指纹绑定与 Bearer 鉴权，在桌面端与移动端之间安全串流或互传曲目。

---

## 内置 MCP AI 校对工作台

Elysium Player 内置了 **MCP Streamable HTTP** 服务端（仅监听 `127.0.0.1` 本机回环、每次启动重新生成一次性 Bearer Token、采用常量时间校验、实时统计在线会话数，并提供交互式调用日志面板）。

### 支持的客户端（工作台内一键复制配置）

- **OpenCode 2.x**（`opencode.json` 远程服务配置片段）
- **Cursor / Claude Desktop / 通用 Streamable HTTP 客户端**（`mcpServers` JSON 配置）
- **Claude Code CLI**（`claude mcp add --transport http ...` 单行命令）

### 暴露的 MCP 工具（11 个）与内置提示词（1 个）

| 能力分类 | 名称 | 用途说明 |
| --- | --- | --- |
| 项目发现 | `list_projects` | 列出本地歌词项目及其阶段、状态、修订版本号与草稿标记 |
| 草稿检查 | `get_draft` | 读取完整歌词行、时间戳、健康度诊断及双引擎备选识别结果 |
| 风险排序 | `get_review_queue` | 按风险优先级排序待审行（空行、低置信度、双引擎分歧、时间轴异常） |
| 在线检索 | `search_online_lyrics` | 从 LRCLIB、网易云音乐与酷狗检索候选参考歌词 |
| 对齐评估 | `evaluate_candidate` / `evaluate_reference_lyrics` | 计算候选歌词覆盖率并生成就地槽位替换方案（`replace`、`splitReplace`、`mergeReplace`） |
| 差异对比 | `get_row_diff` | 查看逐行字符级 Diff 与时间轴对齐状态 |
| 自动校对 | `auto_proofread_project` | 支持预演（`apply: false`）或直接执行端到端校对与时间轴修复 |
| 提案提交 | `propose_corrections` / `apply_proposal` | 提交带理由的逐行修正提案（仅允许修改文本与行结构，严禁改写时间字段）并凭 `expectedRevision` 应用 |
| 撤销恢复 | `undo_last_proofread` | 通过乐观版本校验恢复最近一次写入前的单槽位备份快照 |
| 内置提示词 | `proofread_project_lyrics` | 可通过 `prompts/list` 与 `prompts/get` 调用，引导 Agent 执行完整的端到端歌词校对工作流 |

> **安全保障：** Agent 仅负责判断歌词文本与分行结构，绝不会直接覆写时间戳或篡改用户已手动编辑的行。每次写入都必须携带 `expectedRevision`，记录完整的溯源信息，并自动保存可恢复的写入前快照。

---

## 键盘优先的歌词工坊

无需离开键盘即可高速完成歌词校对与微调：

| 快捷键 | 操作说明 |
| --- | --- |
| `Space` | 试听 / 重播当前选中歌词行 |
| `Enter` | 聚焦行内文本编辑框或提交当前修改 |
| `Alt+Enter` / `F9` | 将当前行标记为已审校，并自动跳转且试听下一条待审项 |
| `Alt+←` / `Alt+→` | 以 ±100 ms 步长微调当前行开始时间并立即试听 |
| `Alt+Shift+←` / `Alt+Shift+→` | 以 ±100 ms 步长微调当前行结束时间并立即试听 |
| `Alt+V` | 试听时在分离人声轨与原唱混音之间快速切换 |
| `Alt+R` | 跳转到下一条未审校的高风险歌词行 |

---

## 下载与支持平台

Windows、macOS、iOS 与 Android 预编译安装包均发布于 [**Releases**](https://github.com/BrainEno/ElysiumPlayer/releases) 页面，并附带 SHA-256 校验和。

| 平台 | 发布产物 | 能力与说明 |
| --- | --- | --- |
| **Windows x64** | `ElysiumPlayer-<tag>-windows-x64-setup.exe` | 完整播放器、歌词工坊、MCP 工作台、KTV 工坊、`htdemucs` 自动人声分离，以及 Whisper.cpp + Qwen3-ASR（支持 CUDA 加速）。 |
| **macOS** | `ElysiumPlayer-<tag>-macos.dmg` | 完整本地播放器、歌词工坊、MCP 工作台及受支持的桌面端制作工作流。 |
| **Android** | `ElysiumPlayer-<tag>-android.apk` | 移动端播放器、本地曲库、同步歌词与局域网 Media Hub 同步。 |
| **iOS** | `ElysiumPlayer-<tag>-ios-unsigned.ipa` | 移动端播放器、本地曲库、同步歌词与局域网 Media Hub 同步（未签名 IPA，供自签 / 侧载安装）。 |
| **Linux** | 从源码构建 | 本地播放与音乐库管理（依赖系统已安装的音频后端库）。 |

---

## 从源码构建

1. 安装 **Flutter 3.47.7**（版本锁定在 [`.fvmrc`](.fvmrc)），确保内置 Dart SDK 与 CI 格式化规范一致。
2. 运行 `flutter doctor -v` 检查目标平台工具链。
3. 克隆仓库并安装依赖：

   ```bash
   git clone https://github.com/BrainEno/ElysiumPlayer.git
   cd ElysiumPlayer
   flutter --version
   flutter pub get
   ```

4. 在目标设备上运行：

   ```bash
   flutter devices
   flutter run -d macos # 或 windows / linux / android / ios
   ```

### 各平台构建命令

```bash
# 桌面端
flutter build windows --release
flutter build macos --release
flutter build linux --release

# Android（Windows 辅助脚本会将 APK 与 SHA-256 输出至 release/android）
.\scripts\build_android_apk.ps1 -Mode release

# iOS（需在配备 Xcode 与 CocoaPods 的 macOS 环境下执行）
cd ios && pod install && cd ..
flutter build ios --no-codesign
```

在 Xcode 中打开 iOS 工程时，请始终打开 `ios/Runner.xcworkspace`，切勿打开 `Runner.xcodeproj`。

---

## 本地 ASR 运行要求

语音转录与时间轴对齐的运行时和模型权重与日常音乐播放相互独立。请在受支持的桌面端通过应用内运行时向导进行安装，并为模型权重与归一化音频预留充足的磁盘空间。下载模型时需要联网；安装完成后所有推理均在本地离线运行。

**最高质量（Highest Quality）**模式会结合全曲 Whisper 转录、Qwen3-ASR 二次复核与强制时间轴对齐。所有识别结果均被视为可审校草稿，不会未经核对直接视为最终真值。

---

## 安全与信任边界

### Media Hub 局域网安全

Media Hub 共享默认保持关闭，直到用户显式确认共享范围才会开启。设备配对时会锁定桌面端的 HTTPS 证书指纹，所有请求均需携带 Bearer 鉴权，且服务仅绑定到检测到的私有局域网或 Tailscale IPv4 地址。请勿将 Media Hub 暴露在不受信的公共网络中。入站上传会校验音频文件扩展名（`MP3`、`FLAC`、`WAV`、`M4A`、`AAC`、`OGG`）；请仅与你信任的设备配对。

### 本地 ASR 运行时信任边界

桌面端通过子进程在本机回环 HTTP 上运行 Qwen3-ASR 与 ForcedAligner（`qwen3-asr serve`）：

- **受信任调用方：** 仅限拉起该运行时的当前 Elysium Player 进程；本机其他进程、浏览器页面与远端节点均视为不可信。
- **会话鉴权：** 每次启动都会通过 `Random.secure()` 生成新的 256-bit 密钥，并仅通过 **stdin**（`--lyricforge-session-stdin`）传入，绝不经由命令行参数、环境变量、URL 或磁盘传递。每个请求均携带覆盖 HTTP 方法、路径、时间戳（±120 秒窗口）、Nonce 与请求体 SHA-256 的 HMAC-SHA256 签名。
- **服务身份与端口独占：** 运行时的每条响应均带有 HMAC 签名；监听直接绑定 `127.0.0.1:0`（Windows 上启用 `SO_EXCLUSIVEADDRUSE`，macOS/Linux 上禁用 `SO_REUSEPORT`），若身份证明缺失或校验失败则立即 fail-closed 拒绝服务。
- **凭证生命周期：** 密钥仅驻留于内存，在关闭、失败或释放时立即清零，且 stdin 收到 EOF 时子进程自动退出。此机制依赖 `asr-runtime-v3`（见 `tool/patches/qwen3-asr-session-auth.patch`）。

---

## 开发与测试

提交 Pull Request 前请先阅读 [`CONTRIBUTING.md`](CONTRIBUTING.md) 与 [`AGENTS.md`](AGENTS.md)。

```bash
flutter analyze --no-pub --no-fatal-infos lib test
flutter test
dart tool/work_log.dart check
```

### 项目目录结构

- `lib/features/` — 按 `presentation`、`domain`、`data` 分层的业务功能模块。
- `lib/core/` — 共享基础设施、设计系统 Token、响应式布局以及内置 MCP 服务端（`lib/core/mcp/`）。
- `packages/` — 项目维护的本地插件集成与 Fork。
- `scripts/` — 构建、质量门禁与发布校验辅助脚本。
- `docs/` — 架构设计、环境配置、工作日志与工程决策记录（见 [`docs/INDEX.md`](docs/INDEX.md)）。

---

## 适用范围与局限说明

Elysium Player 是一款处于积极开发中的开源项目。自动语音转录与时间轴对齐仅作为审校辅助工具，仍可能出现漏词或时间戳偏移。在开始长时间录音前，建议先在目标机器上验证本地音频输出、麦克风延迟、设备配对以及打包的 ASR 运行时状态。

在 Windows x64 平台上，歌词识别会优先自动分离主唱人声（基于 ONNX Runtime 的微调版 `htdemucs` 人声模型，支持 DirectML GPU 加速并在必要时回退至 CPU）；分离器会在首次使用时自动下载，可在识别设置中关闭，失败时自动回退至原唱混音。分离出的人声轨会关联至当前项目并自动复用。同一次分离过程还会生成伴奏轨（去除主唱后的混音）；若项目本身没有伴奏，它将自动作为 KTV 伴奏轨使用，也可以在项目详情中不执行歌词识别而单独生成伴奏。其他平台暂不支持自动人声分离。在桌面端，项目详情支持将已有的伴奏文件或人声分轨导入应用存储；手动导入的人声分轨优先级始终高于自动分离结果。伴奏可用于 KTV 播放，人声分轨则会优先用于语音转录与强制对齐。请选择与原曲时间轴一致的音轨：应用不会自动校准或校验外部导入音轨的内容。所引用的文件在播放时必须保持可访问状态，否则请切换回原唱混音；如果该项目当前正在播放，请先切换至其他歌曲再重新打开项目播放器以加载新音轨。

## 开源协议

本项目基于 [MIT License](LICENSE) 开源发布。第三方依赖与本地插件集成各自保留其原有许可协议。
