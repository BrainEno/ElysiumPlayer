import '../../../project/domain/models/lyric_document.dart';
import '../models/asr_confidence.dart';
import '../models/vocal_activity.dart';

/// How [LyricHallucinationAndBleedGuard] handles flagged lines.
enum HallucinationGuardMode {
  /// Removes flagged lines from the output document and records them in the
  /// report's [HallucinationGuardResult.quarantinedLines].
  drop,

  /// Keeps flagged lines in the document but downgrades their confidence
  /// (when scored) so proofreaders immediately spot them.
  downgradeConfidence,

  /// Leaves the document untouched and only reports findings.
  reportOnly,
}

/// Specific reason a lyric line was flagged as hallucination or instrumental
/// bleed.
enum HallucinationFlagReason {
  /// Matches known subtitle/ASR boilerplate ("thanks for watching", "amara.org", etc.).
  subtitleBoilerplate,

  /// Contains only musical symbols, punctuation, or bracketed non-vocal tags
  /// like `[Music]`, `(Instrumental)`, `♪`.
  nonVocalAnnotation,

  /// Sits completely inside an unvoiced instrumental region according to a
  /// reliable [VocalActivityProfile] AND has low/unscored confidence or short
  /// isolated text.
  unvoicedInstrumentalGhost,

  /// Severe decoder loop repetition (e.g. same token repeated 3+ times).
  decoderLoopRepetition,

  /// Exact duplicate of the immediately preceding line spanning an abnormally
  /// short echo window (<= 600ms) typical of chunk-boundary bleed.
  chunkBoundaryEcho,
}

/// Configuration for [LyricHallucinationAndBleedGuard].
class HallucinationGuardConfig {
  final HallucinationGuardMode mode;

  /// Maximum voiced ratio for a line to be considered an unvoiced ghost.
  final double unvoicedGhostThreshold;

  /// Lines with scored confidence at or above this threshold are protected from
  /// [HallucinationFlagReason.unvoicedInstrumentalGhost] drops (protects quiet
  /// whispered vocals).
  final int protectedHighConfidence;

  /// Maximum gap between two identical consecutive lines to treat the second as
  /// a chunk-boundary echo.
  final Duration maxEchoGap;

  /// Maximum duration of a candidate chunk-boundary echo line.
  final Duration maxEchoDuration;

  /// Confidence floor used when [mode] is [HallucinationGuardMode.downgradeConfidence].
  final int downgradedConfidence;

  const HallucinationGuardConfig({
    this.mode = HallucinationGuardMode.drop,
    this.unvoicedGhostThreshold = 0.05,
    this.protectedHighConfidence = 88,
    this.maxEchoGap = const Duration(milliseconds: 250),
    this.maxEchoDuration = const Duration(milliseconds: 900),
    this.downgradedConfidence = 20,
  });
}

/// Record of a single quarantined or flagged lyric line.
class QuarantinedLyricRecord {
  final int originalIndex;
  final LyricLine line;
  final HallucinationFlagReason reason;
  final double? voicedRatio;
  final String detail;

  const QuarantinedLyricRecord({
    required this.originalIndex,
    required this.line,
    required this.reason,
    required this.voicedRatio,
    required this.detail,
  });

  Map<String, Object?> toJson() => {
    'originalIndex': originalIndex,
    'text': line.text,
    'startMs': line.startTime.inMilliseconds,
    'endMs': line.endTime.inMilliseconds,
    'reason': reason.name,
    'voicedRatio': voicedRatio == null
        ? null
        : (voicedRatio! * 1000).roundToDouble() / 1000,
    'detail': detail,
  };
}

/// Output of [LyricHallucinationAndBleedGuard.inspect].
class HallucinationGuardResult {
  final LyricDocument document;
  final List<QuarantinedLyricRecord> quarantinedLines;
  final HallucinationGuardMode mode;

  const HallucinationGuardResult({
    required this.document,
    required this.quarantinedLines,
    required this.mode,
  });

  int get flaggedCount => quarantinedLines.length;

  int countByReason(HallucinationFlagReason reason) =>
      quarantinedLines.where((r) => r.reason == reason).length;

  Map<String, Object?> summaryJson() => {
    'mode': mode.name,
    'flaggedCount': flaggedCount,
    'remainingLineCount': document.lines.length,
    'byReason': {
      for (final r in HallucinationFlagReason.values)
        if (countByReason(r) > 0) r.name: countByReason(r),
    },
  };
}

/// Filters or flags ASR hallucinations, subtitle boilerplate, non-vocal
/// annotations, chunk-boundary echoes, and unvoiced instrumental ghosts.
class LyricHallucinationAndBleedGuard {
  final HallucinationGuardConfig config;

  const LyricHallucinationAndBleedGuard({
    this.config = const HallucinationGuardConfig(),
  });

  static final List<RegExp> _boilerplatePatterns = [
    RegExp(r'\bthanks?\s+for\s+watching\b', caseSensitive: false),
    RegExp(r'\bplease\s+subscribe\b', caseSensitive: false),
    RegExp(
      r'\bsubscribe\s+to\s+(?:my|our|the)\s+channel\b',
      caseSensitive: false,
    ),
    RegExp(r'\bsubtitles?\s+by\b', caseSensitive: false),
    RegExp(r'\bcaptions?\s+by\b', caseSensitive: false),
    RegExp(r'\bamara\.org\b', caseSensitive: false),
    RegExp(r'\btranscribed\s+by\b', caseSensitive: false),
    RegExp(r'感谢观看|请订阅|字幕制作|由.*提供字幕'),
  ];

  static final RegExp _bracketedAnnotationPattern = RegExp(
    r'^[\s♪♫♬♩\[\]\(\)（）【】\{\}.,!?;:~—–\-]+$'
    r'|^[\[\(（【]\s*(?:music|instrumental|guitar\s+solo|applause|cheering|laughter|silence|blank_audio|inaudible|音乐|伴奏|间奏|掌声|笑声)\s*[\]\)）】]$',
    caseSensitive: false,
  );

  HallucinationGuardResult inspect({
    required LyricDocument document,
    VocalActivityProfile? vocalProfile,
  }) {
    if (document.lines.isEmpty) {
      return HallucinationGuardResult(
        document: document,
        quarantinedLines: const [],
        mode: config.mode,
      );
    }

    final useProfile = vocalProfile != null && vocalProfile.isReliable;
    final kept = <LyricLine>[];
    final quarantined = <QuarantinedLyricRecord>[];

    for (var i = 0; i < document.lines.length; i++) {
      final line = document.lines[i];
      final prevKept = kept.isNotEmpty ? kept.last : null;
      final voicedRatio = _voicedRatio(line, useProfile ? vocalProfile : null);

      final finding = _evaluateLine(
        line: line,
        prevKept: prevKept,
        voicedRatio: voicedRatio,
      );

      if (finding == null) {
        kept.add(line);
        continue;
      }

      quarantined.add(
        QuarantinedLyricRecord(
          originalIndex: i,
          line: line,
          reason: finding.reason,
          voicedRatio: voicedRatio,
          detail: finding.detail,
        ),
      );

      switch (config.mode) {
        case HallucinationGuardMode.drop:
          // Omit from output.
          break;
        case HallucinationGuardMode.downgradeConfidence:
          if (line.hasConfidenceScore) {
            kept.add(
              line.copyWith(
                confidence: config.downgradedConfidence < line.confidence
                    ? config.downgradedConfidence
                    : line.confidence,
                confidenceSource: LyricConfidenceSource.heuristic,
              ),
            );
          } else {
            kept.add(line);
          }
          break;
        case HallucinationGuardMode.reportOnly:
          kept.add(line);
          break;
      }
    }

    return HallucinationGuardResult(
      document: LyricDocument(
        language: document.language,
        lines: kept,
        globalOffset: document.globalOffset,
        metadata: document.metadata,
      ),
      quarantinedLines: quarantined,
      mode: config.mode,
    );
  }

  ({HallucinationFlagReason reason, String detail})? _evaluateLine({
    required LyricLine line,
    required LyricLine? prevKept,
    required double? voicedRatio,
  }) {
    final trimmed = line.text.trim();
    if (trimmed.isEmpty || _bracketedAnnotationPattern.hasMatch(trimmed)) {
      return (
        reason: HallucinationFlagReason.nonVocalAnnotation,
        detail: 'Non-vocal annotation or symbol-only line',
      );
    }

    for (final pattern in _boilerplatePatterns) {
      if (pattern.hasMatch(trimmed)) {
        return (
          reason: HallucinationFlagReason.subtitleBoilerplate,
          detail: 'Matched ASR subtitle boilerplate pattern',
        );
      }
    }

    if (hasSuspiciousRepetition(trimmed) &&
        (!line.hasConfidenceScore || line.confidence < 75)) {
      return (
        reason: HallucinationFlagReason.decoderLoopRepetition,
        detail: 'Detected repetitive decoder loop pattern',
      );
    }

    if (prevKept != null) {
      final normCurr = _normalizeEcho(trimmed);
      final normPrev = _normalizeEcho(prevKept.text);
      final gap = line.startTime - prevKept.endTime;
      final duration = line.endTime - line.startTime;
      if (normCurr.isNotEmpty &&
          normCurr == normPrev &&
          gap <= config.maxEchoGap &&
          duration <= config.maxEchoDuration) {
        return (
          reason: HallucinationFlagReason.chunkBoundaryEcho,
          detail: 'Short duplicate echo right after identical preceding line',
        );
      }
    }

    if (voicedRatio != null && voicedRatio <= config.unvoicedGhostThreshold) {
      final isProtected =
          line.hasConfidenceScore &&
          line.confidence >= config.protectedHighConfidence;
      if (!isProtected) {
        return (
          reason: HallucinationFlagReason.unvoicedInstrumentalGhost,
          detail:
              'Line sits in unvoiced instrumental region (voicedRatio=${voicedRatio.toStringAsFixed(2)})',
        );
      }
    }

    return null;
  }

  static double? _voicedRatio(LyricLine line, VocalActivityProfile? profile) {
    if (profile == null || line.endTime <= line.startTime) return null;
    final voiced = profile.voicedWithin(line.startTime, line.endTime);
    return (voiced.inMilliseconds /
            (line.endTime - line.startTime).inMilliseconds)
        .clamp(0.0, 1.0);
  }

  static String _normalizeEcho(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9\u3400-\u9fff\u3040-\u30ff]+'), '')
      .trim();
}
