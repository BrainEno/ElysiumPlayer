import 'dart:async';

import '../../domain/models/playback_state.dart';
import '../../domain/services/audio_player_service.dart';
import '../../domain/services/playback_session_service.dart';
import '../../domain/services/sleep_timer_service.dart';

class DefaultSleepTimerService implements SleepTimerService {
  final PlaybackSessionService _playbackSession;
  final AudioPlayerService _audioPlayer;
  final DateTime Function() _clock;
  final Duration _tickInterval;

  final StreamController<SleepTimerState> _controller =
      StreamController<SleepTimerState>.broadcast();

  SleepTimerState _state = const SleepTimerState.off();
  Timer? _timer;
  String? _armedItemId;
  StreamSubscription<PlaybackSessionState>? _sessionSub;
  StreamSubscription<PlaybackState>? _audioSub;
  bool _disposed = false;

  DefaultSleepTimerService({
    required PlaybackSessionService playbackSession,
    required AudioPlayerService audioPlayer,
    DateTime Function()? clock,
    Duration tickInterval = const Duration(seconds: 1),
  }) : _playbackSession = playbackSession,
       _audioPlayer = audioPlayer,
       _clock = clock ?? DateTime.now,
       _tickInterval = tickInterval {
    _sessionSub = _playbackSession.stateStream.listen(_onSessionChanged);
    _audioSub = _audioPlayer.stateStream.listen(_onAudioChanged);
  }

  @override
  Stream<SleepTimerState> get stateStream => _controller.stream;

  @override
  SleepTimerState get currentState => _state;

  @override
  void start(Duration duration) {
    if (_disposed) return;
    _timer?.cancel();
    _timer = null;
    _armedItemId = null;

    if (duration <= Duration.zero) {
      _triggerPauseAndReset();
      return;
    }

    final endsAt = _clock().add(duration);
    _emit(
      SleepTimerState(
        mode: SleepTimerMode.countdown,
        remaining: duration,
        endsAt: endsAt,
      ),
    );
    _timer = Timer.periodic(_tickInterval, (_) => _onTick(endsAt));
  }

  @override
  void stopAfterCurrentTrack() {
    if (_disposed) return;
    _timer?.cancel();
    _timer = null;
    _armedItemId = _playbackSession.currentState.currentItem?.id;
    _emit(const SleepTimerState(mode: SleepTimerMode.afterCurrentTrack));
  }

  @override
  void cancel() {
    if (_disposed) return;
    _timer?.cancel();
    _timer = null;
    _armedItemId = null;
    if (_state.isActive) {
      _emit(const SleepTimerState.off());
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    unawaited(_sessionSub?.cancel());
    unawaited(_audioSub?.cancel());
    unawaited(_controller.close());
  }

  void _onTick(DateTime endsAt) {
    if (_disposed || _state.mode != SleepTimerMode.countdown) return;
    final remaining = endsAt.difference(_clock());
    if (remaining <= Duration.zero) {
      _triggerPauseAndReset();
      return;
    }
    _emit(
      SleepTimerState(
        mode: SleepTimerMode.countdown,
        remaining: remaining,
        endsAt: endsAt,
      ),
    );
  }

  void _onSessionChanged(PlaybackSessionState sessionState) {
    if (_disposed || _state.mode != SleepTimerMode.afterCurrentTrack) return;
    final currentId = sessionState.currentItem?.id;
    if (_armedItemId == null) {
      _armedItemId = currentId;
      return;
    }
    if (currentId != _armedItemId) {
      _triggerPauseAndReset();
    }
  }

  void _onAudioChanged(PlaybackState playbackState) {
    if (_disposed || _state.mode != SleepTimerMode.afterCurrentTrack) return;
    if (playbackState.isCompleted) {
      _triggerPauseAndReset();
    }
  }

  void _triggerPauseAndReset() {
    _timer?.cancel();
    _timer = null;
    _armedItemId = null;
    _emit(const SleepTimerState.off());
    unawaited(_pauseSafely());
  }

  Future<void> _pauseSafely() async {
    try {
      await _audioPlayer.pause();
    } catch (_) {
      // Ignore backend pause errors if audio was already released or idle.
    }
  }

  void _emit(SleepTimerState next) {
    _state = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }
}
