import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/default_sleep_timer_service.dart';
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
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/repositories/project_repository.dart';

void main() {
  NowPlayingDependencies buildDeps({
    required _FakePlaybackSession session,
    required _FakeAudioPlayer audio,
    required DefaultSleepTimerService sleepTimer,
  }) {
    return NowPlayingDependencies(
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
      sleepTimer: sleepTimer,
    );
  }

  testWidgets(
    'NowPlayingScreen sleep timer sheet and all playback speed presets sync with backend',
    (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final item = PlaybackItem(
        id: 'track-1',
        title: 'Machine Gun',
        artist: 'Peter Brotzmann Octet',
        audioAsset: const AudioAsset(
          originalPath: '/tmp/machine_gun.flac',
          format: 'flac',
          duration: Duration(minutes: 17, seconds: 15),
        ),
      );
      final session = _FakePlaybackSession(
        PlaybackSessionState(queue: [item], currentIndex: 0),
      );
      final audio = _FakeAudioPlayer();
      final sleepTimer = DefaultSleepTimerService(
        playbackSession: session,
        audioPlayer: audio,
        tickInterval: const Duration(seconds: 30),
      );
      addTearDown(() {
        sleepTimer.dispose();
        session.close();
        audio.close();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: NowPlayingScreen(
            dependencies: buildDeps(
              session: session,
              audio: audio,
              sleepTimer: sleepTimer,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open sleep timer sheet and pick 15 minutes.
      await tester.tap(find.byTooltip('睡眠定时'));
      await tester.pumpAndSettle();
      expect(find.text('睡眠定时'), findsOneWidget);
      await tester.tap(find.text('15 分钟'));
      await tester.pumpAndSettle();
      expect(find.text('15:00'), findsOneWidget);

      // Reopen sheet and cancel sleep timer.
      await tester.tap(find.text('15:00'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭定时'));
      await tester.pumpAndSettle();
      expect(find.text('15:00'), findsNothing);
      expect(find.byTooltip('睡眠定时'), findsOneWidget);

      // Cycle across all 5 speed presets and verify backend + UI stay in sync.
      var currentLabel = '1.0x';
      for (final preset in <(double, String)>[
        (0.75, '0.75x'),
        (1.25, '1.25x'),
        (1.5, '1.5x'),
        (2.0, '2.0x'),
        (1.0, '1.0x'),
      ]) {
        await tester.tap(find.text(currentLabel));
        await tester.pumpAndSettle();
        await tester.tap(find.text(preset.$2).last);
        await tester.pumpAndSettle();
        expect(audio.lastSpeed, preset.$1);
        expect(find.text(preset.$2), findsOneWidget);
        currentLabel = preset.$2;
      }
    },
  );

  testWidgets(
    'NowPlayingScreen handles UnsupportedError from speed backend gracefully without desync',
    (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final item = PlaybackItem(
        id: 'track-2',
        title: 'Live Feedback',
        artist: 'Test Unit',
        audioAsset: const AudioAsset(
          originalPath: '/tmp/live.mp3',
          format: 'mp3',
          duration: Duration(minutes: 4),
        ),
      );
      final session = _FakePlaybackSession(
        PlaybackSessionState(queue: [item], currentIndex: 0),
      );
      final audio = _FakeAudioPlayer(rejectSpeed: true);
      final sleepTimer = DefaultSleepTimerService(
        playbackSession: session,
        audioPlayer: audio,
      );
      addTearDown(() {
        sleepTimer.dispose();
        session.close();
        audio.close();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: NowPlayingScreen(
            dependencies: buildDeps(
              session: session,
              audio: audio,
              sleepTimer: sleepTimer,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('1.0x'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1.5x'));
      await tester.pumpAndSettle();

      // UI stays at real backend speed 1.0x and displays graceful feedback.
      expect(find.text('1.0x'), findsOneWidget);
      expect(find.text('当前音频后端暂不支持调整播放倍速'), findsOneWidget);
    },
  );
}

class _FakePlaybackSession implements PlaybackSessionService {
  final StreamController<PlaybackSessionState> _controller =
      StreamController<PlaybackSessionState>.broadcast();
  final PlaybackSessionState _state;

  _FakePlaybackSession(this._state);

  void close() => _controller.close();

  @override
  PlaybackSessionState get currentState => _state;

  @override
  Stream<PlaybackSessionState> get stateStream => _controller.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAudioPlayer implements AudioPlayerService {
  final bool rejectSpeed;
  final StreamController<PlaybackState> _controller =
      StreamController<PlaybackState>.broadcast();
  PlaybackState _state = const PlaybackState.idle().copyWith(
    isPlaying: true,
    duration: const Duration(minutes: 17, seconds: 15),
    position: const Duration(seconds: 30),
  );
  double lastSpeed = 1.0;

  _FakeAudioPlayer({this.rejectSpeed = false});

  void close() => _controller.close();

  @override
  Future<void> setSpeed(double speed) async {
    if (rejectSpeed) {
      throw UnsupportedError('speed not supported');
    }
    lastSpeed = speed;
    _state = _state.copyWith(speed: speed);
    _controller.add(_state);
  }

  @override
  Future<void> pause() async {
    _state = _state.copyWith(isPlaying: false);
    _controller.add(_state);
  }

  @override
  PlaybackState get currentState => _state;

  @override
  Stream<PlaybackState> get stateStream => _controller.stream;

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

class _DummyCanonicalizer implements AudioPathCanonicalizer {
  @override
  String canonicalize(String path) => path;
}

class _DummyCollectionRepo implements LocalMediaCollectionRepository {
  @override
  Stream<int> get changes => const Stream<int>.empty();

  @override
  Future<bool> isFavorite(String canonicalPath) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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
