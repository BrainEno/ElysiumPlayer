import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/player/data/repositories/file_local_media_metadata_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_metadata.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_collection_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_metadata_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_path_canonicalizer.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_preview_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_microphone_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_recording_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_take_history_store.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/local_song_lyrics_store.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_lyrics_availability.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_lyrics_project_resolver.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/presentation/playback_screen_dependencies.dart';
import 'package:lyric_forge_ktv/features/player/presentation/screens/now_playing_screen.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

PlaybackItem _song({String title = '旧歌名', bool hasLyrics = false}) =>
    PlaybackItem(
      id: 'local-1',
      title: title,
      artist: 'My Little Airport',
      hasLyrics: hasLyrics,
      audioAsset: const AudioAsset(
        originalPath: '/music/song.mp3',
        format: 'mp3',
        duration: Duration(minutes: 3),
      ),
    );

void main() {
  test(
    'saveLocalSongLyrics stores lyrics directly on metadata without creating a lyric project',
    () async {
      final projectRepo = MemoryProjectRepository();
      final metaRepo = _MemoryMetadataRepo();
      final session = _FakeSession(_song());
      const canonicalizer = _PassthroughCanonicalizer();

      final doc = LyricDocument(
        language: 'zh',
        lines: const [
          LyricLine(
            id: 'l1',
            startTime: Duration(seconds: 5),
            endTime: Duration(seconds: 10),
            text: '你在哪里 我竟不知',
          ),
        ],
        metadata: const {'timed': true},
      );

      await saveLocalSongLyrics(
        audioPath: '/music/song.mp3',
        result: LyricImportResult(
          document: doc,
          format: LyricImportFormat.lrc,
          sourcePath: 'online:lrclib',
          detectedEncoding: 'utf-8',
        ),
        metadataRepository: metaRepo,
        playbackSession: session,
        pathCanonicalizer: canonicalizer,
        source: 'online-lyrics',
      );

      expect(await projectRepo.getAllProjects(), isEmpty);
      expect(session.currentState.currentItem?.hasLyrics, isTrue);

      final resolution = await resolvePlaybackLyrics(
        item: session.currentState.currentItem!,
        projectRepository: projectRepo,
        metadataRepository: metaRepo,
        pathCanonicalizer: canonicalizer,
      );
      expect(resolution.hasLyrics, isTrue);
      expect(resolution.hasLocalLyrics, isTrue);
      expect(resolution.projectId, isNull);
      expect(resolution.localLyrics?.lines.single.text, '你在哪里 我竟不知');
    },
  );

  testWidgets(
    'NowPlayingScreen centers transport bar, exposes lyrics toggle, and edits title on double-click',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 680));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final projectRepo = MemoryProjectRepository();
      final metaRepo = _MemoryMetadataRepo();
      final session = _FakeSession(_song(title: '原始歌名'));
      final audio = _FakeAudio();
      const canonicalizer = _PassthroughCanonicalizer();
      final resolver = PlaybackLyricsResolver(
        projectRepository: projectRepo,
        metadataRepository: metaRepo,
        playbackSession: session,
        pathCanonicalizer: canonicalizer,
      );
      final deps = NowPlayingDependencies(
        playbackSession: session,
        audioPlayer: audio,
        lyricsResolver: resolver,
        localCollectionRepository: _FakeCollections(),
        immersiveKtv: ImmersiveKtvDependencies(
          projectRepository: projectRepo,
          metadataRepository: metaRepo,
          audioPlayer: audio,
          playbackSession: session,
          pathCanonicalizer: canonicalizer,
          microphoneService: _NoopMic(),
          recordingService: _NoopRecording(),
          takeHistoryStore: _NoopTakes(),
          previewService: _NoopPreview(),
        ),
        metadataRepository: metaRepo,
      );

      await tester.pumpWidget(
        MaterialApp(home: NowPlayingScreen(dependencies: deps)),
      );
      await tester.pumpAndSettle();

      // 1. Lyrics button is always visible even when song has no lyrics.
      expect(
        find.byKey(const ValueKey('now-playing:lyrics-toggle')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('now-playing:lyrics-cta')),
        findsOneWidget,
      );

      // 2. Transport bar is horizontally centered inside its parent container.
      final transportFinder = find.byKey(
        const ValueKey('now-playing:transport-bar'),
      );
      final transportRect = tester.getRect(transportFinder);
      final sliderRect = tester.getRect(find.byType(Slider).first);
      expect(
        (transportRect.center.dx - sliderRect.center.dx).abs(),
        lessThan(24),
      );

      // 3. Double-clicking song title opens inline editor and saves to metadata.
      final titleFinder = find.byKey(const ValueKey('now-playing:song-title'));
      await tester.tap(titleFinder);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(titleFinder);
      await tester.pumpAndSettle();

      final fieldFinder = find.byKey(
        const ValueKey('now-playing:inline-title-field'),
      );
      expect(fieldFinder, findsOneWidget);
      await tester.enterText(fieldFinder, '新歌名');
      await tester.tap(
        find.byKey(const ValueKey('now-playing:inline-title-save')),
      );
      await tester.pumpAndSettle();

      expect(session.currentState.currentItem?.title, '新歌名');
      final savedMeta = await metaRepo.getForAudio('/music/song.mp3');
      expect(savedMeta?.title, '新歌名');
    },
  );

  testWidgets(
    'NowPlayingScreen compact lyrics mode renders clean lyrics without duplicate bottom bar',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final projectRepo = MemoryProjectRepository();
      final metaRepo = _MemoryMetadataRepo();
      final session = _FakeSession(_song(title: '你說之後會找我', hasLyrics: true));
      final audio = _FakeAudio();
      const canonicalizer = _PassthroughCanonicalizer();
      final resolver = PlaybackLyricsResolver(
        projectRepository: projectRepo,
        metadataRepository: metaRepo,
        playbackSession: session,
        pathCanonicalizer: canonicalizer,
      );
      final deps = NowPlayingDependencies(
        playbackSession: session,
        audioPlayer: audio,
        lyricsResolver: resolver,
        localCollectionRepository: _FakeCollections(),
        immersiveKtv: ImmersiveKtvDependencies(
          projectRepository: projectRepo,
          metadataRepository: metaRepo,
          audioPlayer: audio,
          playbackSession: session,
          pathCanonicalizer: canonicalizer,
          microphoneService: _NoopMic(),
          recordingService: _NoopRecording(),
          takeHistoryStore: _NoopTakes(),
          previewService: _NoopPreview(),
        ),
        metadataRepository: metaRepo,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: NowPlayingScreen(dependencies: deps, initialShowLyrics: true),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('now-playing:compact-lyrics-bottom-bar')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('player-lyrics-pane-replace-lyrics')),
        findsNothing,
      );
    },
  );

  test(
    'FileLocalMediaMetadataRepository emits change events on save',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('meta_changes_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final repo = FileLocalMediaMetadataRepository(rootDirectory: tempDir);
      final events = <int>[];
      final sub = localMediaMetadataChangesOf(repo).listen(events.add);
      addTearDown(sub.cancel);

      await repo.save(
        LocalMediaMetadata(
          sourcePath: '/music/test.mp3',
          title: '更新后的歌名',
          artist: 'My Little Airport',
          updatedAt: DateTime(2026, 1, 1),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(events, isNotEmpty);
    },
  );
}

class _PassthroughCanonicalizer implements AudioPathCanonicalizer {
  const _PassthroughCanonicalizer();

  @override
  String canonicalize(String path) => path;
}

class _MemoryMetadataRepo implements LocalMediaMetadataRepository {
  final Map<String, LocalMediaMetadata> _store = {};

  @override
  Future<LocalMediaMetadata?> getForAudio(String sourcePath) async =>
      _store[sourcePath];

  @override
  Future<LocalMediaMetadata> save(LocalMediaMetadata metadata) async {
    _store[metadata.sourcePath] = metadata;
    return metadata;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSession implements PlaybackSessionService {
  _FakeSession(PlaybackItem initial)
    : _state = PlaybackSessionState(queue: [initial], currentIndex: 0);

  PlaybackSessionState _state;
  final _controller = StreamController<PlaybackSessionState>.broadcast();

  @override
  PlaybackSessionState get currentState => _state;

  @override
  Stream<PlaybackSessionState> get stateStream => _controller.stream;

  @override
  Future<void> updateItem(PlaybackItem item) async {
    final nextQueue = _state.queue
        .map((q) => q.id == item.id ? item : q)
        .toList();
    _state = _state.copyWith(queue: nextQueue);
    _controller.add(_state);
  }

  @override
  Future<void> togglePlayPause() async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> skipNext() async {}

  @override
  Future<void> skipPrevious() async {}

  @override
  Future<void> setRepeatMode(PlaybackRepeatMode mode) async {}

  Future<void> toggleShuffle() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAudio implements AudioPlayerService {
  static const _state = PlaybackState(
    isPlaying: true,
    isBuffering: false,
    isLoading: false,
    isCompleted: false,
    position: Duration(seconds: 22),
    bufferedPosition: Duration.zero,
    duration: Duration(minutes: 3),
    speed: 1.0,
    volume: 0.8,
  );

  @override
  PlaybackState get currentState => _state;

  @override
  Stream<PlaybackState> get stateStream => const Stream.empty();

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCollections implements LocalMediaCollectionRepository {
  @override
  Stream<int> get changes => const Stream<int>.empty();

  @override
  Future<bool> isFavorite(String sourcePath) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoopMic implements KtvMicrophoneService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoopRecording implements KtvRecordingService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoopTakes implements KtvTakeHistoryStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoopPreview implements AudioPreviewService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
