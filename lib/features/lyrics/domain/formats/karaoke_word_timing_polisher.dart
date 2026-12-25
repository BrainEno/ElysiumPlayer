import 'dart:math' as math;

import '../../../project/domain/models/lyric_document.dart';

/// Configuration for [KaraokeWordTimingPolisher].
class KaraokePolishConfig {
  /// Minimum duration assigned to any polished word/character unit.
  final Duration minWordDuration;

  /// Maximum intra-line gap between consecutive words that gets bridged for a
  /// continuous karaoke sweep highlight.
  final Duration smoothMicroGapThreshold;

  /// Whether to synthesize weighted word/character timings for lines that lack
  /// [LyricLine.words].
  final bool synthesizeMissingWords;

  /// Relative pause weight added after clause punctuation (`,`, `;`, `，`, `、`).
  final double clausePauseWeight;

  /// Relative pause weight added after terminal punctuation (`.`, `!`, `?`, `。`).
  final double terminalPauseWeight;

  const KaraokePolishConfig({
    this.minWordDuration = const Duration(milliseconds: 60),
    this.smoothMicroGapThreshold = const Duration(milliseconds: 120),
    this.synthesizeMissingWords = true,
    this.clausePauseWeight = 0.35,
    this.terminalPauseWeight = 0.55,
  });
}

/// Validation metrics describing karaoke readiness of a [LyricDocument].
class KaraokeValidationReport {
  final int totalLines;
  final int linesWithWordTiming;
  final int totalWords;
  final int overlappingWordPairs;
  final int zeroDurationWords;
  final int outOfBoundsWords;
  final double meanWordCoverageRatio;

  const KaraokeValidationReport({
    required this.totalLines,
    required this.linesWithWordTiming,
    required this.totalWords,
    required this.overlappingWordPairs,
    required this.zeroDurationWords,
    required this.outOfBoundsWords,
    required this.meanWordCoverageRatio,
  });

  bool get isKaraokeReady =>
      totalLines > 0 &&
      linesWithWordTiming == totalLines &&
      overlappingWordPairs == 0 &&
      zeroDurationWords == 0 &&
      outOfBoundsWords == 0;

  Map<String, Object?> toJson() => {
    'totalLines': totalLines,
    'linesWithWordTiming': linesWithWordTiming,
    'totalWords': totalWords,
    'overlappingWordPairs': overlappingWordPairs,
    'zeroDurationWords': zeroDurationWords,
    'outOfBoundsWords': outOfBoundsWords,
    'meanWordCoverageRatio':
        (meanWordCoverageRatio * 1000).roundToDouble() / 1000,
    'isKaraokeReady': isKaraokeReady,
  };
}

/// Result of [KaraokeWordTimingPolisher.polish].
class KaraokePolishResult {
  final LyricDocument document;
  final KaraokeValidationReport before;
  final KaraokeValidationReport after;
  final int synthesizedLineCount;
  final int repairedLineCount;
  final int smoothedGapCount;

  const KaraokePolishResult({
    required this.document,
    required this.before,
    required this.after,
    required this.synthesizedLineCount,
    required this.repairedLineCount,
    required this.smoothedGapCount,
  });
}

/// Validates, repairs, smooths, and synthesizes word-level karaoke timings
/// ([LyricWordTiming]) across CJK and Latin lyric documents.
class KaraokeWordTimingPolisher {
  final KaraokePolishConfig config;

  const KaraokeWordTimingPolisher({this.config = const KaraokePolishConfig()});

  /// Audits karaoke word-timing readiness without mutating [document].
  KaraokeValidationReport validate(LyricDocument document) {
    var withWords = 0;
    var totalWords = 0;
    var overlaps = 0;
    var zeroDur = 0;
    var outOfBounds = 0;
    var coverageSum = 0.0;

    for (final line in document.lines) {
      if (line.words.isEmpty) continue;
      withWords++;
      totalWords += line.words.length;
      var coveredMs = 0;

      for (var i = 0; i < line.words.length; i++) {
        final w = line.words[i];
        if (w.end <= w.start) zeroDur++;
        if (w.start < line.startTime || w.end > line.endTime) {
          outOfBounds++;
        }
        if (i > 0 && w.start < line.words[i - 1].end) {
          overlaps++;
        }
        if (w.end > w.start) {
          coveredMs += (w.end - w.start).inMilliseconds;
        }
      }

      final spanMs = (line.endTime - line.startTime).inMilliseconds;
      if (spanMs > 0) {
        coverageSum += (coveredMs / spanMs).clamp(0.0, 1.0);
      }
    }

    return KaraokeValidationReport(
      totalLines: document.lines.length,
      linesWithWordTiming: withWords,
      totalWords: totalWords,
      overlappingWordPairs: overlaps,
      zeroDurationWords: zeroDur,
      outOfBoundsWords: outOfBounds,
      meanWordCoverageRatio: withWords == 0 ? 0.0 : coverageSum / withWords,
    );
  }

  /// Polishes every line in [document]:
  /// - Synthesizes syllable/character-weighted timings for lines missing words
  ///   (when [KaraokePolishConfig.synthesizeMissingWords] is true).
  /// - Repairs out-of-bounds, overlapping, or zero-duration word spans.
  /// - Smooths micro-gaps between consecutive words for fluid KTV sweep.
  KaraokePolishResult polish(LyricDocument document) {
    final before = validate(document);
    var synthesizedCount = 0;
    var repairedCount = 0;
    var smoothedGaps = 0;

    final outLines = <LyricLine>[];
    for (final line in document.lines) {
      if (line.endTime <= line.startTime || line.text.trim().isEmpty) {
        outLines.add(line);
        continue;
      }

      if (line.words.isEmpty) {
        if (config.synthesizeMissingWords) {
          final synthesized = synthesizeWordTimings(
            text: line.text,
            start: line.startTime,
            end: line.endTime,
          );
          if (synthesized.isNotEmpty) {
            synthesizedCount++;
            outLines.add(line.copyWith(words: synthesized));
            continue;
          }
        }
        outLines.add(line);
        continue;
      }

      final repaired = _repairAndSmoothWords(
        words: line.words,
        lineStart: line.startTime,
        lineEnd: line.endTime,
      );
      if (repaired.repaired) repairedCount++;
      smoothedGaps += repaired.smoothedGaps;
      outLines.add(line.copyWith(words: repaired.words));
    }

    final outDoc = LyricDocument(
      language: document.language,
      lines: outLines,
      globalOffset: document.globalOffset,
      metadata: document.metadata,
    );
    final after = validate(outDoc);

    return KaraokePolishResult(
      document: outDoc,
      before: before,
      after: after,
      synthesizedLineCount: synthesizedCount,
      repairedLineCount: repairedCount,
      smoothedGapCount: smoothedGaps,
    );
  }

  /// Generates smooth, weighted [LyricWordTiming] units across `[start, end]`.
  ///
  /// CJK characters receive one unit per character; Latin/alphabetic words are
  /// weighted by estimated syllable count so longer words receive proportionally
  /// more highlight duration.
  List<LyricWordTiming> synthesizeWordTimings({
    required String text,
    required Duration start,
    required Duration end,
  }) {
    final units = _tokenizeUnits(text);
    if (units.isEmpty || end <= start) return const [];

    final weights = [for (final u in units) _unitWeight(u)];
    final totalWeight = weights.fold<double>(0, (a, b) => a + b);
    if (totalWeight <= 0) return const [];

    final totalUs = (end - start).inMicroseconds;
    final out = <LyricWordTiming>[];
    var accWeight = 0.0;
    var cursorUs = start.inMicroseconds;

    for (var i = 0; i < units.length; i++) {
      accWeight += weights[i];
      final targetEndUs = i == units.length - 1
          ? end.inMicroseconds
          : start.inMicroseconds +
                ((accWeight / totalWeight) * totalUs).round();
      final clampedEndUs = math.max(
        cursorUs + 1000,
        math.min(targetEndUs, end.inMicroseconds),
      );
      out.add(
        LyricWordTiming(
          text: units[i],
          start: Duration(microseconds: cursorUs),
          end: Duration(
            microseconds: math.min(clampedEndUs, end.inMicroseconds),
          ),
        ),
      );
      cursorUs = math.min(clampedEndUs, end.inMicroseconds);
    }
    return out;
  }

  ({List<LyricWordTiming> words, bool repaired, int smoothedGaps})
  _repairAndSmoothWords({
    required List<LyricWordTiming> words,
    required Duration lineStart,
    required Duration lineEnd,
  }) {
    var repaired = false;
    var smoothedGaps = 0;
    final spanUs = (lineEnd - lineStart).inMicroseconds;
    final minWordUs = math.min(
      config.minWordDuration.inMicroseconds,
      math.max(1000, spanUs ~/ math.max(1, words.length)),
    );

    final working = <LyricWordTiming>[];
    var cursorUs = lineStart.inMicroseconds;
    final maxUs = lineEnd.inMicroseconds;

    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      var sUs = w.start.inMicroseconds;
      var eUs = w.end.inMicroseconds;

      if (sUs < cursorUs) {
        sUs = cursorUs;
        repaired = true;
      }
      if (sUs > maxUs - minWordUs) {
        sUs = math.max(cursorUs, maxUs - minWordUs);
        repaired = true;
      }
      if (eUs <= sUs) {
        final remainingSlots = words.length - i;
        final share = math.max(minWordUs, (maxUs - sUs) ~/ remainingSlots);
        eUs = math.min(maxUs, sUs + share);
        repaired = true;
      }
      if (eUs > maxUs) {
        eUs = maxUs;
        repaired = true;
      }
      if (eUs < sUs) {
        eUs = sUs;
      }

      cursorUs = eUs;
      working.add(
        LyricWordTiming(
          text: w.text,
          start: Duration(microseconds: sUs),
          end: Duration(microseconds: eUs),
        ),
      );
    }

    // Smooth micro-gaps between adjacent words for fluid karaoke sweep.
    final gapLimit = config.smoothMicroGapThreshold;
    if (gapLimit > Duration.zero && working.length >= 2) {
      for (var i = 1; i < working.length; i++) {
        final prev = working[i - 1];
        final curr = working[i];
        final gap = curr.start - prev.end;
        if (gap > Duration.zero && gap <= gapLimit) {
          working[i - 1] = LyricWordTiming(
            text: prev.text,
            start: prev.start,
            end: curr.start,
          );
          smoothedGaps++;
        }
      }
    }

    return (words: working, repaired: repaired, smoothedGaps: smoothedGaps);
  }

  static List<String> _tokenizeUnits(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return const [];
    final units = <String>[];
    final buf = StringBuffer();

    void flushLatin() {
      if (buf.isNotEmpty) {
        units.add(buf.toString());
        buf.clear();
      }
    }

    for (final rune in trimmed.runes) {
      final ch = String.fromCharCode(rune);
      if (ch.trim().isEmpty) {
        flushLatin();
      } else if (_isCjkRune(rune)) {
        flushLatin();
        units.add(ch);
      } else {
        buf.write(ch);
      }
    }
    flushLatin();
    return units;
  }

  double _unitWeight(String unit) {
    if (unit.isEmpty) return 1.0;
    var base = 1.0;
    if (!_isCjkRune(unit.runes.first)) {
      base = _estimateLatinSyllables(unit).toDouble();
    }
    final last = unit[unit.length - 1];
    if (last == ',' || last == ';' || last == '，' || last == '、') {
      base += config.clausePauseWeight;
    } else if (last == '.' ||
        last == '!' ||
        last == '?' ||
        last == '。' ||
        last == '！' ||
        last == '？') {
      base += config.terminalPauseWeight;
    }
    return base;
  }

  static int _estimateLatinSyllables(String word) {
    final lower = word.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    if (lower.length <= 3) return 1;
    final groups = RegExp(r'[aeiouy]+').allMatches(lower).length;
    var count = groups;
    if (lower.endsWith('e') && count > 1) count--;
    return math.max(1, count);
  }

  static bool _isCjkRune(int r) =>
      (r >= 0x3400 && r <= 0x9FFF) ||
      (r >= 0x3040 && r <= 0x30FF) ||
      (r >= 0xAC00 && r <= 0xD7AF);
}
