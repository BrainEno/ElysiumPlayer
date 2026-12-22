import '../../../project/domain/models/lyric_document.dart';
import '../../domain/models/aligner_word_timing_repair.dart';
import '../../domain/models/asr_confidence.dart';

/// Everything the timestamp contract rejected or flagged, counted instead
/// of silently dropped or altered. The recognition metadata publishes these
/// numbers so a schema drift (wrong key, wrong unit, negative times) stays
/// visible instead of
/// turning into plausible-looking lyric rows.
class QwenTimestampDiagnostics {
  const QwenTimestampDiagnostics({
    this.notAnObject = 0,
    this.blankText = 0,
    this.missingTime = 0,
    this.negativeTime = 0,
    this.emptySpan = 0,
    this.invertedWordSpans = 0,
    this.zeroLengthWords = 0,
    this.startsBeyondAudio = 0,
    this.endsBeyondAudio = 0,
    this.unitMismatch = 0,
    this.nestedWordsMissingTime = 0,
    this.nestedWordsNegativeTime = 0,
    this.nestedWordsInvertedSpans = 0,
    this.nestedWordsZeroLength = 0,
    this.nestedWordsUnitSuspect = 0,
    this.nestedWordsStartsBeyondAudio = 0,
    this.nestedWordsEndsBeyondAudio = 0,
    this.nestedWordsRepaired = 0,
    this.nestedWordsNotAnObject = 0,
    this.nestedWordsBlankText = 0,
    this.aliasTimeMismatch = 0,
  });

  /// Timestamp items that were not JSON objects.
  final int notAnObject;

  /// Items without usable text.
  final int blankText;

  /// Items whose start/end were missing or not numeric.
  final int missingTime;

  /// Items with a negative start or end.
  final int negativeTime;

  /// Segment rows with end at or before start.
  final int emptySpan;

  /// Words whose end preceded their start; normalised to zero length and
  /// left to [AlignerWordTimingRepair] to place.
  final int invertedWordSpans;

  /// Words that arrived with no length (kept and repaired downstream).
  final int zeroLengthWords;

  /// Items that started after the audio ended (audio duration known).
  /// Kept in the rows and counted here; never dropped silently.
  final int startsBeyondAudio;

  /// Items whose end ran past the audio (audio duration known). Kept
  /// unchanged and counted here; never clamped silently.
  final int endsBeyondAudio;

  /// Items rejected because the whole batch looked like another time unit
  /// (see [QwenTimestampParser] for the detection rule).
  final int unitMismatch;

  /// Nested word timings (`words`/`tokens` inside a segment) whose start or
  /// end was missing or not numeric. Skipped from the word spans, counted
  /// here so the skip stays visible.
  final int nestedWordsMissingTime;

  /// Nested words with a negative start or end. Skipped and counted.
  final int nestedWordsNegativeTime;

  /// Nested words whose end preceded their start; normalised to zero length
  /// and repaired downstream. The original anomaly stays in this counter.
  final int nestedWordsInvertedSpans;

  /// Nested words that arrived with (or were normalised to) no length and
  /// were kept for [AlignerWordTimingRepair].
  final int nestedWordsZeroLength;

  /// Nested words skipped because their span looked like another time unit
  /// (an end beyond ten times the audio length while the parent segment is
  /// inside the audio). Reinterpreting them would fabricate times.
  final int nestedWordsUnitSuspect;

  /// Nested words starting after the audio ended (audio duration known).
  /// Kept unchanged and counted (the D-083 flag-only rule).
  final int nestedWordsStartsBeyondAudio;

  /// Nested words whose end ran past the audio (audio duration known).
  /// Kept unchanged and counted.
  final int nestedWordsEndsBeyondAudio;

  /// Nested words whose anomalous span (inverted or zero length) came back
  /// from the repair with a positive length. Repaired results are counted
  /// here; the original anomalies stay in their own counters above.
  final int nestedWordsRepaired;

  /// Nested entries that were not JSON objects. Skipped and counted.
  final int nestedWordsNotAnObject;

  /// Nested entries without usable text. Skipped and counted.
  final int nestedWordsBlankText;

  /// Items whose alias fields for the same role (e.g. `end` vs `finish`)
  /// disagreed numerically. The selected alias wins and only the selected
  /// value feeds the unit checks; the disagreement is recorded here instead
  /// of being treated as a unit mismatch.
  final int aliasTimeMismatch;

  Map<String, Object?> toJson() => {
    'notAnObject': notAnObject,
    'blankText': blankText,
    'missingTime': missingTime,
    'negativeTime': negativeTime,
    'emptySpan': emptySpan,
    'invertedWordSpans': invertedWordSpans,
    'zeroLengthWords': zeroLengthWords,
    'startsBeyondAudio': startsBeyondAudio,
    'endsBeyondAudio': endsBeyondAudio,
    'unitMismatch': unitMismatch,
    'nestedWordsMissingTime': nestedWordsMissingTime,
    'nestedWordsNegativeTime': nestedWordsNegativeTime,
    'nestedWordsInvertedSpans': nestedWordsInvertedSpans,
    'nestedWordsZeroLength': nestedWordsZeroLength,
    'nestedWordsUnitSuspect': nestedWordsUnitSuspect,
    'nestedWordsStartsBeyondAudio': nestedWordsStartsBeyondAudio,
    'nestedWordsEndsBeyondAudio': nestedWordsEndsBeyondAudio,
    'nestedWordsRepaired': nestedWordsRepaired,
    'nestedWordsNotAnObject': nestedWordsNotAnObject,
    'nestedWordsBlankText': nestedWordsBlankText,
    'aliasTimeMismatch': aliasTimeMismatch,
  };

  @override
  String toString() => 'QwenTimestampDiagnostics(${toJson()})';
}

/// The result of one parse: lyric rows plus the contract diagnostics.
class QwenTimestampParseResult {
  const QwenTimestampParseResult({
    required this.segmentLines,
    required this.wordLines,
    required this.diagnostics,
    required this.unitSuspect,
    required this.inputSegmentItems,
    required this.inputWordItems,
  });

  /// Rows built from segment-level timestamp items.
  final List<LyricLine> segmentLines;

  /// Rows grouped from word-level timestamp items.
  final List<LyricLine> wordLines;

  final QwenTimestampDiagnostics diagnostics;

  /// True when the batch looked like milliseconds read as seconds; no rows
  /// are produced from such a batch, so the caller falls back to plain text
  /// instead of publishing timestamps 1000x too long.
  final bool unitSuspect;

  final int inputSegmentItems;
  final int inputWordItems;

  /// Rows for the caller to use: segments win when present, exactly as the
  /// native runtime documents its response.
  List<LyricLine> get preferredLines =>
      segmentLines.isNotEmpty ? segmentLines : wordLines;

  Map<String, Object?> toJson() => {
    'unitSuspect': unitSuspect,
    'inputSegmentItems': inputSegmentItems,
    'inputWordItems': inputWordItems,
    'segmentRows': segmentLines.length,
    'wordRows': wordLines.length,
    'diagnostics': diagnostics.toJson(),
  };
}

/// The explicit timestamp contract of the Qwen3-ASR native runtime and of
/// its ForcedAligner, in one place.
///
/// Contract (pinned by `qwen_timestamp_parser_test.dart`):
///
/// * Time values are in **seconds** (fractional allowed; numeric strings are
///   accepted). Milliseconds are not a supported unit. When the audio length
///   is known and a batch carries the milliseconds-as-seconds signature
///   (any `end` beyond ten times the audio length), the whole batch is
///   rejected with [QwenTimestampDiagnostics.unitMismatch] — reinterpreting the
///   numbers would silently fabricate times.
/// * Accepted item shapes are the documented aliases of both producers:
///   text `text`/`word`, start `start`/`start_time`/`begin`, end
///   `end`/`end_time`/`finish`, confidence `confidence`/`score`/
///   `probability`/`p` (values <= 1 are read as fractions).
/// * Segment sources, in priority order: `segments`, `timestamps.segment`,
///   `timestamps.segments`. Word sources: `words`, `time_stamps`,
///   `timestamps.word`, `timestamps.words`, `timestamps.items`, or a bare
///   `timestamps` list. The first source that yields usable items wins.
/// * Negative times are rejected. Segment rows need `end > start`. Words
///   with `end <= start` are kept at zero length for
///   [AlignerWordTimingRepair]; words with `end < start` are normalised to
///   zero length first and counted as inverted.
/// * When the audio length is known, items starting after it (with one
///   second of tolerance) and word ends beyond it are kept unchanged and
///   counted: a batch that runs past the audio is a duration or timeline
///   mismatch to surface, not something to silently drop or clamp (the
///   D-083 flag-only rule).
/// * Every rejection is counted in [QwenTimestampDiagnostics]; nothing is
///   silently dropped and no missing value is defaulted.
///
/// The ForcedAligner's `/v1/align` response is parsed by
/// `ForcedAlignmentHttpClient`, not here. The two schemas must not be
/// merged: this parser is for recognition timestamps; the aligner returns
/// `AlignedWord` spans for text it was given.
class QwenTimestampParser {
  const QwenTimestampParser({this.repair = const AlignerWordTimingRepair()});

  final AlignerWordTimingRepair repair;

  QwenTimestampParseResult parse(
    Map<String, dynamic> response, {
    Duration? audioDuration,
  }) {
    final segmentCandidates = <dynamic>[
      response['segments'],
      if (response['timestamps'] is Map)
        (response['timestamps'] as Map)['segment'],
      if (response['timestamps'] is Map)
        (response['timestamps'] as Map)['segments'],
    ];
    final wordCandidates = <dynamic>[
      response['words'],
      response['time_stamps'],
      if (response['timestamps'] is Map)
        (response['timestamps'] as Map)['word'],
      if (response['timestamps'] is Map)
        (response['timestamps'] as Map)['words'],
      if (response['timestamps'] is Map)
        (response['timestamps'] as Map)['items'],
      if (response['timestamps'] is List) response['timestamps'],
    ];

    var notAnObject = 0;
    var blankText = 0;
    var missingTime = 0;
    var negativeTime = 0;
    var emptySpan = 0;
    var invertedWordSpans = 0;
    var zeroLengthWords = 0;
    var startsBeyondAudio = 0;
    var endsBeyondAudio = 0;
    var aliasTimeMismatch = 0;
    final nested = _NestedWordCounters();

    _Item? readItem(dynamic raw, {required bool segment}) {
      if (raw is! Map) {
        notAnObject++;
        return null;
      }
      final item = Map<String, dynamic>.from(raw);
      // Disagreeing aliases are a structure problem to record, not a unit
      // mismatch: only the selected value (below) feeds the unit checks.
      aliasTimeMismatch += _aliasDisagreement(item);
      final text = (item['text'] ?? item['word'])?.toString().trim();
      if (text == null || text.isEmpty) {
        blankText++;
        return null;
      }
      final start = _readSeconds(
        item['start'] ?? item['start_time'] ?? item['begin'],
      );
      final end = _readSeconds(
        item['end'] ?? item['end_time'] ?? item['finish'],
      );
      if (start == null || end == null) {
        missingTime++;
        return null;
      }
      if (start < 0 || end < 0) {
        negativeTime++;
        return null;
      }
      if (audioDuration != null && audioDuration > Duration.zero) {
        final durationSeconds = audioDuration.inMilliseconds / 1000;
        // Items beyond the audio are kept and counted, never dropped or
        // clamped: a batch that runs past the audio is a duration or
        // timeline mismatch to surface in diagnostics (the D-083 flag-only
        // rule), and the aligner-repair contract keeps such items.
        if (start > durationSeconds + 1) startsBeyondAudio++;
        if (end > durationSeconds) endsBeyondAudio++;
      }
      final startMs = (start * 1000).round();
      var endMs = (end * 1000).round();
      if (segment && endMs <= startMs) {
        emptySpan++;
        return null;
      }
      if (!segment && endMs < startMs) {
        // Inverted word span: normalise to zero length; the repair spreads
        // it instead of losing the word.
        invertedWordSpans++;
        endMs = startMs;
      }
      if (!segment && endMs == startMs) {
        zeroLengthWords++;
      }
      return _Item(
        text: text,
        start: Duration(milliseconds: startMs),
        end: Duration(milliseconds: endMs),
        confidence: _readConfidence(item),
        source: item,
      );
    }

    // First usable source wins per level, matching the native runtime's
    // documented alternatives.
    List<_Item> readLevel(List<dynamic> candidates, {required bool segment}) {
      for (final candidate in candidates) {
        if (candidate is! List || candidate.isEmpty) continue;
        final items = <_Item>[];
        for (final raw in candidate) {
          final item = readItem(raw, segment: segment);
          if (item != null) items.add(item);
        }
        if (items.isNotEmpty) return items;
      }
      return const [];
    }

    // Milliseconds-as-seconds signature: one batch, one unit. If any raw
    // item's SELECTED end lands beyond ten times the audio length the whole
    // batch is rejected loudly instead of reinterpreted. Only the selected
    // alias feeds this check — the same selection `readItem` makes — so a
    // stray unselected alias (e.g. `finish` in ms while `end` is seconds)
    // can never trigger the unit alarm by itself; disagreements are counted
    // as [aliasTimeMismatch] instead (pinned by the parser regression tests).
    var unitSuspect = false;
    var aliasMismatches = 0;
    if (audioDuration != null && audioDuration > Duration.zero) {
      final limitSeconds = audioDuration.inMilliseconds / 1000 * 10;
      for (final candidates in [segmentCandidates, wordCandidates]) {
        for (final candidate in candidates) {
          if (candidate is! List) continue;
          for (final raw in candidate) {
            if (raw is! Map) continue;
            final item = Map<String, dynamic>.from(raw);
            aliasMismatches += _aliasDisagreement(item);
            final end = _readSeconds(
              item['end'] ?? item['end_time'] ?? item['finish'],
            );
            if (end != null && end > limitSeconds) {
              unitSuspect = true;
            }
          }
        }
      }
    }

    if (unitSuspect) {
      var rejectedItems = 0;
      for (final candidates in [segmentCandidates, wordCandidates]) {
        for (final candidate in candidates) {
          if (candidate is List) rejectedItems += candidate.length;
        }
      }
      return QwenTimestampParseResult(
        segmentLines: const [],
        wordLines: const [],
        diagnostics: QwenTimestampDiagnostics(
          unitMismatch: rejectedItems,
          aliasTimeMismatch: aliasMismatches,
        ),
        unitSuspect: true,
        inputSegmentItems: 0,
        inputWordItems: 0,
      );
    }

    final segments = readLevel(segmentCandidates, segment: true);
    final words = readLevel(wordCandidates, segment: false);

    final segmentLines = [
      for (final item in segments)
        _segmentLine(item, nested: nested, audioDuration: audioDuration),
    ];
    final wordLines = _groupWords(words);

    return QwenTimestampParseResult(
      segmentLines: segmentLines,
      wordLines: wordLines,
      diagnostics: QwenTimestampDiagnostics(
        notAnObject: notAnObject,
        blankText: blankText,
        missingTime: missingTime,
        negativeTime: negativeTime,
        emptySpan: emptySpan,
        invertedWordSpans: invertedWordSpans,
        zeroLengthWords: zeroLengthWords,
        startsBeyondAudio: startsBeyondAudio,
        endsBeyondAudio: endsBeyondAudio,
        nestedWordsMissingTime: nested.missingTime,
        nestedWordsNegativeTime: nested.negativeTime,
        nestedWordsInvertedSpans: nested.invertedSpans,
        nestedWordsZeroLength: nested.zeroLength,
        nestedWordsUnitSuspect: nested.unitSuspect,
        nestedWordsStartsBeyondAudio: nested.startsBeyondAudio,
        nestedWordsEndsBeyondAudio: nested.endsBeyondAudio,
        nestedWordsRepaired: nested.repaired,
        nestedWordsNotAnObject: nested.notAnObject,
        nestedWordsBlankText: nested.blankText,
        aliasTimeMismatch: aliasTimeMismatch,
      ),
      unitSuspect: false,
      inputSegmentItems: segments.length,
      inputWordItems: words.length,
    );
  }

  LyricLine _segmentLine(
    _Item item, {
    required _NestedWordCounters nested,
    required Duration? audioDuration,
  }) {
    // The native response usually has no calibrated lexical confidence; see
    // [scoreAsrLine] for how a missing score stays visibly missing.
    final score = scoreAsrLine(
      text: item.text,
      start: item.start,
      end: item.end,
      explicitConfidence: item.confidence,
    );
    return LyricLine(
      text: item.text,
      startTime: item.start,
      endTime: item.end,
      confidence: score.value,
      confidenceSource: score.source,
      words: _nestedWords(
        item.source,
        parentEnd: item.end,
        audioDuration: audioDuration,
        counters: nested,
      ),
    );
  }

  /// Word timing nested in a segment (`words` / `tokens`), kept so karaoke
  /// export and splitting can use the aligner's real times.
  ///
  /// Every entry the contract skips or flags is counted in [counters]: the
  /// anomalies are evidence, not noise. A repaired span is recorded apart
  /// from the original anomaly that produced it.
  List<LyricWordTiming> _nestedWords(
    Map<String, dynamic> raw, {
    required Duration parentEnd,
    required Duration? audioDuration,
    required _NestedWordCounters counters,
  }) {
    final entries = raw['words'] ?? raw['tokens'];
    if (entries is! List) return const [];
    final items = <_Item>[];
    for (final entry in entries) {
      if (entry is! Map) {
        counters.notAnObject++;
        continue;
      }
      final item = Map<String, dynamic>.from(entry);
      final text = (item['text'] ?? item['word'])?.toString().trim();
      if (text == null || text.isEmpty) {
        counters.blankText++;
        continue;
      }
      final start = _readSeconds(
        item['start'] ?? item['start_time'] ?? item['begin'],
      );
      final end = _readSeconds(
        item['end'] ?? item['end_time'] ?? item['finish'],
      );
      if (start == null || end == null) {
        counters.missingTime++;
        continue;
      }
      if (start < 0 || end < 0) {
        counters.negativeTime++;
        continue;
      }
      if (audioDuration != null && audioDuration > Duration.zero) {
        final durationSeconds = audioDuration.inMilliseconds / 1000;
        final unitLimit = durationSeconds * 10;
        final parentSeconds = parentEnd.inMilliseconds / 1000;
        // Nested span in another time unit while the parent segment is
        // inside the audio: keep it out of the word spans and count it —
        // reinterpreting the numbers would fabricate times.
        if (end > unitLimit && parentSeconds <= unitLimit) {
          counters.unitSuspect++;
          continue;
        }
        // Beyond-audio spans stay unchanged and counted (D-083 flag-only).
        if (start > durationSeconds + 1) counters.startsBeyondAudio++;
        if (end > durationSeconds) counters.endsBeyondAudio++;
      }
      final startMs = (start * 1000).round();
      var endMs = (end * 1000).round();
      if (endMs < startMs) {
        counters.invertedSpans++;
        endMs = startMs;
      }
      if (endMs == startMs) {
        counters.zeroLength++;
      }
      items.add(
        _Item(
          text: text,
          start: Duration(milliseconds: startMs),
          end: Duration(milliseconds: endMs),
          confidence: _readConfidence(item),
          source: item,
        ),
      );
    }
    if (items.isEmpty) return const [];
    final repaired = repair.repair([
      for (final item in items)
        AlignedWord(text: item.text, start: item.start, end: item.end),
    ]).words;
    // Count repairs separately: the original anomaly stays in its counter
    // above, and the repaired span is recorded here.
    if (repaired.length == items.length) {
      for (var index = 0; index < items.length; index++) {
        final anomalous = items[index].end <= items[index].start;
        if (anomalous && repaired[index].end > repaired[index].start) {
          counters.repaired++;
        }
      }
    }
    if (repaired.length != items.length) {
      return List.unmodifiable([
        for (final item in items)
          LyricWordTiming(text: item.text, start: item.start, end: item.end),
      ]);
    }
    return List.unmodifiable([
      for (var index = 0; index < items.length; index++)
        LyricWordTiming(
          text: items[index].text,
          start: repaired[index].start,
          end: repaired[index].end,
        ),
    ]);
  }

  List<LyricLine> _groupWords(List<_Item> items) {
    if (items.isEmpty) return const [];
    // Word timing nested in segments is parsed by the service; here the
    // aligner's zero-length words are kept and spread out (see
    // [AlignerWordTimingRepair]).
    final repaired = repair.repair([
      for (final item in items)
        AlignedWord(text: item.text, start: item.start, end: item.end),
    ]).words;
    // The repair keeps every non-blank word in order, and parsing already
    // dropped blank ones, so the lists line up one to one.
    final tokens = repaired.length == items.length
        ? [
            for (var index = 0; index < items.length; index++)
              _Item(
                text: items[index].text,
                start: repaired[index].start,
                end: repaired[index].end,
                confidence: items[index].confidence,
                source: items[index].source,
              ),
          ]
        : items;

    final lines = <LyricLine>[];
    final buffer = <_Item>[];

    void flush() {
      if (buffer.isEmpty) return;

      final rawText = _joinTokens([for (final token in buffer) token.text]);
      final text = _stripBoundaryPunctuationArtifacts(rawText);
      if (text.isEmpty) {
        buffer.clear();
        return;
      }

      // The row's end is the latest end in the group, never before its
      // start: a non-monotonic token sequence must not publish a row whose
      // end precedes its start.
      var lineEnd = buffer.first.end;
      for (final token in buffer) {
        if (token.end > lineEnd) lineEnd = token.end;
      }
      if (lineEnd < buffer.first.start) lineEnd = buffer.first.start;

      final confidences = [
        for (final token in buffer)
          if (token.confidence != null) token.confidence!,
      ];
      final explicitConfidence = confidences.isEmpty
          ? null
          : (confidences.reduce((a, b) => a + b) / confidences.length).round();

      final score = scoreAsrLine(
        text: text,
        start: buffer.first.start,
        end: lineEnd,
        explicitConfidence: explicitConfidence,
      );
      lines.add(
        LyricLine(
          text: text,
          startTime: buffer.first.start,
          endTime: lineEnd,
          confidence: score.value,
          confidenceSource: score.source,
          words: List.unmodifiable([
            for (final token in buffer)
              LyricWordTiming(
                text: token.text,
                start: token.start,
                end: token.end,
              ),
          ]),
        ),
      );
      buffer.clear();
    }

    for (final token in tokens) {
      if (buffer.isNotEmpty) {
        final previous = buffer.last;
        final gap = token.start - previous.end;
        final lineDuration = previous.end - buffer.first.start;
        final currentText = _joinTokens([for (final item in buffer) item.text]);

        if (gap >= const Duration(milliseconds: 650) ||
            lineDuration >= const Duration(seconds: 7) ||
            currentText.length >= 54 ||
            _endsPhrase(previous.text)) {
          flush();
        }
      }

      buffer.add(token);
    }

    flush();
    return lines;
  }

  String _joinTokens(List<String> tokens) {
    final buffer = StringBuffer();

    for (final raw in tokens) {
      final token = raw.trim();
      if (token.isEmpty) continue;

      if (buffer.isNotEmpty && _needsSpace(buffer.toString(), token)) {
        buffer.write(' ');
      }
      buffer.write(token);
    }

    return buffer.toString().trim();
  }

  bool _needsSpace(String previous, String next) {
    final nextStartsLatin = RegExp(r'^[A-Za-z0-9]').hasMatch(next);
    if (!nextStartsLatin) return false;

    return RegExp(r'[A-Za-z0-9]$').hasMatch(previous) ||
        RegExp(r'[,.;:!?]$').hasMatch(previous);
  }

  bool _endsPhrase(String text) {
    return RegExp(r'[。！？!?；;]$').hasMatch(text.trim());
  }

  /// Trims stray chunk-boundary exclamation artifacts emitted by qwen3-asr-rs
  /// (e.g. `!He asked her...!!!`) without altering legitimate single trailing
  /// exclamation marks or word-level timestamps.
  static String _stripBoundaryPunctuationArtifacts(String text) {
    var result = text.trim();
    result = result.replaceFirst(RegExp(r'^[!！]+\s*'), '');
    result = result.replaceFirst(RegExp(r'[!！]{2,}$'), '');
    return result.trim();
  }

  static double? _readSeconds(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  static int? _readConfidence(Map<String, dynamic> item) {
    final raw =
        item['confidence'] ?? item['score'] ?? item['probability'] ?? item['p'];
    if (raw is! num) return null;

    final value = raw.toDouble();
    final normalized = value <= 1 ? value * 100 : value;
    return normalized.round().clamp(0, 100).toInt();
  }
}

class _Item {
  const _Item({
    required this.text,
    required this.start,
    required this.end,
    required this.source,
    this.confidence,
  });

  final String text;
  final Duration start;
  final Duration end;
  final int? confidence;

  /// The raw JSON map, kept for nested word timings in segments.
  final Map<String, dynamic> source;
}

/// Per-parse counters for word timings nested inside segments. Every entry
/// `_nestedWords` skips or flags lands here; nothing is skipped silently.
class _NestedWordCounters {
  int notAnObject = 0;
  int blankText = 0;
  int missingTime = 0;
  int negativeTime = 0;
  int invertedSpans = 0;
  int zeroLength = 0;
  int unitSuspect = 0;
  int startsBeyondAudio = 0;
  int endsBeyondAudio = 0;
  int repaired = 0;
}

/// Counts one item when its alias fields for the same role (start or end)
/// carry numerically disagreeing values. The disagreement is a structure
/// problem to record in diagnostics — never a unit-mismatch verdict, which
/// only the selected field may give.
int _aliasDisagreement(Map<String, dynamic> item) {
  const startRoles = ['start', 'start_time', 'begin'];
  const endRoles = ['end', 'end_time', 'finish'];
  for (final roles in [startRoles, endRoles]) {
    final values = <double>[];
    for (final role in roles) {
      final value = QwenTimestampParser._readSeconds(item[role]);
      if (value != null) values.add(value);
    }
    if (values.length < 2) continue;
    var low = values.first;
    var high = values.first;
    for (final value in values) {
      if (value < low) low = value;
      if (value > high) high = value;
    }
    final tolerance = (high.abs() * 0.02).clamp(0.05, double.infinity);
    if (high - low > tolerance) return 1;
  }
  return 0;
}
