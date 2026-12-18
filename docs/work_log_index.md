# Work Log Index

> Navigation snapshot through 2026-12-17. Verify Git/current code before treating follow-up notes as unresolved.

## Read order

1. Read `AGENTS.md` and this index.
2. Read only the 1–3 relevant entry files in `docs/log/entries/` (`Get-ChildItem docs/log/entries | Sort-Object Name`).
3. Search `docs/log/entries/` or `docs/work_log_archive.md` by topic/date only when older history matters; never load the whole directory.
4. Resuming an interrupted session? Read `docs/handoff.md` first, then this index.
5. Check `git status --short` and diffs before editing.

## Log layout

- `docs/log/entries/<yyyy-mm-dd-hhmm>-<slug>.md` — one immutable file per completed task; bodies live here, never moved or deleted.
- `docs/work_log.md` — **generated** active summary (newest 8 entries). `dart tool/work_log.dart write` regenerates it, syncs the index snapshot date, and maintains archive links for aged-out entries; verify with `dart tool/work_log.dart check`. Do not hand-edit.
- `docs/work_log_archive.md` — stage-grouped navigation for older entries, plus an automatically maintained fallback section for references not yet grouped by stage.
- `docs/decisions.md` — durable decisions that still bind future work.
- `docs/handoff.md` — single-slot interruption handoff; overwrite before ending a session.

## Recent work areas

- **Player UI sharpening and agent proofreading (2026-12-17):** seven screenshot-driven fixes land in one round — one-typeface leak fixes, centred transport controls, a lyric display button (默认显示 ⇄ 滚动歌词), a centred now-playing row icon, an aligned and pruned proofread menu, 重跑识别 engine buttons with a reviewable candidate flow, and the MCP workbench that shows what the local agent does (D-097). See the [2026-12-17 17:30 entry](log/entries/2026-12-17-1730-sharpen-player-ui-and-hand-proofread-to-agent.md).

- **One-click proofread P0 (2026-12-12):** every pass now previews its per-row word-level diffs before saving with one confirmation, the noMatch fallback can salvage high-confidence rows without inserting anything, and pass errors surface instead of dying silently (D-088). See the [2026-12-12 12:10 entry](log/entries/2026-12-12-1210-preview-one-click-proofread-changes-before-saving.md).

- **Online-proofread decision gap (2026-12-11):** the 一键校对 domain pipeline (search → matcher → safe-batch apply, local timeline kept) is complete; the plan closes a silent-exception hole in `_runProofreadPass`, adds pre-apply word-diff previews and batch grey-zone decisions (P1), and proposes an in-app MCP server so the user's local agent makes the semantic calls over the same propose/apply primitives (P2). See the [judgment plan](lyric_proofread_judgment_plan.md) and the [2026-12-11 16:30 entry](log/entries/2026-12-11-1630-map-online-proofread-decision-gap.md).

- **Editor strip spacing and row audition (2026-12-11):** the 校对 page control strip is grouped (playback / review / timing / proofreading) with the D-087 `AppSpacing` group rhythm and token-only padding; the row audition button now loads the audio before playing, so a restored session (queue filled, nothing loaded) no longer leaves it dead, and every audition click ends in playback or a visible message. See the [2026-12-11 14:30 entry](log/entries/2026-12-11-1430-editor-strip-spacing-and-row-audition-fix.md).

- **Reference ForcedAligner review (#319):** V2 supports separately selected reference alignment times and bounded absolute-time audition on the verified active local audio source; audio/project checks are point-in-time, and real-audio accuracy and native accessibility remain open.

- **Automatic V2 evidence (#319):** a metadata-only preview preselects a complete, source-hashed single-input pair when its primary matches the current draft; the user-confirmed load still rechecks project revision, selected audio bytes, offsets, engines, and draft. For Whisper secondary runs, the bounded raw-JSON parser is shared with recognition and its artifact is used only when every parsed line matches the verified embedded snapshot; missing or stale artifacts fall back to that snapshot. Non-matching drafts and complete chunk snapshots remain explicitly read-only and never enter current-draft consensus. The preview is not authorization, file lock, model verification, or evidence of recognition accuracy; real-song validation keeps #319 open.

- **Reference alignment extraction (#323):** a domain use case prepares review and materializes confirmed changes with backup and provenance; timeline confirmation and revision guards remain UI responsibilities. Editor size and complete UX audit remain.

- **Reference proofreading extraction (#323):** a domain plan prepares and applies text-only or evidence-backed corrections; reference alignment and proofreading now check editor revisions across modal waits. Other editor flows and screen size remain follow-up work.

- **V2 proofreading orchestration (#323):** strategy, protection, alignment requests, and review assembly now have a UI-independent use case. Other editor flows, screen size, and full UX audit remain open; reference timing is selected independently from text and verified before application (#319).

- **Fusion timing snapshots:** dual-engine output records exact-text hashes and fusion-specific realignment flags; aligned input remains unknown, and consumers must validate the snapshot against current rows. No automatic alignment or playback certification. See [timing evidence](log/entries/2026-11-07-2054-record-fusion-timing-evidence.md).

- **V2 stale proposal guard:** editor mutations and history restoration advance an in-memory revision; asynchronous V2 proposals are discarded on mismatch and only one run is allowed per editor. See [F-01 guard](log/entries/2026-11-07-2053-guard-proofread-editor-state.md). Other asynchronous edit flows need separate audit.

- **ASR segmentation safety:** shared secondary segments remain review-only, and overlap chunk merging preserves the restrictive candidate. Candidate evidence now records individual secondary segment times and chunk origin; cross-chunk matching is not yet implemented. See [segment evidence](log/entries/2026-11-07-2047-record-secondary-asr-segments.md) and [chunk review safety](log/entries/2026-11-07-2048-preserve-shared-asr-chunk-review.md). Real-song accuracy remains unmeasured.

- **ASR installation safety:** preflight cancellation and a per-caller installation lease wrapper are tested; the wrapper has no production callers, and shared-caller cancellation and app-scoped installation leases remain unconnected. See [installation ownership](log/entries/2026-11-07-2050-coordinate-asr-installation.md), [preflight cancellation](log/entries/2026-11-07-2051-asr-install-preflight-cancellation.md), and `docs/handoff.md`.

- **Immersive KTV chrome lifecycle:** App-level chrome notifications must occur after route mount/dispose frames so a child route cannot mark an ancestor `ValueListenableBuilder` dirty while the tree is building. Regression coverage is in `immersive_ktv_recording_test.dart`.
- **Phase 4.5 CI workflow simplification:** the ASR client-only, transcription execution-failure, transcription readiness, transcription settings, and root widget focused workflows are removed because the universal Flutter Quality Gate runs their analyze/tests; native, KTV recovery, runtime-release, and icon workflows remain for separate audits.
- **Phase 4.4 editor/player state:** editor document state is observable through a local Provider/Selector scope; desktop playback chrome reuses its existing session snapshot in queue/mode controls, while services remain the only playback state source. See the newest work-log entry and the updated deep review; recognition algorithms are untouched.
- **Dashboard empty/retry coverage (#223):** `DashboardScreen` accepts optional repository/player/queue collaborators so widget tests can cover empty playback/history/project states and the recent-project error→retry→empty path without initializing the global service locator. This is a focused first slice, not completion of the broader coverage gap.


- **Project onboarding (#215):** `README.md` now documents local-first product scope, platform distinctions, source builds, ASR/runtime caveats, Media Hub security and the MIT license. `CONTRIBUTING.md`, issue forms and the PR template define pinned-toolchain setup, privacy-safe reporting and validation expectations.

- **Recoverable JSON persistence (#221):** `AtomicJsonFile` keeps validated temp/backup sidecars and restores missing/invalid canonical stores. This branch uses direct POSIX rename for atomic replacement and retains Windows' recoverable delete/rename fallback; schemaVersion migration remains separate. Verify platform-specific behavior and all store consumers before closing the issue.

- **Cross-platform application identity:** Android namespace/application ID, iOS/macOS bundle identifiers, and Linux GTK application ID use `io.github.braineno.lyricforge`; Windows runner metadata uses the repository owner rather than `com.example`. `scripts/check_app_identifiers.sh` is enforced before Flutter setup in CI.

- **Media Hub upload reservation (#234):** Incoming uploads claim a final filename through an exclusive `.reserve` marker and write to a unique `.lyricforge-<uuid>.part` file. A concurrent same-name regression test validates distinct output names, both SHA-256 digests, and cleanup of temporary files.

- **Media Hub browser isolation (#227):** The native pinned-HTTPS service no longer sends wildcard CORS headers and rejects browser `OPTIONS` preflights. Native Media Hub clients do not require CORS; bearer auth and TLS pinning remain mandatory. See `http_media_hub_upload_test.dart` and the 2026-10-29 CORS hardening entry.

- **Media Hub bearer authentication (#222):** HTTP authorization requires a Bearer header; URL token parameters are stripped from remote-player proxy/rebase URLs and must not authorize requests. `mediaHubConstantTimeEquals` is shared by HTTP token validation and discovery proof checks; see `media_hub_discovery_auth_test.dart` and the #222 follow-up entry. Full timing guarantees remain bounded by Dart runtime behavior.

- **Flutter/Dart toolchain (#216):** `.fvmrc` is the active Flutter pin; the shared CI action and local shell/PowerShell quality/build scripts verify that Flutter and the `dart` executable on PATH use the same bundled SDK pair. See `docs/development-environment.md` and `scripts/check_flutter_sdk.*` before formatting changed Dart files.

- **Media Hub URL credentials (#222):** Remote artwork no longer gets a session token appended to URL query parameters. Artwork bytes are fetched through the pinned HTTPS client with Bearer Authorization; static regression contracts prevent restoring `Image.network` against a credential-bearing URI.

- **App startup/navigation:** route observer coalesces Navigator route changes and publishes the current route after the frame, avoiding a ValueNotifier notification during initial route restoration. Regression coverage: `current_route_observer_test.dart`.
- **Lyrics ↔ local songs:** linking from transcription/import, self-healing resolver (item project ID → persisted `linkedProjectId` → same-audio-path fallback), auto-link on first lyric save, queue `hasLyrics` enrichment, and an app-shell availability sync that retracts or raises that flag from the resolved project. Key tests: `playback_lyrics_project_linker_test.dart`, `playback_lyrics_project_resolver_test.dart`, `playback_lyrics_availability_test.dart`, `file_project_repository_test.dart`, `local_media_metadata_playback_test.dart`, `now_playing_lyrics_project_action_test.dart`.
- **ASR downloads/runtime:** the pinned Qwen Rust runtime's eager-attention Q/K/V transpose views must be made contiguous for CUDA matmul; both Windows CUDA and Intel Mac builds apply `tool/patches/qwen3-asr-eager-attention-contiguous.patch` and run the Rust regression. Fixed bundles ship as `asr-runtime-v2` with an explicit patch revision; the installer detects missing/stale runtime markers, stages/verifies a replacement before switching, preserves model weights, and invalidates the old Qwen readiness marker. Managed FFmpeg downloads are being hardened in the issue #217 PR with pinned release assets, pre-extraction SHA-256 checks and staged activation. Real Windows + RTX 5080 song self-check remains mandatory.
- **KTV microphone/recording:** monitoring, take recording/mix export, input device selection and persistence; physical device behavior was not fully verified in the log.
- **Player/LRC:** effective timestamp export, follow-play scrolling, editor return refresh, and KTV backing mode. Search entry files for `LRC`, `auto-scroll`, `backing`, or `KTV`.
- **GitHub Actions CI:** PR #147 adds an always-on Flutter quality gate for all PRs targeting `main`, `main` pushes, and manual dispatch. The issue #225 CI refactor centralizes the SDK version in `.fvmrc` through `.github/actions/setup-flutter/action.yml`, keeps the full suite in the universal quality gate, and leaves focused checks/native builds in specialist workflows. Work-log lint remains a preflight. Use `dart tool/work_log.dart new --timestamp "YYYY-MM-DD HH:mm" --slug <ascii-slug> --title <title>` for complete entry scaffolds, then `write` and `check`; required branch protection still needs to be enabled in repository Settings.
- **Lyric review / proofread v2:** PR #189 and #190 are merged. Review displays bounded ForcedAligner coverage diagnostics; `tool/forced_alignment_eval.dart` reports text recall/precision and boundary errors against manual references. Its `capture` subcommand records actual local `/v1/align` responses into a corpus, converts seconds to milliseconds, validates span/audio bounds, and refuses non-loopback endpoints. Use manually checked Chinese/English/Japanese samples on a rebuilt runtime before drawing accuracy conclusions or designing confirmed timestamp repair.
- **V2 line audition:** The proofread review dialog exposes original-versus-proposed time audition with each document's own global offset, and displays playback failures inline. Widget tests cover callback arguments and visible failure feedback; Windows/MPV seek and sound output still require end-to-end verification.
- **Highest-quality ASR fusion (#317):** Shared Unicode-aware comparison preserves Korean and other tokenizer-supported scripts, folds common Latin diacritics, and treats empty normalized strings as no agreement. Regression coverage includes Korean duplicates/conflicts/secondary-only rows, chunk-overlap matching versus distinct Korean lines, dual-engine matching for diacritic-folded English, Japanese, Greek (including polytonic Greek Extended), Cyrillic (including supplementary/extended ranges), Latin Extended-C/D/E, and Chinese in both engine orders, supplementary-plane CJK Unified Ideographs (Extensions B–J), distinct Chinese review candidates, and non-empty raw lines with empty normalized text remaining unmatched in both engine orders. The issue remains open pending a complete audit of its acceptance criteria; real-song recall/WER requires a manually checked corpus.
- **V2 proofreading text diff (#259):** Proposal review highlights text additions/deletions between original and proposed lines without altering acceptance; existing comparison is code-point based and falls back to whole-line replacement for very large inputs. Device verification remains open.
- **Chunked ASR repeats:** Merge only one-to-one equal-text matches from adjacent chunks when both timestamps intersect inside their shared audio; preserve within-chunk repetitions and remap review indices. Timing disagreements can still leave duplicates; real-song validation is pending.
- **Chunked ASR terminal events (#321):** The wrapper reports a single whole-task terminal outcome rather than forwarding per-attempt completion/failure; cancellation during merge is observed and committed checkpoints remain resumable. Native/device verification and the full issue audit remain open.
- **ASR busy queue safety:** A typed busy result pauses the queue without failing songs, survives restart, and requires explicit resume; separate from environment repair. Production ASR coordination is still incomplete.
- **ASR resource coordination:** App-scoped ordinary transcription and V2 forced alignment share a single-isolate lease; independent rerun supports the same coordinator but has no production caller. Busy alignment prompts a retry; installation remains unwired, and idle Qwen can retain resources.
- **ASR and proofreading review (2026-11-07):** [review](reviews/2026-11-07-asr-and-proofreading-review.md) records transcription overwrite and consensus fixes; successful single-input dual-engine runs retain pre-fusion transcript snapshots; traceable inputs can carry a SHA-256 with a standalone staleness verifier. An isolated single-engine rerun service returns the current draft without writes; a bounded, revision-checked candidate store can persist both versions without replacing lyrics; a standalone assessor reports current baseline/audio status while explicitly marking model contents unverified. A backend workflow now checks the selected runtime, invokes the chosen engine and saves the pair; app-wide ASR resource coordination and UI/production wiring remain outstanding. [Product follow-up](reviews/2026-11-07-asr-product-followup.md) tracks provenance, safe reruns, chunked evidence, comparison, timing UX and real-song evaluation. No accuracy gain is claimed.
- **ASR transcript benchmarking:** `tool/asr_transcript_eval.dart` compares Whisper/Qwen/fusion output against manually checked references and enforces exact input/model/runtime provenance. `tool/asr_preprocessing_ab_eval.dart` compares per-engine normalization with the shared-WAV path, pairing each song/engine while requiring the same original source hash, reviewed reference, duration, model revision, and runtime version; it reports CER/token/edit-operation deltas and whether actual normalized WAV bytes changed. `tool/forced_alignment_eval.dart` separately measures span recall and timestamp boundary error. No metric substitutes for a checked real-song corpus.

## Follow-up leads — re-check before acting

- **Recognition quality + editor complexity (2026-11-01):** [reviews/2026-10-31-recognition-quality-and-ux-deep-review.md](reviews/2026-10-31-recognition-quality-and-ux-deep-review.md) traces the perceived recognition regression to global 3-minute chunking, duplicate-inserting dual-engine fusion, chunk-merge metadata loss, config-blind chunk checkpoints, RTX-5080-only auto install, and a neutral-50 confidence default; it also lists the editor/navigation complexity findings plus a phased plan with acceptance criteria. Read it before changing recognition quality, the review queue semantics, or editor information architecture.

- **Open-source product-quality roadmap:** [engineering_risks_roadmap.md](engineering_risks_roadmap.md) prioritizes persistence recovery, ASR lifecycle, Media Hub upload limits, separation/MVP scope, installable app packages, and real-song/mix quality gates. Third-party provenance/notices are scoped to artifacts actually bundled; they are not a general development or monetization gate.

- **Media Hub security (#218):** [PR #239](https://github.com/BrainEno/lyric-forge-ktv/pull/239) merged on 2026-10-29 after the final-head Flutter Quality Gate, KTV recovery validation, and Windows Debug build all passed. Physical Android-to-desktop pairing and real audio playback still need a device-level smoke test; protocol-v1 saved connections must pair again.
- **Media Hub uploads (#224/#234):** merged guardrails are a 2 GiB default cap, 30-second idle timeout, 45-minute deadline, 256 MiB free-space reserve with periodic probes, and process/session concurrency limits (413/408/429/507); the `.part` reservation race is covered by the exclusive `.reserve` claim. Device-level upload smoke tests remain.
- **Recoverable JSON persistence:** `lib/core/persistence/atomic_json_file.dart` keeps a validated previous generation before replacement and restores invalid/missing canonical stores from valid temp/backup sidecars. See the newest work-log entry and verify all migrated stores in CI.
- **macOS Media Hub Release entitlement:** [PR #208](https://github.com/BrainEno/lyric-forge-ktv/pull/208) adds and CI-validates client/server entitlements in source plists and signed Debug/Release artifacts. LAN/Tailscale device smoke tests remain a separate end-to-end check.
- **Engineering review risk register:** [engineering_risks_roadmap.md](engineering_risks_roadmap.md) tracks the remaining ASR process-timeout, JSON-store scale, audio-clock alignment, and Media Hub token/range risks.

- **Dashboard history (#223):** propagated read errors are distinguished from empty results; failed file-history initial loads may be retried after repair. Successful loads remain cached, while partial-read behavior and other repositories remain separate concerns.
- **Separation scope (#320):** desktop project details can copy and attach user-supplied accompaniment and vocal tracks; automatic separation, alignment and managed-copy cleanup remain open. Referenced tracks still require accessible files; project details attempts a guarded playback-session update after import; rejected or unsupported updates still require switching away and reopening. The open project player and KTV entry sheet use the matching session item; stale sheet selections are rejected before and after switching. Real-device playback remains unverified.
- Creating lyrics in another project may silently replace an existing audio→project link; conflict confirmation was deferred. Audio relink now checks metadata completeness and rejects destination metadata conflicts before migration, but later failures and concurrent writes can still leave partially migrated stores.
- Playback lyric resolution fails closed on propagated read errors and incomplete file-backed media metadata, while display reads remain best effort. Project stores reject partial or duplicate records; failed project and history loads can retry after repair, but other stores may skip malformed records or cache failures. Successful loads stay cached; link writes lack compare-and-swap protection. First-lyric background link failures are caught and logged but have no user-facing warning or automatic retry.
- Real Windows/macOS microphone switching, latency, and end-to-end audio checks were not fully verified.
- Live Hugging Face proxy/download behavior was not tested end-to-end.
- The analyzer was reported clean (0 issues project-wide) and the full test suite passed (513 tests, 2 skipped as of the E5 entry); vendored `packages/just_audio_media_kit` is excluded via `analysis_options.yaml` on purpose.
- The work-log harness lint (`dart tool/work_log.dart check`) runs in the universal GitHub Actions Flutter quality gate and the local quality-gate scripts.

## Follow-up leads — media backend

- **Vendored audio backend (#236):** `packages/just_audio_media_kit/README.md` records the upstream v2.1.0 commit, all local MPV workarounds and update procedure. Its nested setup tests run explicitly in the universal Flutter Quality Gate; they do not replace native Windows/Linux playback checks.

- `media_kit`/MPV terminal messages are independent of the route observer. The audio-only `just_audio_media_kit` adapter avoids the unsupported OSC runtime write and now explicitly sets `cache-on-disk=no` before opening media, preserving normal memory/network caching. Verify `lavf: Failed to create file cache` and first-play behavior on Windows after rebuilding; do not suppress MPV errors globally.

## Archive map

- Apr 22–23, 2025: initial app, repositories, import, editor/player, quick play.
- Oct 9, 2026 11:46–12:03: timeline/LRC and player refresh.
- Oct 9, 2026 12:14–15:42: KTV microphone/recording and device support.
- Oct 19, 2026 15:17–16:11: ASR retry, progress, proxy and persistence.
- Oct 19, 2026 16:48–21:22: lyric association and playback queue.

## Maintenance

- Keep this index compact (target <80 lines); update only for changed focus, stable decisions, material risks, or navigation.
- New task → write one entry file, run `dart tool/work_log.dart write` (it syncs summary, snapshot date, and missing archive references), then run `dart tool/work_log.dart check`. Update this index body only if focus/decisions/risks changed; optionally group auto-archived references by stage.
- Never delete entry files; superseded decisions are marked `已取代` in `docs/decisions.md`.
