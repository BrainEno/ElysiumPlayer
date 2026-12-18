# [2026-12-18 14:50] Add online lyric source self-check and proofread landing statistics

- Scope: round 69, the evidence the judgment plan asks for before any
  P1 threshold is tuned: (1) 联网歌词源自检 — probe LRCLIB / 网易云 /
  酷狗 with one fixed public query and record reachability, latency and
  parse health; (2) 一键校对落点统计 — record where every finished run
  landed with its counts and grey-zone decisions; (3) fold both into the
  existing DiagnosticsReport so they export and copy with everything
  else. The privacy contract is absolute: counts, states and latency
  only — never song titles, lyrics, audio or project content.
  - (1) `OnlineLyricSourceHealthProbe` (domain/online/source_health.dart)
    sends its fixed query (《月亮代表我的心》· 邓丽君) to each configured
    source and classifies answers: ok (candidates parsed, zero is still
    an answer), timeout, or a short failure reason. `SourceHealthSnapshot`
    persists rounds as JSON with fail-closed parsing (a tampered row
    rejects itself and is skipped, never trusted); `SourceHealthTrend`
    derives availability, median healthy latency, consecutive failures
    and a latency-regression flag over the saved history.
  - (2) `ProofreadRunLanding` (domain/proofreading/
    proofread_outcome_journal.dart) is the seven-way landing vocabulary
    (applied / appliedHighConfidenceOnly / nothingToDo / cancelled /
    pasted / error / abandoned) crossed with the seven
    `AutoProofreadLyricStatus` outcomes; error and abandoned carry no
    status. `ProofreadRunRecord` keeps the nine line counts, the
    grey-zone batch decisions (accepted/dropped), whether reference
    review opened, best-candidate coverage ratios and failed source
    names — nothing else. `LyricAutoProofreadFlow` wraps its run in a
    landing record on every path (search loop, fallback dialog, paste,
    preview confirm/cancel, batch apply, reference review, exception),
    and a journal write failure can never fail the run it describes.
  - (3) Two new DiagnosticsReport sections (`online_lyrics`,
    `proofread_outcomes`) collect the same evidence the dialog shows.
    The settings card's 故障排查 gains 联网歌词源自检与校对落点: per-source
    health rows with 「○●●○」 probe history and streak/regression chips,
    the landing distribution with its verdict line, failure ranking,
    the last eight runs, 复制摘要 and 清空记录. Opening it re-probes
    quietly when the newest self-check is over a day old; app start
    warms the same way. A one-line teaser (自检 N/M 源正常 · 校对 X 轮)
    sits on the card itself.
  - The wiring holds the feature lines: the settings surface sees only
    dependency callbacks (no lyrics import, the #232 ratchet is
    untouched); the dialog lives in lyrics/presentation; both file
    stores use the shared `SerialWriteQueue`; the diagnostics assembly
    memoizes one `OnlineLyricDiagnosticsService` so the card, the
    editor's journal and the report read the same files. 清空记录 only
    erases probe results and landing counts — projects, lyrics and
    audio are never in scope.
- Files: lib/features/lyrics/domain/online/source_health.dart (probe,
  snapshot, trend, facade + staleness/teaser extensions);
  lib/features/lyrics/domain/proofreading/proofread_outcome_journal.dart
  (landing vocabulary, record, journal contract, stats with failure
  ranking); lib/features/lyrics/domain/proofreading/
  proofread_outcome_report.dart (the shared content-free wording);
  lib/features/lyrics/data/services/file_proofread_outcome_journal.dart
  and file_source_health_store.dart (bounded, fail-closed, serial-write
  stores) and online_lyric_diagnostics_service.dart (facade impl);
  lib/features/lyrics/presentation/widgets/
  online_lyric_diagnostics_dialog.dart; lyric_auto_proofread_flow.dart
  (run wraps a landing record on every exit); app assembly
  (online_lyric_diagnostics_assembly.dart + diagnostics_assembly
  sections + app_services warm-up); settings card/dependencies/screen
  (callback entry + teaser); three test files (probe classification and
  fixed query, snapshot/trend/stale policy, store round-trip/capacity/
  corrupt recovery, stats, dialog smoke and the summary contract).
- Validation: `50246056346` Flutter Quality Gate ✅（format+analyze+
  全量测试 5700+ 含新增 3 文件 + work_log check）；ASR 四件同轮 ✅
  （`50246056316`/`50246056481`/`50246056294`/`50246056347`）；KTV
  history 与 Transcription queue 两件为路径过滤未触发。首轮全量跑中
  `high_quality_transcription_service_test`（whisper-only SKIPPED）一次
  flake 红，同代码重跑绿，与本改动无耦合（该测试不构造 AppServices）。
  分层与卫生自查双净（presentation→data 零新边、颜色/圆角/字号零字面
  量）；格式按仓约 temp 捕流字节级回灌（本轮 formatter 零改动档）。
  分析修复三轮：data/services 相对导入层级、AppColors 非 const 导致的
  invalid_constant、`clearHistory` 契约漏登记、报告缺 enum 导出库——
  均为编译面修复，不改行为。
- Notes: the probe needs network; a machine offline sees its sources
  fail with 超时/连接 refused reasons, which is honest evidence, not an
  error. The 24-hour staleness window means two sessions on the same
  day share one probe. Landing vocabulary is frozen for the judgment
  plan; if a new fallthrough path appears it must add its landing, not
  reuse one. Windows real-device review of the dialog remains open, and
  the trend/regression heuristics (3+3 median split) are deliberately
  crude until there is real history to tune against.
- Commit: Add online lyric source self-check and proofread landing statistics
