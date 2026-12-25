import 'dart:math' as math;

import '../../../project/domain/models/lyric_document.dart';
import '../models/vocal_activity.dart';

/// Root-cause bucket assigned to a transcription discrepancy when comparing
/// pipeline stages (raw mix vs. separated vocal vs. fused vs. postprocessed)
/// against a reference lyric transcript.
enum ErrorAttributionCategory {
  /// Reference line was recognized cleanly on the original mix but degraded or
  /// vanished after vocal separation (separator over-suppressed vocals).
  vocalSeparationLoss,

  /// Vocal separation preserved/improved the stem, yet ASR substituted words
  /// (accent, rasp, pronunciation, or language-model bias).
  asrSubstitution,

  /// Vocal activity is present on the stem, yet ASR omitted the entire line or
  /// most of its tokens (decoder silence/no-speech threshold too aggressive).
  asrOmission,

  /// ASR emitted extra words/lines where no reference lyric exists and vocal
  /// activity is absent (instrumental bleed / hallucination).
  instrumentalBleedHallucination,

  /// Text is accurate (>= 0.80 token similarity) but start/end timestamps drift
  /// beyond tolerance from the reference timeline.
  timelineDrift,

  /// Multiple reference sentences were glued into one line or one reference
  /// line was fragmented across multiple hypothesis lines.
  segmentationMismatch,

  /// Line matched reference text and timing within tolerances.
  cleanMatch,
}

/// Severity of an attributed discrepancy.
enum AttributionSeverity { info, minor, major, critical }

/// Per-reference-line error attribution record.
class LineAttributionRecord {
  final int referenceIndex;
  final String referenceText;
  final Duration referenceStart;
  final Duration referenceEnd;
  final String matchedHypothesisText;
  final Duration? matchedHypothesisStart;
  final Duration? matchedHypothesisEnd;
  final String? mixBaselineText;
  final double hypothesisTokenRecall;
  final double? mixBaselineTokenRecall;
  final double? vocalActivityRatio;
  final Duration? startDrift;
  final Duration? endDrift;
  final ErrorAttributionCategory category;
  final AttributionSeverity severity;
  final String explanation;

  const LineAttributionRecord({
    required this.referenceIndex,
    required this.referenceText,
    required this.referenceStart,
    required this.referenceEnd,
    required this.matchedHypothesisText,
    required this.matchedHypothesisStart,
    required this.matchedHypothesisEnd,
    required this.mixBaselineText,
    required this.hypothesisTokenRecall,
    required this.mixBaselineTokenRecall,
    required this.vocalActivityRatio,
    required this.startDrift,
    required this.endDrift,
    required this.category,
    required this.severity,
    required this.explanation,
  });

  Map<String, Object?> toJson() => {
    'referenceIndex': referenceIndex,
    'referenceText': referenceText,
    'referenceStartMs': referenceStart.inMilliseconds,
    'referenceEndMs': referenceEnd.inMilliseconds,
    'matchedHypothesisText': matchedHypothesisText,
    'matchedHypothesisStartMs': matchedHypothesisStart?.inMilliseconds,
    'matchedHypothesisEndMs': matchedHypothesisEnd?.inMilliseconds,
    'mixBaselineText': mixBaselineText,
    'hypothesisTokenRecall': _round3(hypothesisTokenRecall),
    'mixBaselineTokenRecall': mixBaselineTokenRecall == null
        ? null
        : _round3(mixBaselineTokenRecall!),
    'vocalActivityRatio': vocalActivityRatio == null
        ? null
        : _round3(vocalActivityRatio!),
    'startDriftMs': startDrift?.inMilliseconds,
    'endDriftMs': endDrift?.inMilliseconds,
    'category': category.name,
    'severity': severity.name,
    'explanation': explanation,
  };

  static double _round3(double v) => (v * 1000).roundToDouble() / 1000;
}

/// Extra hypothesis line that did not align with any reference line.
class UnmatchedHypothesisRecord {
  final int hypothesisIndex;
  final LyricLine line;
  final double? vocalActivityRatio;
  final ErrorAttributionCategory category;
  final String explanation;

  const UnmatchedHypothesisRecord({
    required this.hypothesisIndex,
    required this.line,
    required this.vocalActivityRatio,
    required this.category,
    required this.explanation,
  });

  Map<String, Object?> toJson() => {
    'hypothesisIndex': hypothesisIndex,
    'text': line.text,
    'startMs': line.startTime.inMilliseconds,
    'endMs': line.endTime.inMilliseconds,
    'vocalActivityRatio': vocalActivityRatio == null
        ? null
        : (vocalActivityRatio! * 1000).roundToDouble() / 1000,
    'category': category.name,
    'explanation': explanation,
  };
}

/// Complete error-attribution report for a track.
class ErrorAttributionReport {
  final String trackLabel;
  final List<LineAttributionRecord> lineRecords;
  final List<UnmatchedHypothesisRecord> unmatchedHypotheses;
  final double meanTokenRecall;
  final double? meanMixBaselineRecall;
  final double meanAbsStartDriftMs;
  final ErrorAttributionCategory dominantFailureCategory;

  const ErrorAttributionReport({
    required this.trackLabel,
    required this.lineRecords,
    required this.unmatchedHypotheses,
    required this.meanTokenRecall,
    required this.meanMixBaselineRecall,
    required this.meanAbsStartDriftMs,
    required this.dominantFailureCategory,
  });

  Map<ErrorAttributionCategory, int> get categoryCounts {
    final counts = <ErrorAttributionCategory, int>{};
    for (final rec in lineRecords) {
      counts[rec.category] = (counts[rec.category] ?? 0) + 1;
    }
    for (final extra in unmatchedHypotheses) {
      counts[extra.category] = (counts[extra.category] ?? 0) + 1;
    }
    return counts;
  }

  /// Renders a concise, human-readable Markdown summary for benchmark logs and
  /// pull-request diagnostics.
  String toMarkdown() {
    final buf = StringBuffer()
      ..writeln('# Error Attribution Report: $trackLabel')
      ..writeln()
      ..writeln(
        '- **Reference lines**: ${lineRecords.length} | '
        '**Unmatched hypothesis lines**: ${unmatchedHypotheses.length}',
      )
      ..writeln(
        '- **Mean token recall**: ${(meanTokenRecall * 100).toStringAsFixed(1)}%'
        '${meanMixBaselineRecall != null ? ' (mix baseline: ${(meanMixBaselineRecall! * 100).toStringAsFixed(1)}%)' : ''}',
      )
      ..writeln(
        '- **Mean |start drift|**: ${meanAbsStartDriftMs.toStringAsFixed(0)} ms',
      )
      ..writeln(
        '- **Dominant failure mode**: `${dominantFailureCategory.name}`',
      )
      ..writeln()
      ..writeln('## Breakdown by Root Cause')
      ..writeln('| Category | Count |')
      ..writeln('| --- | ---: |');
    final counts = categoryCounts;
    for (final cat in ErrorAttributionCategory.values) {
      final count = counts[cat] ?? 0;
      if (count > 0) {
        buf.writeln('| `${cat.name}` | $count |');
      }
    }
    return buf.toString();
  }

  Map<String, Object?> toJson() => {
    'trackLabel': trackLabel,
    'referenceLineCount': lineRecords.length,
    'unmatchedHypothesisCount': unmatchedHypotheses.length,
    'meanTokenRecall': (meanTokenRecall * 1000).roundToDouble() / 1000,
    'meanMixBaselineRecall': meanMixBaselineRecall == null
        ? null
        : (meanMixBaselineRecall! * 1000).roundToDouble() / 1000,
    'meanAbsStartDriftMs': (meanAbsStartDriftMs * 10).roundToDouble() / 10,
    'dominantFailureCategory': dominantFailureCategory.name,
    'categoryCounts': {
      for (final entry in categoryCounts.entries) entry.key.name: entry.value,
    },
    'lineRecords': [for (final r in lineRecords) r.toJson()],
    'unmatchedHypotheses': [for (final u in unmatchedHypotheses) u.toJson()],
  };
}

/// Attributes lyric transcription errors to their pipeline root cause by
/// comparing a hypothesis [LyricDocument] against a ground-truth reference
/// [LyricDocument], optional original-mix baseline [LyricDocument], and
/// optional [VocalActivityProfile].
class DualEngineErrorAttributor {
  /// Maximum temporal window around a reference line used to gather candidate
  /// hypothesis lines.
  final Duration alignmentWindow;

  /// Drift above this threshold flags [ErrorAttributionCategory.timelineDrift]
  /// even when text matches cleanly.
  final Duration driftTolerance;

  const DualEngineErrorAttributor({
    this.alignmentWindow = const Duration(seconds: 2),
    this.driftTolerance = const Duration(milliseconds: 550),
  });

  ErrorAttributionReport attribute({
    required String trackLabel,
    required LyricDocument reference,
    required LyricDocument hypothesis,
    LyricDocument? mixBaseline,
    VocalActivityProfile? vocalProfile,
  }) {
    final useProfile = vocalProfile != null && vocalProfile.isReliable;
    final matchedHypothesisIndices = <int>{};
    final lineRecords = <LineAttributionRecord>[];

    var recallSum = 0.0;
    var mixRecallSum = 0.0;
    var mixRecallCount = 0;
    var driftSumMs = 0.0;
    var driftCount = 0;

    for (var i = 0; i < reference.lines.length; i++) {
      final ref = reference.lines[i];
      final refTokens = _tokenize(ref.text);
      final voicedRatio = useProfile ? _voicedRatio(ref, vocalProfile) : null;

      final hypCandidates = _findWindowMatches(
        ref: ref,
        candidates: hypothesis.lines,
      );
      for (final c in hypCandidates) {
        matchedHypothesisIndices.add(c.index);
      }

      final combinedHypText = hypCandidates.map((c) => c.line.text).join(' ');
      final hypRecall = _tokenRecall(refTokens, _tokenize(combinedHypText));
      recallSum += hypRecall;

      String? mixText;
      double? mixRecall;
      if (mixBaseline != null) {
        final mixCandidates = _findWindowMatches(
          ref: ref,
          candidates: mixBaseline.lines,
        );
        mixText = mixCandidates.map((c) => c.line.text).join(' ');
        mixRecall = _tokenRecall(refTokens, _tokenize(mixText));
        mixRecallSum += mixRecall;
        mixRecallCount++;
      }

      final hypStart = hypCandidates.isNotEmpty
          ? hypCandidates.first.line.startTime
          : null;
      final hypEnd = hypCandidates.isNotEmpty
          ? hypCandidates.last.line.endTime
          : null;
      final startDrift = hypStart != null ? hypStart - ref.startTime : null;
      final endDrift = hypEnd != null ? hypEnd - ref.endTime : null;

      if (startDrift != null) {
        driftSumMs += startDrift.inMilliseconds.abs();
        driftCount++;
      }

      final classification = _classifyLine(
        ref: ref,
        hypCandidates: hypCandidates,
        hypRecall: hypRecall,
        mixRecall: mixRecall,
        voicedRatio: voicedRatio,
        startDrift: startDrift,
        endDrift: endDrift,
      );

      lineRecords.add(
        LineAttributionRecord(
          referenceIndex: i,
          referenceText: ref.text,
          referenceStart: ref.startTime,
          referenceEnd: ref.endTime,
          matchedHypothesisText: combinedHypText,
          matchedHypothesisStart: hypStart,
          matchedHypothesisEnd: hypEnd,
          mixBaselineText: mixText,
          hypothesisTokenRecall: hypRecall,
          mixBaselineTokenRecall: mixRecall,
          vocalActivityRatio: voicedRatio,
          startDrift: startDrift,
          endDrift: endDrift,
          category: classification.category,
          severity: classification.severity,
          explanation: classification.explanation,
        ),
      );
    }

    // Identify unmatched hypothesis lines (extra insertions / bleed ghosts).
    final unmatched = <UnmatchedHypothesisRecord>[];
    for (var i = 0; i < hypothesis.lines.length; i++) {
      if (matchedHypothesisIndices.contains(i)) continue;
      final line = hypothesis.lines[i];
      final voicedRatio = useProfile ? _voicedRatio(line, vocalProfile) : null;
      final isUnvoiced = voicedRatio != null && voicedRatio < 0.15;
      unmatched.add(
        UnmatchedHypothesisRecord(
          hypothesisIndex: i,
          line: line,
          vocalActivityRatio: voicedRatio,
          category: ErrorAttributionCategory.instrumentalBleedHallucination,
          explanation: isUnvoiced
              ? 'Unmatched insertion in unvoiced instrumental region'
              : 'Extra hypothesis line with no matching reference window',
        ),
      );
    }

    final failureCounts = <ErrorAttributionCategory, int>{};
    for (final rec in lineRecords) {
      if (rec.category != ErrorAttributionCategory.cleanMatch) {
        failureCounts[rec.category] = (failureCounts[rec.category] ?? 0) + 1;
      }
    }
    for (final u in unmatched) {
      failureCounts[u.category] = (failureCounts[u.category] ?? 0) + 1;
    }

    var dominant = ErrorAttributionCategory.cleanMatch;
    var bestCount = 0;
    for (final entry in failureCounts.entries) {
      if (entry.value > bestCount) {
        bestCount = entry.value;
        dominant = entry.key;
      }
    }

    return ErrorAttributionReport(
      trackLabel: trackLabel,
      lineRecords: lineRecords,
      unmatchedHypotheses: unmatched,
      meanTokenRecall: lineRecords.isEmpty
          ? 1.0
          : recallSum / lineRecords.length,
      meanMixBaselineRecall: mixRecallCount == 0
          ? null
          : mixRecallSum / mixRecallCount,
      meanAbsStartDriftMs: driftCount == 0 ? 0 : driftSumMs / driftCount,
      dominantFailureCategory: dominant,
    );
  }

  ({
    ErrorAttributionCategory category,
    AttributionSeverity severity,
    String explanation,
  })
  _classifyLine({
    required LyricLine ref,
    required List<({int index, LyricLine line})> hypCandidates,
    required double hypRecall,
    required double? mixRecall,
    required double? voicedRatio,
    required Duration? startDrift,
    required Duration? endDrift,
  }) {
    // 1. Vocal separation regression: mix baseline succeeded, separated vocal dropped.
    if (mixRecall != null &&
        mixRecall >= 0.70 &&
        hypRecall <= mixRecall - 0.30) {
      return (
        category: ErrorAttributionCategory.vocalSeparationLoss,
        severity: AttributionSeverity.critical,
        explanation:
            'Original mix achieved ${(mixRecall * 100).round()}% recall vs '
            '${(hypRecall * 100).round()}% after vocal separation',
      );
    }

    // 2. Complete or near-complete omission.
    if (hypCandidates.isEmpty || hypRecall < 0.25) {
      final hasVoice = voicedRatio == null || voicedRatio >= 0.20;
      return (
        category: hasVoice
            ? ErrorAttributionCategory.asrOmission
            : ErrorAttributionCategory.vocalSeparationLoss,
        severity: AttributionSeverity.critical,
        explanation: hasVoice
            ? 'ASR omitted line despite vocal energy in window'
            : 'Vocal stem shows near-silence across reference span',
      );
    }

    // 3. Segmentation mismatch: many-to-one or over-fragmented lines despite good recall.
    final singleLine = hypCandidates.length == 1
        ? hypCandidates.first.line
        : null;
    if (hypCandidates.length >= 3 ||
        (singleLine != null &&
            (singleLine.endTime - singleLine.startTime) >
                (ref.endTime - ref.startTime) * 2.4 &&
            singleLine.text.length > ref.text.length * 1.9)) {
      return (
        category: ErrorAttributionCategory.segmentationMismatch,
        severity: AttributionSeverity.major,
        explanation: hypCandidates.length >= 3
            ? 'Reference line fragmented across ${hypCandidates.length} hypothesis lines'
            : 'Reference line merged inside an oversized hypothesis segment',
      );
    }

    // 4. Text substitution error.
    if (hypRecall < 0.80) {
      return (
        category: ErrorAttributionCategory.asrSubstitution,
        severity: hypRecall < 0.55
            ? AttributionSeverity.major
            : AttributionSeverity.minor,
        explanation:
            'Partial token recall (${(hypRecall * 100).round()}%) in matched window',
      );
    }

    // 5. Accurate text, check timeline drift.
    final maxDriftMs = math.max(
      startDrift?.inMilliseconds.abs() ?? 0,
      endDrift?.inMilliseconds.abs() ?? 0,
    );
    if (maxDriftMs > driftTolerance.inMilliseconds) {
      return (
        category: ErrorAttributionCategory.timelineDrift,
        severity: maxDriftMs > 1500
            ? AttributionSeverity.major
            : AttributionSeverity.minor,
        explanation:
            'Text matched cleanly but boundary drifted by ${maxDriftMs}ms',
      );
    }

    return (
      category: ErrorAttributionCategory.cleanMatch,
      severity: AttributionSeverity.info,
      explanation: 'Matched reference text and timing within tolerances',
    );
  }

  List<({int index, LyricLine line})> _findWindowMatches({
    required LyricLine ref,
    required List<LyricLine> candidates,
  }) {
    final winStart = ref.startTime - alignmentWindow;
    final winEnd = ref.endTime + alignmentWindow;
    final hits = <({int index, LyricLine line})>[];
    for (var i = 0; i < candidates.length; i++) {
      final c = candidates[i];
      if (c.endTime < winStart || c.startTime > winEnd) continue;
      // Require actual overlap or tight proximity (< 500ms) to ref span.
      final overlaps = c.startTime <= ref.endTime && c.endTime >= ref.startTime;
      final nearStart =
          (c.startTime - ref.startTime).abs() <=
          const Duration(milliseconds: 500);
      if (overlaps || nearStart) {
        hits.add((index: i, line: c));
      }
    }
    return hits;
  }

  static double _voicedRatio(LyricLine line, VocalActivityProfile profile) {
    if (line.endTime <= line.startTime) return 0;
    final voiced = profile.voicedWithin(line.startTime, line.endTime);
    return (voiced.inMilliseconds /
            (line.endTime - line.startTime).inMilliseconds)
        .clamp(0.0, 1.0);
  }

  static List<String> _tokenize(String text) {
    final cleaned = text
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]+', unicode: true), ' ')
        .trim();
    if (cleaned.isEmpty) return const [];
    final tokens = <String>[];
    for (final part in cleaned.split(RegExp(r'\s+'))) {
      if (part.isEmpty) continue;
      final hasCjk = part.runes.any(
        (r) =>
            (r >= 0x3400 && r <= 0x9FFF) ||
            (r >= 0x3040 && r <= 0x30FF) ||
            (r >= 0xAC00 && r <= 0xD7AF),
      );
      if (hasCjk) {
        for (final r in part.runes) {
          tokens.add(String.fromCharCode(r));
        }
      } else {
        tokens.add(part);
      }
    }
    return tokens;
  }

  static double _tokenRecall(List<String> refTokens, List<String> hypTokens) {
    if (refTokens.isEmpty) return 1.0;
    if (hypTokens.isEmpty) return 0.0;
    final hypBag = <String, int>{};
    for (final t in hypTokens) {
      hypBag[t] = (hypBag[t] ?? 0) + 1;
    }
    var matched = 0;
    for (final t in refTokens) {
      final avail = hypBag[t] ?? 0;
      if (avail > 0) {
        matched++;
        hypBag[t] = avail - 1;
      }
    }
    return matched / refTokens.length;
  }
}
