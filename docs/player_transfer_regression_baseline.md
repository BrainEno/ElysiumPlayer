# 播放器核心与跨设备播放回归基线（Issue #223）

> 基线提交：`8e8d8c83`（`origin/main`）｜更新日期：2027-01-03

本文档记录 Issue #223 的当前实测基线、缺口清单、按风险定义的行为质量门槛，以及无法由 CI 替代的真机验证清单。

## 1. 统计口径与当前 Feature 基线

### 1.1 静态文件与行数分布（基线 `8e8d8c83`）

统计口径：扫描 `lib/` 与 `test/` 下全部 `.dart` 文件，按 `features/<name>` 分组统计文件数与物理行数（不含本次新增测试）。

| Feature / 区域 | 生产文件 | 生产行数 | 测试文件 | 测试行数 |
|---|---:|---:|---:|---:|
| `lyrics` | 228 | 82,484 | 218 | 61,692 |
| `player` | 186 | 47,672 | 118 | 29,231 |
| `transcription` | 146 | 43,687 | 139 | 39,292 |
| `discover` | 37 | 13,393 | 11 | 4,301 |
| `transfer` | 61 | 13,386 | 29 | 6,597 |
| `(core)` | 62 | 9,901 | 53 | 9,586 |
| `project` | 33 | 6,940 | 20 | 4,344 |
| `settings` | 15 | 3,685 | 11 | 3,102 |
| `(app)` | 17 | 2,848 | 4 | 803 |
| `home` | 9 | 2,217 | 4 | 1,340 |
| `search` | 10 | 1,913 | 5 | 878 |
| `import` | 4 | 1,284 | 2 | 151 |
| 其他顶层/契约/工具测试 | 1 | 89 | 59 | 20,768 |
| **合计** | **809** | **229,499** | **673** | **182,085** |

### 1.2 核心回归集实测行覆盖率（含本次新增测试）

统计口径：在 macOS 本地执行：

```bash
flutter test --no-pub --coverage \
  test/features/home test/features/player test/features/transfer
```

仅统计该三次子集执行命中（`lcov.info`），未包含 `lyrics`/`transcription`/`discover` 等独立测试目录。

| 范围 / 核心文件 | 命中行 / 可执行行 | 行覆盖率 | 说明 |
|---|---:|---:|---|
| `lib/features/home/` | 749 / 871 | 86.0% | 覆盖空态、历史/工程加载失败重试与恢复 |
| `lib/features/player/` | 13,243 / 19,043 | 69.5% | 含队列、切歌、回滚、持久化与系统媒体会话 |
| `lib/features/transfer/` | 3,423 / 5,195 | 65.9% | 含 HTTPS/TLS Pin、Range、上传与跨端回环代理 |
| `system_media_audio_handler.dart` | 132 / 137 | 96.4% | 本次新增测试，由 0% 提升至 96.4% |
| `media_hub_remote_playback_item_resolver.dart` | 80 / 86 | 93.0% | 远程曲目重绑定与封面缓存回退 |
| `media_hub_rebinding_audio_player_service.dart` | 129 / 149 | 86.6% | 本次补齐真实回环集成并修复同端口 Token 轮换 401 |
| `default_playback_session_service.dart` | 507 / 714 | 71.0% | 队列、切歌回滚、去重与持久化恢复 |
| `remote_rebinding_playback_session_service.dart` | 89 / 135 | 65.9% | 离线启动与显式播放重绑定 |
| `http_media_hub_service.dart` | 319 / 502 | 63.5% | 真实自签 TLS、鉴权与字节 Range 服务 |
| `just_audio_player_service.dart` | 8 / 132 | 6.1% | 封装原生 `just_audio` 插件，仅纯静态逻辑可在无头单测运行，真机播放/焦点需走第 4 节真机验证 |

## 2. 缺口审查与最小新增测试

| 缺口 | 可复现步骤 | 原有覆盖 | 本次最小新增测试 / 修复 |
|---|---|---|---|
| **平台媒体会话与音频中断防误触**（`LyricForgeSystemMediaHandler`） | 1. 在移动端播放时拔出耳机触发 `becomingNoisyEventStream` 连续调用 `pause()`；2. 锁屏快进/快退越界、封面缓存被删后回退 `remoteArtworkUri` | **0 个测试文件** | 新增 `test/features/player/data/services/system_media_audio_handler_test.dart`（6 个行为用例），覆盖状态投影、暂停幂等（已暂停时再调 `pause()` 不得误触发续播）、锁屏导航与边界裁剪、封面缓存缺失回退及 `disposeBridge()` 退订 |
| **Media Hub 与本地播放共用 `AudioPlayerService` 端到端集成** | 1. 同一 `AudioPlayerService` 先播本地工程并切音源，再切 Media Hub 远程流，再切回本地；2. 桌面端重启后同端口轮换 Bearer Token，手机端直接点续播 | 原 `media_hub_cross_device_playback_integration_test.dart` 仅起自写 Mock `HttpServer`，未接入 `HttpMediaHubService` 与 `MediaHubRebindingAudioPlayerService` | 新增 `test/features/transfer/media_hub_shared_audio_player_integration_test.dart`（5 个端到端用例）串联真实生产栈，覆盖本地/远程互切与旧代理 `404` 失效、真实 TLS 回环代理 `206`/`HEAD`/`416`、断网报错与重连续播、服务停机 `502` 回退本地播放、下载缓存离线播放；并修复了 `MediaHubRebindingAudioPlayerService._handleProxyRequest` 在桌面同端口重连轮换 Token 后沿用旧 Token 返回 `401` 的真实缺陷 |

## 3. 按风险定义的行为质量门槛（替代测试行数比例）

不以“测试行数 / 生产行数”作为质量门槛；`home`、`player`、`transfer` 三个高风险模块按以下行为契约作为 CI 必过门槛：

- **Home（首页）**
  - 空态、历史记录读取失败、工程列表读取失败各自独立展示错误并支持一键重试恢复，不得将读取失败静默吞为空态。
- **Player（播放器核心）**
  - 队列增删移动、切歌、seek、shuffle/repeat 边界一致；目标曲目不可播时必须回滚到原曲目与原进度且不抛出未捕获异常。
  - 本地/远程持久化恢复启动阶段必须保持离线且禁止自动播放；坏分轨回退原曲，播放完成状态不误报 `isPlaying == true`。
  - 平台媒体会话桥接层（`LyricForgeSystemMediaHandler`）保证 `pause()`/`play()` 幂等、快进/快退不越界、错误与缓冲状态准确透传。
- **Transfer / Media Hub（跨设备播放与传输）**
  - 本地与远程共用同一 `AudioPlayerService`：切回本地时立即注销旧回环代理（返回 `404`），远程流严禁在 URL Query 中泄露 `token`。
  - 回环 TLS-Pin 代理完整透传 `Range`（`206`/`416`）与 `HEAD`，并在重连轮换 Token/端口后自动使用最新连接鉴权。
  - 断网/停机时失败可控、不破坏已恢复队列，已下载缓存离线可播。

## 4. 真机验证清单（Issue #223 第 5 项，CI 不可替代）

以下场景依赖 iOS/Android 系统音频会话与硬件路由，**当前未在 CI 执行，需在真机实测并补充结果后方可关闭 #223**：

- [ ] **后台播放**：锁屏与切后台后连续播放超过 10 分钟不断流、切歌自动推进。
- [ ] **锁屏与通知栏控制**：Android 通知栏 / iOS 锁屏与控制中心执行播放/暂停、上一首/下一首、进度条拖动，进度与封面同步。
- [ ] **蓝牙耳机切换与拔出暂停**：连接/断开蓝牙耳机或切换扬声器时触发 `becomingNoisy` 自动暂停，不外放突兀出声。
- [ ] **音频中断恢复**：来电、微信语音或导航播报打断播放后，挂断/结束是否按预期恢复或保持暂停且 UI 状态与底层一致。
