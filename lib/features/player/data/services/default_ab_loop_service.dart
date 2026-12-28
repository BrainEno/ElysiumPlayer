import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/services/ab_loop_service.dart';
import '../../domain/services/audio_player_service.dart';
import '../../domain/services/playback_session_service.dart';

/// Default [AbLoopService] monitoring playback position and track changes.
///
/// Automatically seeks back to `pointA` whenever the active track reaches or
/// passes `pointB`, and clears the loop automatically when the track changes.
class DefaultAbLoopService implements AbLoopService {
  static const Duration defaultMinLoopSpan = Duration(milliseconds: 500);

  final PlaybackSessionService _playbackSession;
  final AudioPlayerService _audioPlayer;
  final Duration minLoopSpan;

  final _stateController = StreamController<AbLoopState>.broadcast();
  AbLoopState _state = AbLoopState.inactive;
  StreamSubscription<PlaybackSessionState>? _sessionSubscription;
  StreamSubscription<Duration>? _positionSubscription;
  bool _seekingBack = false;
  bool _disposed = false;

  DefaultAbLoopService({
    required PlaybackSessionService playbackSession,
    required AudioPlayerService audioPlayer,
    this.minLoopSpan = defaultMinLoopSpan,
  }) : _playbackSession = playbackSession,
       _audioPlayer = audioPlayer {
    _sessionSubscription = _playbackSession.stateStream.listen((session) {
      if (_disposed) return;
      final activeId = session.currentItem?.id;
      if (_state.phase != AbLoopPhase.inactive && activeId != _state.trackId) {
        clear();
      }
    });

    _positionSubscription = _audioPlayer.positionStream.listen((position) {
      if (_disposed || !_state.isActive || _seekingBack) return;
      final pointA = _state.pointA;
      final pointB = _state.pointB;
      if (pointA == null || pointB == null) return;
      if (position >= pointB) {
        _seekingBack = true;
        unawaited(
          _seekToPointASafely(pointA).whenComplete(() {
            _seekingBack = false;
          }),
        );
      }
    });
  }

  @override
  Stream<AbLoopState> get stateStream => _stateController.stream;

  @override
  AbLoopState get currentState => _state;

  @override
  bool toggleAtCurrentPosition() {
    if (_disposed) return false;
    final position = _audioPlayer.currentState.position;
    return switch (_state.phase) {
      AbLoopPhase.inactive => setPointA(position),
      AbLoopPhase.pointASet => setPointB(position),
      AbLoopPhase.active => () {
        clear();
        return true;
      }(),
    };
  }

  @override
  bool setPointA(Duration position) {
    if (_disposed) return false;
    final trackId = _playbackSession.currentState.currentItem?.id;
    if (trackId == null) return false;
    final clamped = position < Duration.zero ? Duration.zero : position;
    _emit(
      AbLoopState(
        phase: AbLoopPhase.pointASet,
        pointA: clamped,
        trackId: trackId,
      ),
    );
    return true;
  }

  @override
  bool setPointB(Duration position) {
    if (_disposed) return false;
    final trackId = _playbackSession.currentState.currentItem?.id;
    final pointA = _state.pointA;
    if (trackId == null || pointA == null || _state.trackId != trackId) {
      return false;
    }
    if (position - pointA < minLoopSpan) {
      return false;
    }
    _emit(
      AbLoopState(
        phase: AbLoopPhase.active,
        pointA: pointA,
        pointB: position,
        trackId: trackId,
      ),
    );
    return true;
  }

  @override
  void clear() {
    if (_disposed || _state.phase == AbLoopPhase.inactive) return;
    _emit(AbLoopState.inactive);
  }

  Future<void> _seekToPointASafely(Duration pointA) async {
    if (_disposed) return;
    try {
      await _playbackSession.seek(pointA);
    } catch (error) {
      debugPrint('AbLoopService: failed to seek back to $pointA: $error');
    }
  }

  void _emit(AbLoopState next) {
    if (_state == next || _disposed) return;
    _state = next;
    _stateController.add(_state);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _sessionSubscription?.cancel();
    await _positionSubscription?.cancel();
    await _stateController.close();
  }
}
