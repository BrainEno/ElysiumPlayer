import 'dart:math' as math;

import '../../../project/domain/models/lyric_document.dart';
import '../models/vocal_activity.dart';

/// Strategy used to pick the split boundary when two consecutive lyric lines
/// overlap in time.
enum OverlapSplitStrategy {
  /// Splits at the quietest RMS frame inside the overlap region (falls back to
  /// [confidenceWeighted] when no [VocalEnergyEnvelope] is supplied).
  energyMinimum,

  /// Shifts the boundary toward the lower-confidence line so the higher-
  /// confidence line preserves more of its original span.
  confidenceWeighted,

  /// Splits symmetrically at the exact midpoint of the overlap window.
  midpoint,
}

/// Configuration for [TimelineOverlapAndGapResolver].
class TimelineSanitizationConfig {
  /// Minimum gap enforced between consecutive lines after resolving overlaps.
  final Duration minInterLineGap;

  /// Micro-gaps smaller than or equal to [bridgeMicroGapThreshold] (when
  /// non-zero) can optionally be closed cleanly to avoid flicker during karaoke
  /// playback. Set to [Duration.zero] to disable micro-gap bridging.
  final Duration bridgeMicroGapThreshold;

  /// Minimum valid duration for any lyric line.
  final Duration minLineDuration;

  /// Maximum duration allowed for an inverted/degenerate line fallback.
  final Duration fallbackDegenerateDuration;

  /// Strategy for resolving line-to-line overlaps.
  final OverlapSplitStrategy overlapStrategy;

  /// Whether to enforce strict monotonic containment on [LyricLine.words].
  final bool sanitizeWordTimings;

  /// Whether to drop empty/whitespace-only lines before sanitizing.
  final bool dropBlankLines;

  const TimelineSanitizationConfig({
    this.minInterLineGap = const Duration(milliseconds: 20),
    this.bridgeMicroGapThreshold = Duration.zero,
    this.minLineDuration = const Duration(milliseconds: 200),
    this.fallbackDegenerateDuration = const Duration(milliseconds: 1200),
    this.overlapStrategy = OverlapSplitStrategy.energyMinimum,
    this.sanitizeWordTimings = true,
    this.dropBlankLines = true,
  });
}

/// Immutable timeline health snapshot computed before or after sanitization.
class TimelineIntegrityMetrics {
  final int lineCount;
  final int overlapCount;
  final Duration totalOverlapDuration;
  final Duration maxOverlapDuration;
  final int invertedLineCount;
  final int negativeStartCount;
  final int unsortedPairCount;
  final int microGapCount;
  final int outOfBoundsWordCount;
  final int overlappingWordPairCount;

  const TimelineIntegrityMetrics({
    required this.lineCount,
    required this.overlapCount,
    required this.totalOverlapDuration,
    required this.maxOverlapDuration,
    required this.invertedLineCount,
    required this.negativeStartCount,
    required this.unsortedPairCount,
    required this.microGapCount,
    required this.outOfBoundsWordCount,
    required this.overlappingWordPairCount,
  });

  bool get isClean =>
      overlapCount == 0 &&
      invertedLineCount == 0 &&
      negativeStartCount == 0 &&
      unsortedPairCount == 0 &&
      outOfBoundsWordCount == 0 &&
      overlappingWordPairCount == 0;

  Map<String, Object?> toJson() => {
    'lineCount': lineCount,
    'overlapCount': overlapCount,
    'totalOverlapMs': totalOverlapDuration.inMilliseconds,
    'maxOverlapMs': maxOverlapDuration.inMilliseconds,
    'invertedLineCount': invertedLineCount,
    'negativeStartCount': negativeStartCount,
    'unsortedPairCount': unsortedPairCount,
    'microGapCount': microGapCount,
    'outOfBoundsWordCount': outOfBoundsWordCount,
    'overlappingWordPairCount': overlappingWordPairCount,
    'isClean': isClean,
  };
}

/// Record of a single resolved overlap between two adjacent lines.
class ResolvedOverlapRecord {
  final int precedingLineIndex;
  final int followingLineIndex;
  final Duration originalOverlap;
  final Duration splitPoint;
  final OverlapSplitStrategy strategyUsed;

  const ResolvedOverlapRecord({
    required this.precedingLineIndex,
    required this.followingLineIndex,
    required this.originalOverlap,
    required this.splitPoint,
    required this.strategyUsed,
  });

  Map<String, Object?> toJson() => {
    'precedingLineIndex': precedingLineIndex,
    'followingLineIndex': followingLineIndex,
    'originalOverlapMs': originalOverlap.inMilliseconds,
    'splitPointMs': splitPoint.inMilliseconds,
    'strategyUsed': strategyUsed.name,
  };
}

/// Complete result of [TimelineOverlapAndGapResolver.sanitize].
class TimelineSanitizationResult {
  final LyricDocument document;
  final TimelineIntegrityMetrics before;
  final TimelineIntegrityMetrics after;
  final List<ResolvedOverlapRecord> resolvedOverlaps;
  final int droppedBlankLineCount;
  final int repairedInvertedLineCount;
  final int bridgedMicroGapCount;
  final int sanitizedWordCount;

  const TimelineSanitizationResult({
    required this.document,
    required this.before,
    required this.after,
    required this.resolvedOverlaps,
    required this.droppedBlankLineCount,
    required this.repairedInvertedLineCount,
    required this.bridgedMicroGapCount,
    required this.sanitizedWordCount,
  });

  Map<String, Object?> summaryJson() => {
    'before': before.toJson(),
    'after': after.toJson(),
    'resolvedOverlapCount': resolvedOverlaps.length,
    'droppedBlankLineCount': droppedBlankLineCount,
    'repairedInvertedLineCount': repairedInvertedLineCount,
    'bridgedMicroGapCount': bridgedMicroGapCount,
    'sanitizedWordCount': sanitizedWordCount,
  };
}

/// Guarantees a strictly non-overlapping, monotonic, word-contained lyric
/// timeline across both line and word granularities.
///
/// Designed as a post-fusion & post-snap invariant enforcer so that downstream
/// players, karaoke renderers, and LRC/ASS exporters never observe overlapping
/// lines, negative starts, inverted durations, or out-of-bounds word timings.
class TimelineOverlapAndGapResolver {
  final TimelineSanitizationConfig config;

  const TimelineOverlapAndGapResolver({
    this.config = const TimelineSanitizationConfig(),
  });

  /// Audits [document] without modifying it.
  TimelineIntegrityMetrics audit(LyricDocument document) {
    final lines = document.lines;
    var overlapCount = 0;
    var totalOverlap = Duration.zero;
    var maxOverlap = Duration.zero;
    var invertedCount = 0;
    var negativeStartCount = 0;
    var unsortedPairCount = 0;
    var microGapCount = 0;
    var outOfBoundsWords = 0;
    var overlappingWordPairs = 0;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.startTime < Duration.zero) negativeStartCount++;
      if (line.endTime <= line.startTime) invertedCount++;

      if (i > 0) {
        final prev = lines[i - 1];
        if (line.startTime < prev.startTime) {
          unsortedPairCount++;
        }
        if (line.startTime < prev.endTime) {
          overlapCount++;
          final overlap = prev.endTime - line.startTime;
          totalOverlap += overlap;
          if (overlap > maxOverlap) maxOverlap = overlap;
        } else {
          final gap = line.startTime - prev.endTime;
          if (gap > Duration.zero && gap < const Duration(milliseconds: 50)) {
            microGapCount++;
          }
        }
      }

      for (var w = 0; w < line.words.length; w++) {
        final word = line.words[w];
        if (word.start < line.startTime ||
            word.end > line.endTime ||
            word.end < word.start) {
          outOfBoundsWords++;
        }
        if (w > 0 && word.start < line.words[w - 1].end) {
          overlappingWordPairs++;
        }
      }
    }

    return TimelineIntegrityMetrics(
      lineCount: lines.length,
      overlapCount: overlapCount,
      totalOverlapDuration: totalOverlap,
      maxOverlapDuration: maxOverlap,
      invertedLineCount: invertedCount,
      negativeStartCount: negativeStartCount,
      unsortedPairCount: unsortedPairCount,
      microGapCount: microGapCount,
      outOfBoundsWordCount: outOfBoundsWords,
      overlappingWordPairCount: overlappingWordPairs,
    );
  }

  /// Sanitizes [document], eliminating all overlaps, inversions, and
  /// out-of-bounds word timings.
  ///
  /// When [envelope] is supplied and [TimelineSanitizationConfig.overlapStrategy]
  /// is [OverlapSplitStrategy.energyMinimum], overlap boundaries are placed at
  /// the lowest vocal RMS energy point inside the overlap interval.
  TimelineSanitizationResult sanitize(
    LyricDocument document, {
    VocalEnergyEnvelope? envelope,
    Duration? audioDuration,
  }) {
    final before = audit(document);
    if (document.lines.isEmpty) {
      return TimelineSanitizationResult(
        document: document,
        before: before,
        after: before,
        resolvedOverlaps: const [],
        droppedBlankLineCount: 0,
        repairedInvertedLineCount: 0,
        bridgedMicroGapCount: 0,
        sanitizedWordCount: 0,
      );
    }

    // 1. Optional blank-line filtering & non-negative clamping.
    var droppedBlanks = 0;
    var repairedInverted = 0;
    final working = <LyricLine>[];

    for (final raw in document.lines) {
      if (config.dropBlankLines && raw.text.trim().isEmpty) {
        droppedBlanks++;
        continue;
      }
      var start = raw.startTime < Duration.zero ? Duration.zero : raw.startTime;
      var end = raw.endTime;
      if (audioDuration != null && audioDuration > Duration.zero) {
        if (start > audioDuration) start = audioDuration;
        if (end > audioDuration) end = audioDuration;
      }
      if (end <= start) {
        repairedInverted++;
        end = start + config.fallbackDegenerateDuration;
        if (audioDuration != null &&
            audioDuration > Duration.zero &&
            end > audioDuration) {
          end = audioDuration;
          if (end <= start) {
            start = _maxDuration(Duration.zero, end - config.minLineDuration);
          }
        }
      }
      working.add(raw.copyWith(startTime: start, endTime: end));
    }

    // 2. Stable chronological sort by (startTime, endTime).
    final indexed = [
      for (var i = 0; i < working.length; i++) (index: i, line: working[i]),
    ];
    indexed.sort((a, b) {
      final cmpStart = a.line.startTime.compareTo(b.line.startTime);
      if (cmpStart != 0) return cmpStart;
      final cmpEnd = a.line.endTime.compareTo(b.line.endTime);
      if (cmpEnd != 0) return cmpEnd;
      return a.index.compareTo(b.index);
    });
    final sorted = [for (final item in indexed) item.line];

    // 3. Resolve all line-to-line overlaps deterministically.
    final resolvedOverlaps = <ResolvedOverlapRecord>[];
    for (var i = 1; i < sorted.length; i++) {
      final prev = sorted[i - 1];
      final curr = sorted[i];
      final minNextStart = prev.endTime + config.minInterLineGap;
      if (curr.startTime < minNextStart) {
        final actualOverlap = curr.startTime < prev.endTime
            ? prev.endTime - curr.startTime
            : Duration.zero;

        final splitChoice = _chooseSplitPoint(
          prev: prev,
          curr: curr,
          envelope: envelope,
        );
        final halfGap = Duration(
          microseconds: config.minInterLineGap.inMicroseconds ~/ 2,
        );
        final otherHalfGap = config.minInterLineGap - halfGap;

        var newPrevEnd = splitChoice.point - halfGap;
        var newCurrStart = splitChoice.point + otherHalfGap;

        // Protect minimum duration on prev if possible.
        final minPrevEnd = prev.startTime + config.minLineDuration;
        if (newPrevEnd < minPrevEnd &&
            minPrevEnd + config.minInterLineGap < curr.endTime) {
          newPrevEnd = minPrevEnd;
          newCurrStart = newPrevEnd + config.minInterLineGap;
        }

        // Protect minimum duration on curr if possible.
        var newCurrEnd = curr.endTime;
        if (newCurrEnd - newCurrStart < config.minLineDuration) {
          newCurrEnd = newCurrStart + config.minLineDuration;
        }
        if (newPrevEnd <= prev.startTime) {
          newPrevEnd = prev.startTime + const Duration(milliseconds: 50);
          newCurrStart = newPrevEnd + config.minInterLineGap;
          if (newCurrEnd <= newCurrStart) {
            newCurrEnd = newCurrStart + config.minLineDuration;
          }
        }

        sorted[i - 1] = prev.copyWith(endTime: newPrevEnd);
        sorted[i] = curr.copyWith(startTime: newCurrStart, endTime: newCurrEnd);

        if (actualOverlap > Duration.zero) {
          resolvedOverlaps.add(
            ResolvedOverlapRecord(
              precedingLineIndex: i - 1,
              followingLineIndex: i,
              originalOverlap: actualOverlap,
              splitPoint: splitChoice.point,
              strategyUsed: splitChoice.strategy,
            ),
          );
        }
      }
    }

    // 4. Optional micro-gap bridging (only when configured > 0 and > minInterLineGap).
    var bridgedCount = 0;
    if (config.bridgeMicroGapThreshold > config.minInterLineGap) {
      for (var i = 1; i < sorted.length; i++) {
        final prev = sorted[i - 1];
        final curr = sorted[i];
        final gap = curr.startTime - prev.endTime;
        if (gap > config.minInterLineGap &&
            gap <= config.bridgeMicroGapThreshold) {
          final targetEnd = curr.startTime - config.minInterLineGap;
          if (targetEnd > prev.endTime) {
            sorted[i - 1] = prev.copyWith(endTime: targetEnd);
            bridgedCount++;
          }
        }
      }
    }

    // 5. Sanitize word timings so every word is strictly inside its line and
    //    monotonic.
    var sanitizedWords = 0;
    if (config.sanitizeWordTimings) {
      for (var i = 0; i < sorted.length; i++) {
        final line = sorted[i];
        if (line.words.isEmpty) continue;
        final cleaned = _sanitizeLineWords(
          words: line.words,
          lineStart: line.startTime,
          lineEnd: line.endTime,
        );
        sanitizedWords += cleaned.changedCount;
        if (cleaned.changedCount > 0) {
          sorted[i] = line.copyWith(words: cleaned.words);
        }
      }
    }

    final outDoc = LyricDocument(
      language: document.language,
      lines: sorted,
      globalOffset: document.globalOffset,
      metadata: document.metadata,
    );
    final after = audit(outDoc);

    return TimelineSanitizationResult(
      document: outDoc,
      before: before,
      after: after,
      resolvedOverlaps: resolvedOverlaps,
      droppedBlankLineCount: droppedBlanks,
      repairedInvertedLineCount: repairedInverted,
      bridgedMicroGapCount: bridgedCount,
      sanitizedWordCount: sanitizedWords,
    );
  }

  ({Duration point, OverlapSplitStrategy strategy}) _chooseSplitPoint({
    required LyricLine prev,
    required LyricLine curr,
    required VocalEnergyEnvelope? envelope,
  }) {
    final overlapStart = curr.startTime > prev.startTime
        ? curr.startTime
        : prev.startTime;
    final overlapEnd = prev.endTime < curr.endTime
        ? prev.endTime
        : curr.endTime;

    if (overlapEnd <= overlapStart) {
      return (point: curr.startTime, strategy: OverlapSplitStrategy.midpoint);
    }

    if (config.overlapStrategy == OverlapSplitStrategy.energyMinimum &&
        envelope != null &&
        envelope.frameRms.isNotEmpty &&
        envelope.frameLength > Duration.zero) {
      final frameUs = envelope.frameLength.inMicroseconds;
      final fromIdx = (overlapStart.inMicroseconds ~/ frameUs).clamp(
        0,
        envelope.frameRms.length - 1,
      );
      final toIdx = (overlapEnd.inMicroseconds ~/ frameUs).clamp(
        fromIdx,
        envelope.frameRms.length - 1,
      );
      if (toIdx > fromIdx) {
        var minIdx = fromIdx;
        var minRms = envelope.frameRms[fromIdx];
        for (var idx = fromIdx + 1; idx <= toIdx; idx++) {
          if (envelope.frameRms[idx] < minRms) {
            minRms = envelope.frameRms[idx];
            minIdx = idx;
          }
        }
        final point = Duration(microseconds: minIdx * frameUs);
        return (
          point: _clampDuration(point, overlapStart, overlapEnd),
          strategy: OverlapSplitStrategy.energyMinimum,
        );
      }
    }

    if (config.overlapStrategy == OverlapSplitStrategy.confidenceWeighted ||
        config.overlapStrategy == OverlapSplitStrategy.energyMinimum) {
      final prevWeight = prev.hasConfidenceScore
          ? prev.confidence.clamp(20, 100)
          : 60;
      final currWeight = curr.hasConfidenceScore
          ? curr.confidence.clamp(20, 100)
          : 60;
      final ratio = prevWeight / (prevWeight + currWeight);
      final offsetUs = ((overlapEnd - overlapStart).inMicroseconds * ratio)
          .round();
      return (
        point: overlapStart + Duration(microseconds: offsetUs),
        strategy: OverlapSplitStrategy.confidenceWeighted,
      );
    }

    final midUs =
        (overlapStart.inMicroseconds + overlapEnd.inMicroseconds) ~/ 2;
    return (
      point: Duration(microseconds: midUs),
      strategy: OverlapSplitStrategy.midpoint,
    );
  }

  ({List<LyricWordTiming> words, int changedCount}) _sanitizeLineWords({
    required List<LyricWordTiming> words,
    required Duration lineStart,
    required Duration lineEnd,
  }) {
    final out = <LyricWordTiming>[];
    var changed = 0;
    var cursor = lineStart;
    final totalSpanUs = math.max(1, (lineEnd - lineStart).inMicroseconds);
    final evenSlotUs = totalSpanUs ~/ math.max(1, words.length);

    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      var s = w.start;
      var e = w.end;

      if (s < cursor) s = cursor;
      if (s > lineEnd) s = lineEnd;
      if (e < s) {
        e = Duration(
          microseconds: math.min(
            lineEnd.inMicroseconds,
            s.inMicroseconds + math.max(1000, evenSlotUs ~/ 2),
          ),
        );
      }
      if (e > lineEnd) e = lineEnd;
      if (s > e) s = e;

      if (s != w.start || e != w.end) {
        changed++;
      }
      cursor = e;
      out.add(LyricWordTiming(text: w.text, start: s, end: e));
    }

    return (words: out, changedCount: changed);
  }

  static Duration _maxDuration(Duration a, Duration b) => a >= b ? a : b;
  static Duration _clampDuration(Duration v, Duration minV, Duration maxV) {
    if (maxV < minV) return minV;
    if (v < minV) return minV;
    if (v > maxV) return maxV;
    return v;
  }
}
