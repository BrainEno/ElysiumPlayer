import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/default_playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/data/services/system_media_audio_handler.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart'
    as app;
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';

/// Regression coverage for [LyricForgeSystemMediaHandler] (#223):
/// - Platform media session state projection (queue, mediaItem, controls,
///   processingState, repeat/shuffle modes, error propagation).
/// - Lock-screen / headset control routing and clamping (play/pause idempotency,
///   fastForward/rewind clamping, playFromMediaId, stop, speed, repeat/shuffle).
/// - Audio interruption / becoming-noisy safety (pause while already paused must
///   never accidentally resume playback).
/// - Remote artwork cache-miss fallback to protected remoteArtworkUri.
/// - Clean subscription teardown on disposeBridge().
void main() {
  group('LyricForgeSystemMediaHandler (#223)', () {
    late _FakeAudioPlayer audio;
    late DefaultPlaybackSessionService session;
    late LyricForgeSystemMediaHandler handler;

    setUp(() {
      audio = _FakeAudioPlayer();
      session = DefaultPlaybackSessionService(audio);
      handler = LyricForgeSystemMediaHandler(session: session, audio: audio);
    });

    tearDown(() async {
      await handler.disposeBridge();
      await session.dispose();
      await audio.dispose();
    });

    test('publishes idle state when queue is empty', () {
      expect(handler.queue.value, isEmpty);
      expect(handler.mediaItem.value, isNull);
      expect(
        handler.playbackState.value.processingState,
        AudioProcessingState.idle,
      );
      expect(handler.playbackState.value.controls, isEmpty);
      expect(handler.playbackState.value.systemActions, isEmpty);
      expect(handler.playbackState.value.queueIndex, isNull);
    });

    test(
      'projects queue, active media item, controls, and processing states',
      () async {
        final items = [
          _localItem('t1', 'First Song', artist: 'Artist A', album: 'Album 1'),
          _localItem('t2', 'Second Song', artist: 'Artist B'),
          _localItem('t3', 'Third Song'),
        ];

        await session.setQueue(items, startIndex: 1);
        await pumpEventQueue();

        expect(handler.queue.value.map((m) => m.id), ['t1', 't2', 't3']);
        expect(handler.mediaItem.value?.id, 't2');
        expect(handler.mediaItem.value?.title, 'Second Song');
        expect(handler.mediaItem.value?.artist, 'Artist B');
        expect(handler.playbackState.value.queueIndex, 1);
        expect(handler.playbackState.value.playing, isTrue);
        expect(
          handler.playbackState.value.processingState,
          AudioProcessingState.ready,
        );
        expect(handler.playbackState.value.controls, [
          MediaControl.skipToPrevious,
          MediaControl.pause,
          MediaControl.skipToNext,
        ]);
        expect(handler.playbackState.value.androidCompactActionIndices, [
          0,
          1,
          2,
        ]);

        // Buffering state
        audio.emitState(audio.currentState.copyWith(isBuffering: true));
        await pumpEventQueue();
        expect(
          handler.playbackState.value.processingState,
          AudioProcessingState.buffering,
        );

        // Loading state takes precedence over buffering
        audio.emitState(
          audio.currentState.copyWith(isLoading: true, isBuffering: false),
        );
        await pumpEventQueue();
        expect(
          handler.playbackState.value.processingState,
          AudioProcessingState.loading,
        );

        // Error state takes precedence over everything
        audio.emitState(
          audio.currentState.copyWith(isLoading: false, error: 'decode failed'),
        );
        await pumpEventQueue();
        expect(
          handler.playbackState.value.processingState,
          AudioProcessingState.error,
        );
        expect(handler.playbackState.value.errorCode, 1);
        expect(handler.playbackState.value.errorMessage, 'decode failed');
      },
    );

    test(
      'audio interruption / becoming-noisy pause is idempotent and resumes cleanly',
      () async {
        await session.setQueue([_localItem('t1', 'Track One')]);
        await pumpEventQueue();
        expect(audio.currentState.isPlaying, isTrue);

        // First pause (e.g. becomingNoisyEventStream on headset unplug) pauses.
        await handler.pause();
        await pumpEventQueue();
        expect(audio.currentState.isPlaying, isFalse);
        expect(audio.pauseCalls, 1);

        // Second pause while already paused must be a no-op (must NOT toggle play).
        await handler.pause();
        await pumpEventQueue();
        expect(audio.currentState.isPlaying, isFalse);
        expect(audio.playCalls, 1);

        // Resume after interruption ends.
        await handler.play();
        await pumpEventQueue();
        expect(audio.currentState.isPlaying, isTrue);
        expect(audio.playCalls, 2);

        // Calling play() while already playing is a no-op.
        await handler.play();
        await pumpEventQueue();
        expect(audio.currentState.isPlaying, isTrue);
        expect(audio.playCalls, 2);
      },
    );

    test(
      'routes lock-screen navigation, clamping seek, speed, repeat, shuffle, and stop',
      () async {
        final items = [
          _localItem('t1', 'One'),
          _localItem('t2', 'Two'),
          _localItem('t3', 'Three'),
        ];
        await session.setQueue(items, startIndex: 0);
        await pumpEventQueue();

        // Fast-forward from 0 -> 10s, rewind from 10s -> 0s, rewind at 0s clamps to 0s.
        await handler.fastForward();
        expect(audio.seeks.last, const Duration(seconds: 10));

        await handler.rewind();
        expect(audio.seeks.last, Duration.zero);

        await handler.rewind();
        expect(audio.seeks.last, Duration.zero);

        // Fast-forward near the end clamps to duration (3:00).
        await handler.seek(const Duration(seconds: 175));
        await handler.fastForward();
        expect(audio.seeks.last, const Duration(minutes: 3));

        // Skip next / previous / queue index / playFromMediaId
        await handler.skipToNext();
        await pumpEventQueue();
        expect(session.currentState.currentItem?.id, 't2');

        await handler.skipToQueueItem(2);
        await pumpEventQueue();
        expect(session.currentState.currentItem?.id, 't3');

        await handler.playFromMediaId('t1');
        await pumpEventQueue();
        expect(session.currentState.currentItem?.id, 't1');

        // Unknown mediaId is ignored safely.
        await handler.playFromMediaId('missing-id');
        await pumpEventQueue();
        expect(session.currentState.currentItem?.id, 't1');

        // Speed, repeat, shuffle
        await handler.setSpeed(1.5);
        expect(audio.currentState.speed, 1.5);

        await handler.setRepeatMode(AudioServiceRepeatMode.one);
        await pumpEventQueue();
        expect(session.currentState.repeatMode, PlaybackRepeatMode.one);
        expect(
          handler.playbackState.value.repeatMode,
          AudioServiceRepeatMode.one,
        );

        await handler.setRepeatMode(AudioServiceRepeatMode.all);
        await pumpEventQueue();
        expect(session.currentState.repeatMode, PlaybackRepeatMode.all);
        expect(
          handler.playbackState.value.repeatMode,
          AudioServiceRepeatMode.all,
        );

        await handler.setShuffleMode(AudioServiceShuffleMode.all);
        await pumpEventQueue();
        expect(session.currentState.shuffleEnabled, isTrue);
        expect(
          handler.playbackState.value.shuffleMode,
          AudioServiceShuffleMode.all,
        );

        // Stop clears the queue completely.
        await handler.stop();
        await pumpEventQueue();
        expect(session.currentState.queue, isEmpty);
        expect(handler.mediaItem.value, isNull);
        expect(
          handler.playbackState.value.processingState,
          AudioProcessingState.idle,
        );
      },
    );

    test(
      'resolves remote artwork cache file and falls back to remoteArtworkUri when deleted',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'system_media_art_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });
        final cachedCover = File(
          '${tempDir.path}${Platform.pathSeparator}cover.jpg',
        );
        await cachedCover.writeAsBytes(const [1, 2, 3], flush: true);

        final remoteWithExistingCache = PlaybackItem(
          id: 'remote:1',
          title: 'Cached Remote',
          artworkPath: cachedCover.path,
          streamUri: Uri.parse('https://10.0.0.2:8443/v1/tracks/1/audio'),
          audioAsset: const AudioAsset(
            originalPath: 'https://10.0.0.2:8443/v1/tracks/1/audio',
            format: 'flac',
            metadata: {
              'remoteArtworkUri': 'https://10.0.0.2:8443/v1/tracks/1/artwork',
            },
          ),
        );

        await session.setQueue([remoteWithExistingCache]);
        await pumpEventQueue();
        expect(handler.mediaItem.value?.artUri, Uri.file(cachedCover.path));

        // Delete cached artwork and re-publish: must fall back to remote HTTPS URI.
        await cachedCover.delete();
        await session.updateItem(
          remoteWithExistingCache.copyWith(title: 'Cache Deleted Remote'),
        );
        await pumpEventQueue();
        expect(
          handler.mediaItem.value?.artUri,
          Uri.parse('https://10.0.0.2:8443/v1/tracks/1/artwork'),
        );

        // Non-http(s) remoteArtworkUri must not be published.
        await session.updateItem(
          remoteWithExistingCache.copyWith(
            artworkPath: cachedCover.path,
            audioAsset: remoteWithExistingCache.audioAsset.copyWith(
              metadata: const {'remoteArtworkUri': 'javascript:alert(1)'},
            ),
          ),
        );
        await pumpEventQueue();
        expect(handler.mediaItem.value?.artUri, isNull);
      },
    );

    test(
      'disposeBridge stops projecting subsequent session/player updates',
      () async {
        await session.setQueue([_localItem('t1', 'Before Dispose')]);
        await pumpEventQueue();
        expect(handler.mediaItem.value?.id, 't1');

        await handler.disposeBridge();
        await session.setQueue([_localItem('t2', 'After Dispose')]);
        await pumpEventQueue();

        expect(
          handler.mediaItem.value?.id,
          't1',
          reason: 'disposed bridge must not process further stream events',
        );
      },
    );
  });
}

PlaybackItem _localItem(
  String id,
  String title, {
  String? artist,
  String? album,
}) {
  return PlaybackItem(
    id: id,
    title: title,
    artist: artist,
    audioAsset: AudioAsset(
      originalPath: '/tmp/$id.mp3',
      format: 'mp3',
      duration: const Duration(minutes: 3),
      metadata: {'album': ?album},
    ),
  );
}

class _FakeAudioPlayer implements AudioPlayerService {
  final _stateController = StreamController<app.PlaybackState>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();

  app.PlaybackState _state = const app.PlaybackState.idle();
  final List<Duration> seeks = [];
  int playCalls = 0;
  int pauseCalls = 0;

  @override
  app.PlaybackState get currentState => _state;

  @override
  Stream<app.PlaybackState> get stateStream => _stateController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration?> get durationStream => _durationController.stream;

  void emitState(app.PlaybackState next) {
    _state = next;
    _stateController.add(_state);
  }

  @override
  Future<void> loadProjectAudio({
    required AudioAsset audioAsset,
    AudioSourceType preferredSource = AudioSourceType.instrumental,
  }) async {
    emitState(
      app.PlaybackState(
        isPlaying: false,
        isBuffering: false,
        isCompleted: false,
        isLoading: false,
        position: Duration.zero,
        duration: audioAsset.duration ?? const Duration(minutes: 3),
        bufferedPosition: Duration.zero,
        speed: _state.speed,
        volume: _state.volume,
        currentSource: preferredSource,
      ),
    );
  }

  @override
  Future<void> loadAudioUri({
    required Uri uri,
    AudioSourceType source = AudioSourceType.original,
  }) async {
    emitState(
      app.PlaybackState(
        isPlaying: false,
        isBuffering: false,
        isCompleted: false,
        isLoading: false,
        position: Duration.zero,
        duration: const Duration(minutes: 3),
        bufferedPosition: Duration.zero,
        speed: _state.speed,
        volume: _state.volume,
        currentSource: source,
      ),
    );
  }

  @override
  Future<void> play() async {
    playCalls++;
    emitState(_state.copyWith(isPlaying: true, isCompleted: false));
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    emitState(_state.copyWith(isPlaying: false));
  }

  @override
  Future<void> stop() async {
    emitState(const app.PlaybackState.idle());
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    emitState(_state.copyWith(position: position, isCompleted: false));
    _positionController.add(position);
  }

  @override
  Future<void> switchSource(AudioSourceType source) async {
    emitState(_state.copyWith(currentSource: source));
  }

  @override
  Future<void> setSpeed(double speed) async {
    emitState(_state.copyWith(speed: speed));
  }

  @override
  Future<void> setVolume(double volume) async {
    emitState(_state.copyWith(volume: volume));
  }

  @override
  Future<void> dispose() async {
    await _stateController.close();
    await _positionController.close();
    await _durationController.close();
  }
}
