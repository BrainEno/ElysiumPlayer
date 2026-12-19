# [2026-12-18 15:00] KTV export peak safety with limiter, measured evidence, and export self-check

- Scope: round 70, P1「Validate exported mix peaks」/「Define a safe default
  headroom and, if measurements require it, adopt a limiter」. The pre-70
  chain summed voice (up to 2.0) and backing (up to 1.0) with
  `amix normalize=0` straight into 16-bit PCM: in-phase peaks can reach
  3.0 and hard-clip, and the tests only matched filter-argument strings —
  nothing measured a rendered sample. This round makes the export carry
  an explicit peak budget and proves the budget with real renders:
  (1) 默认余量与限幅策略 — `MixHeadroomPolicy` (domain/services/
  mix_headroom_policy.dart): default ceiling −1 dBFS, `alimiter` stage
  appended after `amix` with `level=disabled` (never rides quiet takes),
  「不限幅（旧链）」 kept byte-for-byte for A/B. The legacy filter
  substrings (`volume=…[b]`, `volume=…[v]`, `amix=inputs=2:duration=
  shortest`, `normalize=0`) are preserved verbatim; the limiter only
  appends after `[m]`. (2) 峰值实测 — `AudioPeakAnalyzer` +
  `PeakAccumulator` (sample peak, inter-sample estimate, clipped samples,
  longest clip run, RMS, per-channel, duration) measure the rendered
  `mix.wav` through `Pcm16WavReader` (chunk-tree RIFF walk, `scanFile`
  streaming for long takes) and `ExportPeakVerifier` (passive: never
  re-renders, never fails the export it describes; unmeasurable files
  keep the honest verdict 「峰值未测量」). `KtvRecordingSession` gains
  `mixPeakStats` + `mixPolicy` (provenance) with legacy-manifest-compatible
  parsing. The take result sheet shows the verdict line; old takes are
  re-measured on open and via 为旧混音补测峰值 batch action; the choice
  稳妥（限幅）/旧链 persists through `FileKtvExportPreferenceStore`.
  (3) 合成夹具与真渲染回归 — `Pcm16ToneBuilder` + `MixFixtureMatrix`
  (in-phase, hot gain, out-of-phase, transient, quiet, hot-voice) with
  `tool/mix_peak_eval.dart` (--analyze-only reference-model mode, baseline
  write/compare) and the FFmpeg-rendered regression test: legacy must
  actually clip the worst fixtures (fixture sanity), the default chain
  must hold ≤ ceiling with zero clips, quiet takes must stay quiet
  (`level=disabled` contract), and duration/alignment must not move
  (duration delta + `MixAlignmentProbe` onset probe). Diagnostics gains
  `ktv_export_peaks` (counts and dB numbers only).
- Files: lib/features/player/domain/services/audio_peak_analysis.dart,
  mix_headroom_policy.dart, mix_reference_model.dart,
  mix_alignment_probe.dart; data/services/pcm16_wav_reader.dart,
  pcm16_tone_builder.dart, export_peak_verifier.dart,
  file_ktv_export_preference_store.dart; domain/models/
  ktv_recording_session.dart (stats + policy fields, tolerant parse);
  data/services/local_ktv_recording_service.dart (policy in
  buildKtvMixFfmpegArguments, post-export verification, remeasureMix,
  preference methods) + domain/services/ktv_recording_service.dart +
  timed_ktv_recording_service.dart; presentation/widgets/
  mix_peak_stats_line.dart + ktv_take_result_sheet.dart (guard selector,
  verdict line, auto remeasure) + ktv_take_history_sheet.dart (dense
  verdict row, batch remeasure); app/diagnostics_assembly.dart +
  app_services.dart (ktv_export_peaks); tool/mix_peak_eval.dart; seven
  test files (analyzer/accumulator, reader round-trip, policy contract,
  reference model, injected verification, alignment probe, FFmpeg render
  matrix) plus fixture fakes updated for the new interface members.
- Validation: temp 分支格式 wf 字节级回灌；Flutter Quality Gate format+
  analyze+全量测试+work_log check；FFmpeg 真渲染矩阵在 CI ubuntu 自带
  ffmpeg 上真跑（本机无 ffmpeg 的机器整组自跳，`--analyze-only` 模式仍
  可复核解析预言）；注入流契约测试守住「假档=unmeasured、导出永不因
  测量失败、失败时 mixedOutputPath 保持 null、Unicode 路径独立参数、
  进程中改名/收藏合入」五个既有约定不回退。
- Notes: the inter-sample peak is a 4× linear estimate labelled as such
  everywhere it is shown — not a certified true-peak meter. The limiter
  is time-preserving and touches only the rendered mix; the original
  stems (mic stem, backing) are never modified or deleted (P0 hardening).
  The reference model (`MixReferenceModel`) is the pure-Dart half of the
  evidence: it predicts the pre-clamp peak and clip counts without
  FFmpeg, which is why the default is a limiter at all. Windows
  real-device audio review remains out of scope, as before.
- Commit: KTV export peak safety with limiter, measured evidence, and export self-check (round 70)
