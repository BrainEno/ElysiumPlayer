import 'dart:math' as math;

import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

/// Strategy used to split a single [LyricLine].
enum SmartSplitStrategy {
  /// Split using word-level timestamps in [LyricLine.words].
  wordTimestamps,

  /// Conservative fallback for legacy lines without word timestamps.
  punctuationFallback,
}

/// Traceable record of a single line split performed by [SmartLyricLineSplitter].
class SmartLineSplitEvent {
  final int originalLineIndex;
  final String originalText;
  final Duration originalStartTime;
  final Duration originalEndTime;
  final int resultLineCount;
  final SmartSplitStrategy strategy;
  final List<String> reasons;

  const SmartLineSplitEvent({
    required this.originalLineIndex,
    required this.originalText,
    required this.originalStartTime,
    required this.originalEndTime,
    required this.resultLineCount,
    required this.strategy,
    this.reasons = const [],
  });

  Map<String, dynamic> toJson() => {
    'originalLineIndex': originalLineIndex,
    'originalText': originalText,
    'originalStartMs': originalStartTime.inMilliseconds,
    'originalEndMs': originalEndTime.inMilliseconds,
    'resultLineCount': resultLineCount,
    'strategy': strategy.name,
    'reasons': reasons,
  };
}

/// Result of running [SmartLyricLineSplitter] on a [LyricDocument].
class SmartLineSplitResult {
  final LyricDocument document;
  final List<SmartLineSplitEvent> events;

  const SmartLineSplitResult({required this.document, required this.events});

  bool get changed => events.isNotEmpty;

  int get splitLineCount => events.length;

  int get addedLineCount =>
      events.fold<int>(0, (sum, e) => sum + (e.resultLineCount - 1));

  Map<String, dynamic> toMetadataJson() => {
    'version': 1,
    'splitLineCount': splitLineCount,
    'addedLineCount': addedLineCount,
    'events': [for (final e in events) e.toJson()],
  };
}

/// Configuration thresholds for [SmartLyricLineSplitter].
class SmartLineSplitOptions {
  /// Minimum duration for any resulting sub-line (prevents tiny flicker lines).
  final Duration minSegmentDuration;

  /// Inter-word silence that strongly indicates a natural vocal phrase break.
  final Duration strongPauseGap;

  /// Inter-word silence that indicates a moderate breath or clause boundary.
  final Duration moderatePauseGap;

  /// Small pause that is meaningful when paired with punctuation or repetition.
  final Duration microPauseGap;

  /// Maximum comfortable duration before a multi-clause line becomes a split
  /// candidate (never used as a blind mechanical cut).
  final Duration candidateDuration;

  /// Minimum score required to accept a boundary split.
  final double splitScoreThreshold;

  const SmartLineSplitOptions({
    this.minSegmentDuration = const Duration(milliseconds: 450),
    this.strongPauseGap = const Duration(milliseconds: 520),
    this.moderatePauseGap = const Duration(milliseconds: 280),
    this.microPauseGap = const Duration(milliseconds: 120),
    this.candidateDuration = const Duration(milliseconds: 6500),
    this.splitScoreThreshold = 1.0,
  });
}

enum _ScriptProfile { latin, cjk, japanese, mixed }

class _WordSpan {
  final LyricWordTiming word;
  final int textStart;
  final int textEnd;

  const _WordSpan({
    required this.word,
    required this.textStart,
    required this.textEnd,
  });
}

class _BoundaryCandidate {
  final int wordIndex;
  final int splitOffset;
  final double score;
  final List<String> reasons;

  const _BoundaryCandidate({
    required this.wordIndex,
    required this.splitOffset,
    required this.score,
    required this.reasons,
  });
}

/// Independent, pure-domain post-processing service that splits over-long,
/// multi-clause ASR lyric lines using existing [LyricLine.words] timestamps.
///
/// Key guarantees:
/// - Never re-runs ASR or mutates original [LyricLine] / [LyricDocument] data.
/// - Never mechanically slices on fixed time intervals (e.g. every 10s).
/// - Combines inter-word pause duration, punctuation, language-aware line
///   length, repeated-chorus phrase structure, and singing continuity.
/// - Preserves exact word order and ownership, recomputes monotonic
///   non-overlapping [startTime]/[endTime], and is strictly idempotent.
/// - Safely handles missing, out-of-order, or anomalous word timestamps.
class SmartLyricLineSplitter {
  static const metadataKey = 'smartLineSplit';

  static const _strongEndPunctuation = '.!?。！？';
  static const _clausePunctuation = ',;:，、；：…—';
  static const _trailingBoundaryChars = ' \t　"\'”’）)】]」』';

  static const _englishClauseStarters = {
    'and',
    'but',
    'or',
    'so',
    'because',
    'while',
    'when',
    'well',
    'yeah',
    'oh',
    'baby',
    'let',
    'keep',
    'gonna',
    'gotta',
    'then',
    'now',
  };

  final SmartLineSplitOptions options;

  const SmartLyricLineSplitter({this.options = const SmartLineSplitOptions()});

  /// Splits over-long multi-clause lines in [document] without mutating the
  /// input document. Records traceable metadata under [metadataKey] when any
  /// line is split (and preserves prior metadata unchanged if nothing splits).
  SmartLineSplitResult splitDocument(LyricDocument document) {
    final outputLines = <LyricLine>[];
    final events = <SmartLineSplitEvent>[];

    for (var i = 0; i < document.lines.length; i++) {
      final line = document.lines[i];
      final split = _splitLineWithTrace(line, originalIndex: i);
      if (split.event != null) {
        events.add(split.event!);
      }
      outputLines.addAll(split.lines);
    }

    if (events.isEmpty) {
      return SmartLineSplitResult(document: document, events: const []);
    }

    final result = SmartLineSplitResult(
      document: document.copyWith(
        lines: List.unmodifiable(outputLines),
        metadata: {
          ...document.metadata,
          metadataKey: {
            'version': 1,
            'splitLineCount': events.length,
            'addedLineCount': events.fold<int>(
              0,
              (sum, e) => sum + (e.resultLineCount - 1),
            ),
            'events': [for (final e in events) e.toJson()],
          },
        },
      ),
      events: List.unmodifiable(events),
    );
    return result;
  }

  /// Splits a single [LyricLine] into one or more non-overlapping lines.
  List<LyricLine> splitLine(LyricLine line) {
    return _splitLineWithTrace(line, originalIndex: 0).lines;
  }

  ({List<LyricLine> lines, SmartLineSplitEvent? event}) _splitLineWithTrace(
    LyricLine line, {
    required int originalIndex,
  }) {
    final trimmed = line.text.trim();
    if (trimmed.isEmpty || line.endTime <= line.startTime) {
      return (lines: [line], event: null);
    }

    final profile = _detectScriptProfile(trimmed);
    final duration = line.endTime - line.startTime;

    // Never split short punchy lines or sustained single-word notes.
    if (!_isCandidateLine(trimmed, duration, line.words, profile)) {
      return (lines: [line], event: null);
    }

    // Path 1: Word-timestamp-driven smart splitting.
    if (line.words.length >= 2) {
      final spans = _alignAndValidateWords(line);
      if (spans != null && spans.length >= 2) {
        final splitResult = _splitByWordSpans(line, spans, profile);
        if (splitResult.lines.length > 1 &&
            _verifyIntegrity(line, splitResult.lines, requireWordMatch: true)) {
          return (
            lines: splitResult.lines,
            event: SmartLineSplitEvent(
              originalLineIndex: originalIndex,
              originalText: line.text,
              originalStartTime: line.startTime,
              originalEndTime: line.endTime,
              resultLineCount: splitResult.lines.length,
              strategy: SmartSplitStrategy.wordTimestamps,
              reasons: splitResult.reasons,
            ),
          );
        }
      }
      // If word timestamps exist and were valid but no boundary scored high
      // enough (e.g. continuous singing without pause), do NOT force a split.
      if (spans != null) {
        return (lines: [line], event: null);
      }
      // If word timestamps were corrupted/anomalous, fall through to the
      // conservative punctuation fallback only if safe, or leave untouched.
    }

    // Path 2: Legacy compatibility fallback for lines without valid words.
    final fallback = _splitLegacyWithoutWords(line, profile);
    if (fallback.lines.length > 1 &&
        _verifyIntegrity(line, fallback.lines, requireWordMatch: false)) {
      return (
        lines: fallback.lines,
        event: SmartLineSplitEvent(
          originalLineIndex: originalIndex,
          originalText: line.text,
          originalStartTime: line.startTime,
          originalEndTime: line.endTime,
          resultLineCount: fallback.lines.length,
          strategy: SmartSplitStrategy.punctuationFallback,
          reasons: fallback.reasons,
        ),
      );
    }

    return (lines: [line], event: null);
  }

  /// Determines whether [line] is long or multi-clause enough to be evaluated
  /// for splitting. Protects short lines and sustained single/few-word notes.
  bool _isCandidateLine(
    String text,
    Duration duration,
    List<LyricWordTiming> words,
    _ScriptProfile profile,
  ) {
    // Must be long enough to hold at least two valid segments.
    if (duration < options.minSegmentDuration * 2) {
      return false;
    }

    final unitCount = _effectiveUnitCount(text, profile);
    final minUnitsToSplit = switch (profile) {
      _ScriptProfile.cjk => 10,
      _ScriptProfile.japanese => 12,
      _ScriptProfile.mixed => 10,
      _ScriptProfile.latin => 8, // words
    };

    // Sustained note protection: even a 10-second line with only 1-4 words
    // (or < minUnitsToSplit) must never be split.
    if (unitCount < minUnitsToSplit) {
      return false;
    }

    // Check if line exceeds comfortable length or duration, OR has explicit
    // internal strong punctuation / clear internal pause.
    final comfortUnits = _comfortableLineUnits(profile);
    if (unitCount > comfortUnits) {
      return true;
    }
    if (duration >= options.candidateDuration) {
      return true;
    }

    // Even under candidateDuration, if a line contains internal strong
    // sentence-ending punctuation (e.g. "Line one. Line two.") with enough
    // content on both sides, evaluate it.
    if (_hasInternalStrongPunctuation(text)) {
      return true;
    }

    // Or if there is a prominent singing pause inside the line.
    if (words.length >= 4) {
      for (var i = 0; i + 1 < words.length; i++) {
        final gap = words[i + 1].start - words[i].end;
        if (gap >= options.strongPauseGap) {
          return true;
        }
      }
    }

    return false;
  }

  /// Aligns [line.words] sequentially onto [line.text] and validates that
  /// timestamps are monotonic and well-formed. Returns null if timestamps are
  /// anomalous/out-of-order or cannot be mapped reliably.
  List<_WordSpan>? _alignAndValidateWords(LyricLine line) {
    final words = line.words;
    final text = line.text;
    if (words.isEmpty) return null;

    // Validate timestamp sanity: no negative timestamps, no inverted words,
    // no major backward jumps (allow tiny <= 40ms aligner jitter by clamping
    // only if monotonic start holds; reject genuine out-of-order timestamps).
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      if (w.start < Duration.zero || w.end < w.start) {
        return null;
      }
      if (i > 0) {
        final prev = words[i - 1];
        // Out-of-order start time is anomalous.
        if (w.start < prev.start) {
          return null;
        }
        // Significant overlap (> 120ms) indicates corrupted word timestamps.
        if (prev.end - w.start > const Duration(milliseconds: 120)) {
          return null;
        }
      }
    }

    // Words should roughly live within the line's time envelope (with small
    // tolerance for ASR rounding).
    const tolerance = Duration(milliseconds: 250);
    if (words.first.start + tolerance < line.startTime ||
        words.last.end > line.endTime + tolerance) {
      return null;
    }

    // Map each word sequentially into line.text.
    final spans = <_WordSpan>[];
    var cursor = 0;
    for (final word in words) {
      final token = word.text.trim();
      if (token.isEmpty) return null;
      var found = text.indexOf(token, cursor);
      if (found < 0) {
        // Case-insensitive fallback for capitalization differences.
        found = text.toLowerCase().indexOf(token.toLowerCase(), cursor);
      }
      if (found < 0) return null;
      final end = found + token.length;
      spans.add(_WordSpan(word: word, textStart: found, textEnd: end));
      cursor = end;
    }
    return spans;
  }

  ({List<LyricLine> lines, List<String> reasons}) _splitByWordSpans(
    LyricLine originalLine,
    List<_WordSpan> spans,
    _ScriptProfile profile,
  ) {
    final repeatedStarts = _detectRepeatedPhraseStarts(spans);
    final reasons = <String>{};

    // Recursively partition [0 .. spans.length - 1] by picking the highest-
    // scoring valid boundary whenever a segment still warrants splitting.
    List<(int startIdx, int endIdx)> partition(int startIdx, int endIdx) {
      final segSpans = spans.sublist(startIdx, endIdx + 1);
      final segText = _sliceText(
        originalLine.text,
        spans,
        startIdx,
        endIdx,
      ).trim();
      final segStart = startIdx == 0
          ? originalLine.startTime
          : _clampDuration(
              spans[startIdx].word.start,
              originalLine.startTime,
              originalLine.endTime,
            );
      final segEnd = endIdx == spans.length - 1
          ? originalLine.endTime
          : _clampDuration(
              spans[endIdx].word.end,
              originalLine.startTime,
              originalLine.endTime,
            );
      final segDuration = segEnd - segStart;

      final hasInternalRepetition = repeatedStarts.any(
        (idx) => idx > startIdx && idx <= endIdx,
      );
      if (!hasInternalRepetition &&
          !_isCandidateLine(segText, segDuration, [
            for (final s in segSpans) s.word,
          ], profile)) {
        return [(startIdx, endIdx)];
      }

      final candidate = _findBestBoundary(
        originalLine: originalLine,
        spans: spans,
        startIdx: startIdx,
        endIdx: endIdx,
        segStart: segStart,
        segEnd: segEnd,
        profile: profile,
        repeatedStarts: repeatedStarts,
      );

      if (candidate == null) {
        return [(startIdx, endIdx)];
      }

      reasons.addAll(candidate.reasons);
      return [
        ...partition(startIdx, candidate.wordIndex),
        ...partition(candidate.wordIndex + 1, endIdx),
      ];
    }

    final ranges = partition(0, spans.length - 1);
    if (ranges.length <= 1) {
      return (lines: [originalLine], reasons: const []);
    }

    // Materialize LyricLines with strictly monotonic, non-overlapping times.
    final built = <LyricLine>[];
    for (var i = 0; i < ranges.length; i++) {
      final (sIdx, eIdx) = ranges[i];
      final subText = _sliceText(originalLine.text, spans, sIdx, eIdx).trim();
      final subWords = [for (var k = sIdx; k <= eIdx; k++) spans[k].word];

      var start = i == 0
          ? originalLine.startTime
          : _clampDuration(
              subWords.first.start,
              originalLine.startTime,
              originalLine.endTime,
            );
      var end = i == ranges.length - 1
          ? originalLine.endTime
          : _clampDuration(
              subWords.last.end,
              originalLine.startTime,
              originalLine.endTime,
            );

      // Enforce strict non-overlap with previous segment.
      if (built.isNotEmpty && start < built.last.endTime) {
        start = built.last.endTime;
      }
      // Ensure end >= start + 1ms; integrity check will verify min duration.
      if (end <= start) {
        return (lines: [originalLine], reasons: const []);
      }

      built.add(
        LyricLine(
          text: subText,
          startTime: start,
          endTime: end,
          isChorus: originalLine.isChorus,
          confidence: originalLine.confidence,
          confidenceSource: originalLine.confidenceSource,
          id: i == 0 ? originalLine.id : null,
          words: List.unmodifiable(subWords),
        ),
      );
    }

    return (lines: built, reasons: reasons.toList()..sort());
  }

  _BoundaryCandidate? _findBestBoundary({
    required LyricLine originalLine,
    required List<_WordSpan> spans,
    required int startIdx,
    required int endIdx,
    required Duration segStart,
    required Duration segEnd,
    required _ScriptProfile profile,
    required Set<int> repeatedStarts,
  }) {
    final fullText = originalLine.text;
    final segText = _sliceText(fullText, spans, startIdx, endIdx).trim();
    final totalUnits = _effectiveUnitCount(segText, profile);
    final segDuration = segEnd - segStart;
    final comfortUnits = _comfortableLineUnits(profile);
    final isVeryLong =
        totalUnits >= comfortUnits * 1.6 ||
        segDuration >= const Duration(seconds: 10);

    _BoundaryCandidate? best;

    for (var i = startIdx; i < endIdx; i++) {
      final leftWord = spans[i].word;
      final rightWord = spans[i + 1].word;

      // Raw inter-word gap (clamp tiny negative jitter to 0).
      final gapMs = math.max(
        0,
        rightWord.start.inMilliseconds - leftWord.end.inMilliseconds,
      );

      // Compute exact text split offset (include trailing punctuation on left).
      final splitOffset = _boundaryTextOffset(fullText, spans[i], spans[i + 1]);
      final leftText = fullText
          .substring(startIdx == 0 ? 0 : spans[startIdx].textStart, splitOffset)
          .trim();
      final rightText = fullText
          .substring(
            splitOffset,
            endIdx == spans.length - 1
                ? fullText.length
                : spans[endIdx].textEnd,
          )
          .trim();

      if (leftText.isEmpty || rightText.isEmpty) continue;

      // Check segment duration floors.
      final leftEnd = _clampDuration(
        leftWord.end,
        originalLine.startTime,
        originalLine.endTime,
      );
      final rightStart = _clampDuration(
        rightWord.start,
        originalLine.startTime,
        originalLine.endTime,
      );
      if (leftEnd > rightStart) continue;
      final leftDuration = leftEnd - segStart;
      final rightDuration = segEnd - rightStart;
      if (leftDuration < options.minSegmentDuration ||
          rightDuration < options.minSegmentDuration) {
        continue;
      }

      // Check minimum textual size per side so we never create orphan stubs.
      final leftUnits = _effectiveUnitCount(leftText, profile);
      final rightUnits = _effectiveUnitCount(rightText, profile);
      final minSideUnits = switch (profile) {
        _ScriptProfile.cjk => 3,
        _ScriptProfile.japanese => 4,
        _ScriptProfile.mixed => 3,
        _ScriptProfile.latin => 2,
      };
      if (leftUnits < minSideUnits || rightUnits < minSideUnits) {
        continue;
      }

      // Score this boundary using multi-signal evidence.
      var score = 0.0;
      final reasons = <String>[];

      // 1. Inter-word pause / singing gap.
      if (gapMs >= options.strongPauseGap.inMilliseconds) {
        score += 1.15 + math.min(0.6, (gapMs - 520) / 1500.0);
        reasons.add('strong_pause');
      } else if (gapMs >= options.moderatePauseGap.inMilliseconds) {
        score += 0.65;
        reasons.add('moderate_pause');
      } else if (gapMs >= options.microPauseGap.inMilliseconds) {
        score += 0.25;
        reasons.add('micro_pause');
      }

      // 2. Punctuation between spans[i] and spans[i + 1].
      final betweenText = fullText.substring(
        spans[i].textEnd,
        spans[i + 1].textStart,
      );
      final leftEnding = leftText.isNotEmpty
          ? leftText[leftText.length - 1]
          : '';
      final hasStrongPunct =
          _containsAny(betweenText, _strongEndPunctuation) ||
          _strongEndPunctuation.contains(leftEnding);
      final hasClausePunct =
          _containsAny(betweenText, _clausePunctuation) ||
          _clausePunctuation.contains(leftEnding);

      if (hasStrongPunct) {
        score += 1.05;
        reasons.add('sentence_punctuation');
      } else if (hasClausePunct) {
        score += 0.55;
        reasons.add('clause_punctuation');
      }

      // 3. Repeated chorus / refrain boundary (e.g. "Let it roll... | Let it roll...").
      if (repeatedStarts.contains(i + 1)) {
        final hasSupportingBoundaryCue =
            gapMs >= options.microPauseGap.inMilliseconds ||
            hasStrongPunct ||
            hasClausePunct ||
            RegExp(r'[A-Z]').hasMatch(rightText[0]);
        score += hasSupportingBoundaryCue ? 0.95 : 0.40;
        reasons.add('repeated_phrase');
      }

      // 4. Linguistic / script cues (only helpful as secondary tie-breakers).
      final nextTokenLower = rightWord.text.trim().toLowerCase().replaceAll(
        RegExp(r"[^a-z']"),
        '',
      );
      if (profile == _ScriptProfile.latin || profile == _ScriptProfile.mixed) {
        // Capitalized start after a pause or clause often marks a new lyric line.
        final rightFirstChar = rightText[0];
        final isUpperStart =
            RegExp(r'[A-Z]').hasMatch(rightFirstChar) && nextTokenLower != 'i';
        if (isUpperStart &&
            (gapMs >= 100 || hasClausePunct || hasStrongPunct)) {
          score += 0.25;
          reasons.add('capitalized_clause');
        }
        if (_englishClauseStarters.contains(nextTokenLower) &&
            (gapMs >= 150 || hasClausePunct || isVeryLong)) {
          score += 0.20;
          reasons.add('clause_starter');
        }
      }

      // 5. Continuous singing protection: if there is NO pause (< 120ms), NO
      // punctuation, and NO repeated phrase, do NOT split normal continuous
      // singing or fast rap unless the line is truly extreme AND has a clear
      // linguistic cue.
      final hasNaturalCue =
          gapMs >= options.microPauseGap.inMilliseconds ||
          hasStrongPunct ||
          hasClausePunct ||
          repeatedStarts.contains(i + 1);
      if (!hasNaturalCue) {
        // Continuous singing with zero acoustic or syntactic cue: skip!
        continue;
      }

      // 6. Length-pressure bonus when line is clearly over-long.
      if (isVeryLong) {
        score += 0.20;
      }

      // 7. Balance adjustment: gently prefer splits that avoid extreme
      // lopsidedness when other signals are equal (never overriding strong cues).
      final ratio = leftUnits / math.max(1, totalUnits);
      final balanceBonus = (1.0 - (ratio - 0.5).abs() * 2.0) * 0.15;
      score += balanceBonus;

      if (score >= options.splitScoreThreshold) {
        if (best == null || score > best.score) {
          best = _BoundaryCandidate(
            wordIndex: i,
            splitOffset: splitOffset,
            score: score,
            reasons: reasons,
          );
        }
      }
    }

    return best;
  }

  /// Finds word indices where a repeated n-gram phrase (2–4 words) begins a
  /// new repetition inside the same line (e.g. chorus loops).
  Set<int> _detectRepeatedPhraseStarts(List<_WordSpan> spans) {
    final normalized = [
      for (final s in spans)
        s.word.text.toLowerCase().replaceAll(
          RegExp(r"[^\p{L}\p{N}']", unicode: true),
          '',
        ),
    ];
    final starts = <int>{};
    for (final n in const [4, 3, 2]) {
      if (normalized.length < n * 2) continue;
      final seen = <String, int>{};
      for (var i = 0; i + n <= normalized.length; i++) {
        final slice = normalized.sublist(i, i + n);
        if (slice.any((t) => t.isEmpty)) continue;
        final key = slice.join(' ');
        final prev = seen[key];
        if (prev != null && i - prev >= n && i > 0) {
          final gapMs =
              spans[i].word.start.inMilliseconds -
              spans[i - 1].word.end.inMilliseconds;
          final tokenText = spans[i].word.text.trim();
          final looksLikePhraseStart =
              gapMs >= options.microPauseGap.inMilliseconds ||
              (tokenText.isNotEmpty &&
                  RegExp(r'[A-Z]').hasMatch(tokenText[0])) ||
              normalized[i] == normalized.first;
          // Only mark the leading start of a repeated phrase, never interior
          // suffixes of an already-matched longer repetition.
          final coveredByEarlierStart = starts.any((s) => s < i && i - s <= 3);
          if (looksLikePhraseStart && !coveredByEarlierStart) {
            starts.add(i);
          }
        } else {
          seen.putIfAbsent(key, () => i);
        }
      }
    }
    return starts;
  }

  /// Conservative compatibility fallback for legacy cached lines that lack
  /// word-level timestamps. Splits ONLY on explicit sentence/clause punctuation
  /// when the line is clearly multi-clause, interpolating timestamps
  /// proportionally by character weight.
  ({List<LyricLine> lines, List<String> reasons}) _splitLegacyWithoutWords(
    LyricLine line,
    _ScriptProfile profile,
  ) {
    final text = line.text.trim();
    final comfortUnits = _comfortableLineUnits(profile);
    final totalUnits = _effectiveUnitCount(text, profile);
    final duration = line.endTime - line.startTime;

    // Require strong evidence before splitting without word timestamps.
    if (totalUnits < comfortUnits && duration < const Duration(seconds: 8)) {
      return (lines: [line], reasons: const []);
    }

    // Split on sentence-ending punctuation first; if none, try clause
    // punctuation only when the line is very long.
    var parts = _splitTextByPunctuation(text, _strongEndPunctuation);
    var reason = 'legacy_sentence_punctuation';
    if (parts.length < 2 &&
        (totalUnits >= comfortUnits * 1.4 ||
            duration >= const Duration(seconds: 10))) {
      parts = _splitTextByPunctuation(text, _clausePunctuation);
      reason = 'legacy_clause_punctuation';
    }

    if (parts.length < 2) {
      return (lines: [line], reasons: const []);
    }

    // Merge tiny stub fragments back into neighbors.
    final minUnits = switch (profile) {
      _ScriptProfile.cjk => 3,
      _ScriptProfile.japanese => 4,
      _ScriptProfile.mixed => 3,
      _ScriptProfile.latin => 2,
    };
    final merged = <String>[];
    for (final part in parts) {
      if (merged.isNotEmpty && _effectiveUnitCount(part, profile) < minUnits) {
        merged[merged.length - 1] = '${merged.last} $part'.trim();
      } else {
        merged.add(part);
      }
    }
    if (merged.length < 2) {
      return (lines: [line], reasons: const []);
    }

    // Allocate durations proportionally by non-whitespace character length.
    final weights = [
      for (final m in merged)
        math.max(1, m.replaceAll(RegExp(r'\s+'), '').length),
    ];
    final totalWeight = weights.fold<int>(0, (a, b) => a + b);
    final totalMs = duration.inMilliseconds;

    final built = <LyricLine>[];
    var currentMs = line.startTime.inMilliseconds;
    for (var i = 0; i < merged.length; i++) {
      final isLast = i == merged.length - 1;
      final segEndMs = isLast
          ? line.endTime.inMilliseconds
          : currentMs + ((totalMs * weights[i]) / totalWeight).round();
      if (segEndMs - currentMs < options.minSegmentDuration.inMilliseconds) {
        return (lines: [line], reasons: const []);
      }
      built.add(
        LyricLine(
          text: merged[i],
          startTime: Duration(milliseconds: currentMs),
          endTime: Duration(milliseconds: segEndMs),
          isChorus: line.isChorus,
          confidence: line.confidence,
          confidenceSource: line.confidenceSource,
          id: i == 0 ? line.id : null,
          words: const [],
        ),
      );
      currentMs = segEndMs;
    }

    return (lines: built, reasons: [reason]);
  }

  /// Verifies strict post-split invariants:
  /// - non-empty text
  /// - monotonic non-overlapping timestamps within [original.startTime, original.endTime]
  /// - exact word count & sequence preservation (when word-based)
  /// - exact non-whitespace character preservation (no dropped/duplicated text)
  bool _verifyIntegrity(
    LyricLine original,
    List<LyricLine> result, {
    required bool requireWordMatch,
  }) {
    if (result.length < 2) return false;

    for (var i = 0; i < result.length; i++) {
      final seg = result[i];
      if (seg.text.trim().isEmpty) return false;
      if (seg.endTime <= seg.startTime) return false;
      if (seg.endTime - seg.startTime < options.minSegmentDuration) {
        return false;
      }
      if (seg.startTime < original.startTime ||
          seg.endTime > original.endTime) {
        return false;
      }
      if (i > 0 && seg.startTime < result[i - 1].endTime) {
        return false;
      }
    }

    if (requireWordMatch) {
      final flattenedWords = [for (final seg in result) ...seg.words];
      if (flattenedWords.length != original.words.length) return false;
      for (var i = 0; i < flattenedWords.length; i++) {
        if (flattenedWords[i].text != original.words[i].text ||
            flattenedWords[i].start != original.words[i].start ||
            flattenedWords[i].end != original.words[i].end) {
          return false;
        }
      }
    }

    // Verify no dropped or duplicated non-whitespace text.
    final origCompact = original.text.replaceAll(RegExp(r'\s+'), '');
    final joinedCompact = result
        .map((l) => l.text)
        .join('')
        .replaceAll(RegExp(r'\s+'), '');
    if (origCompact != joinedCompact) return false;

    return true;
  }

  int _boundaryTextOffset(String fullText, _WordSpan left, _WordSpan right) {
    var offset = left.textEnd;
    final limit = right.textStart;
    while (offset < limit) {
      final ch = fullText[offset];
      if (_strongEndPunctuation.contains(ch) ||
          _clausePunctuation.contains(ch) ||
          _trailingBoundaryChars.contains(ch)) {
        offset++;
      } else {
        break;
      }
    }
    return offset;
  }

  String _sliceText(
    String fullText,
    List<_WordSpan> spans,
    int startIdx,
    int endIdx,
  ) {
    final textStart = startIdx == 0
        ? 0
        : _boundaryTextOffset(fullText, spans[startIdx - 1], spans[startIdx]);
    final textEnd = endIdx == spans.length - 1
        ? fullText.length
        : _boundaryTextOffset(fullText, spans[endIdx], spans[endIdx + 1]);
    return fullText.substring(textStart, textEnd);
  }

  List<String> _splitTextByPunctuation(String text, String delimiters) {
    final result = <String>[];
    var start = 0;
    for (var i = 0; i < text.length; i++) {
      if (delimiters.contains(text[i])) {
        var end = i + 1;
        while (end < text.length &&
            _trailingBoundaryChars.contains(text[end])) {
          end++;
        }
        final piece = text.substring(start, end).trim();
        if (piece.isNotEmpty) result.add(piece);
        start = end;
        i = end - 1;
      }
    }
    if (start < text.length) {
      final tail = text.substring(start).trim();
      if (tail.isNotEmpty) result.add(tail);
    }
    return result;
  }

  bool _hasInternalStrongPunctuation(String text) {
    for (var i = 0; i < text.length - 1; i++) {
      if (_strongEndPunctuation.contains(text[i])) {
        final tail = text.substring(i + 1).trim();
        if (tail.length >= 3) return true;
      }
    }
    return false;
  }

  bool _containsAny(String text, String chars) {
    for (var i = 0; i < text.length; i++) {
      if (chars.contains(text[i])) return true;
    }
    return false;
  }

  Duration _clampDuration(Duration value, Duration min, Duration max) {
    if (value < min) return min;
    if (value > max) return max;
    return value;
  }

  _ScriptProfile _detectScriptProfile(String text) {
    var cjk = 0;
    var kana = 0;
    var latin = 0;
    for (final rune in text.runes) {
      if ((rune >= 0x3040 && rune <= 0x309F) ||
          (rune >= 0x30A0 && rune <= 0x30FF)) {
        kana++;
      } else if (rune >= 0x4E00 && rune <= 0x9FFF) {
        cjk++;
      } else if ((rune >= 0x41 && rune <= 0x5A) ||
          (rune >= 0x61 && rune <= 0x7A)) {
        latin++;
      }
    }
    if (kana >= 3) return _ScriptProfile.japanese;
    if (cjk >= 3 && latin >= 3) return _ScriptProfile.mixed;
    if (cjk >= 3) return _ScriptProfile.cjk;
    return _ScriptProfile.latin;
  }

  /// Counts language-appropriate lyric units: CJK/kana characters count as 1
  /// unit each; Latin words count as 1 unit each.
  int _effectiveUnitCount(String text, _ScriptProfile profile) {
    switch (profile) {
      case _ScriptProfile.cjk:
      case _ScriptProfile.japanese:
        return text
            .replaceAll(RegExp(r'[\s\p{P}]', unicode: true), '')
            .runes
            .length;
      case _ScriptProfile.latin:
        return text
            .trim()
            .split(RegExp(r'\s+'))
            .where((t) => t.isNotEmpty)
            .length;
      case _ScriptProfile.mixed:
        var units = 0;
        var inLatinWord = false;
        for (final rune in text.runes) {
          final isCjkOrKana =
              (rune >= 0x4E00 && rune <= 0x9FFF) ||
              (rune >= 0x3040 && rune <= 0x30FF);
          final isLatin =
              (rune >= 0x41 && rune <= 0x5A) ||
              (rune >= 0x61 && rune <= 0x7A) ||
              (rune >= 0x30 && rune <= 0x39);
          if (isCjkOrKana) {
            units++;
            inLatinWord = false;
          } else if (isLatin) {
            if (!inLatinWord) {
              units++;
              inLatinWord = true;
            }
          } else {
            inLatinWord = false;
          }
        }
        return units;
    }
  }

  int _comfortableLineUnits(_ScriptProfile profile) => switch (profile) {
    _ScriptProfile.cjk => 16,
    _ScriptProfile.japanese => 18,
    _ScriptProfile.mixed => 14,
    _ScriptProfile.latin => 11,
  };
}
