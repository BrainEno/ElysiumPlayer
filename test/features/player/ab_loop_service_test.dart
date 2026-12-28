import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/default_ab_loop_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ab_loop_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';

void main() {
  test(
    '3-step toggle sets A, sets B, loops back on reaching B, and clears',
    () async {
      final session = _FakeSession(trackId: 'track-1');
      final audio = _FakeAudioPlayer();
      final service = DefaultAbLoopService(
        playbackSession: session,
        audioPlayer: audio,
      );
      addTearDown(() async {
        await service.dispose();
        await session.close();
        await audio.close();
      });

      audio.emitPosition(const Duration(seconds: 12));
      expect(service.toggleAtCurrentPosition(), isTrue);
      expect(service.currentState.phase, AbLoopPhase.pointASet);
      expect(service.currentState.shortLabel, 'A 00:12');

      // Too close (<500ms) is rejected cleanly.
      audio.emitPosition(const Duration(seconds: 12, milliseconds: 200));
      expect(service.toggleAtCurrentPosition(), isFalse);
      expect(service.currentState.phase, AbLoopPhase.pointASet);

      // Valid point B activates the loop.
      audio.emitPosition(const Duration(seconds: 28));
      await Future<void>.delayed(Duration.zero);
      expect(service.toggleAtCurrentPosition(), isTrue);
      expect(service.currentState.phase, AbLoopPhase.active);
      expect(service.currentState.shortLabel, 'A-B 00:12–00:28');

      // Crossing point B seeks back to point A.
      audio.emitPosition(const Duration(seconds: 28, milliseconds: 100));
      await Future<void>.delayed(Duration.zero);
      expect(session.seeks, [const Duration(seconds: 12)]);

      // Third toggle clears loop.
      expect(service.toggleAtCurrentPosition(), isTrue);
      expect(service.currentState.phase, AbLoopPhase.inactive);
    },
  );

  test('automatically clears active A-B loop when track changes', () async {
    final session = _FakeSession(trackId: 'track-1');
    final audio = _FakeAudioPlayer();
    final service = DefaultAbLoopService(
      playbackSession: session,
      audioPlayer: audio,
    );
    addTearDown(() async {
      await service.dispose();
      await session.close();
      await audio.close();
    });

    expect(service.setPointA(const Duration(seconds: 5)), isTrue);
    expect(service.setPointB(const Duration(seconds: 15)), isTrue);
    expect(service.currentState.isActive, isTrue);

    session.switchTrack('track-2');
    await Future<void>.delayed(Duration.zero);
    expect(service.currentState.phase, AbLoopPhase.inactive);
  });
}

class _FakeSession implements PlaybackSessionService {
  final _controller = StreamController<PlaybackSessionState>.broadcast();
  late PlaybackSessionState _state;
  final List<Duration> seeks = [];

  _FakeSession({required String trackId}) {
    _state = _buildState(trackId);
  }

  static PlaybackSessionState _buildState(String trackId) {
    return PlaybackSessionState(
      queue: [
        PlaybackItem(
          id: trackId,
          title: 'Song $trackId',
          audioAsset: const AudioAsset(
            originalPath: '/tmp/song.mp3',
            format: 'mp3',
          ),
        ),
      ],
      currentIndex: 0,
    );
  }

  void switchTrack(String nextId) {
    _state = _buildState(nextId);
    _controller.add(_state);
  }

  Future<void> close() => _controller.close();

  @override
  Stream<PlaybackSessionState> get stateStream => _controller.stream;

  @override
  PlaybackSessionState get currentState => _state;

  @override
  PlaybackState get playbackState => const PlaybackState.idle();

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
  }

  @override
  Future<void> clearQueue({bool keepCurrent = true}) async {}

  @override
  Future<void> dispose() async {}

  @override
  Future<void> enqueue(PlaybackItem item) async {}

  @override
  Future<void> moveItem(int oldIndex, int newIndex) async {}

  @override
  Future<void> playAt(int index) async {}

  @override
  Future<void> playItem(PlaybackItem item, {Duration? resumeFrom}) async {}

  @override
  Future<void> removeAt(int index) async {}

  @override
  Future<void> setQueue(List<PlaybackItem> items, {int startIndex = 0}) async {}

  @override
  Future<void> setRepeatMode(PlaybackRepeatMode mode) async {}

  @override
  Future<void> setShuffleEnabled(bool enabled) async {}

  @override
  Future<void> skipNext() async {}

  @override
  Future<void> skipPrevious() async {}

  @override
  Future<void> togglePlayPause() async {}

  @override
  Future<void> updateItem(PlaybackItem item) async {}
}

class _FakeAudioPlayer implements AudioPlayerService {
  final _stateController = StreamController<PlaybackState>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  PlaybackState _state = const PlaybackState.idle();

  void emitPosition(Duration position) {
    _state = _state.copyWith(position: position);
    _stateController.add(_state);
    _positionController.add(position);
  }

  Future<void> close() async {
    await _stateController.close();
    await _positionController.close();
  }

  @override
  Stream<PlaybackState> get stateStream => _stateController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  PlaybackState get currentState => _state;

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
