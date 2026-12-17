# [2026-12-17 07:47] Propose fragment merges for pause-cut lyric lines

- Scope: round 67, the independent proposal form D-094's status line left
  for later ("单行只拆一次……不做碎片合并——合并属独立提案形态，留后续"):
  the inverse of the T5 line-break split. Where a recogniser pause glued
  two sung lines into one row, T5 proposes the split in the proofread
  review; where a recogniser pause cut one sung line into a fragment,
  nothing in the review chain said so — the merge only existed in the
  editor's manual 整理断行 tool. The review now carries fragment-merge
  proposals as first-class review items (T6).
  - One heuristic, one vocabulary: the proposals reuse the editor tool's
    fragment detection verbatim (`LyricStructureAdvisor`'s mergeFragment
    suggestions: sung weight ≤ 2 or duration < 700 ms, silence ≤ 350 ms,
    merged row still fits a line, empty/boilerplate/annotation/
    "建议补入" rows excluded) and its row-merge construction
    (`LyricLineStructureService.merge`: earlier row's id survives, union
    span, weaker confidence, word timing concatenated, language-aware
    text join). The manual tool and the review can never disagree.
  - Proposal shape mirrors T5: the earlier row carries
    `ProofreadLineResult.mergeProposal` (merged line + absorbed index),
    the fragment's own review item is suppressed at assembly, and the
    review item gains `absorbedSourceIndices` — accept replaces both rows
    with the merged row, reject restores both rows in draft order, one
    checkbox one fate. Reason `ProofreadReason.fragmentMerge`, forced
    amber, `proposedDocument` untouched, never auto-applied.
  - Conservative gates: a pair is dropped when either row carries a T5
    split proposal (one row is touched by at most one structural proposal
    form); protected rows are skipped by the advisor as before; the
    composer's absorption gate consumes the absorbed row whether the item
    is accepted or rejected so no restore segment or other item can emit
    it twice.
- Files: domain `lyric_line_merge_analyzer.dart` (new),
  `proofread_result.dart` (reason enum + mergeProposal),
  `asr_first_pipeline.dart` (post-loop mapping, absorbed-row reasons
  folded into the merge item), `proofread_review_proposal.dart`
  (absorbedSourceIndices), `proofread_review_assembler.dart`
  (suppression + mapping), `proofread_document_composer.dart`
  (absorbed semantics); presentation `lyric_review_strings.dart`;
  tests `lyric_line_merge_test.dart` (new — analyzer heuristics, pipeline
  carrying, assembly mapping, composer atomic accept/reject, reusing
  `expectProofreadPipelineInvariants`) and `lyric_review_strings_test.dart`
  (exhaustive labels map). The MCP catalogue, the grey-zone batch screen,
  the editor 整理断行 tool and pinned strings are untouched.
- Validation:
  - 自动化测试证明: CI 台账（4 run）：50004541022 ❌work-log
    （`work_log_index.md` 快照行未随最新生效日更新到 2026-12-17）→
    50005503264 ❌format（assembler/test 重排缩进，temp 捕字节流回填）→
    50006579852 ❌测试（并集测的 timingConflict 由头需 audioDuration
    在场，夹具补参）→ 50008786400 ✅（a5df208）。测试面：合并套件
    7 测（分析器 4+管线 3）+装配/合成 4 测+穷举表+全量 5733 绿。
  - 代码审查推断: proposals carry no timing authorship — the merged span
    is the union of the two rows' own spans and playback stays local
    (D-052); the earlier row's identity survives so manual-edit marking
    and provenance keys stay meaningful; protected rows can never enter a
    pair; the split/merge exclusivity keeps one row under one structural
    proposal form; proposedDocument stays verbatim, so every shared
    pipeline invariant holds unchanged.
- Notes: the fragment heuristic is weight/duration based and can only
  guess; every merge is amber-confirmed, never auto-applied, and does not
  claim accuracy gains. Merge direction is the advisor's existing
  "closer neighbour in time" rule folded into the earlier row. The
  real-device review flow remains Windows-device territory.
- Commit: Propose fragment merges for pause-cut lyric lines
