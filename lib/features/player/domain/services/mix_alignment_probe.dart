import 'dart:math' as math;
import 'dart:typed_data';

import 'audio_peak_analysis.dart';

/// Alignment probe for rendered mixes (round 70).
///
/// The export chain trims the backing at the take start and stacks the
/// voice at zero — 「对齐不可再验证就降级」 (D-052) is about the recorder;
/// this probe is the render-side half: did the voice land where the take
/// says it should?
///
/// Method: onset energy. The probe finds the first window whose RMS
/// crosses a fraction of the overall peak and reports how far that onset
/// sits from the expected position. It is a smoke alarm for gross
/// misalignment (a shifted stem), not a sample-accurate correlation.
class MixAlignmentProbe {
  const MixAlignmentProbe({this.window = 480, this.thresholdRatio = 0.2});

  /// Window size in frames (10 ms at 48 kHz).
  final int window;

  /// Onset = first window RMS above this fraction of peak window RMS.
  final double thresholdRatio;

  /// Onset position of [samples] measured from the start, or null when
  /// the signal never crosses the threshold (silence).
  Duration? onset(
    Int16List samples, {
    int channels = 1,
    int sampleRate = 48000,
  }) {
    if (samples.isEmpty || sampleRate <= 0 || channels <= 0) return null;
    final frames = samples.length ~/ channels;
    if (frames == 0) return null;
    final windows = frames ~/ window;
    if (windows == 0) return null;

    var peakRms = 0.0;
    final rmsByWindow = List<double>.filled(windows, 0);
    for (var w = 0; w < windows; w++) {
      var sumSquares = 0.0;
      final start = w * window * channels;
      final end = start + window * channels;
      for (var i = start; i < end && i < samples.length; i++) {
        final linear = samples[i] / 32768;
        sumSquares += linear * linear;
      }
      final rms = math.sqrt(sumSquares / (window * channels));
      rmsByWindow[w] = rms;
      if (rms > peakRms) peakRms = rms;
    }
    if (peakRms <= 0) return null;

    final threshold = peakRms * thresholdRatio;
    for (var w = 0; w < windows; w++) {
      if (rmsByWindow[w] >= threshold) {
        return Duration(
          microseconds:
              (w * window * Duration.microsecondsPerSecond) ~/ sampleRate,
        );
      }
    }
    return null;
  }

  /// Lag of the rendered onset against [expectedOnset]: positive means
  /// the voice arrived late. Null when either side is unmeasurable.
  Duration? lag(
    Int16List rendered, {
    required Duration expectedOnset,
    int channels = 1,
    int sampleRate = 48000,
  }) {
    final found = onset(rendered, channels: channels, sampleRate: sampleRate);
    if (found == null) return null;
    return found - expectedOnset;
  }

  /// True when the rendered onset sits within [tolerance] of the
  /// expectation. Unmeasurable renders are NOT silently aligned — the
  /// caller decides what null means.
  bool? alignedWithin(
    Int16List rendered, {
    required Duration expectedOnset,
    Duration tolerance = const Duration(milliseconds: 25),
    int channels = 1,
    int sampleRate = 48000,
  }) {
    final drift = lag(
      rendered,
      expectedOnset: expectedOnset,
      channels: channels,
      sampleRate: sampleRate,
    );
    if (drift == null) return null;
    return drift.abs() <= tolerance;
  }
}

/// Convenience: onset over a whole WAV-shaped measurement already held
/// as a stats-compatible buffer.
extension MixAlignmentProbeStats on MixAlignmentProbe {
  Duration? onsetOf(
    MixPeakStats stats,
    Int16List samples, {
    int sampleRate = 48000,
  }) => onset(samples, channels: stats.channels, sampleRate: sampleRate);
}
