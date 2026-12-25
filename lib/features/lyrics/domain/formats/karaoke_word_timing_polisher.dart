import 'dart:math' as math;

import '../../../project/domain/models/lyric_document.dart';

/// Provenance classification distinguishing real measured word timings from
/// synthesized estimates or repaired spans.
enum WordTimingProvenance {
  /// Genuine word-level timings measured by forced alignment, tap-to-sync, or
  /// imported from a word-timed source, untouched by repair.
  measured,

  /// Word timings synthesized heuristically from line text & duration; must
  /// never be presented as true measured alignment.
  estimated,

  /// Existing word timings that contained timeline defects (overlaps,
  /// inversions, out-of-bounds, zero/negative duration) and were repaired.
  repaired,

  /// Line has no word timings (or invalid line span) and remains unscored.
  unscored,
}

/// Configuration for [KaraokeWordTimingPolisher].
class KaraokePolishConfig {
  /// Minimum duration assigned to repaired or synthesized word/character units.
  final Duration minWordDuration;

  /// Maximum intra-line gap between consecutive words that gets bridged for a
  /// continuous karaoke sweep highlight. Set to [Duration.zero] to leave valid
  /// measured word gaps completely untouched.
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

/// Validation metrics describing karaoke readiness and timing provenance of a
/// [LyricDocument].
class KaraokeValidationReport {
  final int totalLines;
  final int linesWithWordTiming;
  final int measuredLineCount;
  final int estimatedLineCount;
  final int repairedLineCount;
  final int unscoredLineCount;
  final int totalWords;
  final int overlappingWordPairs;
  final int reversedWordPairs;
  final int zeroDurationWords;
  final int negativeDurationWords;
  final int outOfBoundsWords;
  final double meanWordCoverageRatio;
  final double measuredCoverageRatio;
  final double estimatedCoverageRatio;
  final List<WordTimingProvenance> lineProvenances;

  const KaraokeValidationReport({
    required this.totalLines,
    required this.linesWithWordTiming,
    required this.measuredLineCount,
    required this.estimatedLineCount,
    required this.repairedLineCount,
    required this.unscoredLineCount,
    required this.totalWords,
    required this.overlappingWordPairs,
    required this.reversedWordPairs,
    required this.zeroDurationWords,
    required this.negativeDurationWords,
    required this.outOfBoundsWords,
    required this.meanWordCoverageRatio,
    required this.measuredCoverageRatio,
    required this.estimatedCoverageRatio,
    this.lineProvenances = const [],
  });

  /// Structural invariant check: every line has clean, non-overlapping,
  /// positive-duration, in-bounds word spans.
  bool get hasCleanWordTimeline =>
      totalLines > 0 &&
      linesWithWordTiming == totalLines &&
      overlappingWordPairs == 0 &&
      reversedWordPairs == 0 &&
      zeroDurationWords == 0 &&
      negativeDurationWords == 0 &&
      outOfBoundsWords == 0;

  /// True only when the document has a clean word timeline AND at least one
  /// line carries real measured (or repaired-from-measured) timings rather than
  /// purely synthesized estimates.
  bool get hasMeasuredKaraokeQuality =>
      hasCleanWordTimeline && (measuredLineCount + repairedLineCount) > 0;

  /// True when all timed lines are purely heuristic estimates.
  bool get isEstimatedOnly =>
      linesWithWordTiming > 0 &&
      estimatedLineCount == linesWithWordTiming &&
      measuredLineCount == 0 &&
      repairedLineCount == 0;

  /// Backwards-compatible readiness flag: requires clean timeline invariants
  /// across all lines (callers should inspect [hasMeasuredKaraokeQuality] and
  /// [measuredCoverageRatio] vs [estimatedCoverageRatio] for quality grading).
  bool get isKaraokeReady => hasCleanWordTimeline;

  Map<String, Object?> toJson() => {
    'totalLines': totalLines,
    'linesWithWordTiming': linesWithWordTiming,
    'measuredLineCount': measuredLineCount,
    'estimatedLineCount': estimatedLineCount,
    'repairedLineCount': repairedLineCount,
    'unscoredLineCount': unscoredLineCount,
    'totalWords': totalWords,
    'overlappingWordPairs': overlappingWordPairs,
    'reversedWordPairs': reversedWordPairs,
    'zeroDurationWords': zeroDurationWords,
    'negativeDurationWords': negativeDurationWords,
    'outOfBoundsWords': outOfBoundsWords,
    'meanWordCoverageRatio':
        (meanWordCoverageRatio * 1000).roundToDouble() / 1000,
    'measuredCoverageRatio':
        (measuredCoverageRatio * 1000).roundToDouble() / 1000,
    'estimatedCoverageRatio':
        (estimatedCoverageRatio * 1000).roundToDouble() / 1000,
    'hasMeasuredKaraokeQuality': hasMeasuredKaraokeQuality,
    'isEstimatedOnly': isEstimatedOnly,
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
  final int preservedMeasuredLineCount;
  final int smoothedGapCount;

  const KaraokePolishResult({
    required this.document,
    required this.before,
    required this.after,
    required this.synthesizedLineCount,
    required this.repairedLineCount,
    required this.preservedMeasuredLineCount,
    required this.smoothedGapCount,
  });
}

/// Validates, repairs, smooths, and synthesizes word-level karaoke timings
/// ([LyricWordTiming]) across Chinese, Japanese, English, and mixed-language
/// documents while strictly tracking [WordTimingProvenance].
class KaraokeWordTimingPolisher {
  /// Metadata key storing per-line [WordTimingProvenance] names so downstream
  /// UI/exports never mistake synthesized estimates for real measured timings.
  static const String provenanceMetadataKey = 'wordTimingProvenance';

  final KaraokePolishConfig config;

  const KaraokeWordTimingPolisher({this.config = const KaraokePolishConfig()});

  /// Audits karaoke word-timing quality and provenance without mutating
  /// [document].
  KaraokeValidationReport validate(LyricDocument document) {
    final recorded = _readProvenanceMetadata(document);
    var withWords = 0;
    var measuredCount = 0;
    var estimatedCount = 0;
    var repairedCount = 0;
    var unscoredCount = 0;
    var totalWords = 0;
    var overlaps = 0;
    var reversed = 0;
    var zeroDur = 0;
    var negativeDur = 0;
    var outOfBounds = 0;
    var coverageSum = 0.0;
    var measuredCoverageSum = 0.0;
    var estimatedCoverageSum = 0.0;
    final provenances = <WordTimingProvenance>[];

    for (var idx = 0; idx < document.lines.length; idx++) {
      final line = document.lines[idx];
      if (line.words.isEmpty) {
        unscoredCount++;
        provenances.add(WordTimingProvenance.unscored);
        continue;
      }

      withWords++;
      totalWords += line.words.length;
      final prov = (recorded != null && idx < recorded.length)
          ? recorded[idx]
          : WordTimingProvenance.measured;
      provenances.add(prov);

      var coveredMs = 0;
      for (var i = 0; i < line.words.length; i++) {
        final w = line.words[i];
        if (w.end < w.start) {
          negativeDur++;
        } else if (w.end == w.start) {
          zeroDur++;
        }
        if (w.start < line.startTime || w.end > line.endTime) {
          outOfBounds++;
        }
        if (i > 0) {
          if (w.start < line.words[i - 1].start) {
            reversed++;
          }
          if (w.start < line.words[i - 1].end) {
            overlaps++;
          }
        }
        if (w.end > w.start) {
          coveredMs += (w.end - w.start).inMilliseconds;
        }
      }

      final spanMs = (line.endTime - line.startTime).inMilliseconds;
      final ratio = spanMs > 0 ? (coveredMs / spanMs).clamp(0.0, 1.0) : 0.0;
      coverageSum += ratio;

      switch (prov) {
        case WordTimingProvenance.measured:
          measuredCount++;
          measuredCoverageSum += ratio;
          break;
        case WordTimingProvenance.estimated:
          estimatedCount++;
          estimatedCoverageSum += ratio;
          break;
        case WordTimingProvenance.repaired:
          repairedCount++;
          measuredCoverageSum += ratio;
          break;
        case WordTimingProvenance.unscored:
          unscoredCount++;
          break;
      }
    }

    final totalLines = document.lines.length;
    return KaraokeValidationReport(
      totalLines: totalLines,
      linesWithWordTiming: withWords,
      measuredLineCount: measuredCount,
      estimatedLineCount: estimatedCount,
      repairedLineCount: repairedCount,
      unscoredLineCount: unscoredCount,
      totalWords: totalWords,
      overlappingWordPairs: overlaps,
      reversedWordPairs: reversed,
      zeroDurationWords: zeroDur,
      negativeDurationWords: negativeDur,
      outOfBoundsWords: outOfBounds,
      meanWordCoverageRatio: withWords == 0 ? 0.0 : coverageSum / withWords,
      measuredCoverageRatio: totalLines == 0
          ? 0.0
          : measuredCoverageSum / totalLines,
      estimatedCoverageRatio: totalLines == 0
          ? 0.0
          : estimatedCoverageSum / totalLines,
      lineProvenances: provenances,
    );
  }

  /// Polishes every line in [document]:
  /// - Preserves valid existing `measured` word timings untouched unless they
  ///   actually violate timeline invariants or have bridgeable micro-gaps.
  /// - Repairs reversed, overlapping, zero/negative-duration, or out-of-bounds
  ///   word spans and marks them [WordTimingProvenance.repaired].
  /// - Synthesizes weighted estimates for lines missing words (when enabled)
  ///   and explicitly stamps them [WordTimingProvenance.estimated].
  KaraokePolishResult polish(LyricDocument document) {
    final before = validate(document);
    final existingProvenances = _readProvenanceMetadata(document);
    var synthesizedCount = 0;
    var repairedCount = 0;
    var preservedMeasuredCount = 0;
    var smoothedGaps = 0;

    final outLines = <LyricLine>[];
    final outProvenances = <WordTimingProvenance>[];

    for (var idx = 0; idx < document.lines.length; idx++) {
      final line = document.lines[idx];
      if (line.endTime <= line.startTime || line.text.trim().isEmpty) {
        outLines.add(line);
        outProvenances.add(WordTimingProvenance.unscored);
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
            outProvenances.add(WordTimingProvenance.estimated);
            continue;
          }
        }
        outLines.add(line);
        outProvenances.add(WordTimingProvenance.unscored);
        continue;
      }

      final priorProv =
          (existingProvenances != null && idx < existingProvenances.length)
          ? existingProvenances[idx]
          : WordTimingProvenance.measured;

      final repaired = _repairAndSmoothWords(
        words: line.words,
        lineStart: line.startTime,
        lineEnd: line.endTime,
      );
      if (repaired.repaired || repaired.smoothedGaps > 0) {
        if (repaired.repaired) repairedCount++;
        smoothedGaps += repaired.smoothedGaps;
        outLines.add(line.copyWith(words: repaired.words));
        outProvenances.add(
          priorProv == WordTimingProvenance.estimated
              ? WordTimingProvenance.estimated
              : WordTimingProvenance.repaired,
        );
      } else {
        // Untouched valid timing: keep exact original objects & provenance.
        if (priorProv == WordTimingProvenance.measured) {
          preservedMeasuredCount++;
        }
        outLines.add(line);
        outProvenances.add(priorProv);
      }
    }

    final outDoc = LyricDocument(
      language: document.language,
      lines: outLines,
      globalOffset: document.globalOffset,
      metadata: {
        ...document.metadata,
        provenanceMetadataKey: [for (final p in outProvenances) p.name],
      },
    );
    final after = validate(outDoc);

    return KaraokePolishResult(
      document: outDoc,
      before: before,
      after: after,
      synthesizedLineCount: synthesizedCount,
      repairedLineCount: repairedCount,
      preservedMeasuredLineCount: preservedMeasuredCount,
      smoothedGapCount: smoothedGaps,
    );
  }

  /// Generates smooth, weighted [LyricWordTiming] units across `[start, end]`.
  ///
  /// Chinese/Japanese/Korean characters receive one unit per character (with
  /// Japanese small kana/prolonged sound marks attached to the preceding mora);
  /// Latin/alphabetic words are weighted by estimated syllable count.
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
      final minNextUs = math.min(cursorUs + 1000, end.inMicroseconds);
      final clampedEndUs = math.max(
        minNextUs,
        math.min(targetEndUs, end.inMicroseconds),
      );
      out.add(
        LyricWordTiming(
          text: units[i],
          start: Duration(microseconds: cursorUs),
          end: Duration(microseconds: clampedEndUs),
        ),
      );
      cursorUs = clampedEndUs;
    }
    return out;
  }

  ({List<LyricWordTiming> words, bool repaired, int smoothedGaps})
  _repairAndSmoothWords({
    required List<LyricWordTiming> words,
    required Duration lineStart,
    required Duration lineEnd,
  }) {
    // Fast-path: check whether every word already satisfies all invariants.
    var hasDefect = false;
    var hasBridgeableGap = false;
    final gapLimit = config.smoothMicroGapThreshold;
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      if (w.end <= w.start || w.start < lineStart || w.end > lineEnd) {
        hasDefect = true;
        break;
      }
      if (i > 0) {
        final prev = words[i - 1];
        if (w.start < prev.start || w.start < prev.end) {
          hasDefect = true;
          break;
        }
        final gap = w.start - prev.end;
        if (gapLimit > Duration.zero &&
            gap > Duration.zero &&
            gap <= gapLimit) {
          hasBridgeableGap = true;
        }
      }
    }

    if (!hasDefect && !hasBridgeableGap) {
      return (words: words, repaired: false, smoothedGaps: 0);
    }

    var repaired = hasDefect;
    var smoothedGaps = 0;

    // Sort only if start times were reversed.
    final sorted = List<LyricWordTiming>.of(words);
    var wasReversed = false;
    for (var i = 1; i < sorted.length; i++) {
      if (sorted[i].start < sorted[i - 1].start) {
        wasReversed = true;
        break;
      }
    }
    if (wasReversed) {
      sorted.sort((a, b) => a.start.compareTo(b.start));
      repaired = true;
    }

    final spanUs = (lineEnd - lineStart).inMicroseconds;
    final minWordUs = math.min(
      config.minWordDuration.inMicroseconds,
      math.max(1000, spanUs ~/ math.max(1, sorted.length)),
    );

    final working = <LyricWordTiming>[];
    var cursorUs = lineStart.inMicroseconds;
    final maxUs = lineEnd.inMicroseconds;

    for (var i = 0; i < sorted.length; i++) {
      final w = sorted[i];
      var sUs = w.start.inMicroseconds;
      var eUs = w.end.inMicroseconds;
      final remainingSlots = sorted.length - i;
      final maxStartUs = math.max(cursorUs, maxUs - remainingSlots * minWordUs);

      if (sUs < cursorUs) {
        sUs = cursorUs;
        repaired = true;
      }
      if (sUs > maxStartUs) {
        sUs = maxStartUs;
        repaired = true;
      }
      if (eUs <= sUs) {
        final share = math.max(minWordUs, (maxUs - sUs) ~/ remainingSlots);
        eUs = math.min(maxUs, sUs + share);
        repaired = true;
      }
      if (eUs > maxUs) {
        eUs = maxUs;
        repaired = true;
      }
      // Leave room for remaining words if this word greedily consumed the tail.
      final maxAllowedEnd = maxUs - (remainingSlots - 1) * minWordUs;
      if (remainingSlots > 1 && eUs > maxAllowedEnd && maxAllowedEnd > sUs) {
        eUs = maxAllowedEnd;
        repaired = true;
      }
      if (eUs <= sUs && maxUs > sUs) {
        eUs = math.min(
          maxUs,
          sUs + math.max(1, (maxUs - sUs) ~/ remainingSlots),
        );
        repaired = true;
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

  static List<WordTimingProvenance>? _readProvenanceMetadata(
    LyricDocument document,
  ) {
    final raw = document.metadata[provenanceMetadataKey];
    if (raw is! List) return null;
    return [
      for (final item in raw)
        WordTimingProvenance.values.firstWhere(
          (p) => p.name == item.toString(),
          orElse: () => WordTimingProvenance.unscored,
        ),
    ];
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
      } else if (_isJapaneseSmallKanaOrChoon(rune) && units.isNotEmpty) {
        flushLatin();
        units[units.length - 1] = '${units.last}$ch';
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
    } else if (unit.runes.length > 1) {
      // Mora with prolonged sound mark (ー) or small kana gets slightly more time.
      base = 1.0 + (unit.runes.length - 1) * 0.45;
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

  static bool _isJapaneseSmallKanaOrChoon(int r) =>
      r == 0x30FC || // ー prolonged sound mark
      (r >= 0x3041 && r <= 0x3049 && r.isOdd) || // ぁぃぅぇぉ
      r == 0x3063 || // っ
      r == 0x3083 ||
      r == 0x3085 ||
      r == 0x3087 || // ゃゅょ
      (r >= 0x30A1 && r <= 0x30A9 && r.isOdd) || // ァィゥェォ
      r == 0x30C3 || // ッ
      r == 0x30E3 ||
      r == 0x30E5 ||
      r == 0x30E7; // ャュョ

  static bool _isCjkRune(int r) =>
      (r >= 0x3400 && r <= 0x9FFF) ||
      (r >= 0x3040 && r <= 0x30FF) ||
      (r >= 0xAC00 && r <= 0xD7AF);
}
