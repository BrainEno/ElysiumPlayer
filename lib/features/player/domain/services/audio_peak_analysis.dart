import 'dart:math' as math;
import 'dart:typed_data';

/// One measurement of a rendered mix (round 70, P1「导出防削波」).
///
/// The numbers answer one question honestly: did the exported WAV stay
/// inside its peak budget? Every field is measured from the actual
/// samples — no filter-string guessing. When a file cannot be measured
/// the verdict is [MixPeakVerdict.unmeasured], never a silent "fine".
class MixPeakStats {
  /// Where the export landed relative to the peak budget.
  final MixPeakVerdict verdict;

  /// Highest absolute sample amplitude, 0.0–1.0 (32767 maps to 1.0).
  final double samplePeak;

  /// Rough inter-sample peak estimate (4× linear upsampling), ≥ samplePeak.
  /// An estimate, not a certified true-peak meter.
  final double interSamplePeak;

  /// RMS level of the whole measurement window, 0.0–1.0.
  final double rms;

  /// Samples at or beyond the full-scale threshold (|s| ≥ 32767).
  final int clippedSamples;

  /// Longest run of consecutive clipped samples — one click is not the
  /// same damage as a second of hard clipping.
  final int longestClipRun;

  /// Frames that entered the measurement (one frame = one instant across
  /// channels).
  final int measuredFrames;

  /// Measured sample rate; 0 in the unmeasured case.
  final int sampleRate;

  /// Measured channels; 0 in the unmeasured case.
  final int channels;

  /// Rendered audio length derived from the samples.
  final Duration measuredDuration;

  /// How far the render drifted from the requested take duration
  /// (positive = longer). Null when no expectation was supplied.
  final Duration? durationDelta;

  /// Why the file could not be measured (verdict == unmeasured only).
  final String? unmeasuredReason;

  const MixPeakStats({
    required this.verdict,
    required this.samplePeak,
    required this.interSamplePeak,
    required this.rms,
    required this.clippedSamples,
    required this.longestClipRun,
    required this.measuredFrames,
    this.sampleRate = 0,
    this.channels = 0,
    this.measuredDuration = Duration.zero,
    this.durationDelta,
    this.unmeasuredReason,
  });

  /// The honest empty result for files that are not measurable PCM.
  const MixPeakStats.unmeasured(String reason)
    : this(
        verdict: MixPeakVerdict.unmeasured,
        samplePeak: 0,
        interSamplePeak: 0,
        rms: 0,
        clippedSamples: 0,
        longestClipRun: 0,
        measuredFrames: 0,
        unmeasuredReason: reason,
      );

  /// Copy with an expected-duration comparison folded in.
  MixPeakStats withExpectedDuration(Duration expected) {
    if (verdict == MixPeakVerdict.unmeasured) return this;
    return MixPeakStats(
      verdict: verdict,
      samplePeak: samplePeak,
      interSamplePeak: interSamplePeak,
      rms: rms,
      clippedSamples: clippedSamples,
      longestClipRun: longestClipRun,
      measuredFrames: measuredFrames,
      sampleRate: sampleRate,
      channels: channels,
      measuredDuration: measuredDuration,
      durationDelta: measuredDuration - expected,
    );
  }

  /// dBFS for a linear amplitude; -inf is pinned to a floor so JSON and
  /// UI never see a bare -Infinity.
  static double toDbfs(double linear, {double floorDb = -120}) {
    if (linear <= 0) return floorDb;
    final db = 20 * math.log(linear) / math.ln10;
    return db < floorDb ? floorDb : db;
  }

  /// Human line for the take sheet and the peak-eval tool.
  String describe() {
    if (verdict == MixPeakVerdict.unmeasured) {
      return '峰值未测量${unmeasuredReason == null ? '' : '（$unmeasuredReason）'}';
    }
    final peak = toDbfs(interSamplePeak).toStringAsFixed(1);
    final delta = durationDelta;
    final drift = delta == null
        ? ''
        : (delta.abs() > const Duration(milliseconds: 20)
              ? ' · 时长偏差 ${delta.inMilliseconds} ms'
              : '');
    if (clippedSamples > 0) {
      return '峰值 $peak dBFS · 削波 $clippedSamples 点（最长 $longestClipRun 点）$drift';
    }
    return '峰值 $peak dBFS · 无削波$drift';
  }

  Map<String, Object?> toJson() => {
    'verdict': verdict.name,
    'samplePeak': samplePeak,
    'interSamplePeak': interSamplePeak,
    'rms': rms,
    'clippedSamples': clippedSamples,
    'longestClipRun': longestClipRun,
    'measuredFrames': measuredFrames,
    'sampleRate': sampleRate,
    'channels': channels,
    'measuredDurationUs': measuredDuration.inMicroseconds,
    if (durationDelta != null) 'durationDeltaUs': durationDelta!.inMicroseconds,
    if (unmeasuredReason != null) 'unmeasuredReason': unmeasuredReason,
  };

  /// Manifest parsing is deliberately forgiving: an old or hand-edited
  /// manifest degrades to "no stats" instead of breaking the take list.
  static MixPeakStats? tryParse(Object? json) {
    if (json is! Map) return null;
    final verdict = MixPeakVerdict.values.asNameMap()[json['verdict']];
    if (verdict == null) return null;
    double readRatio(Object? value) =>
        value is num ? value.toDouble().clamp(0.0, 1.0).toDouble() : 0.0;
    int readCount(Object? value) => value is int && value >= 0 ? value : 0;
    final samplePeak = readRatio(json['samplePeak']);
    final interSamplePeak = math.max(
      samplePeak,
      readRatio(json['interSamplePeak']),
    );
    return MixPeakStats(
      verdict: verdict,
      samplePeak: samplePeak,
      interSamplePeak: interSamplePeak,
      rms: readRatio(json['rms']),
      clippedSamples: readCount(json['clippedSamples']),
      longestClipRun: readCount(json['longestClipRun']),
      measuredFrames: readCount(json['measuredFrames']),
      sampleRate: readCount(json['sampleRate']),
      channels: readCount(json['channels']),
      measuredDuration: Duration(
        microseconds: readCount(json['measuredDurationUs']),
      ),
      durationDelta: json['durationDeltaUs'] is int
          ? Duration(microseconds: json['durationDeltaUs'] as int)
          : null,
      unmeasuredReason: json['unmeasuredReason'] is String
          ? json['unmeasuredReason'] as String
          : null,
    );
  }
}

/// The three honest outcomes of a post-export peak check.
enum MixPeakVerdict {
  /// Measured, inside the budget, nothing clipped.
  withinBudget,

  /// Measured, above the budget or clipping.
  overBudget,

  /// Not measurable (not PCM, unreadable, wrong format).
  unmeasured,
}

/// Incremental form of [AudioPeakAnalyzer] for streamed files (round
/// 70): feed frame-aligned chunks, finish once. Long KTV takes are
/// minutes of 48 kHz stereo — measuring them must not buffer the whole
/// mix in memory.
class PeakAccumulator {
  PeakAccumulator({
    required this.channels,
    required this.sampleRate,
    required this.ceiling,
    this.tolerance = 0.01,
  }) : assert(channels > 0);

  final int channels;
  final int sampleRate;
  final double ceiling;
  final double tolerance;

  late final List<double> _perChannelPeak = List<double>.filled(channels, 0);
  double _sumSquares = 0;
  int _samples = 0;
  int _clippedSamples = 0;
  int _longestClipRun = 0;
  int _currentClipRun = 0;
  int _carry = 0;
  bool _hasCarry = false;

  /// Feeds interleaved samples.
  void add(Int16List chunk) {
    for (var i = 0; i < chunk.length; i++) {
      _observe(chunk[i]);
    }
  }

  /// Feeds raw little-endian PCM16 bytes, handling frame tearing at
  /// chunk boundaries.
  void addBytes(Uint8List bytes) {
    final view = ByteData.sublistView(bytes);
    var offset = 0;
    if (_hasCarry && bytes.isNotEmpty) {
      // Complete the two-byte sample torn across the boundary.
      final value = _carry | (bytes[0] << 8);
      _observe(value.toSigned(16));
      _hasCarry = false;
      offset = 1;
    }
    final wholeEnd = offset + ((bytes.length - offset) ~/ 2) * 2;
    for (var i = offset; i + 1 < wholeEnd; i += 2) {
      _observe(view.getInt16(i, Endian.little));
    }
    if (wholeEnd < bytes.length) {
      _carry = bytes[wholeEnd];
      _hasCarry = true;
    }
  }

  void _observe(int value) {
    final magnitude = value == -32768 ? 32768 : value.abs();
    final channel = _samples % channels;
    final linear = magnitude / 32768;
    if (linear > _perChannelPeak[channel]) _perChannelPeak[channel] = linear;
    _sumSquares += linear * linear;
    _samples += 1;
    if (magnitude >= AudioPeakAnalyzer.clipThreshold) {
      _clippedSamples += 1;
      _currentClipRun += 1;
      if (_currentClipRun > _longestClipRun) _longestClipRun = _currentClipRun;
    } else {
      _currentClipRun = 0;
    }
  }

  /// Finishes the measurement. Inter-sample peak needs neighbours, so it
  /// is reported from the sample peak here (streamed files use the
  /// full-file path when they fit in memory, which does compute it).
  MixPeakStats finish() {
    if (_samples == 0 || _samples % channels != 0) {
      return const MixPeakStats.unmeasured('没有可测量的样点');
    }
    final frames = _samples ~/ channels;
    final samplePeak = _perChannelPeak.reduce(math.max);
    return MixPeakStats(
      verdict: (_clippedSamples > 0 || samplePeak > ceiling + tolerance)
          ? MixPeakVerdict.overBudget
          : MixPeakVerdict.withinBudget,
      samplePeak: samplePeak,
      interSamplePeak: samplePeak,
      rms: math.sqrt(_sumSquares / _samples),
      clippedSamples: _clippedSamples,
      longestClipRun: _longestClipRun,
      measuredFrames: frames,
      sampleRate: sampleRate,
      channels: channels,
      measuredDuration: sampleRate <= 0
          ? Duration.zero
          : Duration(
              microseconds:
                  (frames * Duration.microsecondsPerSecond) ~/ sampleRate,
            ),
    );
  }
}

/// Pure peak/clip measurement over interleaved 16-bit PCM frames.
///
/// Domain maths only: no files, no FFmpeg. The WAV reader in the data
/// layer feeds this, and so does the fixture synthesizer's test tones.
abstract final class AudioPeakAnalyzer {
  /// |s| at or beyond this counts as a clipped sample. 32767 is the
  /// positive rail; -32768 is the negative one — both are damage.
  static const int clipThreshold = 32767;

  /// Measures interleaved 16-bit samples. [channels] must divide the
  /// sample count; measurement over zero frames yields the unmeasured
  /// stats rather than fake zeroes with a "fine" verdict.
  ///
  /// [tolerance] is linear slack above [ceiling] before a peak counts as
  /// over budget (0.01 ≈ 0.09 dB): a limiter that lands exactly on its
  /// limit must not be punished for floating-point dust.
  static MixPeakStats analyze(
    Int16List samples, {
    int channels = 1,
    int sampleRate = 48000,
    required double ceiling,
    double tolerance = 0.01,
  }) {
    assert(channels > 0);
    if (samples.isEmpty || samples.length % channels != 0) {
      return const MixPeakStats.unmeasured('没有可测量的样点');
    }
    final frames = samples.length ~/ channels;
    final perChannelPeak = List<double>.filled(channels, 0);
    var sumSquares = 0.0;
    var clippedSamples = 0;
    var longestClipRun = 0;
    var currentClipRun = 0;

    for (var i = 0; i < samples.length; i++) {
      final value = samples[i];
      final magnitude = value == -32768 ? 32768 : value.abs();
      final channel = i % channels;
      final linear = magnitude / 32768;
      if (linear > perChannelPeak[channel]) {
        perChannelPeak[channel] = linear;
      }
      sumSquares += linear * linear;
      if (magnitude >= clipThreshold) {
        clippedSamples += 1;
        currentClipRun += 1;
        if (currentClipRun > longestClipRun) longestClipRun = currentClipRun;
      } else {
        currentClipRun = 0;
      }
    }

    final samplePeak = perChannelPeak.reduce(math.max);
    return MixPeakStats(
      verdict: (clippedSamples > 0 || samplePeak > ceiling + tolerance)
          ? MixPeakVerdict.overBudget
          : MixPeakVerdict.withinBudget,
      samplePeak: samplePeak,
      interSamplePeak: _interSamplePeak(samples, channels),
      rms: math.sqrt(sumSquares / samples.length),
      clippedSamples: clippedSamples,
      longestClipRun: longestClipRun,
      measuredFrames: frames,
      sampleRate: sampleRate,
      channels: channels,
      measuredDuration: sampleRate <= 0
          ? Duration.zero
          : Duration(
              microseconds:
                  (frames * Duration.microsecondsPerSecond) ~/ sampleRate,
            ),
    );
  }

  /// Rough inter-sample peak: 4× linear upsampling per channel. Real
  /// oversampled true-peak meters use polyphase filters; this catches
  /// the obvious "sample peak −0.1 dB but the wave overshoots" cases and
  /// is labelled an estimate everywhere it is shown.
  static double _interSamplePeak(Int16List samples, int channels) {
    var peak = 0.0;
    for (var channel = 0; channel < channels; channel++) {
      var previous = samples[channel] / 32768;
      if (previous.abs() > peak) peak = previous.abs();
      for (
        var frame = 1;
        frame * channels + channel < samples.length;
        frame++
      ) {
        final next = samples[frame * channels + channel] / 32768;
        for (var step = 1; step < 4; step++) {
          final between = previous + (next - previous) * (step / 4);
          final magnitude = between.abs();
          if (magnitude > peak) peak = magnitude;
        }
        if (next.abs() > peak) peak = next.abs();
        previous = next;
      }
    }
    return peak;
  }
}
