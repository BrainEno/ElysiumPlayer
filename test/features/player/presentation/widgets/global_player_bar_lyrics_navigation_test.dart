import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/core/navigation/routes.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_metadata.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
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
import 'package:lyric_forge_ktv/features/player/presentation/local_library_dependencies.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/global_player_bar.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/repositories/project_repository.dart';

const _playing = PlaybackState(
  isPlaying: true,
  isBuffering: false,
  isLoading: false,
  isCompleted: false,
  position: Duration(seconds: 30),
  bufferedPosition: Duration.zero,
  duration: Duration(minutes: 4),
  speed: 1.0,
  volume: 1.0,
);

PlaybackItem _localSong({required bool hasLyrics, String? projectId}) =>
    PlaybackItem(
      id: 'song-1',
      title: '晴天',
      artist: '周杰伦',
      projectId: projectId,
      hasLyrics: hasLyrics,
      audioAsset: const AudioAsset(
        originalPath: '/music/qingtian.flac',
        format: 'flac',
        duration: Duration(minutes: 4),
      ),
    );

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  testWidgets(
    'desktop player bar lyrics button opens scrolling player instead of editor when lyrics exist',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final pushedRoutes = <String>[];
      final resolver = _StubLyricsResolver(resolvedProjectId: 'proj-qingtian');

      await tester.pumpWidget(
        _host(
          GlobalPlayerBar(
            dependencies: _dependencies(
              PlaybackSessionState(
                queue: [_localSong(hasLyrics: true)],
                currentIndex: 0,
              ),
              resolver,
            ),
          ),
          pushedRoutes,
        ),
      );
      await tester.pumpAndSettle();

      final btn = find.byKey(const ValueKey('player-bar:lyrics-button'));
      expect(btn, findsOneWidget);
      await tester.tap(btn);
      await tester.pumpAndSettle();

      expect(pushedRoutes, contains(Routes.playerPath('proj-qingtian')));
      expect(
        pushedRoutes,
        isNot(contains(Routes.lyricEditorPath('proj-qingtian'))),
      );
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'desktop player bar lyrics button navigates directly to scrolling player for project item',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final pushedRoutes = <String>[];
      final resolver = _StubLyricsResolver(resolvedProjectId: null);

      await tester.pumpWidget(
        _host(
          GlobalPlayerBar(
            dependencies: _dependencies(
              PlaybackSessionState(
                queue: [_localSong(hasLyrics: true, projectId: 'proj-direct')],
                currentIndex: 0,
              ),
              resolver,
            ),
          ),
          pushedRoutes,
        ),
      );
      await tester.pumpAndSettle();

      final btn = find.byKey(const ValueKey('player-bar:lyrics-button'));
      expect(btn, findsOneWidget);
      await tester.tap(btn);
      await tester.pumpAndSettle();

      expect(pushedRoutes, contains(Routes.playerPath('proj-direct')));
      expect(
        pushedRoutes,
        isNot(contains(Routes.lyricEditorPath('proj-direct'))),
      );
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'desktop player bar opens import source sheet when no lyrics project is linked',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final pushedRoutes = <String>[];
      final resolver = _StubLyricsResolver(resolvedProjectId: null);

      await tester.pumpWidget(
        _host(
          GlobalPlayerBar(
            dependencies: _dependencies(
              PlaybackSessionState(
                queue: [_localSong(hasLyrics: false)],
                currentIndex: 0,
              ),
              resolver,
            ),
          ),
          pushedRoutes,
        ),
      );
      await tester.pumpAndSettle();

      final btn = find.byKey(const ValueKey('player-bar:lyrics-button'));
      expect(btn, findsOneWidget);
      await tester.tap(btn);
      await tester.pumpAndSettle();

      // Should open the lyrics source sheet instead of pushing a player/editor route.
      expect(pushedRoutes, isEmpty);
      expect(find.text('导入歌词文件'), findsWidgets);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'compact desktop bar overflow menu opens scrolling player when lyrics exist',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await tester.binding.setSurfaceSize(const Size(680, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final pushedRoutes = <String>[];
      final resolver = _StubLyricsResolver(resolvedProjectId: 'proj-compact');

      await tester.pumpWidget(
        _host(
          GlobalPlayerBar(
            dependencies: _dependencies(
              PlaybackSessionState(
                queue: [_localSong(hasLyrics: true)],
                currentIndex: 0,
              ),
              resolver,
            ),
          ),
          pushedRoutes,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('player-bar:song-actions')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开歌词'));
      await tester.pumpAndSettle();

      expect(pushedRoutes, contains(Routes.playerPath('proj-compact')));
      expect(
        pushedRoutes,
        isNot(contains(Routes.lyricEditorPath('proj-compact'))),
      );
      debugDefaultTargetPlatformOverride = null;
    },
  );
}

Widget _host(Widget bar, List<String> routes) => MaterialApp(
  onGenerateRoute: (settings) {
    routes.add(settings.name ?? '');
    return MaterialPageRoute<void>(
      settings: settings,
      builder: (_) => const Scaffold(body: Text('歌词播放页')),
    );
  },
  home: Scaffold(bottomNavigationBar: bar),
);

LocalLibraryDependencies _dependencies(
  PlaybackSessionState session,
  PlaybackLyricsResolver resolver,
) => LocalLibraryDependencies(
  libraryRepository: _Library(),
  collectionRepository: _Collections(),
  metadataRepository: _Metadata(),
  playHistoryRepository: _History(),
  relinkService: _Relink(),
  libraryImportService: _LibraryImport(),
  playbackSession: _Session(session),
  audioPlayer: _Audio(_playing),
  lyricsImport: LyricsImportDependencies(
    lyricsResolver: resolver,
    importer: _LyricImporter(),
  ),
);

class _StubLyricsResolver implements PlaybackLyricsResolver {
  _StubLyricsResolver({required this.resolvedProjectId});

  final String? resolvedProjectId;

  @override
  final ProjectRepository projectRepository = MemoryProjectRepository();

  @override
  final LocalMediaMetadataRepository metadataRepository = _Metadata();

  @override
  Future<PlaybackLyricsResolution> resolveAndSync(PlaybackItem item) async {
    return PlaybackLyricsResolution(
      projectId: resolvedProjectId,
      hasLyrics: resolvedProjectId != null,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements PlaybackSessionService {
  _Session(this.currentState);

  @override
  final PlaybackSessionState currentState;

  @override
  Stream<PlaybackSessionState> get stateStream =>
      const Stream<PlaybackSessionState>.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio implements AudioPlayerService {
  _Audio(this.currentState);

  @override
  final PlaybackState currentState;

  @override
  Stream<PlaybackState> get stateStream => const Stream<PlaybackState>.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Library implements LocalMediaLibraryRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Collections implements LocalMediaCollectionRepository {
  @override
  Stream<int> get changes => const Stream<int>.empty();

  @override
  Future<bool> isFavorite(String sourcePath) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Metadata implements LocalMediaMetadataRepository {
  @override
  Future<LocalMediaMetadata?> getForAudio(String sourcePath) async => null;

  @override
  Future<List<LocalMediaMetadata>> getAll() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _History implements PlayHistoryRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Relink implements LocalMediaRelinkService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LibraryImport implements AudioLibraryImportService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LyricImporter implements LyricFileImportService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
