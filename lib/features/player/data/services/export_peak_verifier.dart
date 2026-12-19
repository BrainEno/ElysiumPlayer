import 'dart:io';

import '../../domain/services/audio_peak_analysis.dart';
import '../../domain/services/mix_headroom_policy.dart';
import 'pcm16_wav_reader.dart';

/// Measures a rendered mix after export (round 70, P1).
///
/// The check is deliberately passive: it never re-renders, never
/// modifies the mix, and never fails the export it describes. A mix
/// that cannot be measured keeps its file and gets the honest verdict
/// 「峰值未测量」 with the reason — silence about safety would be the
/// one unacceptable outcome.
///
/// Small files are measured in memory (including the inter-sample
/// estimate); long takes stream through [PeakAccumulator] so a 20-minute
/// mix never lands in the heap at once.
class ExportPeakVerifier {
  const ExportPeakVerifier();

  /// Files at or below this size get the full in-memory measurement.
  static const int inMemoryLimitBytes = 32 * 1024 * 1024;

  /// The budget a render must respect under [policy]: the limiter's
  /// ceiling when protected, plain full scale when it runs the legacy
  /// chain.
  static double budgetFor(MixHeadroomPolicy policy) =>
      policy.useLimiter ? policy.limitLinear : 1.0;

  Future<MixPeakStats> verify(
    String wavPath, {
    required MixHeadroomPolicy policy,
    Duration? expectedDuration,
  }) async {
    final ceiling = budgetFor(policy);
    final MixPeakStats stats;
    final size = await _fileSize(wavPath);
    if (size != null && size <= inMemoryLimitBytes) {
      final read = await Pcm16WavReader.read(wavPath);
      if (!read.ok) {
        return MixPeakStats.unmeasured(read.failure ?? '无法读取混音文件');
      }
      final data = read.data!;
      stats = AudioPeakAnalyzer.analyze(
        data.samples,
        channels: data.channels,
        sampleRate: data.sampleRate,
        ceiling: ceiling,
      );
    } else {
      PeakAccumulator? accumulator;
      final scan = await Pcm16WavReader.scanFile(
        wavPath,
        onHeader: (sampleRate, channels) {
          accumulator = PeakAccumulator(
            channels: channels,
            sampleRate: sampleRate,
            ceiling: ceiling,
          );
        },
        onBytes: (bytes) => accumulator?.addBytes(bytes),
      );
      if (!scan.ok) {
        return MixPeakStats.unmeasured(scan.failure ?? '无法读取混音文件');
      }
      stats =
          accumulator?.finish() ?? const MixPeakStats.unmeasured('没有可测量的样点');
    }
    return expectedDuration == null
        ? stats
        : stats.withExpectedDuration(expectedDuration);
  }

  static Future<int?> _fileSize(String path) async {
    try {
      return await File(path).length();
    } on Object {
      return null;
    }
  }
}
