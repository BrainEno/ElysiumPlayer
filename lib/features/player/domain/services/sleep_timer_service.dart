import 'dart:async';

enum SleepTimerMode { off, countdown, afterCurrentTrack }

class SleepTimerState {
  final SleepTimerMode mode;
  final Duration? remaining;
  final DateTime? endsAt;

  /// True during the final volume fade-out window before a countdown pauses.
  final bool isFadingOut;

  const SleepTimerState({
    required this.mode,
    this.remaining,
    this.endsAt,
    this.isFadingOut = false,
  });

  const SleepTimerState.off()
    : mode = SleepTimerMode.off,
      remaining = null,
      endsAt = null,
      isFadingOut = false;

  bool get isActive => mode != SleepTimerMode.off;

  String get shortLabel {
    switch (mode) {
      case SleepTimerMode.off:
        return '';
      case SleepTimerMode.afterCurrentTrack:
        return '本曲后';
      case SleepTimerMode.countdown:
        final d = remaining ?? Duration.zero;
        final clamped = d.isNegative ? Duration.zero : d;
        final totalSeconds = clamped.inSeconds;
        final hours = totalSeconds ~/ 3600;
        final minutes = (totalSeconds % 3600) ~/ 60;
        final seconds = totalSeconds % 60;
        final mm = minutes.toString().padLeft(2, '0');
        final ss = seconds.toString().padLeft(2, '0');
        if (hours > 0) {
          return '$hours:$mm:$ss';
        }
        return '$mm:$ss';
    }
  }
}

/// App-scoped sleep timer that pauses playback after a countdown or at the end
/// of the current track.
abstract class SleepTimerService {
  Stream<SleepTimerState> get stateStream;
  SleepTimerState get currentState;

  void start(Duration duration);
  void stopAfterCurrentTrack();
  void cancel();
  void dispose();
}
