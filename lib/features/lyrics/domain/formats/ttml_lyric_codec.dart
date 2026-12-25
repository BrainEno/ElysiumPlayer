import '../../../project/domain/models/lyric_document.dart';
import 'lyric_format_codec.dart';

/// Bidirectional W3C TTML / word-timed XML lyrics codec (`.ttml`).
///
/// Pure Dart implementation with zero external XML dependencies:
/// - Parses `<tt xml:lang="...">`, `<ttm:title>`, `<p begin="..." end="...">`,
///   and nested word-level `<span begin="..." end="...">word</span>` elements
/// - Supports clock-time (`HH:MM:SS.mmm`, `MM:SS.mmm`, `SS.mmm`) and metric
///   offset-time (`12.345s`, `1234ms`, `1.5m`) expressions
/// - Handles XML entity escaping/unescaping (`&amp;`, `&lt;`, `&gt;`, `&quot;`,
///   `&apos;`)
class TtmlLyricCodec implements LyricFormatCodec {
  const TtmlLyricCodec();

  @override
  LyricFileFormat get format => LyricFileFormat.ttml;

  static final RegExp _ttTagRegex = RegExp(
    r'<tt\b([^>]*)>',
    caseSensitive: false,
  );
  static final RegExp _titleTagRegex = RegExp(
    r'<(?:ttm:)?title[^>]*>(.*?)</(?:ttm:)?title>',
    caseSensitive: false,
    dotAll: true,
  );
  static final RegExp _pElementRegex = RegExp(
    r'<p\b([^>]*)>(.*?)</p>',
    caseSensitive: false,
    dotAll: true,
  );
  static final RegExp _spanElementRegex = RegExp(
    r'<span\b([^>]*)>(.*?)</span>',
    caseSensitive: false,
    dotAll: true,
  );
  static final RegExp _attrRegex = RegExp(
    r'([a-zA-Z0-9_:\-]+)\s*=\s*(?:"([^"]*)"|'
    "'"
    r"([^']*)')",
  );
  static final RegExp _stripTagsRegex = RegExp(r'<[^>]+>');

  @override
  LyricParseResult parse(String input, {String defaultLanguage = 'und'}) {
    final cleaned = LyricFormatRegistry.stripUtf8Bom(input);
    final diagnostics = <LyricFormatDiagnostic>[];

    String? language;
    final ttMatch = _ttTagRegex.firstMatch(cleaned);
    if (ttMatch != null) {
      final attrs = _parseAttributes(ttMatch.group(1)!);
      language = attrs['xml:lang'] ?? attrs['lang'];
    } else {
      diagnostics.add(
        const LyricFormatDiagnostic(
          lineNumber: 1,
          severity: LyricDiagnosticSeverity.warning,
          code: 'TTML_MISSING_ROOT',
          message: 'Missing <tt> root element; attempting best-effort <p> scan',
        ),
      );
    }

    String? title;
    final titleMatch = _titleTagRegex.firstMatch(cleaned);
    if (titleMatch != null) {
      final rawTitle = _unescapeXml(titleMatch.group(1)!.trim());
      if (rawTitle.isNotEmpty) title = rawTitle;
    }

    final lines = <LyricLine>[];
    final pMatches = _pElementRegex.allMatches(cleaned).toList();

    for (var i = 0; i < pMatches.length; i++) {
      final pm = pMatches[i];
      final attrs = _parseAttributes(pm.group(1)!);
      final body = pm.group(2)!;

      final begin = parseTtmlTime(attrs['begin']);
      final end = parseTtmlTime(attrs['end']);
      final dur = parseTtmlTime(attrs['dur']);

      if (begin == null) {
        diagnostics.add(
          LyricFormatDiagnostic(
            lineNumber: i + 1,
            severity: LyricDiagnosticSeverity.warning,
            code: 'TTML_MISSING_BEGIN',
            message: 'Skipped <p> element without valid begin timestamp',
          ),
        );
        continue;
      }

      final resolvedEnd =
          end ??
          (dur != null ? begin + dur : begin + const Duration(seconds: 3));

      final spanMatches = _spanElementRegex.allMatches(body).toList();
      final words = <LyricWordTiming>[];
      String plainText;

      if (spanMatches.isNotEmpty) {
        final textBuf = StringBuffer();
        var lastCursor = 0;
        for (final sm in spanMatches) {
          if (sm.start > lastCursor) {
            final between = _unescapeXml(
              body
                  .substring(lastCursor, sm.start)
                  .replaceAll(_stripTagsRegex, ''),
            );
            textBuf.write(between);
          }
          final sAttrs = _parseAttributes(sm.group(1)!);
          final sText = _unescapeXml(
            sm.group(2)!.replaceAll(_stripTagsRegex, ''),
          );
          final trimmedWord = sText.trim();
          final sBegin = parseTtmlTime(sAttrs['begin']);
          final sEnd = parseTtmlTime(sAttrs['end']);
          final sDur = parseTtmlTime(sAttrs['dur']);

          if (trimmedWord.isNotEmpty && sBegin != null) {
            final wEnd = sEnd ?? (sDur != null ? sBegin + sDur : resolvedEnd);
            words.add(
              LyricWordTiming(
                text: trimmedWord,
                start: sBegin,
                end: wEnd >= sBegin ? wEnd : sBegin,
              ),
            );
          }
          textBuf.write(sText);
          lastCursor = sm.end;
        }
        if (lastCursor < body.length) {
          textBuf.write(
            _unescapeXml(
              body.substring(lastCursor).replaceAll(_stripTagsRegex, ''),
            ),
          );
        }
        plainText = textBuf.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
      } else {
        plainText = _unescapeXml(
          body.replaceAll(_stripTagsRegex, ''),
        ).replaceAll(RegExp(r'\s+'), ' ').trim();
      }

      if (plainText.isEmpty) continue;

      final role = (attrs['ttm:role'] ?? attrs['itunes:songPart'] ?? '')
          .toLowerCase();
      final isChorus = role.contains('chorus');

      lines.add(
        LyricLine(
          text: plainText,
          startTime: begin,
          endTime: resolvedEnd > begin
              ? resolvedEnd
              : begin + const Duration(milliseconds: 200),
          isChorus: isChorus,
          words: words,
          confidenceSource: LyricConfidenceSource.unscored,
          confidence: unscoredConfidencePlaceholder,
        ),
      );
    }

    lines.sort((a, b) => a.startTime.compareTo(b.startTime));

    final metadata = LyricFormatMetadata(title: title, language: language);

    return LyricParseResult(
      document: LyricDocument(
        language: language ?? defaultLanguage,
        lines: lines,
        metadata: metadata.toDocumentMetadata(),
      ),
      detectedFormat: LyricFileFormat.ttml,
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
    final lang = (meta.language ?? document.language).isNotEmpty
        ? (meta.language ?? document.language)
        : 'und';
    final shift = options.applyGlobalOffset
        ? (meta.offset ?? document.globalOffset)
        : null;

    final buf = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8"?>$sep')
      ..write('<tt xml:lang="${_escapeXml(lang)}">$sep')
      ..write('  <head>$sep')
      ..write('    <metadata>$sep');
    if (meta.title != null && meta.title!.isNotEmpty) {
      buf.write('      <ttm:title>${_escapeXml(meta.title!)}</ttm:title>$sep');
    }
    buf
      ..write('    </metadata>$sep')
      ..write('  </head>$sep')
      ..write('  <body>$sep')
      ..write('    <div>$sep');

    for (final line in document.lines) {
      final start = LyricFormatRegistry.applyOffset(line.startTime, shift);
      final end = LyricFormatRegistry.applyOffset(line.endTime, shift);
      final roleAttr = line.isChorus ? ' ttm:role="chorus"' : '';
      buf.write(
        '      <p begin="${formatTtmlTime(start)}" '
        'end="${formatTtmlTime(end)}"$roleAttr>',
      );
      if (options.includeWordTimings && line.words.isNotEmpty) {
        for (var i = 0; i < line.words.length; i++) {
          final w = line.words[i];
          final ws = LyricFormatRegistry.applyOffset(w.start, shift);
          final we = LyricFormatRegistry.applyOffset(w.end, shift);
          buf.write(
            '<span begin="${formatTtmlTime(ws)}" end="${formatTtmlTime(we)}">'
            '${_escapeXml(w.text)}</span>',
          );
          if (i + 1 < line.words.length &&
              _needsInterSpanSpace(w.text, line.words[i + 1].text)) {
            buf.write(' ');
          }
        }
      } else {
        buf.write(_escapeXml(line.text));
      }
      buf.write('</p>$sep');
    }

    buf
      ..write('    </div>$sep')
      ..write('  </body>$sep')
      ..write('</tt>');
    return buf.toString();
  }

  /// Parses TTML clock-time (`HH:MM:SS.mmm`, `MM:SS.mmm`) or offset-time
  /// (`12.345s`, `1234ms`, `1.5m`) expressions.
  static Duration? parseTtmlTime(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.endsWith('ms')) {
      final val = double.tryParse(trimmed.substring(0, trimmed.length - 2));
      return val == null ? null : Duration(milliseconds: val.round());
    }
    if (trimmed.endsWith('s')) {
      final val = double.tryParse(trimmed.substring(0, trimmed.length - 1));
      return val == null ? null : Duration(milliseconds: (val * 1000).round());
    }
    if (trimmed.endsWith('m')) {
      final val = double.tryParse(trimmed.substring(0, trimmed.length - 1));
      return val == null ? null : Duration(milliseconds: (val * 60000).round());
    }

    final parts = trimmed.split(':');
    if (parts.length == 3) {
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      final s = double.tryParse(parts[2]);
      if (h != null && m != null && s != null) {
        return Duration(hours: h, minutes: m, milliseconds: (s * 1000).round());
      }
    } else if (parts.length == 2) {
      final m = int.tryParse(parts[0]);
      final s = double.tryParse(parts[1]);
      if (m != null && s != null) {
        return Duration(minutes: m, milliseconds: (s * 1000).round());
      }
    } else if (parts.length == 1) {
      final s = double.tryParse(parts[0]);
      if (s != null) {
        return Duration(milliseconds: (s * 1000).round());
      }
    }
    return null;
  }

  static String formatTtmlTime(Duration d) {
    final safe = d < Duration.zero ? Duration.zero : d;
    final totalMs = safe.inMilliseconds;
    final h = (totalMs ~/ 3600000).toString().padLeft(2, '0');
    final m = ((totalMs % 3600000) ~/ 60000).toString().padLeft(2, '0');
    final s = ((totalMs % 60000) ~/ 1000).toString().padLeft(2, '0');
    final ms = (totalMs % 1000).toString().padLeft(3, '0');
    return '$h:$m:$s.$ms';
  }

  static Map<String, String> _parseAttributes(String raw) {
    final map = <String, String>{};
    for (final m in _attrRegex.allMatches(raw)) {
      final key = m.group(1)!;
      final val = m.group(2) ?? m.group(3) ?? '';
      map[key] = _unescapeXml(val);
    }
    return map;
  }

  static String _escapeXml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  static String _unescapeXml(String s) => s
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&');

  static bool _needsInterSpanSpace(String a, String b) {
    if (a.isEmpty || b.isEmpty) return false;
    final last = a.runes.last;
    final first = b.runes.first;
    final asciiA = last >= 0x21 && last <= 0x7E;
    final asciiB = first >= 0x21 && first <= 0x7E;
    return asciiA && asciiB;
  }
}
