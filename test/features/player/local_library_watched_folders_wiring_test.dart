import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/player/data/services/file_watched_roots_store.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_library_entry.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_metadata.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_playlist.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/play_history.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/watched_folder_models.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_collection_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_library_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_metadata_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/play_history_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_library_import_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/local_media_relink_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_lyrics_availability.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_lyrics_project_resolver.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/watched_folder_sync_engine.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/watched_roots_store.dart';
import 'package:lyric_forge_ktv/features/player/presentation/local_library_dependencies.dart';
import 'package:lyric_forge_ktv/features/player/presentation/screens/local_library_explorer_screen.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/watched_folders_management_sheet.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/repositories/project_repository.dart';

void main() {
  testWidgets(
    'desktop library explorer exposes watched-folders action and opens sheet',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = _MemoryLibrary();
      final store = _MemoryWatchedRootsStore();
      final scanner = _FakeScanner();
      final engine = WatchedFolderSyncEngine(
        store: store,
        localLibrary: library,
        scanner: scanner,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: LocalLibraryExplorerScreen(
            dependencies: _buildDependencies(
              library: library,
              watchedEngine: engine,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final button = find.byKey(
        LocalLibraryExplorerScreen.watchedFoldersButtonKey,
      );
      expect(button, findsOneWidget);

      await tester.tap(button);
      await tester.pumpAndSettle();

      expect(find.byType(WatchedFoldersManagementSheet), findsOneWidget);
      expect(find.text('文件夹自动同步（Watched Roots）'), findsOneWidget);
    },
  );

  testWidgets(
    'compact library explorer exposes watched-folders action in overflow menu',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = _MemoryLibrary();
      final engine = WatchedFolderSyncEngine(
        store: _MemoryWatchedRootsStore(),
        localLibrary: library,
        scanner: _FakeScanner(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: LocalLibraryExplorerScreen(
            dependencies: _buildDependencies(
              library: library,
              watchedEngine: engine,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('音乐库操作'));
      await tester.pumpAndSettle();

      expect(find.text('自动同步文件夹'), findsOneWidget);
      await tester.tap(find.text('自动同步文件夹'));
      await tester.pumpAndSettle();

      expect(find.byType(WatchedFoldersManagementSheet), findsOneWidget);
    },
  );

  testWidgets(
    'startup and foreground resume trigger watched-folder sync and reload songs',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var now = DateTime.utc(2026, 12, 30, 8, 0, 0);
      final library = _MemoryLibrary();
      final store = _MemoryWatchedRootsStore(
        initialRoots: [
          WatchedRootConfig(
            id: 'root-1',
            path:
                '${Platform.pathSeparator}music${Platform.pathSeparator}shoegaze',
            label: 'Shoegaze',
            enabled: true,
            addedAt: DateTime.utc(2026, 12, 1),
          ),
        ],
        initialPolicy: const WatchedRootSyncPolicy(
          syncOnStartup: true,
          syncOnResume: true,
          minAutoSyncInterval: Duration(minutes: 5),
        ),
      );
      final scanner = _FakeScanner(
        snapshotsByRoot: {
          '${Platform.pathSeparator}music${Platform.pathSeparator}shoegaze':
              WatchedRootScanSnapshot(
                rootExists: true,
                files: [
                  WatchedFileSnapshot(
                    path:
                        '${Platform.pathSeparator}music${Platform.pathSeparator}shoegaze${Platform.pathSeparator}loveless.flac',
                    sizeBytes: 42000,
                    modifiedAt: DateTime.utc(2026, 12, 29),
                  ),
                ],
              ),
        },
      );
      final engine = WatchedFolderSyncEngine(
        store: store,
        localLibrary: library,
        scanner: scanner,
        clock: () => now,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: LocalLibraryExplorerScreen(
            dependencies: _buildDependencies(
              library: library,
              watchedEngine: engine,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Startup sync discovered loveless.flac and reloaded the explorer list.
      expect(find.text('loveless'), findsOneWidget);

      // Advance clock past throttle interval and add a new track before resume.
      now = now.add(const Duration(minutes: 10));
      scanner.snapshotsByRoot['${Platform.pathSeparator}music${Platform.pathSeparator}shoegaze'] =
          WatchedRootScanSnapshot(
            rootExists: true,
            files: [
              WatchedFileSnapshot(
                path:
                    '${Platform.pathSeparator}music${Platform.pathSeparator}shoegaze${Platform.pathSeparator}loveless.flac',
                sizeBytes: 42000,
                modifiedAt: DateTime.utc(2026, 12, 29),
              ),
              WatchedFileSnapshot(
                path:
                    '${Platform.pathSeparator}music${Platform.pathSeparator}shoegaze${Platform.pathSeparator}souvlaki.flac',
                sizeBytes: 38000,
                modifiedAt: DateTime.utc(2026, 12, 30),
              ),
            ],
          );

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text('souvlaki'), findsOneWidget);
      expect(
        store.history.map((r) => r.trigger),
        containsAll([
          LibrarySyncTrigger.appStartup,
          LibrarySyncTrigger.appResume,
        ]),
      );
    },
  );

  testWidgets('manual refresh button runs forced watched-folder sync', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final library = _MemoryLibrary();
    final store = _MemoryWatchedRootsStore(
      initialRoots: [
        WatchedRootConfig(
          id: 'root-manual',
          path:
              '${Platform.pathSeparator}music${Platform.pathSeparator}ambient',
          label: 'Ambient',
          enabled: true,
          addedAt: DateTime.utc(2026, 12, 1),
        ),
      ],
      initialPolicy: const WatchedRootSyncPolicy(
        syncOnStartup: false,
        syncOnResume: false,
      ),
    );
    final scanner = _FakeScanner(
      snapshotsByRoot: {
        '${Platform.pathSeparator}music${Platform.pathSeparator}ambient':
            WatchedRootScanSnapshot(
              rootExists: true,
              files: [
                WatchedFileSnapshot(
                  path:
                      '${Platform.pathSeparator}music${Platform.pathSeparator}ambient${Platform.pathSeparator}apollo.flac',
                  sizeBytes: 51000,
                  modifiedAt: DateTime.utc(2026, 12, 29),
                ),
              ],
            ),
      },
    );
    final engine = WatchedFolderSyncEngine(
      store: store,
      localLibrary: library,
      scanner: scanner,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: LocalLibraryExplorerScreen(
          dependencies: _buildDependencies(
            library: library,
            watchedEngine: engine,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('apollo'), findsNothing);

    await tester.tap(find.byTooltip('刷新音乐文件夹'));
    await tester.pumpAndSettle();

    expect(find.text('apollo'), findsOneWidget);
    expect(store.history.first.trigger, LibrarySyncTrigger.manual);
  });

  test(
    'LazyFileWatchedRootsStore lazily resolves and persists roots',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'lazy_watched_roots_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      var resolveCalls = 0;
      final store = LazyFileWatchedRootsStore(
        resolveFile: () async {
          resolveCalls++;
          return File(
            '${tempDir.path}${Platform.pathSeparator}watched_roots.json',
          );
        },
      );

      expect(resolveCalls, 0);
      await store.upsertRoot(
        WatchedRootConfig(
          id: 'r1',
          path: '/music/krautrock',
          label: 'Krautrock',
          enabled: true,
          addedAt: DateTime.utc(2026, 12, 30),
        ),
      );
      final loaded = await store.loadRoots();
      expect(resolveCalls, 1);
      expect(loaded, hasLength(1));
      expect(loaded.first.label, 'Krautrock');
    },
  );
}

LocalLibraryDependencies _buildDependencies({
  required LocalMediaLibraryRepository library,
  WatchedFolderSyncEngine? watchedEngine,
}) {
  return LocalLibraryDependencies(
    libraryRepository: library,
    collectionRepository: _Collections(),
    metadataRepository: _Metadata(),
    playHistoryRepository: _History(),
    relinkService: _Relink(),
    libraryImportService: _LibraryImport(),
    playbackSession: _Session(),
    audioPlayer: _Audio(),
    lyricsImport: LyricsImportDependencies(
      lyricsResolver: _StubLyricsResolver(),
      importer: _LyricImporter(),
    ),
    watchedFolderSyncEngine: watchedEngine,
  );
}

class _MemoryLibrary implements LocalMediaLibraryRepository {
  final Map<String, LocalMediaLibraryEntry> _entries = {};
  final Set<String> _roots = {};

  @override
  Future<List<LocalMediaLibraryEntry>> getAll() async =>
      _entries.values.toList(growable: false);

  @override
  Future<List<LocalMediaLibraryEntry>> addPaths(Iterable<String> paths) async {
    final now = DateTime.utc(2026, 12, 30);
    for (final path in paths) {
      final fileName = path.split(RegExp(r'[/\\]')).last;
      final dot = fileName.lastIndexOf('.');
      final format = dot > 0 ? fileName.substring(dot + 1) : '';
      _entries[path] = LocalMediaLibraryEntry(
        sourcePath: path,
        format: format,
        addedAt: now,
        lastSeenAt: now,
      );
    }
    return getAll();
  }

  @override
  Future<void> addRoot(String rootPath) async {
    _roots.add(rootPath);
  }

  @override
  Future<List<String>> getRoots() async => _roots.toList(growable: false);

  @override
  Future<void> remove(String sourcePath) async {
    _entries.remove(sourcePath);
  }

  @override
  Future<List<LocalMediaLibraryEntry>> refreshFromRoots(
    Iterable<String> supportedExtensions,
  ) => getAll();

  @override
  Future<List<LocalMediaLibraryEntry>> refreshMetadata({bool force = false}) =>
      getAll();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemoryWatchedRootsStore implements WatchedRootsStore {
  List<WatchedRootConfig> roots;
  WatchedRootSyncPolicy policy;
  final List<LibrarySyncReport> history = [];

  _MemoryWatchedRootsStore({
    List<WatchedRootConfig>? initialRoots,
    WatchedRootSyncPolicy? initialPolicy,
  }) : roots = List<WatchedRootConfig>.of(initialRoots ?? const []),
       policy = initialPolicy ?? const WatchedRootSyncPolicy();

  @override
  Future<List<WatchedRootConfig>> loadRoots() async =>
      List<WatchedRootConfig>.unmodifiable(roots);

  @override
  Future<void> saveRoots(List<WatchedRootConfig> next) async {
    roots = List<WatchedRootConfig>.of(next);
  }

  @override
  Future<WatchedRootConfig> upsertRoot(WatchedRootConfig root) async {
    final index = roots.indexWhere((r) => r.id == root.id);
    if (index >= 0) {
      roots[index] = root;
    } else {
      roots.add(root);
    }
    return root;
  }

  @override
  Future<void> removeRoot(String rootId) async {
    roots.removeWhere((r) => r.id == rootId);
  }

  @override
  Future<WatchedRootSyncPolicy> loadPolicy() async => policy;

  @override
  Future<void> savePolicy(WatchedRootSyncPolicy next) async {
    policy = next;
  }

  @override
  Future<List<LibrarySyncReport>> loadSyncHistory({int limit = 20}) async =>
      history.take(limit).toList(growable: false);

  @override
  Future<void> recordSyncReport(LibrarySyncReport report) async {
    history.insert(0, report);
  }
}

class _FakeScanner implements WatchedFolderFileScanner {
  final Map<String, WatchedRootScanSnapshot> snapshotsByRoot;

  _FakeScanner({Map<String, WatchedRootScanSnapshot>? snapshotsByRoot})
    : snapshotsByRoot = Map<String, WatchedRootScanSnapshot>.of(
        snapshotsByRoot ?? const {},
      );

  @override
  Future<WatchedRootScanSnapshot> scanRoot({
    required WatchedRootConfig root,
    required WatchedRootSyncPolicy policy,
    WatchedSyncCancellationToken? cancellationToken,
  }) async {
    return snapshotsByRoot[root.path] ??
        const WatchedRootScanSnapshot(rootExists: true, files: []);
  }
}

class _Collections implements LocalMediaCollectionRepository {
  @override
  Stream<int> get changes => const Stream<int>.empty();

  @override
  Future<List<LocalPlaylist>> getPlaylists() async => const [];

  @override
  Future<bool> isFavorite(String sourcePath) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Metadata implements LocalMediaMetadataRepository {
  @override
  Future<List<LocalMediaMetadata>> getAll() async => const [];

  @override
  Future<LocalMediaMetadata?> getForAudio(String sourcePath) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _History implements PlayHistoryRepository {
  @override
  Future<List<PlayHistory>> getRecentPlayHistory({int limit = 20}) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Relink implements LocalMediaRelinkService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LibraryImport implements AudioLibraryImportService {
  @override
  List<String> get supportedExtensions => const ['.mp3', '.flac', '.wav'];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements PlaybackSessionService {
  @override
  PlaybackSessionState get currentState => const PlaybackSessionState();

  @override
  Stream<PlaybackSessionState> get stateStream =>
      const Stream<PlaybackSessionState>.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio implements AudioPlayerService {
  @override
  PlaybackState get currentState => const PlaybackState(
    isPlaying: false,
    isBuffering: false,
    isLoading: false,
    isCompleted: false,
    position: Duration.zero,
    bufferedPosition: Duration.zero,
    duration: Duration.zero,
    speed: 1.0,
    volume: 1.0,
  );

  @override
  Stream<PlaybackState> get stateStream => const Stream<PlaybackState>.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubLyricsResolver implements PlaybackLyricsResolver {
  @override
  final ProjectRepository projectRepository = MemoryProjectRepository();

  @override
  final LocalMediaMetadataRepository metadataRepository = _Metadata();

  @override
  Future<PlaybackLyricsResolution> resolveAndSync(PlaybackItem item) async =>
      const PlaybackLyricsResolution(projectId: null, hasLyrics: false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LyricImporter implements LyricFileImportService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
