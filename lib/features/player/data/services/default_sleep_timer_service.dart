import 'dart:async';

import '../../domain/models/playback_state.dart';
import '../../domain/services/audio_player_service.dart';
import '../../domain/services/playback_session_service.dart';
import '../../domain/services/sleep_timer_service.dart';

/// App-scoped sleep timer supporting both fixed-duration countdowns and
/// "stop after current track" mode.
///
/// Hardened against:
/// - rapid/repeated `start()` or `stopAfterCurrentTrack()` calls
/// - empty playback queues when arming `stopAfterCurrentTrack()`
/// - manual pause/resume cycles (never false-triggers)
/// - duplicate pause invocations or stream races
/// - post-dispose timer ticks or stream callbacks
class DefaultSleepTimerService implements SleepTimerService {
  final PlaybackSessionService _playbackSession;
  final AudioPlayerService _audioPlayer;
  final DateTime Function() _clock;
  final Duration _tickInterval;
  final Duration _fadeOutDuration;

  final StreamController<SleepTimerState> _controller =
      StreamController<SleepTimerState>.broadcast();

  SleepTimerState _state = const SleepTimerState.off();
  Timer? _timer;
  Duration _activeFadeDuration = Duration.zero;
  double? _preFadeVolume;
  double? _lastAppliedFadeVolume;
  String? _armedItemId;
  int _armedQueueIndex = -1;
  bool _wasCompletedBeforeArming = false;
  bool _triggerInFlight = false;
  StreamSubscription<PlaybackSessionState>? _sessionSub;
  StreamSubscription<PlaybackState>? _audioSub;
  bool _disposed = false;

  DefaultSleepTimerService({
    required PlaybackSessionService playbackSession,
    required AudioPlayerService audioPlayer,
    DateTime Function()? clock,
    Duration tickInterval = const Duration(seconds: 1),
    Duration fadeOutDuration = const Duration(seconds: 15),
  }) : _playbackSession = playbackSession,
       _audioPlayer = audioPlayer,
       _clock = clock ?? DateTime.now,
       _tickInterval = tickInterval,
       _fadeOutDuration = fadeOutDuration.isNegative
           ? Duration.zero
           : fadeOutDuration {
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
    _clearPending(restoreVolume: true);

    if (duration <= Duration.zero) {
      _triggerPauseAndReset();
      return;
    }

    _activeFadeDuration = _fadeOutDuration <= Duration.zero
        ? Duration.zero
        : (duration < _fadeOutDuration ? duration : _fadeOutDuration);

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
    _clearPending(restoreVolume: true);
    final session = _playbackSession.currentState;
    final current = session.currentItem;
    if (current == null) {
      // Queue is currently empty: stay off rather than leaving a dangling armed
      // timer that would immediately stop the next song the user starts later.
      _emit(const SleepTimerState.off());
      return;
    }
    _armedItemId = current.id;
    _armedQueueIndex = session.currentIndex;
    _wasCompletedBeforeArming = _audioPlayer.currentState.isCompleted;
    _emit(const SleepTimerState(mode: SleepTimerMode.afterCurrentTrack));
  }

  @override
  void cancel() {
    if (_disposed) return;
    final wasActive = _state.isActive;
    _clearPending(restoreVolume: true);
    if (wasActive) {
      _emit(const SleepTimerState.off());
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    final volumeToRestore = _preFadeVolume;
    _disposed = true;
    _clearPending(restoreVolume: false);
    if (volumeToRestore != null) {
      unawaited(_restoreVolumeUnchecked(volumeToRestore));
    }
    unawaited(_sessionSub?.cancel());
    unawaited(_audioSub?.cancel());
    _sessionSub = null;
    _audioSub = null;
    unawaited(_controller.close());
  }

  void _clearPending({bool restoreVolume = false}) {
    _timer?.cancel();
    _timer = null;
    _activeFadeDuration = Duration.zero;
    final volumeToRestore = _preFadeVolume;
    _preFadeVolume = null;
    _lastAppliedFadeVolume = null;
    if (restoreVolume && volumeToRestore != null) {
      unawaited(_setVolumeSafely(volumeToRestore));
    }
    _armedItemId = null;
    _armedQueueIndex = -1;
    _wasCompletedBeforeArming = false;
  }

  void _onTick(DateTime endsAt) {
    if (_disposed || _state.mode != SleepTimerMode.countdown) return;
    final remaining = endsAt.difference(_clock());
    if (remaining <= Duration.zero) {
      _triggerPauseAndReset();
      return;
    }
    final fading =
        _activeFadeDuration > Duration.zero && remaining <= _activeFadeDuration;
    if (fading) {
      _applyFadeStep(remaining);
    }
    _emit(
      SleepTimerState(
        mode: SleepTimerMode.countdown,
        remaining: remaining,
        endsAt: endsAt,
        isFadingOut: fading,
      ),
    );
  }

  void _applyFadeStep(Duration remaining) {
    if (_preFadeVolume == null) {
      _preFadeVolume = _audioPlayer.currentState.volume
          .clamp(0.0, 1.0)
          .toDouble();
      _lastAppliedFadeVolume = _preFadeVolume;
    }
    final preFade = _preFadeVolume!;
    final totalMs = _activeFadeDuration.inMilliseconds;
    final ratio = totalMs <= 0
        ? 0.0
        : (remaining.inMilliseconds / totalMs).clamp(0.0, 1.0).toDouble();
    final targetVolume = (preFade * ratio).clamp(0.0, 1.0).toDouble();
    if (_lastAppliedFadeVolume == null ||
        (targetVolume - _lastAppliedFadeVolume!).abs() >= 0.001) {
      _lastAppliedFadeVolume = targetVolume;
      unawaited(_setVolumeSafely(targetVolume));
    }
  }

  void _onSessionChanged(PlaybackSessionState sessionState) {
    if (_disposed || _state.mode != SleepTimerMode.afterCurrentTrack) return;
    final currentId = sessionState.currentItem?.id;
    if (currentId == null) {
      // Queue was cleared while armed; disengage cleanly without issuing a
      // spurious pause on an empty player.
      _clearPending();
      _emit(const SleepTimerState.off());
      return;
    }
    if (_armedItemId == null) {
      _armedItemId = currentId;
      _armedQueueIndex = sessionState.currentIndex;
      return;
    }
    // Trigger when playback advances/switches away from the armed track
    // (either different item ID or same item ID at a new queue slot).
    if (currentId != _armedItemId ||
        sessionState.currentIndex != _armedQueueIndex) {
      _triggerPauseAndReset();
    }
  }

  void _onAudioChanged(PlaybackState playbackState) {
    if (_disposed || _state.mode != SleepTimerMode.afterCurrentTrack) return;
    if (!playbackState.isCompleted) {
      // Clear initial completed latch once playback resumes or restarts so
      // a fresh completion will still trigger.
      _wasCompletedBeforeArming = false;
      return;
    }
    if (_wasCompletedBeforeArming) return;
    _triggerPauseAndReset();
  }

  void _triggerPauseAndReset() {
    if (_disposed || _triggerInFlight) return;
    _triggerInFlight = true;
    final volumeToRestore = _preFadeVolume;
    _clearPending(restoreVolume: false);
    _emit(const SleepTimerState.off());
    unawaited(
      _pauseAndRestoreSafely(volumeToRestore).whenComplete(() {
        _triggerInFlight = false;
      }),
    );
  }

  Future<void> _pauseAndRestoreSafely(double? volumeToRestore) async {
    if (_disposed) return;
    try {
      await _audioPlayer.pause();
    } catch (_) {
      // Ignore backend pause errors if audio was already released or idle.
    }
    if (volumeToRestore != null) {
      await _restoreVolumeUnchecked(volumeToRestore);
    }
  }

  Future<void> _setVolumeSafely(double volume) async {
    if (_disposed) return;
    await _restoreVolumeUnchecked(volume);
  }

  Future<void> _restoreVolumeUnchecked(double volume) async {
    try {
      await _audioPlayer.setVolume(volume);
    } catch (_) {
      // Ignore backend volume errors or test doubles without setVolume.
    }
  }

  void _emit(SleepTimerState next) {
    if (_disposed) return;
    _state = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }
}
