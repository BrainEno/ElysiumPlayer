import 'dart:math' as math;

import '../../../project/domain/models/lyric_document.dart';
import '../models/asr_confidence.dart';
import '../models/vocal_activity.dart';

/// Priority tier assigned to a lyric line after acoustic & structural
/// confidence recalibration, guiding proofreaders to the riskiest lines first.
enum ProofreadReviewPriority {
  /// High confidence and strong acoustic alignment; likely needs no edit.
  none,

  /// Minor timing or pacing anomaly worth a quick glance.
  low,

  /// Moderate acoustic mismatch, fast/slow pacing, or partial silence overlap.
  medium,

  /// High hallucination/drift risk (e.g. unvoiced line, severe repetition, or
  /// extreme speaking rate); inspect first.
  high,
}

/// Specific acoustic or structural diagnostic flag attached to a lyric line.
enum AcousticDiagnosticFlag {
  /// Line sits predominantly outside any detected vocal activity region.
  unvoicedSpan,

  /// Line covers only a small fraction of vocal activity (heavy silence).
  lowVoicedRatio,

  /// Speaking rate (units/sec) is abnormally fast, suggesting merged/compressed
  /// timestamps or mis-alignment.
  abnormallyFastRate,

  /// Speaking rate is abnormally slow, suggesting stretched/trailing timestamps.
  abnormallySlowRate,

  /// Line contains repetitive decoder loop patterns.
  suspiciousRepetition,

  /// Line duration exceeds comfortable single-phrase bounds.
  excessiveDuration,

  /// Line has word timings whose coverage of the line span is abnormally sparse.
  sparseWordCoverage,

  /// Line has no engine-provided confidence score (unscored placeholder).
  unscoredEngineOutput,
}

/// Configuration for [AcousticConfidenceRecalibrator].
class ConfidenceRecalibrationConfig {
  /// Below this voiced ratio (when a reliable profile is present), a line is
  /// flagged as [AcousticDiagnosticFlag.unvoicedSpan].
  final double unvoicedThreshold;

  /// Below this voiced ratio (but above [unvoicedThreshold]), a line is flagged
  /// as [AcousticDiagnosticFlag.lowVoicedRatio].
  final double lowVoicedThreshold;

  /// Maximum expected Latin words per second before flagging as compressed.
  final double maxLatinWordsPerSecond;

  /// Minimum expected Latin words per second before flagging as stretched.
  final double minLatinWordsPerSecond;

  /// Maximum expected CJK characters per second before flagging as compressed.
  final double maxCjkCharsPerSecond;

  /// Minimum expected CJK characters per second before flagging as stretched.
  final double minCjkCharsPerSecond;

  /// Maximum comfortable single-line duration before flagging.
  final Duration maxComfortableDuration;

  /// Penalty subtracted from scored confidence when line is unvoiced.
  final int unvoicedPenalty;

  /// Penalty subtracted when line has low voiced ratio.
  final int lowVoicedPenalty;

  /// Penalty subtracted for abnormal speaking rate.
  final int rateAnomalyPenalty;

  /// Penalty subtracted for suspicious repetition.
  final int repetitionPenalty;

  /// Bonus added when voiced ratio is high (>= 0.78) and pacing is healthy.
  final int strongAcousticBonus;

  /// Minimum calibrated confidence clamp (for scored lines).
  final int minConfidence;

  /// Maximum calibrated confidence clamp (for scored lines).
  final int maxConfidence;

  const ConfidenceRecalibrationConfig({
    this.unvoicedThreshold = 0.12,
    this.lowVoicedThreshold = 0.42,
    this.maxLatinWordsPerSecond = 6.2,
    this.minLatinWordsPerSecond = 0.45,
    this.maxCjkCharsPerSecond = 8.5,
    this.minCjkCharsPerSecond = 0.65,
    this.maxComfortableDuration = const Duration(seconds: 9),
    this.unvoicedPenalty = 34,
    this.lowVoicedPenalty = 14,
    this.rateAnomalyPenalty = 12,
    this.repetitionPenalty = 32,
    this.strongAcousticBonus = 4,
    this.minConfidence = 15,
    this.maxConfidence = 99,
  });
}

/// Detailed recalibration assessment for a single lyric line.
class LineConfidenceAssessment {
  final int lineIndex;
  final int originalConfidence;
  final LyricConfidenceSource originalSource;
  final int calibratedConfidence;
  final LyricConfidenceSource calibratedSource;
  final double? voicedRatio;
  final double speakingRatePerSecond;
  final bool isCjkDominant;
  final double? wordTimingCoverage;
  final List<AcousticDiagnosticFlag> flags;
  final ProofreadReviewPriority reviewPriority;

  const LineConfidenceAssessment({
    required this.lineIndex,
    required this.originalConfidence,
    required this.originalSource,
    required this.calibratedConfidence,
    required this.calibratedSource,
    required this.voicedRatio,
    required this.speakingRatePerSecond,
    required this.isCjkDominant,
    required this.wordTimingCoverage,
    required this.flags,
    required this.reviewPriority,
  });

  int get confidenceDelta => calibratedConfidence - originalConfidence;

  Map<String, Object?> toJson() => {
    'lineIndex': lineIndex,
    'originalConfidence': originalConfidence,
    'originalSource': originalSource.name,
    'calibratedConfidence': calibratedConfidence,
    'calibratedSource': calibratedSource.name,
    'voicedRatio': voicedRatio == null ? null : _round3(voicedRatio!),
    'speakingRatePerSecond': _round2(speakingRatePerSecond),
    'isCjkDominant': isCjkDominant,
    'wordTimingCoverage': wordTimingCoverage == null
        ? null
        : _round3(wordTimingCoverage!),
    'flags': [for (final f in flags) f.name],
    'reviewPriority': reviewPriority.name,
  };

  static double _round2(double v) => (v * 100).roundToDouble() / 100;
  static double _round3(double v) => (v * 1000).roundToDouble() / 1000;
}

/// Output of [AcousticConfidenceRecalibrator.recalibrate].
class ConfidenceRecalibrationResult {
  final LyricDocument document;
  final List<LineConfidenceAssessment> assessments;
  final bool usedVocalProfile;

  const ConfidenceRecalibrationResult({
    required this.document,
    required this.assessments,
    required this.usedVocalProfile,
  });

  int get highPriorityCount => assessments
      .where((a) => a.reviewPriority == ProofreadReviewPriority.high)
      .length;

  int get mediumPriorityCount => assessments
      .where((a) => a.reviewPriority == ProofreadReviewPriority.medium)
      .length;

  int get unvoicedLineCount => assessments
      .where((a) => a.flags.contains(AcousticDiagnosticFlag.unvoicedSpan))
      .length;

  /// Indices of lines ordered from highest proofread priority to lowest,
  /// breaking ties by lowest calibrated confidence then chronological index.
  List<int> get prioritizedReviewOrder {
    final ranked = List<LineConfidenceAssessment>.of(assessments)
      ..sort((a, b) {
        final priCmp = b.reviewPriority.index.compareTo(a.reviewPriority.index);
        if (priCmp != 0) return priCmp;
        final confCmp = a.calibratedConfidence.compareTo(
          b.calibratedConfidence,
        );
        if (confCmp != 0) return confCmp;
        return a.lineIndex.compareTo(b.lineIndex);
      });
    return [
      for (final a in ranked)
        if (a.reviewPriority != ProofreadReviewPriority.none) a.lineIndex,
    ];
  }

  Map<String, Object?> summaryJson() => {
    'totalLines': assessments.length,
    'usedVocalProfile': usedVocalProfile,
    'highPriorityCount': highPriorityCount,
    'mediumPriorityCount': mediumPriorityCount,
    'unvoicedLineCount': unvoicedLineCount,
    'reviewQueueLength': prioritizedReviewOrder.length,
  };
}

/// Recalibrates per-line ASR confidence scores and assigns proofread review
/// priorities using acoustic vocal-activity evidence and linguistic pacing.
///
/// Strictly respects [LyricConfidenceSource.unscored]: lines without an engine
/// probability remain `unscored` with [unscoredConfidencePlaceholder], while
/// still receiving full [AcousticDiagnosticFlag]s and [ProofreadReviewPriority]
/// rankings for the proofreader.
class AcousticConfidenceRecalibrator {
  final ConfidenceRecalibrationConfig config;

  const AcousticConfidenceRecalibrator({
    this.config = const ConfidenceRecalibrationConfig(),
  });

  ConfidenceRecalibrationResult recalibrate({
    required LyricDocument document,
    VocalActivityProfile? vocalProfile,
  }) {
    final useProfile = vocalProfile != null && vocalProfile.isReliable;
    final outLines = <LyricLine>[];
    final assessments = <LineConfidenceAssessment>[];

    for (var i = 0; i < document.lines.length; i++) {
      final line = document.lines[i];
      final assessment = _assessLine(
        index: i,
        line: line,
        profile: useProfile ? vocalProfile : null,
      );
      assessments.add(assessment);

      if (assessment.calibratedConfidence != line.confidence ||
          assessment.calibratedSource != line.confidenceSource) {
        outLines.add(
          line.copyWith(
            confidence: assessment.calibratedConfidence,
            confidenceSource: assessment.calibratedSource,
          ),
        );
      } else {
        outLines.add(line);
      }
    }

    return ConfidenceRecalibrationResult(
      document: LyricDocument(
        language: document.language,
        lines: outLines,
        globalOffset: document.globalOffset,
        metadata: document.metadata,
      ),
      assessments: assessments,
      usedVocalProfile: useProfile,
    );
  }

  LineConfidenceAssessment _assessLine({
    required int index,
    required LyricLine line,
    required VocalActivityProfile? profile,
  }) {
    final flags = <AcousticDiagnosticFlag>[];
    final durationSec = math.max(
      0.05,
      (line.endTime - line.startTime).inMilliseconds / 1000.0,
    );

    // 1. Acoustic voiced ratio.
    double? voicedRatio;
    if (profile != null && line.endTime > line.startTime) {
      final voiced = profile.voicedWithin(line.startTime, line.endTime);
      voicedRatio =
          (voiced.inMilliseconds /
                  (line.endTime - line.startTime).inMilliseconds)
              .clamp(0.0, 1.0);
      if (voicedRatio < config.unvoicedThreshold) {
        flags.add(AcousticDiagnosticFlag.unvoicedSpan);
      } else if (voicedRatio < config.lowVoicedThreshold) {
        flags.add(AcousticDiagnosticFlag.lowVoicedRatio);
      }
    }

    // 2. Speaking rate (CJK chars/sec vs Latin words/sec).
    final pacing = _analyzePacing(line.text, durationSec);
    if (pacing.unitCount >= 2) {
      if (pacing.isCjkDominant) {
        if (pacing.rate > config.maxCjkCharsPerSecond) {
          flags.add(AcousticDiagnosticFlag.abnormallyFastRate);
        } else if (pacing.rate < config.minCjkCharsPerSecond &&
            durationSec >= 2.5) {
          flags.add(AcousticDiagnosticFlag.abnormallySlowRate);
        }
      } else {
        if (pacing.rate > config.maxLatinWordsPerSecond) {
          flags.add(AcousticDiagnosticFlag.abnormallyFastRate);
        } else if (pacing.rate < config.minLatinWordsPerSecond &&
            durationSec >= 3.0) {
          flags.add(AcousticDiagnosticFlag.abnormallySlowRate);
        }
      }
    }

    // 3. Repetition & excessive duration.
    if (hasSuspiciousRepetition(line.text)) {
      flags.add(AcousticDiagnosticFlag.suspiciousRepetition);
    }
    if (line.endTime - line.startTime > config.maxComfortableDuration) {
      flags.add(AcousticDiagnosticFlag.excessiveDuration);
    }

    // 4. Word-timing coverage (if word timestamps exist).
    double? wordCoverage;
    if (line.words.isNotEmpty && line.endTime > line.startTime) {
      var coveredMs = 0;
      for (final w in line.words) {
        if (w.end > w.start) {
          coveredMs += (w.end - w.start).inMilliseconds;
        }
      }
      wordCoverage =
          (coveredMs / (line.endTime - line.startTime).inMilliseconds).clamp(
            0.0,
            1.0,
          );
      if (wordCoverage < 0.25 && line.words.length >= 3) {
        flags.add(AcousticDiagnosticFlag.sparseWordCoverage);
      }
    }

    // 5. Confidence adjustment (preserving unscored contract).
    var calibratedScore = line.confidence;
    var calibratedSource = line.confidenceSource;

    if (!line.hasConfidenceScore) {
      flags.add(AcousticDiagnosticFlag.unscoredEngineOutput);
      calibratedScore = unscoredConfidencePlaceholder;
      calibratedSource = LyricConfidenceSource.unscored;
    } else {
      var delta = 0;
      if (flags.contains(AcousticDiagnosticFlag.unvoicedSpan)) {
        delta -= config.unvoicedPenalty;
      } else if (flags.contains(AcousticDiagnosticFlag.lowVoicedRatio)) {
        delta -= config.lowVoicedPenalty;
      }
      if (flags.contains(AcousticDiagnosticFlag.abnormallyFastRate) ||
          flags.contains(AcousticDiagnosticFlag.abnormallySlowRate)) {
        delta -= config.rateAnomalyPenalty;
      }
      if (flags.contains(AcousticDiagnosticFlag.suspiciousRepetition)) {
        delta -= config.repetitionPenalty;
      }
      if (flags.contains(AcousticDiagnosticFlag.excessiveDuration)) {
        delta -= 8;
      }
      if (flags.contains(AcousticDiagnosticFlag.sparseWordCoverage)) {
        delta -= 6;
      }

      if (delta == 0 && voicedRatio != null && voicedRatio >= 0.78) {
        delta += config.strongAcousticBonus;
      }

      if (delta != 0) {
        calibratedScore = (line.confidence + delta)
            .clamp(config.minConfidence, config.maxConfidence)
            .toInt();
        calibratedSource = LyricConfidenceSource.heuristic;
      }
    }

    // 6. Proofread review priority.
    final priority = _classifyPriority(
      flags: flags,
      calibratedScore: calibratedScore,
      hasScore: line.hasConfidenceScore,
    );

    return LineConfidenceAssessment(
      lineIndex: index,
      originalConfidence: line.confidence,
      originalSource: line.confidenceSource,
      calibratedConfidence: calibratedScore,
      calibratedSource: calibratedSource,
      voicedRatio: voicedRatio,
      speakingRatePerSecond: pacing.rate,
      isCjkDominant: pacing.isCjkDominant,
      wordTimingCoverage: wordCoverage,
      flags: flags,
      reviewPriority: priority,
    );
  }

  ProofreadReviewPriority _classifyPriority({
    required List<AcousticDiagnosticFlag> flags,
    required int calibratedScore,
    required bool hasScore,
  }) {
    if (flags.contains(AcousticDiagnosticFlag.unvoicedSpan) ||
        flags.contains(AcousticDiagnosticFlag.suspiciousRepetition) ||
        (hasScore && calibratedScore < 55)) {
      return ProofreadReviewPriority.high;
    }
    final substantiveFlags = flags
        .where((f) => f != AcousticDiagnosticFlag.unscoredEngineOutput)
        .length;
    if (substantiveFlags >= 2 || (hasScore && calibratedScore < 72)) {
      return ProofreadReviewPriority.medium;
    }
    if (substantiveFlags == 1 || (hasScore && calibratedScore < 84)) {
      return ProofreadReviewPriority.low;
    }
    return ProofreadReviewPriority.none;
  }

  static ({bool isCjkDominant, int unitCount, double rate}) _analyzePacing(
    String text,
    double durationSec,
  ) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return (isCjkDominant: false, unitCount: 0, rate: 0);
    }

    var cjkCount = 0;
    var latinCount = 0;
    for (final rune in trimmed.runes) {
      if ((rune >= 0x3400 && rune <= 0x9FFF) ||
          (rune >= 0x3040 && rune <= 0x30FF) ||
          (rune >= 0xAC00 && rune <= 0xD7AF)) {
        cjkCount++;
      } else if ((rune >= 0x41 && rune <= 0x5A) ||
          (rune >= 0x61 && rune <= 0x7A)) {
        latinCount++;
      }
    }

    final isCjk = cjkCount > 0 && cjkCount >= latinCount / 2;
    if (isCjk) {
      return (
        isCjkDominant: true,
        unitCount: cjkCount,
        rate: cjkCount / durationSec,
      );
    }

    final words = trimmed
        .split(RegExp(r'[\s\p{P}]+', unicode: true))
        .where((w) => w.isNotEmpty)
        .length;
    return (isCjkDominant: false, unitCount: words, rate: words / durationSec);
  }
}
