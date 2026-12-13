# [2027-01-07 11:00] Drop instrumental marker rows from the online lyric coverage gate

- Scope: P1.4 of the online-proofread judgment plan (`docs/lyric_proofread_judgment_plan.md`): make the reference-coverage gate robust to instrumental/interlude passages. Plain-text lyrics from the lyric sites carry marker rows such as `[间奏]`, bare `间奏`, `(音乐)` and `♪`. Those rows have no sung words, but they entered the alignment as ordinary reference rows: they inflated the `referenceCoverage` denominator (so a song with a long instrumental intro could fall below the 0.35 gate and be reported `noMatch`) and could be inserted into the KTV draft as a missed line. `OnlineLyricSanitizer` now drops marker rows before the lyric is parsed, so the coverage denominator counts only sung rows and the markers never reach the alignment. LRC metadata rows (`[ti:]`, `[ar:]`, `[offset:]` …) and timestamp-only end markers are kept; a parenthetical sung row such as `(你在哪里) 我爱你` is kept. No visible UI change.
- Files:
  - Changed: `lib/features/lyrics/domain/online/online_lyric_sanitizer.dart` (new `_isInstrumentalMark` / `_isNoise` helpers, `_lrcMetadata` guard, drop marker rows in both the empty-text and sung-text branches).
  - New tests: `test/features/lyrics/domain/online/online_lyric_sanitizer_test.dart` (marker rows dropped, LRC metadata/end markers and parenthetical sung rows kept, timed `[间奏]` dropped), `test/features/lyrics/domain/online/online_lyric_matcher_test.dart` (a plain-text lyric with marker rows is accepted and the markers are absent from `input.lines`).
  - `docs/lyric_proofread_judgment_plan.md` (P1.4 marked done), `docs/handoff.md`.
- Validation:
  - No Dart/Flutter SDK in the sandbox: `dart format`, `flutter analyze` and `flutter test` were NOT_RUN locally; they run in the universal Flutter Quality Gate on CI.
  - `git diff --check` passed (no whitespace errors).
  - Manual review of the sanitizer and both test files for syntax and the architecture layer-import contract (domain-to-domain import only).
- Notes:
  - The fix lives in the sanitizer (the single choke point both `OnlineLyricMatcher` and `SongLyricsLookup` use), so the coverage gate and the missed-line insertion are both covered without touching the matcher or the completion planner.
  - `_isInstrumentalMark` removes timestamps first, so a timestamp-only row is still treated as an end marker and kept; only a row whose non-timestamp content is purely markers/punctuation is dropped.
  - Bare marker words are matched literally against `LyricTextCleanupService.annotationWords`; a sung row that merely contains a marker word keeps its other characters and is not dropped.
  - Real-song verification (a project with a long instrumental intro through 一键校对) remains required before tuning the coverage thresholds; the marker drop itself is deterministic and covered by the new tests.
- Commit: Drop instrumental marker rows from the online lyric coverage gate
