# [2026-12-16 19:56] Transfer KTV recording takes with their projects

- Scope: round 64, the Slice F follow-up (D-093): the project package
  (D-092) moved manifests, lyrics, audio stems and covers between
  machines but left `recordings/take_*` behind — a transferred project
  lost every KTV recording, the one artifact that cannot be
  regenerated. Takes now travel with their project, in exactly the shape
  `FileKtvTakeHistoryStore` validates, so they appear in the take
  history on the importing machine.
  - `local_project_share_catalog.dart` walks
    `<projectDirectory|LyricForge/Projects/<id>>/recordings/take_*`
    through `KtvProjectStorage.resolveProjectDirectory` — the same
    folder the recorder writes and the history store scans. Each take
    ships its flat file list; `session.json` is sanitized on the way out
    (micStemPath/manifestPath/mixedOutputPath become file names,
    `backingPath` is dropped) and an unparseable session.json is not
    offered at all rather than served raw. Take counts join the summary.
  - New routes: `GET /v1/projects/{id}/takes` lists takes and files;
    `GET|HEAD /v1/projects/{id}/takes/{take}/{file}` streams files with
    the same Range semantics as everything else, serving `session.json`
    from the sanitized copy byte-for-byte (its listed size matches).
  - Client: `fetchProjectTakes` / `downloadProjectTakeFile` (partial
    file + rename + progress). A desktop without the takes endpoints
    answers 404 and degrades to "no recordings" instead of failing the
    import.
  - `remote_project_import_service.dart` downloads takes into
    `<projectDirectory>/recordings/<take>/` and rewrites `session.json`:
    take-local paths become `<takeDir>/<file>` absolute paths and
    `backingPath` is rebuilt via `AudioAsset.getPathForSource(
    backingSource)` — the exact contract the history store checks
    (voice.wav beside session.json, optional mix.wav). Progress totals
    count take bytes. The projects row shows 「N 个录音」.
- Files:
  - `lib/features/transfer/domain/models/shared_project_package.dart`
    (SharedProjectTake/SharedProjectTakeFile), `shared_project_summary.dart`
    (takeCount), `remote_project.dart` (takeCount + take models),
    `media_hub_client_service.dart` (two abstract methods),
    `lib/features/transfer/data/services/local_project_share_catalog.dart`
    (take walk + session.json sanitizer), `http_media_hub_service.dart`
    (takes routes), `http_media_hub_client_service.dart` (fetch + download),
    `remote_project_import_service.dart` (_importTakes/_rewriteTakeSession),
    `lib/features/transfer/presentation/widgets/remote_projects_text.dart`,
    `mobile_remote_projects_screen.dart` (row label).
  - `test/features/transfer/local_project_share_catalog_test.dart`
    (sanitized take, dropped unparseable session.json),
    `http_media_hub_project_endpoints_test.dart` (take list, file and
    Range streaming, sanitized session.json bytes, take 404s),
    `remote_project_import_service_test.dart` (take download plus the
    session rewrite ending in a parseable `KtvRecordingSession`),
    `test/features/transfer/presentation/mobile_remote_projects_screen_test.dart`
    (take count label), and the four `MediaHubClientService` test fakes
    extended with the two new stubs.
  - `docs/decisions.md` (D-093).
- Validation:
  - No Dart SDK in the sandbox; the branch CI chain is the only
    verification surface. Flutter Quality Gate runs for this round:
    `49791381510` (2m30s, exit 1) — dart format would change 7 files
    (hand formatting drift); `49792732690` (8m30s, exit 1) — 1 test red
    of 5707: the catalog's first summary test called the take scan for a
    project without a `projectDirectory`, whose folder resolution falls
    through to `getApplicationSupportDirectory` and throws in unit
    tests; `49794773475` (9m, exit 0) — green (the take scan now
    degrades to "no recordings" when storage cannot be resolved, and the
    fixture pins its project directory). The formatter's exact output
    was captured through the temporary capture workflow
    (`49792311706`, its bot commit and the workflow file both absent
    from the final tree).
  - This round adds 2 catalog tests (sanitized take with path-leak
    guard and listed-size check, unparseable session.json dropped), 1
    endpoint test (take list, full and ranged file streaming,
    byte-exact sanitized session.json, fixed take/file 404s) and 1
    import test (take files land in recordings/<take>/, session.json
    rewritten onto local paths with the backing rebuilt from the
    imported asset, and parseable by `KtvRecordingSession.fromJson`),
    plus the take-count label assertion.
  - Windows 实机待验证: a recorded project transfers and its takes
    play back in the take history on the importing machine; interrupted
    takes (completedAt 为空) survive the round trip into the store's
    recovery path.
- Notes:
  - The rewrite targets `FileKtvTakeHistoryStore`'s validation
    literally (manifestPath/micStemPath/mixedOutputPath must resolve to
    the take folder); anything else would import takes the history
    silently drops.
  - Take transport is flat per directory by design — takes are written
    flat (`voice.wav`, `session.json`, `mix.wav`) and the history store
    expects exactly those names next to each other.
  - Old desktops without the takes endpoints degrade to "no
    recordings"; the components import still completes.
  - No new dependencies; the routes reuse the pinned-TLS session and
    Range machinery from D-092.
- Commit: Transfer KTV recording takes with their projects
