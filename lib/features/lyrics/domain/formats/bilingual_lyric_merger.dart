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

  /// Whether to preserve primary line's word-level karaoke timings on merged
  /// output lines.
  final bool preservePrimaryWords;

  /// Whether to include secondary lines that did not match any primary line.
  final bool includeUnmatchedSecondary;

  const BilingualMergeConfig({
    this.style = BilingualMergeStyle.stackedNewline,
    this.maxStartDelta = const Duration(milliseconds: 650),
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

  const BilingualMergeResult({
    required this.document,
    required this.pairedLineCount,
    required this.unmatchedPrimaryCount,
    required this.unmatchedSecondaryCount,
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
  };
}

/// Aligns and merges a primary [LyricDocument] (e.g., original English or
/// Japanese lyrics) with a secondary [LyricDocument] (e.g., Chinese
/// translation or romanization) using overlap-first + nearest-start matching.
class BilingualLyricMerger {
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
      );
    }

    final usedSecondary = <int>{};
    final outLines = <LyricLine>[];
    var paired = 0;
    var unmatchedPrimary = 0;

    for (final pLine in primary.lines) {
      final matchIdx = _findBestSecondaryMatch(
        primaryLine: pLine,
        secondaryLines: secondary.lines,
        used: usedSecondary,
      );

      if (matchIdx == null) {
        unmatchedPrimary++;
        outLines.add(pLine);
        continue;
      }

      usedSecondary.add(matchIdx);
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
    for (var i = 0; i < secondary.lines.length; i++) {
      if (usedSecondary.contains(i)) continue;
      unmatchedSecondary++;
      if (config.includeUnmatchedSecondary) {
        outLines.add(secondary.lines[i]);
      }
    }

    if (config.includeUnmatchedSecondary && unmatchedSecondary > 0) {
      outLines.sort((a, b) => a.startTime.compareTo(b.startTime));
    }

    return BilingualMergeResult(
      document: LyricDocument(
        language: primary.language,
        lines: outLines,
        globalOffset: primary.globalOffset,
        metadata: {
          ...primary.metadata,
          if (secondary.language.isNotEmpty)
            'secondaryLanguage': secondary.language,
        },
      ),
      pairedLineCount: paired,
      unmatchedPrimaryCount: unmatchedPrimary,
      unmatchedSecondaryCount: unmatchedSecondary,
    );
  }

  /// Splits a bilingual [LyricDocument] (whose lines contain `\n` separating
  /// primary and secondary text) back into two separate documents.
  ({LyricDocument primary, LyricDocument secondary}) splitStacked(
    LyricDocument stacked, {
    String secondaryLanguage = 'und',
  }) {
    final primaryLines = <LyricLine>[];
    final secondaryLines = <LyricLine>[];

    for (final line in stacked.lines) {
      final parts = line.text.split('\n');
      final first = parts.first.trim();
      final rest = parts.length > 1 ? parts.sublist(1).join(' ').trim() : '';
      if (first.isNotEmpty) {
        primaryLines.add(line.copyWith(text: first));
      }
      if (rest.isNotEmpty) {
        secondaryLines.add(line.copyWith(text: rest, words: const []));
      }
    }

    return (
      primary: LyricDocument(
        language: stacked.language,
        lines: primaryLines,
        globalOffset: stacked.globalOffset,
        metadata: stacked.metadata,
      ),
      secondary: LyricDocument(
        language:
            (stacked.metadata['secondaryLanguage'] as String?) ??
            secondaryLanguage,
        lines: secondaryLines,
        globalOffset: stacked.globalOffset,
      ),
    );
  }

  int? _findBestSecondaryMatch({
    required LyricLine primaryLine,
    required List<LyricLine> secondaryLines,
    required Set<int> used,
  }) {
    int? bestIdx;
    var bestScore = double.negativeInfinity;

    for (var i = 0; i < secondaryLines.length; i++) {
      if (used.contains(i)) continue;
      final candidate = secondaryLines[i];
      final startDeltaMs = (candidate.startTime - primaryLine.startTime)
          .inMilliseconds
          .abs();
      final overlapStart = candidate.startTime > primaryLine.startTime
          ? candidate.startTime
          : primaryLine.startTime;
      final overlapEnd = candidate.endTime < primaryLine.endTime
          ? candidate.endTime
          : primaryLine.endTime;
      final overlapMs = overlapEnd > overlapStart
          ? (overlapEnd - overlapStart).inMilliseconds
          : 0;

      if (overlapMs == 0 &&
          startDeltaMs > config.maxStartDelta.inMilliseconds) {
        continue;
      }

      // Prefer strong overlap and small start delta.
      final score = overlapMs * 2.0 - startDeltaMs * 1.5;
      if (score > bestScore) {
        bestScore = score;
        bestIdx = i;
      }
    }

    return bestIdx;
  }
}
