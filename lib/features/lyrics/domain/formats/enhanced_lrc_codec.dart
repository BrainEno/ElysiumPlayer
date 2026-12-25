import 'dart:math' as math;

import '../../../project/domain/models/lyric_document.dart';
import 'lyric_format_codec.dart';

/// Bidirectional parser and serializer for standard LRC (`[mm:ss.xx]`) and
/// Enhanced LRC (`<mm:ss.xx>` / `<mm:ss.xxx>`) word-timed karaoke files.
///
/// Handles:
/// - Multi-timestamp chorus lines (`[00:12.00][01:02.50]Chorus line`)
/// - 2-digit centisecond and 3-digit millisecond timestamps (`:` or `.` frac)
/// - Metadata headers (`[ti:]`, `[ar:]`, `[al:]`, `[by:]`, `[la:]`, `[offset:]`)
/// - Inline word-level `<mm:ss.xx>` tags including optional trailing end tags
/// - Automatic end-time inference from the following line's start time
class EnhancedLrcCodec implements LyricFormatCodec {
  /// When true, [serialize] emits `<mm:ss.xx>` inline word tags whenever a line
  /// carries [LyricLine.words] and [LyricSerializeOptions.includeWordTimings]
  /// is enabled.
  final bool preferEnhancedOutput;

  /// Whether to emit 3-digit milliseconds (`[mm:ss.xxx]`) instead of standard
  /// 2-digit centiseconds (`[mm:ss.xx]`).
  final bool millisecondPrecision;

  /// Whether to append a closing `<mm:ss.xx>` tag at the end of enhanced lines
  /// so parsers recover the final word's exact end timestamp losslessly.
  final bool emitTrailingEndTag;

  /// Fallback duration for the final line when no explicit end tag exists.
  final Duration defaultTailDuration;

  const EnhancedLrcCodec({
    this.preferEnhancedOutput = true,
    this.millisecondPrecision = false,
    this.emitTrailingEndTag = true,
    this.defaultTailDuration = const Duration(seconds: 4),
  });

  @override
  LyricFileFormat get format =>
      preferEnhancedOutput ? LyricFileFormat.enhancedLrc : LyricFileFormat.lrc;

  static final RegExp _lineTimestampRegex = RegExp(
    r'\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]',
  );

  static final RegExp _wordTimestampRegex = RegExp(
    r'<(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?>',
  );

  static final RegExp _headerTagRegex = RegExp(
    r'^\s*\[([a-zA-Z]{2,12})\s*:\s*(.*?)\s*\]\s*$',
  );

  @override
  LyricParseResult parse(String input, {String defaultLanguage = 'und'}) {
    final normalized = LyricFormatRegistry.stripUtf8Bom(
      input,
    ).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final rawLines = normalized.split('\n');

    String? title;
    String? artist;
    String? album;
    String? author;
    String? language;
    Duration? globalOffset;
    final extraTags = <String, String>{};
    final diagnostics = <LyricFormatDiagnostic>[];
    final entries = <_ParsedLrcEntry>[];
    var sawEnhancedWords = false;

    for (var i = 0; i < rawLines.length; i++) {
      final lineNo = i + 1;
      final raw = rawLines[i].trim();
      if (raw.isEmpty) continue;

      final tsMatches = _lineTimestampRegex.allMatches(raw).toList();
      if (tsMatches.isEmpty) {
        final header = _headerTagRegex.firstMatch(raw);
        if (header != null) {
          final key = header.group(1)!.toLowerCase();
          final val = header.group(2)!.trim();
          switch (key) {
            case 'ti':
              title = val;
              break;
            case 'ar':
              artist = val;
              break;
            case 'al':
              album = val;
              break;
            case 'by':
              author = val;
              break;
            case 'la':
            case 'lang':
              if (val.isNotEmpty) language = val;
              break;
            case 'offset':
              final ms = int.tryParse(val);
              if (ms != null) {
                globalOffset = Duration(milliseconds: ms);
              } else {
                diagnostics.add(
                  LyricFormatDiagnostic(
                    lineNumber: lineNo,
                    severity: LyricDiagnosticSeverity.warning,
                    code: 'LRC_INVALID_OFFSET',
                    message: 'Could not parse [offset:$val] as integer ms',
                  ),
                );
              }
              break;
            default:
              extraTags[key] = val;
          }
        } else {
          diagnostics.add(
            LyricFormatDiagnostic(
              lineNumber: lineNo,
              severity: LyricDiagnosticSeverity.warning,
              code: 'LRC_UNRECOGNIZED_LINE',
              message: 'Skipped non-timestamped line',
            ),
          );
        }
        continue;
      }

      // Extract payload after the last leading [mm:ss.xx] tag.
      final lastEnd = tsMatches.last.end;
      final payload = raw.substring(lastEnd).trim();
      if (payload.isEmpty && tsMatches.length == 1) {
        // Empty timestamp line often acts as an explicit end marker for the
        // preceding lyric line.
        final markerTime = _parseTimestampMatch(tsMatches.first);
        entries.add(
          _ParsedLrcEntry(
            startTime: markerTime,
            text: '',
            words: const [],
            explicitEndTime: markerTime,
            isEndMarker: true,
            sourceOrder: entries.length,
          ),
        );
        continue;
      }

      final wordMatches = _wordTimestampRegex.allMatches(payload).toList();
      if (wordMatches.isNotEmpty) {
        sawEnhancedWords = true;
      }

      for (final m in tsMatches) {
        final lineStart = _parseTimestampMatch(m);
        if (wordMatches.isNotEmpty) {
          final parsedWords = _parseEnhancedPayload(
            payload: payload,
            wordMatches: wordMatches,
            lineStart: lineStart,
          );
          if (parsedWords.plainText.isNotEmpty) {
            entries.add(
              _ParsedLrcEntry(
                startTime: lineStart,
                text: parsedWords.plainText,
                words: parsedWords.words,
                explicitEndTime: parsedWords.explicitEndTime,
                isEndMarker: false,
                sourceOrder: entries.length,
              ),
            );
          }
        } else if (payload.isNotEmpty) {
          entries.add(
            _ParsedLrcEntry(
              startTime: lineStart,
              text: payload,
              words: const [],
              explicitEndTime: null,
              isEndMarker: false,
              sourceOrder: entries.length,
            ),
          );
        }
      }
    }

    // Sort chronologically (stable by sourceOrder).
    entries.sort((a, b) {
      final cmp = a.startTime.compareTo(b.startTime);
      return cmp != 0 ? cmp : a.sourceOrder.compareTo(b.sourceOrder);
    });

    // Infer end times from next entry or explicit end marker.
    final lines = <LyricLine>[];
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      if (entry.isEndMarker) continue;

      Duration? nextStart;
      for (var j = i + 1; j < entries.length; j++) {
        if (entries[j].startTime > entry.startTime) {
          nextStart = entries[j].startTime;
          break;
        }
      }

      Duration endTime;
      if (entry.explicitEndTime != null &&
          entry.explicitEndTime! > entry.startTime) {
        endTime = entry.explicitEndTime!;
        if (nextStart != null && endTime > nextStart) {
          endTime = nextStart;
        }
      } else if (nextStart != null) {
        endTime = nextStart;
      } else {
        endTime = entry.startTime + defaultTailDuration;
      }

      // Finalize last word's endTime if it was still open.
      final words = _finalizeWordEnds(entry.words, entry.startTime, endTime);

      lines.add(
        LyricLine(
          text: entry.text,
          startTime: entry.startTime,
          endTime: endTime,
          words: words,
          confidenceSource: LyricConfidenceSource.unscored,
          confidence: unscoredConfidencePlaceholder,
        ),
      );
    }

    final metadata = LyricFormatMetadata(
      title: title,
      artist: artist,
      album: album,
      author: author,
      language: language,
      offset: globalOffset,
      extraTags: extraTags,
    );

    return LyricParseResult(
      document: LyricDocument(
        language: language ?? defaultLanguage,
        lines: lines,
        globalOffset: globalOffset,
        metadata: metadata.toDocumentMetadata(),
      ),
      detectedFormat: sawEnhancedWords
          ? LyricFileFormat.enhancedLrc
          : LyricFileFormat.lrc,
      metadata: metadata,
      diagnostics: diagnostics,
    );
  }

  @override
  String serialize(
    LyricDocument document, {
    LyricSerializeOptions options = const LyricSerializeOptions(),
  }) {
    final sep = options.lineSeparator;
    final meta = options.metadata ?? LyricFormatMetadata.fromDocument(document);
    final out = <String>[];

    if (meta.title != null && meta.title!.isNotEmpty) {
      out.add('[ti:${meta.title}]');
    }
    if (meta.artist != null && meta.artist!.isNotEmpty) {
      out.add('[ar:${meta.artist}]');
    }
    if (meta.album != null && meta.album!.isNotEmpty) {
      out.add('[al:${meta.album}]');
    }
    if (meta.author != null && meta.author!.isNotEmpty) {
      out.add('[by:${meta.author}]');
    }
    final lang = meta.language ?? document.language;
    if (lang.isNotEmpty && lang != 'und') {
      out.add('[la:$lang]');
    }
    final effectiveOffset = meta.offset ?? document.globalOffset;
    if (!options.applyGlobalOffset &&
        effectiveOffset != null &&
        effectiveOffset != Duration.zero) {
      out.add('[offset:${effectiveOffset.inMilliseconds}]');
    }
    for (final entry in meta.extraTags.entries) {
      out.add('[${entry.key}:${entry.value}]');
    }

    final shift = options.applyGlobalOffset ? effectiveOffset : null;
    final emitWords = preferEnhancedOutput && options.includeWordTimings;

    for (final line in document.lines) {
      final start = LyricFormatRegistry.applyOffset(line.startTime, shift);
      final end = LyricFormatRegistry.applyOffset(line.endTime, shift);
      final prefix = '[${formatTimestamp(start)}]';

      if (emitWords && line.words.isNotEmpty) {
        final buf = StringBuffer(prefix);
        for (var w = 0; w < line.words.length; w++) {
          final word = line.words[w];
          final wStart = LyricFormatRegistry.applyOffset(word.start, shift);
          buf.write('<${formatTimestamp(wStart)}>');
          buf.write(word.text);
          if (w + 1 < line.words.length &&
              !word.text.endsWith(' ') &&
              !line.words[w + 1].text.startsWith(' ') &&
              _needsInterWordSpace(word.text, line.words[w + 1].text)) {
            buf.write(' ');
          }
        }
        if (emitTrailingEndTag && end > start) {
          buf.write('<${formatTimestamp(end)}>');
        }
        out.add(buf.toString());
      } else {
        out.add('$prefix${line.text}');
      }
    }

    return out.join(sep);
  }

  /// Formats [duration] as `mm:ss.xx` (or `mm:ss.xxx` when [millisecondPrecision]).
  String formatTimestamp(Duration duration) {
    final safe = duration < Duration.zero ? Duration.zero : duration;
    final totalMs = safe.inMilliseconds;
    final minutes = totalMs ~/ 60000;
    final seconds = (totalMs % 60000) ~/ 1000;
    final ms = totalMs % 1000;

    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');
    if (millisecondPrecision) {
      final mmm = ms.toString().padLeft(3, '0');
      return '$mm:$ss.$mmm';
    }
    final xx = (ms ~/ 10).toString().padLeft(2, '0');
    return '$mm:$ss.$xx';
  }

  static Duration _parseTimestampMatch(RegExpMatch m) {
    final minutes = int.parse(m.group(1)!);
    final seconds = int.parse(m.group(2)!);
    final fracStr = m.group(3);
    var ms = 0;
    if (fracStr != null && fracStr.isNotEmpty) {
      if (fracStr.length == 1) {
        ms = int.parse(fracStr) * 100;
      } else if (fracStr.length == 2) {
        ms = int.parse(fracStr) * 10;
      } else {
        ms = int.parse(fracStr.substring(0, 3));
      }
    }
    return Duration(minutes: minutes, seconds: seconds, milliseconds: ms);
  }

  static ({
    String plainText,
    List<LyricWordTiming> words,
    Duration? explicitEndTime,
  })
  _parseEnhancedPayload({
    required String payload,
    required List<RegExpMatch> wordMatches,
    required Duration lineStart,
  }) {
    final words = <LyricWordTiming>[];
    final textBuf = StringBuffer();
    Duration? explicitEnd;

    // Leading text before the first <mm:ss.xx> tag (if any).
    if (wordMatches.first.start > 0) {
      final leading = payload.substring(0, wordMatches.first.start).trim();
      if (leading.isNotEmpty) {
        final firstTagTime = _parseTimestampMatch(wordMatches.first);
        words.add(
          LyricWordTiming(
            text: leading,
            start: lineStart,
            end: firstTagTime >= lineStart ? firstTagTime : lineStart,
          ),
        );
        textBuf.write(leading);
      }
    }

    for (var i = 0; i < wordMatches.length; i++) {
      final m = wordMatches[i];
      final startTime = _parseTimestampMatch(m);
      final nextStartIdx = i + 1 < wordMatches.length
          ? wordMatches[i + 1].start
          : payload.length;
      final rawChunk = payload.substring(m.end, nextStartIdx);
      final trimmedChunk = rawChunk.trim();

      if (trimmedChunk.isEmpty) {
        // Trailing empty <mm:ss.xx> tag acts as explicit end-of-line marker.
        if (i == wordMatches.length - 1) {
          explicitEnd = startTime;
        }
        continue;
      }

      final endTime = i + 1 < wordMatches.length
          ? _parseTimestampMatch(wordMatches[i + 1])
          : startTime;

      if (textBuf.isNotEmpty &&
          !textBuf.toString().endsWith(' ') &&
          _needsInterWordSpace(textBuf.toString(), trimmedChunk)) {
        textBuf.write(' ');
      }
      textBuf.write(trimmedChunk);

      words.add(
        LyricWordTiming(
          text: trimmedChunk,
          start: startTime,
          end: endTime >= startTime ? endTime : startTime,
        ),
      );
    }

    return (
      plainText: textBuf.toString().trim(),
      words: words,
      explicitEndTime: explicitEnd,
    );
  }

  static List<LyricWordTiming> _finalizeWordEnds(
    List<LyricWordTiming> words,
    Duration lineStart,
    Duration lineEnd,
  ) {
    if (words.isEmpty) return const [];
    final out = <LyricWordTiming>[];
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      final nextStart = i + 1 < words.length ? words[i + 1].start : lineEnd;
      final end = w.end > w.start
          ? w.end
          : (nextStart >= w.start ? nextStart : w.start);
      final clampedStart = w.start < lineStart ? lineStart : w.start;
      final clampedEnd = Duration(
        microseconds: math.max(
          clampedStart.inMicroseconds,
          math.min(end.inMicroseconds, lineEnd.inMicroseconds),
        ),
      );
      out.add(
        LyricWordTiming(text: w.text, start: clampedStart, end: clampedEnd),
      );
    }
    return out;
  }

  static bool _needsInterWordSpace(String prev, String next) {
    if (prev.isEmpty || next.isEmpty) return false;
    final lastRune = prev.runes.last;
    final firstRune = next.runes.first;
    final prevAsciiWord =
        (lastRune >= 0x30 && lastRune <= 0x39) ||
        (lastRune >= 0x41 && lastRune <= 0x5A) ||
        (lastRune >= 0x61 && lastRune <= 0x7A) ||
        lastRune == 0x27 ||
        lastRune == 0x2C ||
        lastRune == 0x2E ||
        lastRune == 0x21 ||
        lastRune == 0x3F;
    final nextAsciiWord =
        (firstRune >= 0x30 && firstRune <= 0x39) ||
        (firstRune >= 0x41 && firstRune <= 0x5A) ||
        (firstRune >= 0x61 && firstRune <= 0x7A);
    return prevAsciiWord && nextAsciiWord;
  }
}

class _ParsedLrcEntry {
  final Duration startTime;
  final String text;
  final List<LyricWordTiming> words;
  final Duration? explicitEndTime;
  final bool isEndMarker;
  final int sourceOrder;

  const _ParsedLrcEntry({
    required this.startTime,
    required this.text,
    required this.words,
    required this.explicitEndTime,
    required this.isEndMarker,
    required this.sourceOrder,
  });
}
