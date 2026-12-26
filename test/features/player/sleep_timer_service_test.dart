import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/default_sleep_timer_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/sleep_timer_service.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';

void main() {
  test('countdown pauses audio player on expiry and resets to off', () async {
    var now = DateTime(2026, 1, 1, 23, 0, 0);
    final session = _FakeSession();
    final audio = _FakeAudioPlayer();
    final service = DefaultSleepTimerService(
      playbackSession: session,
      audioPlayer: audio,
      clock: () => now,
      tickInterval: const Duration(milliseconds: 20),
    );
    addTearDown(() {
      service.dispose();
      session.close();
      audio.close();
    });

    service.start(const Duration(seconds: 2));
    expect(service.currentState.mode, SleepTimerMode.countdown);
    expect(service.currentState.shortLabel, '00:02');

    now = now.add(const Duration(seconds: 3));
    await Future<void>.delayed(const Duration(milliseconds: 60));

    expect(audio.pauseCount, 1);
    expect(service.currentState.mode, SleepTimerMode.off);
    expect(service.currentState.isActive, isFalse);
  });

  test('stopAfterCurrentTrack pauses when active item changes', () async {
    final session = _FakeSession(
      initial: PlaybackSessionState(
        queue: [_item('t1'), _item('t2')],
        currentIndex: 0,
      ),
    );
    final audio = _FakeAudioPlayer();
    final service = DefaultSleepTimerService(
      playbackSession: session,
      audioPlayer: audio,
    );
    addTearDown(() {
      service.dispose();
      session.close();
      audio.close();
    });

    service.stopAfterCurrentTrack();
    expect(service.currentState.mode, SleepTimerMode.afterCurrentTrack);
    expect(service.currentState.shortLabel, '本曲后');

    session.emit(
      PlaybackSessionState(queue: [_item('t1'), _item('t2')], currentIndex: 1),
    );
    await Future<void>.delayed(Duration.zero);

    expect(audio.pauseCount, 1);
    expect(service.currentState.isActive, isFalse);
  });

  test('stopAfterCurrentTrack pauses when playback completes', () async {
    final session = _FakeSession(
      initial: PlaybackSessionState(queue: [_item('t1')], currentIndex: 0),
    );
    final audio = _FakeAudioPlayer();
    final service = DefaultSleepTimerService(
      playbackSession: session,
      audioPlayer: audio,
    );
    addTearDown(() {
      service.dispose();
      session.close();
      audio.close();
    });

    service.stopAfterCurrentTrack();
    audio.emit(const PlaybackState.idle().copyWith(isCompleted: true));
    await Future<void>.delayed(Duration.zero);

    expect(audio.pauseCount, 1);
    expect(service.currentState.isActive, isFalse);
  });

  test('cancel stops countdown without pausing playback', () async {
    var now = DateTime(2026, 1, 1, 23, 0, 0);
    final session = _FakeSession();
    final audio = _FakeAudioPlayer();
    final service = DefaultSleepTimerService(
      playbackSession: session,
      audioPlayer: audio,
      clock: () => now,
      tickInterval: const Duration(milliseconds: 20),
    );
    addTearDown(() {
      service.dispose();
      session.close();
      audio.close();
    });

    service.start(const Duration(seconds: 2));
    service.cancel();
    now = now.add(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 60));

    expect(audio.pauseCount, 0);
    expect(service.currentState.isActive, isFalse);
  });
}

PlaybackItem _item(String id) => PlaybackItem(
  id: id,
  title: 'Track $id',
  audioAsset: AudioAsset(originalPath: '/tmp/$id.mp3', format: 'mp3'),
);

class _FakeSession implements PlaybackSessionService {
  final StreamController<PlaybackSessionState> _controller =
      StreamController<PlaybackSessionState>.broadcast();
  PlaybackSessionState _state;

  _FakeSession({PlaybackSessionState initial = const PlaybackSessionState()})
    : _state = initial;

  void emit(PlaybackSessionState next) {
    _state = next;
    _controller.add(next);
  }

  void close() => _controller.close();

  @override
  PlaybackSessionState get currentState => _state;

  @override
  Stream<PlaybackSessionState> get stateStream => _controller.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAudioPlayer implements AudioPlayerService {
  final StreamController<PlaybackState> _controller =
      StreamController<PlaybackState>.broadcast();
  PlaybackState _state = const PlaybackState.idle();
  int pauseCount = 0;

  void emit(PlaybackState next) {
    _state = next;
    _controller.add(next);
  }

  void close() => _controller.close();

  @override
  Future<void> pause() async {
    pauseCount++;
  }

  @override
  PlaybackState get currentState => _state;

  @override
  Stream<PlaybackState> get stateStream => _controller.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
