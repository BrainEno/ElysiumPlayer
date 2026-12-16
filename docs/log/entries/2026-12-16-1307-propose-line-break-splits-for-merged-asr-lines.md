# [2026-12-16 13:07] Propose line-break splits for merged ASR lines

- Scope: round 65, the lyric proofreading v2 T5 tail item (D-094):
  ASR often merges two sung phrases into one line, leaving a wide pause
  between the words. The asrFirst pipeline is a conservative layer that
  never rewrites text or timestamps, so the fix is not an automatic
  re-break but an explicit, separately timed proposal on the amber
  review queue — nothing applies without the user's tick.
  - `LyricLineBreakAnalyzer` (pure) finds one split per eligible line:
    words must match back to the text (cursor walk), the chosen pause
    between words is the qualifying one nearest the text middle
    (gap ≥ 600ms, both halves ≥ 6 characters and ≥ 0.30s), trailing
    separators fold into the first half, and word timings travel with
    their halves. Thresholds live in `ProofreadConstants`.
  - The proposal rides the row as review data
    (`ProofreadLineResult.splitProposal`): the draft text is preserved
    byte-for-byte and `proposedDocument` is untouched; a split row is
    forced amber with `ProofreadReason.lineBreakSplit`. Both
    forced-alignment branches pass `result.lines` through unchanged, so
    the payload survives `ForcedAlignmentProofreadService.buildReview`.
  - The assembler maps the split to one atomic review item:
    `extraProposedLines` carries the second half beside the first, one
    tick for both (the composer's one-consumption-per-draft-row guard
    still holds the 1:1 mapping; extras insert with a null proposal
    index and stay out of the per-proposal output index map). The
    review card previews both halves (`displayProposedLines`) with each
    half's suggested time.
  - The composer applies atomically: accept replaces the row with the
    first half and inserts the extras in order; reject restores the
    original line whole. asrFirst never touches the global offset (the
    offset-reset branch is referenceFirst-only).
- Files:
  - domain `lyric_line_break_analyzer.dart` (new),
    `proofread_constants.dart` (three split thresholds),
    `proofread_result.dart` (lineBreakSplit reason + splitProposal),
    `proofread_review_proposal.dart` (extraProposedLines +
    displayProposedLines), `asr_first_pipeline.dart` (proposal hook),
    `proofread_review_assembler.dart` (atomic item mapping),
    `proofread_document_composer.dart` (atomic extras application);
    presentation `lyric_review_strings.dart` (reason label),
    `lyric_proofread_dialog.dart` (split preview + per-half times).
  - tests `lyric_line_break_test.dart` (analyzer heuristics, pipeline
    carry, assembler mapping, composer atomic apply/reject) reusing the
    shared T7a/T7b `expectProofreadPipelineInvariants`.
- Validation:
  - 自动化测试证明: CI 台账（branch `arena/4c33e48d-lyric-forge-ktv`）:
    49804240642 ❌ format（analyzer/test/dialog 3 文件超宽折行）→
    temp 捕字节流（49804525909 ❌ setup 通道不匹配致 pub get 65；
    49804946670 ✅ 换用仓内 `setup-flutter` 合成动作后 bot
    `59364ca` 落格式字节，tmp workflow 已剔终树）→
    49805462283 ❌ analyze（中点距离 double 误赋 int，改整数
    `2*|左长-中点|`）→ 49806341147 ❌ 2 测红/5718
    （`lyric_review_strings_test` 穷举映射补 lineBreakSplit 案；
    管线测试夹具两行时间重叠破 I3，改单行）→ 49808192225 ✅ 全绿；
    终证 run 回填于 PR 台账。
  - 代码审查推断: split halves keep I1/I2 shape by construction
    (first.end ≤ second.start from the pause, both halves ≥ 0.30s);
    fresh line ids come from the composer's assignMissingLineIds and
    timingProvenance prunes the dropped original id; pinned strings
    (auto_proofread_dialogs/character_diff_service L445-470,
    timestamp_corrections.md) untouched; MCP catalogue and the batch
    proofread screen untouched.
  - Windows 实机待验证: an over-long merged line splits in the review
    dialog, both halves play back with their own word timings after
    acceptance, and reject restores the original row.
- Notes:
  - One split per line per run — no recursive re-breaks and no merge
    proposals for fragment lines; merging is a separate proposal shape
    and stays out of this round.
  - A split is a heuristic suggestion (pause between words), never an
    accuracy claim; everything lands amber for explicit human review,
    per the v2 contract that no proposal applies automatically.
  - The failed #319 acceptance window (closed 2026-12-09, original
    acceptance complete) and real-song benchmarking (human territory)
    are out of scope by plan, and handoff.md stays at its round 57
    snapshot by standing constraint.
- Commit: Propose line-break splits for merged ASR lines
