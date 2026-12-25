import 'dart:math' as math;

import '../../../project/domain/models/lyric_document.dart';

/// How primary and secondary (translated/romanized) lyric lines are combined.
enum BilingualMergeStyle {
  /// Places secondary text on a second line separated by `\n` (ideal for ASS
  /// `\N`, SRT, and dual-line karaoke display).
  stackedNewline,

  /// Emits two separate chronological [LyricLine] entries sharing the same
  /// start/end timestamps (standard dual-timestamp LRC convention).
  pairedSameTimestampLines,

  /// Appends secondary text in parentheses on the same line.
  inlineParenthesized,
}

/// Configuration for [BilingualLyricMerger].
class BilingualMergeConfig {
  final BilingualMergeStyle style;

  /// Maximum difference between primary and secondary start times to pair them
  /// when their spans do not directly overlap.
  final Duration maxStartDelta;

  /// Minimum overlap ratio (relative to the shorter line's duration) required
  /// to pair lines whose start times differ by more than [maxStartDelta].
  final double minOverlapRatioWhenShifted;

  /// Whether to preserve primary line's word-level karaoke timings on merged
  /// output lines.
  final bool preservePrimaryWords;

  /// Whether to include secondary lines that did not match any primary line.
  final bool includeUnmatchedSecondary;

  const BilingualMergeConfig({
    this.style = BilingualMergeStyle.stackedNewline,
    this.maxStartDelta = const Duration(milliseconds: 650),
    this.minOverlapRatioWhenShifted = 0.45,
    this.preservePrimaryWords = true,
    this.includeUnmatchedSecondary = false,
  });
}

/// Result of [BilingualLyricMerger.merge].
class BilingualMergeResult {
  final LyricDocument document;
  final int pairedLineCount;
  final int unmatchedPrimaryCount;
  final int unmatchedSecondaryCount;
  final bool isLosslessReversible;
  final List<String> lossReasons;

  const BilingualMergeResult({
    required this.document,
    required this.pairedLineCount,
    required this.unmatchedPrimaryCount,
    required this.unmatchedSecondaryCount,
    this.isLosslessReversible = true,
    this.lossReasons = const [],
  });

  double get matchRate {
    final total = pairedLineCount + unmatchedPrimaryCount;
    return total == 0 ? 1.0 : pairedLineCount / total;
  }

  Map<String, Object?> summaryJson() => {
    'pairedLineCount': pairedLineCount,
    'unmatchedPrimaryCount': unmatchedPrimaryCount,
    'unmatchedSecondaryCount': unmatchedSecondaryCount,
    'matchRate': (matchRate * 1000).roundToDouble() / 1000,
    'outputLineCount': document.lines.length,
    'isLosslessReversible': isLosslessReversible,
    if (lossReasons.isNotEmpty) 'lossReasons': lossReasons,
  };
}

/// Aligns and merges a primary [LyricDocument] (e.g., original English or
/// Japanese lyrics) with a secondary [LyricDocument] (e.g., Chinese
/// translation or romanization) using global monotonic DP alignment.
class BilingualLyricMerger {
  static const String _layoutMetaKey = 'bilingualLayout';
  static const String _secondaryLangMetaKey = 'secondaryLanguage';

  final BilingualMergeConfig config;

  const BilingualLyricMerger({this.config = const BilingualMergeConfig()});

  BilingualMergeResult merge({
    required LyricDocument primary,
    required LyricDocument secondary,
  }) {
    if (primary.lines.isEmpty) {
      return BilingualMergeResult(
        document: config.includeUnmatchedSecondary ? secondary : primary,
        pairedLineCount: 0,
        unmatchedPrimaryCount: 0,
        unmatchedSecondaryCount: secondary.lines.length,
        isLosslessReversible: !config.includeUnmatchedSecondary,
        lossReasons: config.includeUnmatchedSecondary
            ? const ['Primary document empty; output contains secondary only']
            : const [],
      );
    }

    final pairs = _computeGlobalOptimalPairs(primary.lines, secondary.lines);
    final usedSecondary = pairs.values.toSet();

    final outLines = <LyricLine>[];
    final primarySegmentCounts = <int>[];
    final hasSecondaryFlags = <bool>[];
    final secondaryStartMs = <int?>[];
    final secondaryEndMs = <int?>[];
    var paired = 0;
    var unmatchedPrimary = 0;

    for (var i = 0; i < primary.lines.length; i++) {
      final pLine = primary.lines[i];
      final matchIdx = pairs[i];

      if (matchIdx == null) {
        unmatchedPrimary++;
        outLines.add(
          pLine.copyWith(
            words: config.preservePrimaryWords ? pLine.words : const [],
          ),
        );
        primarySegmentCounts.add(pLine.text.split('\n').length);
        hasSecondaryFlags.add(false);
        secondaryStartMs.add(null);
        secondaryEndMs.add(null);
        continue;
      }

      paired++;
      final sLine = secondary.lines[matchIdx];

      switch (config.style) {
        case BilingualMergeStyle.stackedNewline:
          outLines.add(
            pLine.copyWith(
              text: '${pLine.text}\n${sLine.text}',
              words: config.preservePrimaryWords ? pLine.words : const [],
            ),
          );
          primarySegmentCounts.add(pLine.text.split('\n').length);
          hasSecondaryFlags.add(true);
          secondaryStartMs.add(sLine.startTime.inMilliseconds);
          secondaryEndMs.add(sLine.endTime.inMilliseconds);
          break;
        case BilingualMergeStyle.inlineParenthesized:
          outLines.add(
            pLine.copyWith(
              text: '${pLine.text} (${sLine.text})',
              words: config.preservePrimaryWords ? pLine.words : const [],
            ),
          );
          break;
        case BilingualMergeStyle.pairedSameTimestampLines:
          outLines.add(
            pLine.copyWith(
              words: config.preservePrimaryWords ? pLine.words : const [],
            ),
          );
          outLines.add(
            sLine.copyWith(
              startTime: pLine.startTime,
              endTime: pLine.endTime,
              isChorus: pLine.isChorus,
              words: const [],
            ),
          );
          break;
      }
    }

    var unmatchedSecondary = 0;
    for (var j = 0; j < secondary.lines.length; j++) {
      if (usedSecondary.contains(j)) continue;
      unmatchedSecondary++;
      if (config.includeUnmatchedSecondary) {
        outLines.add(secondary.lines[j]);
      }
    }

    final lossReasons = <String>[];
    if (config.style == BilingualMergeStyle.inlineParenthesized) {
      lossReasons.add(
        'inlineParenthesized style cannot be losslessly split when lyrics contain parentheses',
      );
    }
    if (config.style == BilingualMergeStyle.pairedSameTimestampLines) {
      lossReasons.add(
        'pairedSameTimestampLines overwrites secondary timestamps with primary timestamps',
      );
    }
    if (unmatchedSecondary > 0 && !config.includeUnmatchedSecondary) {
      lossReasons.add(
        '$unmatchedSecondary unmatched secondary line(s) omitted from merged output',
      );
    }
    if (config.includeUnmatchedSecondary && unmatchedSecondary > 0) {
      outLines.sort((a, b) => a.startTime.compareTo(b.startTime));
      lossReasons.add(
        'includeUnmatchedSecondary interleaves unmatched secondary lines into primary stream',
      );
    }
    if (!config.preservePrimaryWords &&
        primary.lines.any((l) => l.words.isNotEmpty)) {
      lossReasons.add('Primary word timings were stripped by config');
    }

    final canRecordStackedLayout =
        config.style == BilingualMergeStyle.stackedNewline &&
        !(config.includeUnmatchedSecondary && unmatchedSecondary > 0);

    final mergedMeta = <String, dynamic>{
      ...primary.metadata,
      if (secondary.language.isNotEmpty)
        _secondaryLangMetaKey: secondary.language,
      if (canRecordStackedLayout)
        _layoutMetaKey: <String, Object?>{
          'style': config.style.name,
          'primarySegmentCounts': primarySegmentCounts,
          'hasSecondary': hasSecondaryFlags,
          'secondaryStartMs': secondaryStartMs,
          'secondaryEndMs': secondaryEndMs,
        },
    };

    return BilingualMergeResult(
      document: LyricDocument(
        language: primary.language,
        lines: outLines,
        globalOffset: primary.globalOffset,
        metadata: mergedMeta,
      ),
      pairedLineCount: paired,
      unmatchedPrimaryCount: unmatchedPrimary,
      unmatchedSecondaryCount: unmatchedSecondary,
      isLosslessReversible: lossReasons.isEmpty && canRecordStackedLayout,
      lossReasons: lossReasons,
    );
  }

  /// Splits a stacked bilingual [LyricDocument] back into primary and secondary
  /// documents while preserving exact whitespace and multi-line secondary text.
  ///
  /// When reversible layout metadata from [merge] is present, restores exact
  /// primary/secondary boundaries (including multi-line primary and secondary
  /// lines) with `isLossless: true`. Otherwise falls back to first-newline
  /// splitting and flags ambiguity explicitly via `isLossless: false` and
  /// [lossReasons].
  ({
    LyricDocument primary,
    LyricDocument secondary,
    bool isLossless,
    List<String> lossReasons,
  })
  splitStacked(LyricDocument stacked, {String secondaryLanguage = 'und'}) {
    final primaryLines = <LyricLine>[];
    final secondaryLines = <LyricLine>[];
    final lossReasons = <String>[];

    final rawLayout = stacked.metadata[_layoutMetaKey];
    List<int>? segCounts;
    List<bool>? hasSec;
    List<int?>? secStarts;
    List<int?>? secEnds;

    if (rawLayout is Map &&
        rawLayout['style'] == BilingualMergeStyle.stackedNewline.name) {
      final rawCounts = rawLayout['primarySegmentCounts'];
      final rawHasSec = rawLayout['hasSecondary'];
      final rawStarts = rawLayout['secondaryStartMs'];
      final rawEnds = rawLayout['secondaryEndMs'];
      if (rawCounts is List &&
          rawHasSec is List &&
          rawCounts.length == stacked.lines.length &&
          rawHasSec.length == stacked.lines.length) {
        segCounts = rawCounts.cast<int>();
        hasSec = rawHasSec.cast<bool>();
        if (rawStarts is List && rawStarts.length == stacked.lines.length) {
          secStarts = rawStarts.cast<int?>();
        }
        if (rawEnds is List && rawEnds.length == stacked.lines.length) {
          secEnds = rawEnds.cast<int?>();
        }
      }
    }

    final hasExactLayout = segCounts != null && hasSec != null;
    if (!hasExactLayout) {
      lossReasons.add(
        'Missing reversible bilingual layout metadata; splitting heuristically on first newline',
      );
    }

    for (var i = 0; i < stacked.lines.length; i++) {
      final line = stacked.lines[i];
      final parts = line.text.split('\n');

      if (hasExactLayout) {
        final pCount = segCounts[i];
        final paired = hasSec[i];
        if (!paired) {
          primaryLines.add(line);
          continue;
        }
        if (parts.length > pCount) {
          final pText = parts.sublist(0, pCount).join('\n');
          final sText = parts.sublist(pCount).join('\n');
          primaryLines.add(line.copyWith(text: pText));
          final sStart = secStarts != null && secStarts[i] != null
              ? Duration(milliseconds: secStarts[i]!)
              : line.startTime;
          final sEnd = secEnds != null && secEnds[i] != null
              ? Duration(milliseconds: secEnds[i]!)
              : line.endTime;
          secondaryLines.add(
            line.copyWith(
              text: sText,
              startTime: sStart,
              endTime: sEnd,
              words: const [],
            ),
          );
          continue;
        }
        lossReasons.add(
          'Line $i text was modified externally and no longer matches recorded layout',
        );
      }

      // Heuristic fallback without layout metadata: preserve exact whitespace
      // and keep multi-line secondary intact instead of collapsing to spaces.
      final first = parts.first;
      final rest = parts.length > 1 ? parts.sublist(1).join('\n') : '';
      if (parts.length > 2) {
        lossReasons.add(
          'Line $i contains ${parts.length} newline-separated segments; '
          'first segment assigned to primary and remaining preserved as secondary',
        );
      }
      if (first.isNotEmpty) {
        primaryLines.add(line.copyWith(text: first));
      }
      if (rest.isNotEmpty) {
        secondaryLines.add(line.copyWith(text: rest, words: const []));
      }
    }

    final cleanPrimaryMeta = Map<String, dynamic>.of(stacked.metadata)
      ..remove(_layoutMetaKey)
      ..remove(_secondaryLangMetaKey);

    return (
      primary: LyricDocument(
        language: stacked.language,
        lines: primaryLines,
        globalOffset: stacked.globalOffset,
        metadata: cleanPrimaryMeta,
      ),
      secondary: LyricDocument(
        language:
            (stacked.metadata[_secondaryLangMetaKey] as String?) ??
            secondaryLanguage,
        lines: secondaryLines,
        globalOffset: stacked.globalOffset,
      ),
      isLossless: lossReasons.isEmpty,
      lossReasons: lossReasons,
    );
  }

  /// Computes a globally optimal monotonic 1-to-1 pairing between [primary]
  /// and [secondary] using dynamic programming so early lines cannot greedily
  /// steal partners from later chorus or overlapping lines.
  Map<int, int> _computeGlobalOptimalPairs(
    List<LyricLine> primary,
    List<LyricLine> secondary,
  ) {
    final n = primary.length;
    final m = secondary.length;
    if (n == 0 || m == 0) return const {};

    // Precompute compatibility scores; null means incompatible (do not force).
    final scores = List<List<double?>>.generate(
      n,
      (i) => List<double?>.generate(
        m,
        (j) => _pairScore(primary[i], secondary[j]),
      ),
    );

    // dp[i][j] = max total alignment score for primary[i..] and secondary[j..].
    // choice[i][j]: 0 = skip primary[i], 1 = skip secondary[j], 2 = pair (i,j).
    final dp = List<List<double>>.generate(
      n + 1,
      (_) => List<double>.filled(m + 1, 0.0),
    );
    final choice = List<List<int>>.generate(
      n + 1,
      (_) => List<int>.filled(m + 1, 0),
    );

    for (var i = n - 1; i >= 0; i--) {
      for (var j = m - 1; j >= 0; j--) {
        var best = dp[i + 1][j];
        var bestChoice = 0;

        if (dp[i][j + 1] > best) {
          best = dp[i][j + 1];
          bestChoice = 1;
        }

        final s = scores[i][j];
        if (s != null && s > 0) {
          final pairVal = s + dp[i + 1][j + 1];
          if (pairVal > best) {
            best = pairVal;
            bestChoice = 2;
          }
        }

        dp[i][j] = best;
        choice[i][j] = bestChoice;
      }
    }

    final result = <int, int>{};
    var i = 0;
    var j = 0;
    while (i < n && j < m) {
      switch (choice[i][j]) {
        case 2:
          result[i] = j;
          i++;
          j++;
          break;
        case 1:
          j++;
          break;
        default:
          i++;
          break;
      }
    }
    return result;
  }

  double? _pairScore(LyricLine primaryLine, LyricLine secondaryLine) {
    final startDeltaMs = (secondaryLine.startTime - primaryLine.startTime)
        .inMilliseconds
        .abs();
    final endDeltaMs = (secondaryLine.endTime - primaryLine.endTime)
        .inMilliseconds
        .abs();
    final maxDeltaMs = config.maxStartDelta.inMilliseconds;

    final overlapStart = secondaryLine.startTime > primaryLine.startTime
        ? secondaryLine.startTime
        : primaryLine.startTime;
    final overlapEnd = secondaryLine.endTime < primaryLine.endTime
        ? secondaryLine.endTime
        : primaryLine.endTime;
    final overlapMs = overlapEnd > overlapStart
        ? (overlapEnd - overlapStart).inMilliseconds
        : 0;

    final pDurMs = math.max(
      1,
      (primaryLine.endTime - primaryLine.startTime).inMilliseconds,
    );
    final sDurMs = math.max(
      1,
      (secondaryLine.endTime - secondaryLine.startTime).inMilliseconds,
    );
    final minDurMs = math.min(pDurMs, sDurMs);
    final overlapRatio = overlapMs / minDurMs;

    if (overlapMs == 0) {
      if (startDeltaMs > maxDeltaMs) return null;
    } else if (startDeltaMs > maxDeltaMs) {
      // Shifted lines require substantial overlap and reasonable start proximity
      // so adjacent overlapping lines aren't falsely paired across boundaries.
      if (overlapRatio < config.minOverlapRatioWhenShifted ||
          startDeltaMs > maxDeltaMs * 3) {
        return null;
      }
    }

    // Strongly reward high overlap ratio and tight start alignment; penalize
    // large start/end drift so misaligned pairs are never preferred over good ones.
    final score =
        1000.0 + overlapRatio * 1200.0 - startDeltaMs * 1.1 - endDeltaMs * 0.25;
    return score > 0 ? score : null;
  }
}
