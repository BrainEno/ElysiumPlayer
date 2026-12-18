# [2026-12-18 11:23] Correlate ASR engine spans under recognition traces

- Scope: Add OpenTelemetry-shaped trace/span correlation to recognition timings and project the real ASR engine lifecycle ledger into child spans. Keep identifiers opaque and omit free-form engine details that may contain paths or user content.
- Files: docs/diagnostics.md; docs/log/entries/2026-12-18-1123-asr-trace-correlation.md; lib/core/diagnostics/operation_timings.dart; lib/core/diagnostics/trace_context.dart; lib/features/transcription/data/services/timed_transcription_service.dart; test/core/diagnostics/operation_timings_test.dart; test/features/transcription/timed_transcription_service_test.dart.
- Validation:
  - dart format (5 changed Dart files) => passed.
  - dart analyze (5 changed Dart files) => passed, no issues.
  - flutter test test/core/diagnostics/operation_timings_test.dart test/features/transcription/timed_transcription_service_test.dart => passed, 22 tests.
  - Full flutter analyze => reports 193 existing info-level lints across the repository and exits 1; no diagnostics were reported in changed Dart files.
  - git diff --check => passed.
- Notes: Trace coverage currently includes the top-level ASR recognition operation and engine lifecycle spans only; vocal separation, language detection, vocal checks, gap filling, project commit, and Agent development sessions are not yet traced. Samples use the existing in-memory recent-20 retention and are included in the user-exported diagnostics report. No lyrics, audio, paths, project identifiers, or free-form engine details are copied into spans.
- Commit: Add correlated spans for ASR recognition runs
