import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/file_watched_roots_store.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_library_entry.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/watched_folder_models.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_library_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/watched_folder_sync_engine.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/watched_roots_store.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/watched_folders_management_sheet.dart';

class _InMemoryLocalLibrary implements LocalMediaLibraryRepository {
  final List<LocalMediaLibraryEntry> entries = <LocalMediaLibraryEntry>[];
  final List<String> roots = <String>[];
  final List<String> addedBatches = <String>[];
  final List<String> removedPaths = <String>[];

  @override
  Future<List<LocalMediaLibraryEntry>> getAll() async =>
      List<LocalMediaLibraryEntry>.of(entries);

  @override
  Future<LocalMediaLibraryEntry?> getByPath(String sourcePath) async {
    for (final e in entries) {
      if (e.sourcePath == sourcePath) return e;
    }
    return null;
  }

  @override
  Future<List<LocalMediaLibraryEntry>> addPaths(Iterable<String> paths) async {
    final now = DateTime.now().toUtc();
    for (final path in paths) {
      addedBatches.add(path);
      final idx = entries.indexWhere((e) => e.sourcePath == path);
      final entry = LocalMediaLibraryEntry(
        sourcePath: path,
        format: _ext(path),
        addedAt: idx >= 0 ? entries[idx].addedAt : now,
        lastSeenAt: now,
      );
      if (idx >= 0) {
        entries[idx] = entry;
      } else {
        entries.add(entry);
      }
    }
    return getAll();
  }

  @override
  Future<List<String>> getRoots() async => List<String>.of(roots);

  @override
  Future<void> addRoot(String rootPath) async {
    if (!roots.contains(rootPath)) roots.add(rootPath);
  }

  @override
  Future<List<LocalMediaLibraryEntry>> refreshAvailability() => getAll();

  @override
  Future<List<LocalMediaLibraryEntry>> refreshFromRoots(
    Iterable<String> supportedExtensions,
  ) => getAll();

  @override
  Future<List<LocalMediaLibraryEntry>> refreshMetadata({bool force = false}) =>
      getAll();

  @override
  Future<void> remove(String sourcePath) async {
    removedPaths.add(sourcePath);
    entries.removeWhere((e) => e.sourcePath == sourcePath);
  }

  @override
  Future<void> removeMissing() async {
    entries.removeWhere((e) => e.isMissing);
  }
}

class _FakeScanner implements WatchedFolderFileScanner {
  final Map<String, WatchedRootScanSnapshot> snapshots;
  final Duration delay;
  int scanCalls = 0;

  _FakeScanner(this.snapshots, {this.delay = Duration.zero});

  @override
  Future<WatchedRootScanSnapshot> scanRoot({
    required WatchedRootConfig root,
    required WatchedRootSyncPolicy policy,
    WatchedSyncCancellationToken? cancellationToken,
  }) async {
    scanCalls++;
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    return snapshots[root.normalizedPath] ??
        const WatchedRootScanSnapshot(rootExists: false);
  }
}

class _InMemoryWatchedRootsStore implements WatchedRootsStore {
  final List<WatchedRootConfig> _roots = <WatchedRootConfig>[];
  WatchedRootSyncPolicy _policy = const WatchedRootSyncPolicy();
  final List<LibrarySyncReport> _history = <LibrarySyncReport>[];

  @override
  Future<List<WatchedRootConfig>> loadRoots() async =>
      List<WatchedRootConfig>.of(_roots);

  @override
  Future<void> saveRoots(List<WatchedRootConfig> roots) async {
    _roots
      ..clear()
      ..addAll(roots);
  }

  @override
  Future<WatchedRootConfig> upsertRoot(WatchedRootConfig root) async {
    final idx = _roots.indexWhere((r) => r.id == root.id);
    if (idx >= 0) {
      _roots[idx] = root;
    } else {
      _roots.add(root);
    }
    return root;
  }

  @override
  Future<void> removeRoot(String rootId) async {
    _roots.removeWhere((r) => r.id == rootId);
  }

  @override
  Future<WatchedRootSyncPolicy> loadPolicy() async => _policy;

  @override
  Future<void> savePolicy(WatchedRootSyncPolicy policy) async {
    _policy = policy;
  }

  @override
  Future<List<LibrarySyncReport>> loadSyncHistory({int limit = 20}) async =>
      _history.take(limit).toList(growable: false);

  @override
  Future<void> recordSyncReport(LibrarySyncReport report) async {
    _history.insert(0, report);
  }
}

void main() {
  group('WatchedFolderSyncEngine', () {
    late Directory tempDir;
    late FileWatchedRootsStore store;
    late _InMemoryLocalLibrary library;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('watched_sync_test_');
      store = FileWatchedRootsStore(File('${tempDir.path}/roots.json'));
      library = _InMemoryLocalLibrary();
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'protects existing tracks when an external drive root is unavailable',
      () async {
        final now = DateTime.utc(2026, 12, 29, 10, 0);
        library.entries.add(
          LocalMediaLibraryEntry(
            sourcePath: '/external_usb/Music/Can - Paperhouse.flac',
            format: 'flac',
            addedAt: now.subtract(const Duration(days: 10)),
            lastSeenAt: now.subtract(const Duration(days: 5)),
          ),
        );

        final scanner = _FakeScanner(<String, WatchedRootScanSnapshot>{
          '/external_usb/Music': const WatchedRootScanSnapshot(
            rootExists: false,
          ),
        });
        final engine = WatchedFolderSyncEngine(
          store: store,
          localLibrary: library,
          scanner: scanner,
          clock: () => now,
        );

        await engine.addWatchedFolder(path: '/external_usb/Music');
        final report = await engine.sync(trigger: LibrarySyncTrigger.manual);

        expect(report.unavailableRoots, <String>['/external_usb/Music']);
        expect(report.totalPurged, 0);
        expect(library.removedPaths, isEmpty);
        expect(library.entries.length, 1);
      },
    );

    test(
      'throttles auto-sync within interval and bypasses throttle on manual sync',
      () async {
        var currentTime = DateTime.utc(2026, 12, 29, 10, 0);
        final scanner = _FakeScanner(<String, WatchedRootScanSnapshot>{
          '/music/underground': WatchedRootScanSnapshot(
            rootExists: true,
            files: <WatchedFileSnapshot>[
              WatchedFileSnapshot(
                path: '/music/underground/Les Rallizes - Night.flac',
                sizeBytes: 32000000,
                modifiedAt: currentTime,
              ),
            ],
          ),
        });
        final engine = WatchedFolderSyncEngine(
          store: store,
          localLibrary: library,
          scanner: scanner,
          clock: () => currentTime,
        );
        await engine.addWatchedFolder(path: '/music/underground');

        final first = await engine.sync(trigger: LibrarySyncTrigger.appStartup);
        expect(first.totalAdded, 1);
        expect(scanner.scanCalls, 1);

        // 2 minutes later (< 5 min default throttle) -> skippedThrottled
        currentTime = currentTime.add(const Duration(minutes: 2));
        final throttled = await engine.sync(
          trigger: LibrarySyncTrigger.appResume,
        );
        expect(
          throttled.outcomes.single.status,
          WatchedRootScanStatus.skippedThrottled,
        );
        expect(scanner.scanCalls, 1);

        // Manual trigger bypasses throttle immediately
        final manual = await engine.sync(trigger: LibrarySyncTrigger.manual);
        expect(manual.outcomes.single.status, WatchedRootScanStatus.synced);
        expect(scanner.scanCalls, 2);
      },
    );

    test(
      'applies missing grace period before purging vanished files under reachable root',
      () async {
        var currentTime = DateTime.utc(2026, 12, 29, 10, 0);
        library.entries.addAll(<LocalMediaLibraryEntry>[
          LocalMediaLibraryEntry(
            sourcePath: '/music/archive/recent_vanished.flac',
            format: 'flac',
            addedAt: currentTime.subtract(const Duration(days: 2)),
            lastSeenAt: currentTime.subtract(const Duration(hours: 6)),
          ),
          LocalMediaLibraryEntry(
            sourcePath: '/music/archive/expired_vanished.flac',
            format: 'flac',
            addedAt: currentTime.subtract(const Duration(days: 10)),
            lastSeenAt: currentTime.subtract(const Duration(hours: 30)),
          ),
        ]);

        final scanner = _FakeScanner(<String, WatchedRootScanSnapshot>{
          '/music/archive': const WatchedRootScanSnapshot(
            rootExists: true,
            files: <WatchedFileSnapshot>[],
          ),
        });
        final engine = WatchedFolderSyncEngine(
          store: store,
          localLibrary: library,
          scanner: scanner,
          clock: () => currentTime,
        );
        await engine.addWatchedFolder(path: '/music/archive');

        final report = await engine.sync(trigger: LibrarySyncTrigger.manual);
        expect(report.totalMissing, 2);
        expect(report.totalPurged, 1);
        expect(library.removedPaths, <String>[
          '/music/archive/expired_vanished.flac',
        ]);
        expect(library.entries.map((e) => e.sourcePath), <String>[
          '/music/archive/recent_vanished.flac',
        ]);
      },
    );

    test(
      'single-flight concurrency lock deduplicates overlapping sync calls',
      () async {
        final scanner = _FakeScanner(<String, WatchedRootScanSnapshot>{
          '/music/sync': WatchedRootScanSnapshot(
            rootExists: true,
            files: <WatchedFileSnapshot>[
              WatchedFileSnapshot(
                path: '/music/sync/Phew - Signal.flac',
                sizeBytes: 12000000,
                modifiedAt: DateTime.utc(2026, 12, 29),
              ),
            ],
          ),
        }, delay: const Duration(milliseconds: 40));
        final engine = WatchedFolderSyncEngine(
          store: store,
          localLibrary: library,
          scanner: scanner,
        );
        await engine.addWatchedFolder(path: '/music/sync');

        final results =
            await Future.wait<LibrarySyncReport>(<Future<LibrarySyncReport>>[
              engine.sync(trigger: LibrarySyncTrigger.manual),
              engine.sync(trigger: LibrarySyncTrigger.manual),
            ]);

        expect(scanner.scanCalls, 1);
        expect(results[0].totalAdded, 1);
        expect(results[1].totalAdded, 1);
      },
    );

    test(
      'IoWatchedFolderFileScanner prunes excluded folders and filters extensions on real disk',
      () async {
        final musicRoot = Directory('${tempDir.path}/real_music');
        final subAlbum = Directory('${musicRoot.path}/PSF_Records');
        final excludedDir = Directory('${musicRoot.path}/__MACOSX');
        await subAlbum.create(recursive: true);
        await excludedDir.create(recursive: true);

        await File(
          '${subAlbum.path}/01_track.flac',
        ).writeAsBytes(List<int>.filled(1024, 1));
        await File(
          '${subAlbum.path}/cover.jpg',
        ).writeAsBytes(List<int>.filled(256, 2));
        await File(
          '${excludedDir.path}/._01_track.flac',
        ).writeAsBytes(List<int>.filled(512, 3));

        const scanner = IoWatchedFolderFileScanner();
        final snapshot = await scanner.scanRoot(
          root: WatchedRootConfig(
            id: 'real-1',
            path: musicRoot.path,
            addedAt: DateTime.utc(2026, 12, 29),
          ),
          policy: const WatchedRootSyncPolicy(),
        );

        expect(snapshot.rootExists, isTrue);
        expect(snapshot.skippedExcludedDirs, 1);
        expect(snapshot.files.length, 1);
        expect(_base(snapshot.files.single.path), '01_track.flac');
      },
    );

    test(
      'FileWatchedRootsStore serializes concurrent upserts without losing roots',
      () async {
        await Future.wait(<Future<WatchedRootConfig>>[
          for (var i = 0; i < 8; i++)
            store.upsertRoot(
              WatchedRootConfig(
                id: 'r$i',
                path: '/library/folder_$i',
                addedAt: DateTime.utc(2026, 12, 29),
              ),
            ),
        ]);
        final loaded = await store.loadRoots();
        expect(loaded.length, 8);
      },
    );

    testWidgets(
      'WatchedFoldersManagementSheet adds a folder and executes sync',
      (tester) async {
        final scanner = _FakeScanner(<String, WatchedRootScanSnapshot>{
          '/music/krautrock': WatchedRootScanSnapshot(
            rootExists: true,
            files: <WatchedFileSnapshot>[
              WatchedFileSnapshot(
                path: '/music/krautrock/Neu - Hallogallo.flac',
                sizeBytes: 42000000,
                modifiedAt: DateTime.utc(2026, 12, 29),
              ),
            ],
          ),
        });
        final engine = WatchedFolderSyncEngine(
          store: _InMemoryWatchedRootsStore(),
          localLibrary: library,
          scanner: scanner,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WatchedFoldersManagementSheet(
                syncEngine: engine,
                folderPickerOverride: () async => '/music/krautrock',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('文件夹自动同步（Watched Roots）'), findsOneWidget);
        await tester.tap(find.text('添加音乐文件夹'));
        await tester.pumpAndSettle();

        expect(find.text('krautrock'), findsOneWidget);
        expect(library.entries.length, 1);
      },
    );
  });
}

String _base(String filePath) {
  final n = filePath.replaceAll('\\', '/');
  final i = n.lastIndexOf('/');
  return i >= 0 ? n.substring(i + 1) : n;
}

String _ext(String filePath) {
  final name = _base(filePath);
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(dot + 1).toLowerCase() : '';
}
