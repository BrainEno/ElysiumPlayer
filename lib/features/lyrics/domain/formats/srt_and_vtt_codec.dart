import '../../../project/domain/models/lyric_document.dart';
import 'lyric_format_codec.dart';

/// Bidirectional SubRip (`.srt`) parser and serializer.
class SrtLyricCodec implements LyricFormatCodec {
  const SrtLyricCodec();

  @override
  LyricFileFormat get format => LyricFileFormat.srt;

  static final RegExp _srtRangeRegex = RegExp(
    r'^(\d{1,2}):(\d{2}):(\d{2})[,.](\d{3})\s*-->\s*(\d{1,2}):(\d{2}):(\d{2})[,.](\d{3})',
  );

  static final RegExp _htmlTagRegex = RegExp(r'<[^>]+>');

  @override
  LyricParseResult parse(String input, {String defaultLanguage = 'und'}) {
    final normalized = LyricFormatRegistry.stripUtf8Bom(
      input,
    ).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final rawLines = normalized.split('\n');
    final diagnostics = <LyricFormatDiagnostic>[];
    final lines = <LyricLine>[];

    var i = 0;
    while (i < rawLines.length) {
      while (i < rawLines.length && rawLines[i].trim().isEmpty) {
        i++;
      }
      if (i >= rawLines.length) break;

      // Optional numeric cue index.
      if (RegExp(r'^\d+$').hasMatch(rawLines[i].trim())) {
        i++;
        if (i >= rawLines.length) break;
      }

      final rangeLineNo = i + 1;
      final rangeMatch = _srtRangeRegex.firstMatch(rawLines[i].trim());
      if (rangeMatch == null) {
        diagnostics.add(
          LyricFormatDiagnostic(
            lineNumber: rangeLineNo,
            severity: LyricDiagnosticSeverity.warning,
            code: 'SRT_INVALID_TIMECODE',
            message: 'Expected SRT timecode range, skipped block',
          ),
        );
        while (i < rawLines.length && rawLines[i].trim().isNotEmpty) {
          i++;
        }
        continue;
      }

      final start = Duration(
        hours: int.parse(rangeMatch.group(1)!),
        minutes: int.parse(rangeMatch.group(2)!),
        seconds: int.parse(rangeMatch.group(3)!),
        milliseconds: int.parse(rangeMatch.group(4)!),
      );
      final end = Duration(
        hours: int.parse(rangeMatch.group(5)!),
        minutes: int.parse(rangeMatch.group(6)!),
        seconds: int.parse(rangeMatch.group(7)!),
        milliseconds: int.parse(rangeMatch.group(8)!),
      );
      i++;

      final textLines = <String>[];
      while (i < rawLines.length && rawLines[i].trim().isNotEmpty) {
        final cleaned = rawLines[i].replaceAll(_htmlTagRegex, '').trim();
        if (cleaned.isNotEmpty) textLines.add(cleaned);
        i++;
      }

      final text = textLines.join(' ').trim();
      if (text.isEmpty) continue;

      lines.add(
        LyricLine(
          text: text,
          startTime: start,
          endTime: end > start
              ? end
              : start + const Duration(milliseconds: 200),
          confidenceSource: LyricConfidenceSource.unscored,
          confidence: unscoredConfidencePlaceholder,
        ),
      );
    }

    lines.sort((a, b) => a.startTime.compareTo(b.startTime));

    return LyricParseResult(
      document: LyricDocument(language: defaultLanguage, lines: lines),
      detectedFormat: LyricFileFormat.srt,
      metadata: LyricFormatMetadata(language: defaultLanguage),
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
    final shift = options.applyGlobalOffset
        ? (meta.offset ?? document.globalOffset)
        : null;

    final blocks = <String>[];
    for (var i = 0; i < document.lines.length; i++) {
      final line = document.lines[i];
      final start = LyricFormatRegistry.applyOffset(line.startTime, shift);
      final end = LyricFormatRegistry.applyOffset(line.endTime, shift);
      blocks.add(
        '${i + 1}$sep'
        '${formatSrtTimestamp(start)} --> ${formatSrtTimestamp(end)}$sep'
        '${line.text}',
      );
    }
    return blocks.join('$sep$sep');
  }

  static String formatSrtTimestamp(Duration d) {
    final safe = d < Duration.zero ? Duration.zero : d;
    final totalMs = safe.inMilliseconds;
    final h = (totalMs ~/ 3600000).toString().padLeft(2, '0');
    final m = ((totalMs % 3600000) ~/ 60000).toString().padLeft(2, '0');
    final s = ((totalMs % 60000) ~/ 1000).toString().padLeft(2, '0');
    final ms = (totalMs % 1000).toString().padLeft(3, '0');
    return '$h:$m:$s,$ms';
  }
}

/// Bidirectional WebVTT (`.vtt`) parser and serializer supporting optional
/// inline karaoke cue timestamps (`<HH:MM:SS.mmm>`).
class WebVttLyricCodec implements LyricFormatCodec {
  const WebVttLyricCodec();

  @override
  LyricFileFormat get format => LyricFileFormat.vtt;

  static final RegExp _vttRangeRegex = RegExp(
    r'^(?:(\d{1,2}):)?(\d{2}):(\d{2})\.(\d{3})\s*-->\s*(?:(\d{1,2}):)?(\d{2}):(\d{2})\.(\d{3})',
  );

  static final RegExp _vttInlineTimeRegex = RegExp(
    r'<(?:(\d{1,2}):)?(\d{2}):(\d{2})\.(\d{3})>',
  );

  static final RegExp _vttTagRegex = RegExp(
    r'</?(?:c(?:\.[^>]+)?|i|b|u|v[^>]*|lang[^>]*)>',
  );

  @override
  LyricParseResult parse(String input, {String defaultLanguage = 'und'}) {
    final normalized = LyricFormatRegistry.stripUtf8Bom(
      input,
    ).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final rawLines = normalized.split('\n');
    final diagnostics = <LyricFormatDiagnostic>[];
    final lines = <LyricLine>[];

    var i = 0;
    while (i < rawLines.length && rawLines[i].trim().isEmpty) {
      i++;
    }
    if (i < rawLines.length && rawLines[i].trim().startsWith('WEBVTT')) {
      i++;
      while (i < rawLines.length && rawLines[i].trim().isNotEmpty) {
        i++;
      }
    }

    while (i < rawLines.length) {
      while (i < rawLines.length && rawLines[i].trim().isEmpty) {
        i++;
      }
      if (i >= rawLines.length) break;

      final first = rawLines[i].trim();
      if (first.startsWith('NOTE') ||
          first.startsWith('STYLE') ||
          first.startsWith('REGION')) {
        while (i < rawLines.length && rawLines[i].trim().isNotEmpty) {
          i++;
        }
        continue;
      }

      // Optional cue identifier line before timecode.
      var rangeMatch = _vttRangeRegex.firstMatch(first);
      if (rangeMatch == null && i + 1 < rawLines.length) {
        final nextMatch = _vttRangeRegex.firstMatch(rawLines[i + 1].trim());
        if (nextMatch != null) {
          i++;
          rangeMatch = nextMatch;
        }
      }

      if (rangeMatch == null) {
        diagnostics.add(
          LyricFormatDiagnostic(
            lineNumber: i + 1,
            severity: LyricDiagnosticSeverity.warning,
            code: 'VTT_INVALID_CUE',
            message: 'Skipped unrecognized WebVTT block',
          ),
        );
        while (i < rawLines.length && rawLines[i].trim().isNotEmpty) {
          i++;
        }
        continue;
      }

      final start = _matchToDuration(
        rangeMatch.group(1),
        rangeMatch.group(2)!,
        rangeMatch.group(3)!,
        rangeMatch.group(4)!,
      );
      final end = _matchToDuration(
        rangeMatch.group(5),
        rangeMatch.group(6)!,
        rangeMatch.group(7)!,
        rangeMatch.group(8)!,
      );
      i++;

      final rawCueLines = <String>[];
      while (i < rawLines.length && rawLines[i].trim().isNotEmpty) {
        rawCueLines.add(rawLines[i].trim());
        i++;
      }
      final rawCueText = rawCueLines.join(' ').replaceAll(_vttTagRegex, '');
      final parsed = _parseInlineWords(
        rawCueText: rawCueText,
        lineStart: start,
        lineEnd: end,
      );
      if (parsed.plainText.isEmpty) continue;

      lines.add(
        LyricLine(
          text: parsed.plainText,
          startTime: start,
          endTime: end > start
              ? end
              : start + const Duration(milliseconds: 200),
          words: parsed.words,
          confidenceSource: LyricConfidenceSource.unscored,
          confidence: unscoredConfidencePlaceholder,
        ),
      );
    }

    lines.sort((a, b) => a.startTime.compareTo(b.startTime));

    return LyricParseResult(
      document: LyricDocument(language: defaultLanguage, lines: lines),
      detectedFormat: LyricFileFormat.vtt,
      metadata: LyricFormatMetadata(language: defaultLanguage),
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
    final shift = options.applyGlobalOffset
        ? (meta.offset ?? document.globalOffset)
        : null;

    final blocks = <String>['WEBVTT'];
    for (final line in document.lines) {
      final start = LyricFormatRegistry.applyOffset(line.startTime, shift);
      final end = LyricFormatRegistry.applyOffset(line.endTime, shift);
      final header =
          '${formatVttTimestamp(start)} --> ${formatVttTimestamp(end)}';
      String body;
      if (options.includeWordTimings && line.words.isNotEmpty) {
        final buf = StringBuffer();
        for (var i = 0; i < line.words.length; i++) {
          final w = line.words[i];
          final wStart = LyricFormatRegistry.applyOffset(w.start, shift);
          if (i > 0 || wStart > start) {
            buf.write('<${formatVttTimestamp(wStart)}>');
          }
          buf.write(w.text);
          if (i + 1 < line.words.length &&
              !w.text.endsWith(' ') &&
              !line.words[i + 1].text.startsWith(' ')) {
            buf.write(' ');
          }
        }
        body = buf.toString().trim();
      } else {
        body = line.text;
      }
      blocks.add('$header$sep$body');
    }
    return blocks.join('$sep$sep');
  }

  static String formatVttTimestamp(Duration d) {
    final safe = d < Duration.zero ? Duration.zero : d;
    final totalMs = safe.inMilliseconds;
    final h = (totalMs ~/ 3600000).toString().padLeft(2, '0');
    final m = ((totalMs % 3600000) ~/ 60000).toString().padLeft(2, '0');
    final s = ((totalMs % 60000) ~/ 1000).toString().padLeft(2, '0');
    final ms = (totalMs % 1000).toString().padLeft(3, '0');
    return '$h:$m:$s.$ms';
  }

  static Duration _matchToDuration(
    String? hours,
    String minutes,
    String seconds,
    String ms,
  ) => Duration(
    hours: hours == null ? 0 : int.parse(hours),
    minutes: int.parse(minutes),
    seconds: int.parse(seconds),
    milliseconds: int.parse(ms),
  );

  static ({String plainText, List<LyricWordTiming> words}) _parseInlineWords({
    required String rawCueText,
    required Duration lineStart,
    required Duration lineEnd,
  }) {
    final matches = _vttInlineTimeRegex.allMatches(rawCueText).toList();
    if (matches.isEmpty) {
      return (plainText: rawCueText.trim(), words: const []);
    }

    final words = <LyricWordTiming>[];
    final buf = StringBuffer();

    if (matches.first.start > 0) {
      final leading = rawCueText.substring(0, matches.first.start).trim();
      if (leading.isNotEmpty) {
        final firstTs = _matchToDuration(
          matches.first.group(1),
          matches.first.group(2)!,
          matches.first.group(3)!,
          matches.first.group(4)!,
        );
        words.add(
          LyricWordTiming(
            text: leading,
            start: lineStart,
            end: firstTs >= lineStart ? firstTs : lineStart,
          ),
        );
        buf.write(leading);
      }
    }

    for (var i = 0; i < matches.length; i++) {
      final m = matches[i];
      final ts = _matchToDuration(
        m.group(1),
        m.group(2)!,
        m.group(3)!,
        m.group(4)!,
      );
      final nextIdx = i + 1 < matches.length
          ? matches[i + 1].start
          : rawCueText.length;
      final chunk = rawCueText.substring(m.end, nextIdx).trim();
      if (chunk.isEmpty) continue;

      final endTs = i + 1 < matches.length
          ? _matchToDuration(
              matches[i + 1].group(1),
              matches[i + 1].group(2)!,
              matches[i + 1].group(3)!,
              matches[i + 1].group(4)!,
            )
          : lineEnd;

      if (buf.isNotEmpty) buf.write(' ');
      buf.write(chunk);
      words.add(
        LyricWordTiming(text: chunk, start: ts, end: endTs >= ts ? endTs : ts),
      );
    }

    return (plainText: buf.toString().trim(), words: words);
  }
}
