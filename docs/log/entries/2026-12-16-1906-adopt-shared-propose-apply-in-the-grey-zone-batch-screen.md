# [2026-12-16 19:06] Adopt shared propose/apply in the grey-zone batch screen

- Scope: round 66, the D-091 tail item the judgment plan §6 named as the
  next small step: the P1 grey-zone batch screen still ran its own
  forced-keys replay (`OneClickProofreadUseCase.build(
  acceptedSuggestionKeys)`), its own insertion-timing and
  timeline-conflict cascade, and its own backup/provenance shape. The
  accepted suggestions now compile into the shared propose/apply
  vocabulary and land through the same `ProofreadProposalApplier` an MCP
  agent's decisions take (D-095).
  - Vocabulary: an accepted suggestion becomes a `ProofreadRowDecision`
    (correction → replace, insertion → insert) with the reason
    `batch-suggestion:<key>`; one backup snapshot (backup base = the
    pre-proofread document, so one undo restores both passes) plus one
    provenance record (actor `user:batch`, evidence = candidate source
    and title). The forced-keys replay is retired outright.
  - Mapped insertion spans ride a new injection channel
    (`ProofreadProposalApplier.apply(insertionSpans:)`, keyed by decision
    index): the batch injects the alignment's mapped span so the pinned
    timing survives; the agent path keeps mid-gap interpolation and
    never authors timing (D-052). `ProofreadSuggestion` now carries the
    apply identity (target/anchor line id, mapped span and its
    provenance), captured from the id-assigned universe the pass runs in.
  - Timeline equivalence chain: injected spans go through the timeline
    auto-repair (only estimated/interpolated insertions redistribute;
    reference-timed and local rows never move; manual rows are
    protected), then the same timeline validator accepts the result; a
    still-broken timeline drops this batch's insertions only (the old
    cascade's first stage — the safe rows were already committed by the
    first pass) and records `rejectedTimelineConflict`.
  - Unchanged UX: `灰区建议已应用（N 条）；M 条补行与时间轴冲突。` keeps
    its counts-and-message contract, manual rows stay untouched, and the
    batch apply is still the second undoable change in the editor.
- Files:
  - domain `proofread_suggestion_batch_applier.dart` (new compiler/applier),
    `proofread_proposal.dart` (insertionSpans channel + status enum),
    `one_click_proofread_suggestions.dart` (apply-identity fields),
    `one_click_proofread_use_case.dart` (build-site fields,
    `manualLineIds` on the result, forced path retired),
    `auto_proofread_service.dart` (`applySuggestionBatch` replaces
    `applySuggestions`); presentation `lyric_auto_proofread_flow.dart`
    (grey-zone branch compiles and applies through the shared path).
  - tests `one_click_proofread_suggestion_batch_test.dart` (rewritten to
    the new path with equivalence assertions — texts, mapped insertion
    span 30500–36000ms, both provenance records — plus manual-row
    rejection and timeline-conflict drop cases),
    `proofread_proposal_test.dart` (span-injection apply case). The flow
    widget tests run the real chain end to end and keep their
    '灰区建议已应用（2 条）' and two-undoable-changes assertions.
- Validation:
  - 自动化测试证明: CI 台账（9 run）：49881940408 ❌format（proposal
    循环行）→49882733787 ❌format（temp 动作缺 pub get 出矮式产物、只
    取一档）→49884281636 ❌analyze（flow evidence 恒假三元
    dead_code）→49885031481 ⤫取消（被下一推取代）→49885162663 ❌测试
    （冲突测旧夹具 6 s 大窗被 repair 整治→早退 status=applied）→
    49888560729 ❌测试（keptDecisions 空回退文档已修、夹具 UUID 宇宙
    失配仍在）→49891334006 ❌format（夹具重写未格式）→49892912896
    ❌测试（外部 assignMissingLineIds 与 applier 内部两次发号失配→
    rejectedMissingRow）→49895772121 ✅（0781b40）。批次套件 4 测+
    proposal 注入用例+全量 5722 绿。
  - 代码审查推断: corrections are text-only (the batch always ran with
    applyReferenceTiming=false); insertion spans are injected verbatim
    and only redistributed when the repair can fit them between fixed
    anchors; one backup per apply restores the pre-proofread document;
    manual rows reject through the same `rejectedManualEdit` accounting
    the agent path uses; MCP tools, the pinned strings and the first
    pass's behavior are untouched.
  - Windows 实机待验证: accept a mixed correction+insertion batch on a
    real project, undo once and confirm both the first pass and the
    batch revert together; confirm the inserted row plays at its mapped
    span.
- Notes:
  - The replay-only result shape (`merged.correctedLines` re-derived
    counts, re-built suggestions) is retired with the replay; the batch
    reports through the applier's outcomes (appliedCount/droppedCount),
    keeping the user-visible message contract.
  - A batch whose insertions break the timeline now still lands its
    replacements (the old replay could reject the merged pass wholesale
    in a rare third cascade stage); strictly more of the user's choices
    survive, and every drop is reported.
  - Real-agent MCP interop and the Windows device passes remain
    human/device territory; handoff.md stays at its round 57 snapshot by
    standing constraint.
- Commit: Adopt shared propose/apply in the grey-zone batch screen
