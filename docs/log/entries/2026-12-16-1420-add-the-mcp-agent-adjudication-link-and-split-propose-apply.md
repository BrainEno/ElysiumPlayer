# [2026-12-16 14:20] Add the MCP agent adjudication link and split propose from apply

- Scope: round 62, the P2 break of the judgment plan
  (`docs/lyric_proofread_judgment_plan.md` §5–6, D-091), following the P1
  batch screen (D-090). Plan step 3+4 land together: a shared propose/apply
  primitive, and an in-app MCP server a local agent connects to so grey-zone
  adjudication stops costing human eye-time.
  - `proofread_proposal.dart` (new): the shared decision vocabulary
    (replace/keep/insert/delete by line id, each with a reason) and
    `ProofreadProposalApplier`. Decisions carry no timing fields by type, so
    the timeline stays the recording's own (D-052); manually edited rows are
    never modified and rejections are reported per row. Every apply writes
    one backup snapshot in the existing `kReferenceAlignmentBackupKey`
    shape, so the existing `ReferenceAlignmentRestoreService` is the
    one-step undo, plus one `agentProofread` provenance record naming the
    actor, the evidence, and each decision's reason and outcome. Inserted
    rows get a mid-gap interpolated time; the agent never authors
    timestamps.
  - `lib/core/mcp/mcp_server.dart` (new): a hand-rolled Streamable HTTP
    JSON-RPC 2.0 server on `dart:io` (no new packages — pub.dev is
    unreachable in this project's build environment). Binds 127.0.0.1
    only, mints one bearer token per start (401 without it), keeps a single
    `Mcp-Session-Id` after `initialize` (404 for stale sessions), speaks
    JSON over POST, answers GET with 405 and DELETE with 204.
  - `agent_adjudication_tools.dart` (new): the seven §5.1 tools —
    list_projects, get_draft, search_online_lyrics, evaluate_candidate,
    get_row_diff, propose_corrections, apply_proposal. Search reuses the
    一键校对 site stack; evaluate and row diffs reuse
    `ApplyReferenceAlignmentUseCase.prepare` and `CharacterDiffService`, so
    the agent judges the same evidence the app does. propose_corrections
    validates rows up front (manual-edit and missing-row rejections) and
    holds the batch in memory; apply_proposal commits through
    `updateProjectIfUnchanged` with an expected revision — conflicts
    surface as revision-conflict errors and nothing is written.
  - `agent_mcp_service.dart` (new) plus the settings 本地代理接入 card
    (new, copy-isolated): start/stop with endpoint and one-shot token shown
    for the local agent. `SettingsScreenDependencies.agentMcp` is nullable
    and hides the card when null.
  - Timeline policy unchanged (D-052): apply_reference_timing is false by
    construction — replace/keep/delete keep local row timing and insertions
    interpolate inside the local gap.
- Files:
  - New: `lib/core/mcp/mcp_server.dart`,
    `lib/features/lyrics/domain/proofreading/proofread_proposal.dart`,
    `lib/features/lyrics/domain/proofreading/agent_adjudication_tools.dart`,
    `lib/features/lyrics/domain/proofreading/agent_mcp_service.dart`,
    `lib/features/settings/presentation/widgets/agent_mcp_settings_card.dart`,
    `lib/app/agent_mcp_assembly.dart`, `test/core/mcp/mcp_server_test.dart`,
    `test/features/lyrics/domain/proofreading/proofread_proposal_test.dart`,
    `test/features/lyrics/domain/proofreading/agent_adjudication_tools_test.dart`.
  - Changed: `settings_screen_dependencies.dart` (nullable `agentMcp`),
    `settings_screen.dart` (本地代理 group),
    `transcription_assembly.dart` (service wiring), `docs/decisions.md`
    (D-091), `docs/lyric_proofread_judgment_plan.md` (§5/§6 status).
- Validation:
  - No Dart SDK in the sandbox; the branch CI chain is the only
    verification surface. Flutter Quality Gate runs for this round:
    `49735266560` (2m50s, exit 1) — dart format would change 7 files
    (hand formatting drift); `49738396178` (exit 1) — analyze: 6 errors
    (`prepare(protectedLineIndices:)` wants `Set<int>` row indices, not
    id strings; `Mcp-Session-Id` header needs a non-null value; a nullable
    `currentProject.revision`; an undefined test import); `49739088968`
    (exit 1) — analyze: one unused import warning (warnings are fatal);
    `49739861077` (7m, exit 1) — 6 tests red, three root causes: the
    proposal applier returned the pre-edit document when a batch contained
    no insertions (replace/delete never materialized) and left inserted
    rows without ids; the HTTP test helpers posted JSON as latin1 so any
    Chinese argument threw a FormatException (green tests had been
    ASCII-only); the settings card styled error text with the fill red,
    which the pinned contrast contract forbids (`errorText` is the text
    tone); `49742801681` (7m30s, exit 0) — green. The formatter's exact
    output was captured through two temporary workflow edits
    (`49736426880`, `49736988882`, `49737835294`, each reverted in the
    final tree): the first attempt formatted without `flutter pub get`
    and produced a 255-file false delta, the corrected capture matched
    the gate's 7 files byte-exactly.
  - This round adds 5 protocol tests (token refusal, initialize plus tools
    list, call with isError and JSON-RPC errors, GET and DELETE session
    rules, stale session 404), 5 apply-primitive tests (replace keeps
    local timing, insert interpolates inside the gap, keep-all writes
    nothing, manual and missing rejections, backup round-trip through the
    existing restore service with provenance), and 4 end-to-end tool tests
    over real HTTP (list and get with manual flags, search, evaluate and
    row-diff evidence, propose validation with revision-guarded apply,
    and unknown-proposal errors). No pinned copy was changed.
  - Windows 实机待验证: an external MCP client's Streamable HTTP handshake
    compatibility; one full seven-tool round driven by a real agent; how
    clients store the one-shot token.
- Notes:
  - No new dependencies by necessity: pub.dev is unreachable and the
    lockfile cannot be regenerated here, so the MCP transport is hand-rolled
    on `dart:io` per §5.2's placement (app = server, local agent = client).
  - The proposal vocabulary is shared with the P1 batch screen's future
    reuse (§6 step 3); this round defines it and drives it from the tools.
    The batch dialog still runs its own `applySuggestions` semantics
    (forced keys, second undoable change); migrating it onto the shared
    applier would churn merged tests and is left for a small later step.
  - Revision-guarded writes and the single-undo backup follow the same
    shapes as the P0 apply surface, so 撤销 stays one consistent action.
  - P1 thresholds unchanged; noMatch 降级 untouched.
- Commit: Add the MCP agent adjudication link and split propose from apply
