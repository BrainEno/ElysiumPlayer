import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/default_ab_loop_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_collection_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_metadata_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_path_canonicalizer.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_preview_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_microphone_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_recording_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_take_history_store.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_lyrics_availability.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/presentation/playback_screen_dependencies.dart';
import 'package:lyric_forge_ktv/features/player/presentation/screens/now_playing_screen.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/seekable_progress_bar.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/repositories/project_repository.dart';

void main() {
  group('SeekableProgressBar A-B loop markers', () {
    const baseState = PlaybackState(
      isPlaying: true,
      isBuffering: false,
      isLoading: false,
      isCompleted: false,
      position: Duration(seconds: 30),
      bufferedPosition: Duration(seconds: 60),
      duration: Duration(seconds: 120),
      volume: 1.0,
      speed: 1.0,
    );

    testWidgets('renders no markers when loopStart is null', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SeekableProgressBar(state: baseState, onSeek: (_) {}),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-marker-a')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-marker-b')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-range')),
        findsNothing,
      );
    });

    testWidgets('renders only marker A when loopStart is set without loopEnd', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SeekableProgressBar(
              state: baseState,
              onSeek: (_) {},
              loopStart: const Duration(seconds: 20),
            ),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-marker-a')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-marker-b')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-range')),
        findsNothing,
      );
    });

    testWidgets('renders range highlight and A/B markers when loop is active', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SeekableProgressBar(
              state: baseState,
              onSeek: (_) {},
              loopStart: const Duration(seconds: 20),
              loopEnd: const Duration(seconds: 60),
            ),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-marker-a')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-marker-b')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-range')),
        findsOneWidget,
      );
    });

    testWidgets('SeekableProgressBar.mini renders A-B markers cleanly', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SeekableProgressBar.mini(
              state: baseState,
              onSeek: (_) {},
              loopStart: const Duration(seconds: 15),
              loopEnd: const Duration(seconds: 45),
            ),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-range')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-marker-a')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-marker-b')),
        findsOneWidget,
      );
    });
  });

  testWidgets(
    'NowPlayingScreen reflects AbLoopService state live on SeekableProgressBar',
    (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final item = PlaybackItem(
        id: 'track-ab',
        title: 'Practice Riff',
        artist: 'Session Band',
        audioAsset: const AudioAsset(
          originalPath: '/tmp/practice.flac',
          format: 'flac',
          duration: Duration(seconds: 180),
        ),
      );
      final session = _FakePlaybackSession(
        PlaybackSessionState(queue: [item], currentIndex: 0),
      );
      final audio = _FakeAudioPlayer(
        const PlaybackState(
          isPlaying: true,
          isBuffering: false,
          isLoading: false,
          isCompleted: false,
          position: Duration(seconds: 20),
          bufferedPosition: Duration(seconds: 60),
          duration: Duration(seconds: 180),
          volume: 1.0,
          speed: 1.0,
        ),
      );
      final abLoop = DefaultAbLoopService(
        playbackSession: session,
        audioPlayer: audio,
      );
      addTearDown(() {
        abLoop.dispose();
        session.close();
        audio.close();
      });

      final deps = NowPlayingDependencies(
        playbackSession: session,
        audioPlayer: audio,
        lyricsResolver: PlaybackLyricsResolver(
          projectRepository: _DummyProjectRepo(),
          metadataRepository: _DummyMetadataRepo(),
          playbackSession: session,
          pathCanonicalizer: _DummyCanonicalizer(),
        ),
        localCollectionRepository: _DummyCollectionRepo(),
        immersiveKtv: ImmersiveKtvDependencies(
          projectRepository: _DummyProjectRepo(),
          metadataRepository: _DummyMetadataRepo(),
          audioPlayer: audio,
          playbackSession: session,
          pathCanonicalizer: _DummyCanonicalizer(),
          microphoneService: _DummyMicService(),
          recordingService: _DummyRecService(),
          takeHistoryStore: _DummyTakeStore(),
          previewService: _DummyPreviewService(),
        ),
        abLoop: abLoop,
      );

      await tester.pumpWidget(
        MaterialApp(home: NowPlayingScreen(dependencies: deps)),
      );
      await tester.pumpAndSettle();

      // Initially inactive: no markers.
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-marker-a')),
        findsNothing,
      );

      // Tap once at 00:20 -> sets Point A.
      await tester.tap(find.byKey(const ValueKey('now-playing:ab-loop')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-marker-a')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-range')),
        findsNothing,
      );

      // Advance playback to 00:50 and tap again -> sets Point B and range.
      audio.emitPosition(const Duration(seconds: 50));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('now-playing:ab-loop')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-marker-a')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-marker-b')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-range')),
        findsOneWidget,
      );

      // Tap third time -> clears A-B loop and markers.
      await tester.tap(find.byKey(const ValueKey('now-playing:ab-loop')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-marker-a')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('seekable-progress:ab-range')),
        findsNothing,
      );
    },
  );
}

class _FakePlaybackSession implements PlaybackSessionService {
  _FakePlaybackSession(this._state);

  final PlaybackSessionState _state;
  final _controller = StreamController<PlaybackSessionState>.broadcast();

  @override
  PlaybackSessionState get currentState => _state;

  @override
  Stream<PlaybackSessionState> get stateStream => _controller.stream;

  void close() => _controller.close();

  @override
  Future<void> seek(Duration position) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAudioPlayer implements AudioPlayerService {
  _FakeAudioPlayer(this._state);

  PlaybackState _state;
  final _controller = StreamController<PlaybackState>.broadcast();

  @override
  PlaybackState get currentState => _state;

  @override
  Stream<PlaybackState> get stateStream => _controller.stream;

  @override
  Stream<Duration> get positionStream =>
      _controller.stream.map((state) => state.position);

  void emitPosition(Duration position) {
    _state = _state.copyWith(position: position);
    _controller.add(_state);
  }

  void close() => _controller.close();

  @override
  Future<void> seek(Duration position) async {
    emitPosition(position);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DummyProjectRepo implements ProjectRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DummyMetadataRepo implements LocalMediaMetadataRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DummyCollectionRepo implements LocalMediaCollectionRepository {
  @override
  Stream<int> get changes => const Stream<int>.empty();

  @override
  Future<bool> isFavorite(String sourcePath) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DummyCanonicalizer implements AudioPathCanonicalizer {
  @override
  String canonicalize(String path) => path;
}

class _DummyMicService implements KtvMicrophoneService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DummyRecService implements KtvRecordingService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DummyTakeStore implements KtvTakeHistoryStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DummyPreviewService implements AudioPreviewService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
