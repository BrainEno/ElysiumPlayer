import 'dart:math' as math;

/// How the KTV mix chain keeps its peak budget (round 70, P1).
///
/// The pre-round-70 chain summed voice (up to 2.0) and backing (up to
/// 1.0) with `amix normalize=0` straight into 16-bit PCM: in-phase
/// peaks can reach 3.0 and hard-clip. This policy gives the export one
/// explicit ceiling instead of hoping the singer stays quiet.
///
/// Two rules hold in every mode:
/// * The limiter never shifts timing and never touches the original
///   stems — it only shapes the rendered mix.
/// * 「不限幅（旧链）」 is kept exactly as it was, so anyone can A/B the
///   difference instead of trusting this comment.
class MixHeadroomPolicy {
  /// Ceiling in dBFS (≤ 0). Linear limit = 10^(ceilingDbfs/20).
  final double ceilingDbfs;

  /// Whether an `alimiter` stage is appended after the mix.
  final bool useLimiter;

  final int attackMs;
  final int releaseMs;

  const MixHeadroomPolicy({
    this.ceilingDbfs = -1.0,
    this.useLimiter = true,
    this.attackMs = 5,
    this.releaseMs = 50,
  }) : assert(ceilingDbfs <= 0, 'ceiling is a reduction, not a boost');

  /// The safe default: one dB of headroom under full scale.
  static const MixHeadroomPolicy defaultPolicy = MixHeadroomPolicy();

  /// The exact pre-round-70 chain, byte for byte.
  static const MixHeadroomPolicy legacy = MixHeadroomPolicy(useLimiter: false);

  /// Linear amplitude of the ceiling, clamped to alimiter's accepted
  /// range (0.0625 … 1.0).
  double get limitLinear {
    final linear = math.pow(10, ceilingDbfs / 20).toDouble();
    return linear.clamp(0.0625, 1.0).toDouble();
  }

  /// The filter stage appended after `amix`, or '' in legacy mode.
  ///
  /// `level=disabled` is deliberate: alimiter's auto-level would RIDE
  /// quiet takes up to the ceiling and change their loudness. Only the
  /// overshoots may be touched.
  String limiterStage({required String input, required String output}) {
    if (!useLimiter) return '';
    return ';[$input]alimiter=limit=${limitLinear.toStringAsFixed(4)}:'
        'level=disabled:attack=$attackMs:release=$releaseMs[$output]';
  }

  /// The label `-map` must read after the chain is assembled.
  String mapLabel({required String mixLabel}) =>
      useLimiter ? '${mixLabel}o' : mixLabel;

  /// What the manifest records next to the mix, so a re-export can
  /// always say which chain produced the file.
  String describe() => useLimiter
      ? '限幅 ${ceilingDbfs.toStringAsFixed(1)} dB'
      : '不限幅（旧链）';

  @override
  bool operator ==(Object other) =>
      other is MixHeadroomPolicy &&
      other.useLimiter == useLimiter &&
      other.ceilingDbfs == ceilingDbfs &&
      other.attackMs == attackMs &&
      other.releaseMs == releaseMs;

  @override
  int get hashCode => Object.hash(useLimiter, ceilingDbfs, attackMs, releaseMs);

  Map<String, Object?> toJson() => {
    'useLimiter': useLimiter,
    'ceilingDbfs': ceilingDbfs,
    'attackMs': attackMs,
    'releaseMs': releaseMs,
  };

  static MixHeadroomPolicy? tryParse(Object? json) {
    if (json is! Map) return null;
    final useLimiter = json['useLimiter'];
    if (useLimiter is! bool) return null;
    double readDb(Object? value, double fallback) {
      if (value is! num) return fallback;
      final db = value.toDouble();
      return db <= 0 ? db : fallback;
    }

    int readMs(Object? value, int fallback) =>
        value is int && value > 0 && value <= 1000 ? value : fallback;
    return MixHeadroomPolicy(
      useLimiter: useLimiter,
      ceilingDbfs: readDb(json['ceilingDbfs'], -1.0),
      attackMs: readMs(json['attackMs'], 5),
      releaseMs: readMs(json['releaseMs'], 50),
    );
  }
}
