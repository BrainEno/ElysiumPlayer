# [2026-12-16 17:20] Transfer KTV projects over the Media Hub session

- Scope: round 63, Slice F of the Media Hub plan (`docs/media_hub_plan.md`,
  D-092): the cross-device loop's last missing piece. Songs already
  browse/stream/download over a shared Media Hub session, but a KTV
  project (manifest, lyrics, original/instrumental/vocals, cover) could
  not move between machines. This round makes the desktop's session offer
  its projects and the client pull one into the local project list.
  - `local_project_share_catalog.dart` (new) serves the persistent
    `ProjectRepository` live (unlike the track catalog, which snapshots at
    share start): summaries carry name/artist/updatedAt/lyric counts and
    only existing components. The exported manifest is sanitized —
    `projectDirectory`, the audio asset's five path keys and any metadata
    key ending in `path` (plus `recording`/`takeDirectory`, recursively)
    are dropped, so the desktop's absolute paths never leave the machine
    (the plan's track rule extended to projects).
  - `http_media_hub_service.dart` gains `GET /v1/projects`,
    `GET /v1/projects/{id}/manifest`, `GET /v1/projects/{id}/lyrics` and
    `GET|HEAD /v1/projects/{id}/files/{kind}` (original/normalized/
    instrumental/vocals/cover) behind an optional `ProjectShareCatalog`
    injection; without a catalog the endpoints stay absent (404), and
    `MediaHubService.startSharing` is untouched. Files stream through the
    same responder as track audio (`_serveRanged` extraction): 200/206,
    open-ended and suffix ranges, 416, HEAD with Content-Length.
  - `remote_project_import_service.dart` (new) downloads every component
    into `imported_projects/<id>/<kind>.<format>`, rewrites the manifest's
    audio asset onto those local files and restores the project through
    `ProjectRecordRestorer` — id, dates and lyrics travel unchanged. A
    same-id clash throws `ProjectRepositoryException`; imports never
    overwrite local work. A project whose original audio was not
    transferable imports as a lyrics-only project.
  - Client surface: `MediaHubClientService.fetchProjects`/
    `fetchProject`/`downloadProjectComponent` (partial-file + rename +
    progress, like track downloads), and the remote library shell gains a
    「工程」tab (`MobileRemoteProjectsScreen`) listing what the desktop
    offers with per-row download, progress, done and clash states
    (`remote_projects_text.dart`).
- Files:
  - New: `lib/features/transfer/domain/models/shared_project_summary.dart`,
    `shared_project_package.dart`, `remote_project.dart`,
    `project_share_catalog.dart`, `project_import_service.dart`,
    `lib/features/transfer/data/services/local_project_share_catalog.dart`,
    `remote_project_import_service.dart`,
    `lib/features/transfer/presentation/screens/mobile_remote_projects_screen.dart`,
    `lib/features/transfer/presentation/widgets/remote_projects_text.dart`,
    `test/features/transfer/http_media_hub_project_endpoints_test.dart`,
    `test/features/transfer/local_project_share_catalog_test.dart`,
    `test/features/transfer/remote_project_import_service_test.dart`,
    `test/features/transfer/presentation/mobile_remote_projects_screen_test.dart`.
  - `lib/features/transfer/data/services/http_media_hub_service.dart`
    (project routes + `projectCatalog`), `http_media_hub_media_responder.dart`
    (`serveProjectFile`/`_serveRanged`), `http_media_hub_client_service.dart`
    (three client methods), `media_hub_client_service.dart` (abstract),
    `lib/features/transfer/presentation/transfer_screen_dependencies.dart`,
    `mobile_remote_library_shell.dart` (工程 tab),
    `lib/app/app_services.dart`, `lib/app/transfer_assembly.dart`,
    `test/architecture/workflow_screen_injection_contract_test.dart`.
  - `docs/decisions.md` (D-092), `docs/media_hub_plan.md` (Slice F status).
- Validation:
  - No Dart SDK in the sandbox; the branch CI chain is the only
    verification surface. Flutter Quality Gate runs for this round:
    `49763402058` (1m15s, exit 1) — dart format would change 8 files
    (hand formatting drift); `49764701459` (2m, exit 1) — analyze: 6
    errors, two in this round's code (the catalog resolved its project
    package without awaiting the future; `AppEmptyState` requires its
    icon argument) and four existing `MediaHubClientService` test fakes
    missing the three new abstract methods; `49765459803` (7m, exit 0)
    — green. The formatter's exact output was captured through the
    temporary capture workflow (`49764221486`, its bot commit and the
    workflow file both absent from the final tree): the 8 files match
    the gate byte-exactly.
  - This round adds 6 endpoint tests (list/manifest path-leak guard,
    lyrics, full/ranged/416 file streaming with HEAD, fixed 404s for
    unknown project/component/kind, token refusal, no-catalog absence),
    3 catalog tests (counts with missing files dropped, recursive
    metadata path scrub, unknown ids), 3 import tests (component
    download plus path rewrite and restore, id-clash refusal, lyrics-only
    import) and 4 widget tests (list, empty state, import success, clash
    message).
  - Windows 实机待验证: one full paired transfer — list → download →
    the project opens and plays on the importing machine; real Range
    streaming of large stems; transfer while sharing stays on.
- Notes:
  - The transport pulls like tracks do; 「推送工程入 hub」 and KTV take
    recordings (takes) are explicit non-goals of this slice. Take paths
    are scrubbed from the exported metadata, so an imported project does
    not point at the other machine's disk.
  - Project listings read the repository per request, so projects saved
    while sharing is on are immediately visible; the track catalog keeps
    its snapshot semantics unchanged.
  - The import keeps the project id on purpose (`restoreProject`
    semantics): the project travels as itself, and a clash is a visible
    decision for the user rather than a silent overwrite.
  - No new dependencies; the endpoints reuse the pinned-TLS session,
    auth and Range machinery of the existing Media Hub.
- Commit: Transfer KTV projects over the Media Hub session
