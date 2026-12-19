import 'dart:typed_data';

import 'audio_peak_analysis.dart';

/// Analytical model of the mix chain (round 70).
///
/// The shipped chain scales the stems, sums them with `amix normalize=0`
/// and writes 16-bit PCM. Before any limiter, this class predicts — from
/// the raw samples alone — the pre-clamp peak and how many samples the
/// s16 write must clip. Two uses:
///
/// * Fixture sanity without FFmpeg: a worst-case fixture that the model
///   says must clip, but the legacy render does not clip, means the
///   fixture or the chain is wrong.
/// * Choosing the default: the model is the measurement that justifies
///   「限幅 −1 dB」 as the safe default (documented in the decision log).
abstract final class MixReferenceModel {
  /// Linear pre-clamp peak of `voice*voiceVolume + backing*backingVolume`
  /// over the overlapping samples. Returns null when the stems cannot be
  /// paired (lengths or channels disagree) — never a guessed number.
  static double? predictedRawPeak(
    Int16List backing,
    Int16List voice, {
    double backingVolume = 1.0,
    double voiceVolume = 1.0,
    int channels = 1,
  }) {
    if (backing.length != voice.length || backing.length % channels != 0) {
      return null;
    }
    var peak = 0.0;
    for (var i = 0; i < backing.length; i++) {
      final sum =
          backing[i] / 32767 * backingVolume + voice[i] / 32767 * voiceVolume;
      final magnitude = sum.abs();
      if (magnitude > peak) peak = magnitude;
    }
    return peak;
  }

  /// Samples whose pre-clamp amplitude exceeds the s16 rails (|x| > 1),
  /// i.e. what `pcm_s16le` must clip away without protection.
  static int predictedClippedSamples(
    Int16List backing,
    Int16List voice, {
    double backingVolume = 1.0,
    double voiceVolume = 1.0,
    int channels = 1,
  }) {
    if (backing.length != voice.length || backing.length % channels != 0) {
      return 0;
    }
    var clipped = 0;
    for (var i = 0; i < backing.length; i++) {
      final sum =
          backing[i] / 32767 * backingVolume + voice[i] / 32767 * voiceVolume;
      if (sum.abs() > 1.0) clipped += 1;
    }
    return clipped;
  }

  /// The ceiling a limiter needs to hold the modeled worst case at or
  /// below [targetDbfs]: the larger of the pre-clamp peak and the
  /// budget, expressed in dBFS. Used by the eval tool's planning note.
  static double suggestedCeilingDbfs(
    Int16List backing,
    Int16List voice, {
    double backingVolume = 1.0,
    double voiceVolume = 1.0,
    double targetDbfs = -1.0,
  }) {
    final peak =
        predictedRawPeak(
          backing,
          voice,
          backingVolume: backingVolume,
          voiceVolume: voiceVolume,
        ) ??
        1.0;
    final peakDb = MixPeakStats.toDbfs(peak);
    return peakDb > targetDbfs ? targetDbfs : peakDb;
  }
}
