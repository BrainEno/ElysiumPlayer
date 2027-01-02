# 文档索引

> 最后核对：2026-12-09。状态依据文件位置、标题和仓库内已记录的状态核对，**不是逐篇审读**。发现与代码不符时以 Git 历史和当前代码为准，并更新本索引。

工作日志的阅读顺序、条目结构与归档规则见 [工作日志索引](work_log_index.md)，本页不重复其内容。

## 状态说明

| 状态 | 含义 |
|---|---|
| `active` | 当前有效，可作为依据 |
| `historical` | 某一时点的快照、评审或已完成的阶段计划，保留作背景，不代表当前状态 |
| `superseded` | 已被后续决定或文档取代，应以指向的新文档为准（决策记录中以"已取代"标记） |
| `archived` | 历史导航，仅在需要追溯旧工作时查阅 |

## 必须先读

1. [`AGENTS.md`](../AGENTS.md)：协作规则、门禁与日志约定。
2. [`work_log_index.md`](work_log_index.md)：近期工作与阅读顺序。
3. [`handoff.md`](handoff.md)：仅在恢复中断的会话时阅读；它是单槽位、每次会话覆盖的交接文件。
4. [`decisions.md`](decisions.md)：仍然约束后续工作的决策。

其余文档只在与任务相关时读取。

## 当前规范与工作流

| 文档 | 状态 | 最后核对 | 用途 |
|---|---|---|---|
| [decisions.md](decisions.md) | active | 2026-12-09 | 持续有效的工程与产品决策（D-xxx） |
| [work_log_index.md](work_log_index.md) | active | 2026-12-09 | 工作日志导航 |
| [work_log.md](work_log.md) | active | 2026-12-09 | 生成的近期工作摘要，禁止手改 |
| [handoff.md](handoff.md) | active | 2026-12-09 | 单槽位中断交接，会话结束时覆盖 |
| [responsive-layout.md](responsive-layout.md) | active | 2026-12-09 | 响应式布局标准的权威来源 |
| [DESIGN.md](DESIGN.md) | active | 2026-12-31 | 桌面端与移动端视觉及布局设计规范 |
| [development-environment.md](development-environment.md) | active | 2026-12-09 | Flutter 与 Dart 开发环境 |
| [diagnostics.md](diagnostics.md) | active | 2026-12-09 | 诊断、日志与实测数据的记录方式 |
| [engineering_risks_roadmap.md](engineering_risks_roadmap.md) | active | 2026-12-09 | 工程风险与产品质量路线图 |
| [player_transfer_regression_baseline.md](player_transfer_regression_baseline.md) | active | 2027-01-03 | 播放器与跨设备播放回归基线、行为门槛与真机验证清单（#223） |

## 产品需求

| 文档 | 状态 | 最后核对 | 用途 |
|---|---|---|---|
| [prd.md](prd.md) | active | 2026-12-09 | 产品需求文档 |
| [prd_player_crossplatform.md](prd_player_crossplatform.md) | active | 2026-12-09 | 独立播放器与跨端传输的需求补充 |
| [media_hub_plan.md](media_hub_plan.md) | active | 2026-12-09 | 桌面音乐库与手机播放器的开发计划 |
| [lyric_review_alignment_plan.md](lyric_review_alignment_plan.md) | active | 2026-12-09 | 歌词纠错与播放控制改进计划 |
| [lyric_proofread_judgment_plan.md](lyric_proofread_judgment_plan.md) | active | 2026-12-11 | 联网校对的裁决缺口与 MCP 裁决移交计划 |

## 架构与技术决策

| 文档 | 状态 | 最后核对 | 用途 |
|---|---|---|---|
| [architecture_player.md](architecture_player.md) | active | 2026-12-09 | 音频播放器与跨端传输架构 |
| [tech_decision_audio_player.md](tech_decision_audio_player.md) | active | 2026-12-09 | 音频播放器选型决策 |
| [high_quality_asr.md](high_quality_asr.md) | active | 2026-12-09 | 高质量本地 ASR 模式的管线与配置 |
| [local_transcription.md](local_transcription.md) | active | 2026-12-09 | 本地 Whisper 转写 |
| [asr_hardware_profiles.md](asr_hardware_profiles.md) | active | 2026-12-09 | ASR 硬件 profile 定义 |
| [asr_phase2_directml_qwen_l4_report.md](asr_phase2_directml_qwen_l4_report.md) | active | 2026-12-10 | 阶段二匿名验收报告：DirectML 证据链、Qwen 时间戳契约、L4 真实链 |
| [asr_quality_baseline.md](asr_quality_baseline.md) | active | 2026-12-09 | 歌词质量基线、语料要求与指标 |
| [asr_root_cause_investigation.md](asr_root_cause_investigation.md) | active | 2026-12-09 | ASR 识别质量根因调查与四级回归体系 |
| [asr_model_selection.md](asr_model_selection.md) | active | 2026-12-22 | 下一代本地 ASR 候选模型选型评估 |
| [lyric_benchmark_workflow.md](lyric_benchmark_workflow.md) | active | 2026-12-22 | 歌词识别与校对端到端基准评测工作流 |
| [lyric-export-format.md](lyric-export-format.md) | active | 2026-12-09 | 歌词导出格式 |
| [lyric_proofreading_v2_plan.md](lyric_proofreading_v2_plan.md) | active | 2026-12-09 | 智能校对 V2 的契约核对 |
| [tailscale_remote_access.md](tailscale_remote_access.md) | active | 2026-12-09 | Tailscale 远程媒体传输方案 |

## 运行与发布

| 文档 | 状态 | 最后核对 | 用途 |
|---|---|---|---|
| [asr_runtime_installation.md](asr_runtime_installation.md) | active | 2026-12-09 | 托管 ASR 运行时的安装与校验 |
| [high_quality_asr_windows_setup.md](high_quality_asr_windows_setup.md) | active | 2026-12-09 | Windows RTX 5080 高质量 ASR 配置 |

发布流程见 `.github/workflows/app-release.yml` 与 `packaging/windows/`。

## 历史评审与归档

| 文档 | 状态 | 最后核对 | 用途 |
|---|---|---|---|
| [full-code-review.md](full-code-review.md) | historical | 2026-12-09 | 全面代码审查快照（2026-11-29 基线） |
| [lyric_proofreading_ux_review.md](lyric_proofreading_ux_review.md) | historical | 2026-12-09 | 校对模块 UX 复盘快照（2026-10-31） |
| [phase1.3_implementation_plan.md](phase1.3_implementation_plan.md) | historical | 2026-12-09 | PlayerScreen 重构阶段计划（阶段已完成） |
| [reviews/2026-10-30-codebase-and-unmerged-branches-review.md](reviews/2026-10-30-codebase-and-unmerged-branches-review.md) | historical | 2026-12-09 | 代码库与未合并分支评审 |
| [reviews/2026-10-31-recognition-quality-and-ux-deep-review.md](reviews/2026-10-31-recognition-quality-and-ux-deep-review.md) | historical | 2026-12-09 | 识别质量与 UX 深度评审 |
| [reviews/2026-11-07-asr-and-proofreading-review.md](reviews/2026-11-07-asr-and-proofreading-review.md) | historical | 2026-12-09 | ASR 与校对评审 |
| [reviews/2026-11-07-asr-product-followup.md](reviews/2026-11-07-asr-product-followup.md) | historical | 2026-12-09 | ASR 产品后续跟进 |
| [benchmarks/2026-11-14-fusion-fixtures-baseline-0e93b65.md](benchmarks/2026-11-14-fusion-fixtures-baseline-0e93b65.md) | historical | 2026-12-09 | 融合夹具基线（提交 0e93b65） |
| [benchmarks/2026-11-14-fusion-fixtures-current.md](benchmarks/2026-11-14-fusion-fixtures-current.md) | historical | 2026-12-09 | 融合夹具当时的结果 |
| [work_log_archive.md](work_log_archive.md) | archived | 2026-12-09 | 旧工作日志的分阶段导航 |
