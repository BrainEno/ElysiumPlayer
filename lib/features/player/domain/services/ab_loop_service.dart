import 'dart:async';

/// Phase of an interactive A-B section repeat loop.
enum AbLoopPhase { inactive, pointASet, active }

/// Snapshot of the current A-B section loop state.
class AbLoopState {
  final AbLoopPhase phase;
  final Duration? pointA;
  final Duration? pointB;
  final String? trackId;

  const AbLoopState({
    this.phase = AbLoopPhase.inactive,
    this.pointA,
    this.pointB,
    this.trackId,
  });

  static const AbLoopState inactive = AbLoopState();

  bool get isActive =>
      phase == AbLoopPhase.active && pointA != null && pointB != null;

  bool get hasPointA => phase != AbLoopPhase.inactive && pointA != null;

  String get shortLabel {
    return switch (phase) {
      AbLoopPhase.inactive => 'A-B',
      AbLoopPhase.pointASet => 'A ${_formatDuration(pointA ?? Duration.zero)}',
      AbLoopPhase.active =>
        'A-B ${_formatDuration(pointA ?? Duration.zero)}–${_formatDuration(pointB ?? Duration.zero)}',
    };
  }

  static String _formatDuration(Duration value) {
    final totalSeconds = value.inSeconds < 0 ? 0 : value.inSeconds;
    final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  bool operator ==(Object other) {
    return other is AbLoopState &&
        other.phase == phase &&
        other.pointA == pointA &&
        other.pointB == pointB &&
        other.trackId == trackId;
  }

  @override
  int get hashCode => Object.hash(phase, pointA, pointB, trackId);
}

/// App-scoped service managing A-B section repeat on the active track.
abstract interface class AbLoopService {
  Stream<AbLoopState> get stateStream;
  AbLoopState get currentState;

  /// 3-step convenience toggle at the player's current position:
  /// 1. `inactive` -> sets Point A
  /// 2. `pointASet` -> sets Point B (if valid) and activates loop
  /// 3. `active` -> clears the loop
  ///
  /// Returns `true` if the state transitioned, `false` if rejected (e.g. no
  /// active track or Point B is too close to / before Point A).
  bool toggleAtCurrentPosition();

  bool setPointA(Duration position);
  bool setPointB(Duration position);
  void clear();
  Future<void> dispose();
}
