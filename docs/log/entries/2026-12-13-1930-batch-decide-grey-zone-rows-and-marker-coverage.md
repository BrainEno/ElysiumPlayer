# [2026-12-13 19:30] Batch-decide grey-zone rows and drop marker rows from coverage

- Scope: round 61, the P1 break of the judgment plan
  (`docs/lyric_proofread_judgment_plan.md` §4, D-090), following the export
  loop (D-089). One batch decision screen replaces the per-row review
  treadmill, and instrumental marker rows stop drowning the online match.
  - Grey-zone rows (0.5 ≤ similarity < 0.8) and confirmation-needed missing
    rows become `ProofreadSuggestionBatch` suggestions built inside
    `OneClickProofreadUseCase.build` (same snapshot discipline as the P0
    change set): corrections carry the row's diff evidence, insertions carry
    position and mapped timing; structural-mismatch rows and manually edited
    rows stay out and remain in 建议复核.
  - `auto_proofread_suggestion_batch_dialog.dart` (new, copy-isolated from
    the pinned `auto_proofread_dialogs.dart`): one screen, default all
    checked, three decisions 全部接受 / 逐条否决 / 接受并保存 plus 暂不处理,
    with the unlisted remainder called out in the subtitle.
  - Accepting replays the same pass with `acceptedSuggestionKeys` forced in
    (`AutoProofreadService.applySuggestions`), delivering one merged document
    as the second undoable change labelled 应用灰区建议. Insertions dropped
    by the timeline guard are reported by count, never silently. Protected
    row indices are snapshotted before the first apply so shifted lines are
    never mistaken for manual edits.
  - `OnlineLyricMatcher.evaluate` referenceCoverage numerator and denominator
    both exclude annotation-only reference rows (deviating from the plan's
    "denominator only" note, so marker rows cannot pair-inflate the score);
    an all-marker lyric scores 0.0 and is refused. Judgment reuses
    `LyricTextCleanupService.isAnnotationOnly`.
  - Timeline policy unchanged (D-052): corrections keep local row timing;
    insertions keep the existing completion semantics.
- Files:
  - New: `lib/features/lyrics/domain/proofreading/one_click_proofread_suggestions.dart`,
    `lib/features/lyrics/presentation/auto_proofread/auto_proofread_suggestion_batch_dialog.dart`,
    `test/features/lyrics/domain/proofreading/one_click_proofread_suggestion_batch_test.dart`,
    `test/features/lyrics/domain/online/online_lyric_matcher_marker_test.dart`,
    `test/features/lyrics/presentation/auto_proofread/auto_proofread_suggestion_batch_dialog_test.dart`.
  - Changed: `one_click_proofread_use_case.dart` (suggestion build, forced
    keys, timeline retries keep safe insertions), `auto_proofread_service.dart`
    (`applySuggestions`), `lyric_auto_proofread_flow.dart` (batch exit),
    `online_lyric_matcher.dart` (marker exclusion),
    `test/.../online_lyric_test_support.dart` (`greyNightFlightDraft`
    fixture), `test/.../lyric_auto_proofread_flow_test.dart` (+2 tests),
    `docs/decisions.md` (D-090), `docs/lyric_proofread_judgment_plan.md`
    (P1 status).
- Validation:
  - No Dart SDK in the sandbox; the branch CI chain is the only verification
    surface. Flutter Quality Gate runs for this round:
    `49108103478` (35s, exit 1) — work-log preflight: PR-phase entries must
    use the legacy Commit line (no backticks) since the subject is not on
    `origin/main` yet; `49109086056` (35s, exit 1) — `dart format` would
    change 4 files (record-return helper deleted as dead code, collection
    literals collapsed to one line, adjacent strings split after `=`);
    `49109559792` (1m11s, exit 1) — analyze: 4 errors in the batch dialog
    (`CharacterDiffType`/`segment.type`/`segment.isEqual` is the real diff
    API, not the assumed `CharacterDiffSegmentKind`); `49109990590`
    (6m0s, exit 1) — 4 tests red: one P0 regression (uncertain count in
    degraded mode used the emptied local set instead of
    `selection.safeMissingReferenceIndices`) plus rich-text finder and
    marker-fixture issues in the new tests; `49111588557` final attempt
    (7m46s, exit 0) — green after one rerun, the first attempt tripped the
    pre-existing timing flake in
    `http_media_hub_lifecycle_test.dart: overlapping startSharing calls
    leave one running session` (transfer feature, untouched this round).
  - Automated proof (tests added this round): 3 domain tests (suggestion
    production, merged replay with local timing kept, protected-row
    exclusion), 3 matcher tests (marker denominator, all-marker refusal,
    `isAnnotationOnly`), 4 batch-dialog widget tests (default-all, per-row
    veto, accept-all/dismiss, leftover note), 2 flow tests (accept=second
    change, 暂不处理 leaves state). No pinned copy was changed.
- Notes:
  - Coverage numerator exclusion is intentional (D-090): excluding only the
    denominator would let marker rows pair-inflate the matched count.
  - Suggestion band reuses the existing constants (0.5 pair floor, 0.8
    auto-replace threshold); threshold tuning stays a Windows field-study
    item per the plan's §6 note.
  - P2 (MCP 裁决移交) untouched; propose/apply refactor remains the
    planned bridge before it.
- Commit: Batch-decide grey-zone rows and drop marker rows from coverage
