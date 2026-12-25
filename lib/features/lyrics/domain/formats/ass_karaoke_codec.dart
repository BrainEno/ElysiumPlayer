import 'dart:math' as math;

import '../../../project/domain/models/lyric_document.dart';
import 'lyric_format_codec.dart';

/// Karaoke sweep tag style used when serializing ASS `Dialogue:` events.
enum AssKaraokeTagStyle {
  /// Smooth left-to-right fill (`\kf<cs>`).
  fillSweep(r'\kf'),

  /// Hard instant highlight (`\k<cs>`).
  hardStep(r'\k'),

  /// Outline highlight before fill (`\ko<cs>`).
  outlineHighlight(r'\ko');

  final String tag;
  const AssKaraokeTagStyle(this.tag);
}

/// Visual styling preset written into `[Script Info]` and `[V4+ Styles]`.
class AssStylePreset {
  final int playResX;
  final int playResY;
  final String fontName;
  final int fontSize;
  final String primaryColor;
  final String secondaryColor;
  final String outlineColor;
  final String backColor;
  final String defaultStyleName;
  final String chorusStyleName;
  final AssKaraokeTagStyle karaokeTagStyle;

  const AssStylePreset({
    this.playResX = 1920,
    this.playResY = 1080,
    this.fontName = 'Noto Sans CJK SC',
    this.fontSize = 64,
    this.primaryColor = '&H0000D4FF',
    this.secondaryColor = '&H00FFFFFF',
    this.outlineColor = '&H00141414',
    this.backColor = '&H64000000',
    this.defaultStyleName = 'Default',
    this.chorusStyleName = 'Chorus',
    this.karaokeTagStyle = AssKaraokeTagStyle.fillSweep,
  });
}

/// Bidirectional Advanced SubStation Alpha (ASS/SSA) karaoke codec.
///
/// Parses `[Script Info]` metadata and `[Events]` `Dialogue:` lines including
/// `\k`, `\kf`, `\ko`, and `\K` karaoke centisecond tags into exact
/// [LyricWordTiming] lists, and serializes [LyricDocument] back into standards-
/// compliant ASS ready for KTV/FFmpeg/libass rendering.
class AssKaraokeCodec implements LyricFormatCodec {
  final AssStylePreset stylePreset;

  const AssKaraokeCodec({this.stylePreset = const AssStylePreset()});

  @override
  LyricFileFormat get format => LyricFileFormat.ass;

  static final RegExp _assTimeRegex = RegExp(
    r'^(\d{1,2}):(\d{2}):(\d{2})[.:](\d{2,3})$',
  );

  static final RegExp _overrideBlockRegex = RegExp(r'\{([^}]*)\}');
  static final RegExp _karaokeTagRegex = RegExp(r'\\(?:kf|ko|K|k)(\d+)');

  @override
  LyricParseResult parse(String input, {String defaultLanguage = 'und'}) {
    final normalized = LyricFormatRegistry.stripUtf8Bom(
      input,
    ).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final rawLines = normalized.split('\n');

    String section = '';
    String? title;
    String? author;
    String? language;
    final extraTags = <String, String>{};
    final diagnostics = <LyricFormatDiagnostic>[];
    final lines = <LyricLine>[];

    // Default ASS v4+ Events column order.
    var formatFields = const [
      'layer',
      'start',
      'end',
      'style',
      'name',
      'marginl',
      'marginr',
      'marginv',
      'effect',
      'text',
    ];

    for (var i = 0; i < rawLines.length; i++) {
      final lineNo = i + 1;
      final raw = rawLines[i].trim();
      if (raw.isEmpty || raw.startsWith(';')) continue;

      if (raw.startsWith('[') && raw.endsWith(']')) {
        section = raw.substring(1, raw.length - 1).trim().toLowerCase();
        continue;
      }

      if (section == 'script info') {
        final colon = raw.indexOf(':');
        if (colon > 0) {
          final key = raw.substring(0, colon).trim().toLowerCase();
          final val = raw.substring(colon + 1).trim();
          switch (key) {
            case 'title':
              if (val.isNotEmpty) title = val;
              break;
            case 'original script':
            case 'script updated by':
              if (val.isNotEmpty) author ??= val;
              break;
            case 'language':
              if (val.isNotEmpty) language = val;
              break;
            default:
              if (val.isNotEmpty) extraTags[key] = val;
          }
        }
        continue;
      }

      if (section == 'events' || raw.startsWith('Dialogue:')) {
        if (raw.toLowerCase().startsWith('format:')) {
          final rest = raw.substring(7);
          formatFields = rest
              .split(',')
              .map((s) => s.trim().toLowerCase())
              .toList();
          continue;
        }
        if (!raw.startsWith('Dialogue:')) continue;

        final payload = raw.substring('Dialogue:'.length).trimLeft();
        final fields = _splitAssFields(payload, formatFields.length);
        if (fields.length < formatFields.length) {
          diagnostics.add(
            LyricFormatDiagnostic(
              lineNumber: lineNo,
              severity: LyricDiagnosticSeverity.warning,
              code: 'ASS_MALFORMED_DIALOGUE',
              message: 'Dialogue line has fewer fields than Format header',
            ),
          );
          continue;
        }

        final startIdx = formatFields.indexOf('start');
        final endIdx = formatFields.indexOf('end');
        final styleIdx = formatFields.indexOf('style');
        final textIdx = formatFields.indexOf('text');
        if (startIdx < 0 || endIdx < 0 || textIdx < 0) continue;

        final startTime = parseAssTimestamp(fields[startIdx].trim());
        final endTime = parseAssTimestamp(fields[endIdx].trim());
        if (startTime == null || endTime == null) {
          diagnostics.add(
            LyricFormatDiagnostic(
              lineNumber: lineNo,
              severity: LyricDiagnosticSeverity.warning,
              code: 'ASS_INVALID_TIMESTAMP',
              message:
                  'Could not parse ASS timestamps "${fields[startIdx]}" -> "${fields[endIdx]}"',
            ),
          );
          continue;
        }

        final styleName = styleIdx >= 0 ? fields[styleIdx].trim() : '';
        final isChorus = styleName.toLowerCase().contains('chorus');
        final rawText = fields[textIdx];

        final parsedText = _parseAssTextAndKaraoke(
          rawText: rawText,
          lineStart: startTime,
          lineEnd: endTime,
        );
        if (parsedText.plainText.isEmpty) continue;

        lines.add(
          LyricLine(
            text: parsedText.plainText,
            startTime: startTime,
            endTime: endTime > startTime
                ? endTime
                : startTime + const Duration(milliseconds: 200),
            isChorus: isChorus,
            words: parsedText.words,
            confidenceSource: LyricConfidenceSource.unscored,
            confidence: unscoredConfidencePlaceholder,
          ),
        );
      }
    }

    lines.sort((a, b) => a.startTime.compareTo(b.startTime));

    final metadata = LyricFormatMetadata(
      title: title,
      author: author,
      language: language,
      extraTags: extraTags,
    );

    return LyricParseResult(
      document: LyricDocument(
        language: language ?? defaultLanguage,
        lines: lines,
        metadata: metadata.toDocumentMetadata(),
      ),
      detectedFormat: LyricFileFormat.ass,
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
    final shift = options.applyGlobalOffset
        ? (meta.offset ?? document.globalOffset)
        : null;

    final out = <String>[
      '[Script Info]',
      'ScriptType: v4.00+',
      'Title: ${meta.title ?? 'ElysiumPlayer Karaoke Lyrics'}',
      if (meta.author != null && meta.author!.isNotEmpty)
        'Original Script: ${meta.author}',
      if ((meta.language ?? document.language).isNotEmpty &&
          (meta.language ?? document.language) != 'und')
        'Language: ${meta.language ?? document.language}',
      'PlayResX: ${stylePreset.playResX}',
      'PlayResY: ${stylePreset.playResY}',
      'WrapStyle: 0',
      'ScaledBorderAndShadow: yes',
      '',
      '[V4+ Styles]',
      'Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, '
          'OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, '
          'ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, '
          'Alignment, MarginL, MarginR, MarginV, Encoding',
      'Style: ${stylePreset.defaultStyleName},${stylePreset.fontName},'
          '${stylePreset.fontSize},${stylePreset.primaryColor},'
          '${stylePreset.secondaryColor},${stylePreset.outlineColor},'
          '${stylePreset.backColor},0,0,0,0,100,100,0,0,1,3,1,2,40,40,60,1',
      'Style: ${stylePreset.chorusStyleName},${stylePreset.fontName},'
          '${stylePreset.fontSize},${stylePreset.primaryColor},'
          '${stylePreset.secondaryColor},${stylePreset.outlineColor},'
          '${stylePreset.backColor},-1,0,0,0,100,100,0,0,1,3,1,2,40,40,60,1',
      '',
      '[Events]',
      'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text',
    ];

    for (final line in document.lines) {
      final start = LyricFormatRegistry.applyOffset(line.startTime, shift);
      final end = LyricFormatRegistry.applyOffset(line.endTime, shift);
      final style = line.isChorus
          ? stylePreset.chorusStyleName
          : stylePreset.defaultStyleName;

      final textPayload = options.includeWordTimings && line.words.isNotEmpty
          ? _serializeKaraokeWords(line.words, start, shift)
          : _escapeAssText(line.text);

      out.add(
        'Dialogue: 0,${formatAssTimestamp(start)},${formatAssTimestamp(end)},'
        '$style,,0,0,0,,$textPayload',
      );
    }

    return out.join(sep);
  }

  /// Parses an ASS timestamp (`H:MM:SS.cc`) into a [Duration].
  static Duration? parseAssTimestamp(String raw) {
    final m = _assTimeRegex.firstMatch(raw.trim());
    if (m == null) return null;
    final hours = int.parse(m.group(1)!);
    final minutes = int.parse(m.group(2)!);
    final seconds = int.parse(m.group(3)!);
    final frac = m.group(4)!;
    final ms = frac.length == 2 ? int.parse(frac) * 10 : int.parse(frac);
    return Duration(
      hours: hours,
      minutes: minutes,
      seconds: seconds,
      milliseconds: ms,
    );
  }

  /// Formats a [Duration] into ASS `H:MM:SS.cc` notation.
  static String formatAssTimestamp(Duration d) {
    final safe = d < Duration.zero ? Duration.zero : d;
    final totalCs = (safe.inMilliseconds / 10).round();
    final hours = totalCs ~/ 360000;
    final minutes = (totalCs % 360000) ~/ 6000;
    final seconds = (totalCs % 6000) ~/ 100;
    final cs = totalCs % 100;
    return '$hours:${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}.'
        '${cs.toString().padLeft(2, '0')}';
  }

  String _serializeKaraokeWords(
    List<LyricWordTiming> words,
    Duration lineStart,
    Duration? shift,
  ) {
    final buf = StringBuffer();
    final tag = stylePreset.karaokeTagStyle.tag;
    var cursor = lineStart;

    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      final wStart = LyricFormatRegistry.applyOffset(w.start, shift);
      final wEnd = LyricFormatRegistry.applyOffset(w.end, shift);

      if (wStart > cursor) {
        final gapCs = ((wStart - cursor).inMilliseconds / 10).round();
        if (gapCs > 0) {
          buf.write('{$tag$gapCs}');
          cursor = wStart;
        }
      }

      final durMs = math.max(10, (wEnd - wStart).inMilliseconds);
      final durCs = math.max(1, (durMs / 10).round());
      final escaped = _escapeAssText(w.text);
      final trailingSpace =
          i + 1 < words.length &&
              !w.text.endsWith(' ') &&
              !words[i + 1].text.startsWith(' ') &&
              _needsSpace(w.text, words[i + 1].text)
          ? ' '
          : '';
      buf.write('{$tag$durCs}$escaped$trailingSpace');
      cursor = wEnd > cursor
          ? wEnd
          : cursor + Duration(milliseconds: durCs * 10);
    }

    return buf.toString();
  }

  ({String plainText, List<LyricWordTiming> words}) _parseAssTextAndKaraoke({
    required String rawText,
    required Duration lineStart,
    required Duration lineEnd,
  }) {
    final matches = _overrideBlockRegex.allMatches(rawText).toList();
    if (matches.isEmpty) {
      return (plainText: _unescapeAssText(rawText).trim(), words: const []);
    }

    final words = <LyricWordTiming>[];
    final plainBuf = StringBuffer();
    var cursor = lineStart;
    var foundKaraokeTag = false;
    var textPos = 0;

    for (var i = 0; i < matches.length; i++) {
      final m = matches[i];
      if (m.start > textPos) {
        final before = _unescapeAssText(rawText.substring(textPos, m.start));
        plainBuf.write(before);
      }

      final tagBody = m.group(1)!;
      final nextStart = i + 1 < matches.length
          ? matches[i + 1].start
          : rawText.length;
      final chunk = _unescapeAssText(rawText.substring(m.end, nextStart));

      final kMatches = _karaokeTagRegex.allMatches(tagBody).toList();
      if (kMatches.isNotEmpty) {
        foundKaraokeTag = true;
        var totalCs = 0;
        for (final km in kMatches) {
          totalCs += int.parse(km.group(1)!);
        }
        final dur = Duration(milliseconds: totalCs * 10);
        final wordEnd = cursor + dur;
        final trimmed = chunk.trim();
        if (trimmed.isNotEmpty) {
          words.add(
            LyricWordTiming(
              text: trimmed,
              start: cursor,
              end: wordEnd <= lineEnd ? wordEnd : lineEnd,
            ),
          );
        }
        cursor = wordEnd;
      }

      plainBuf.write(chunk);
      textPos = nextStart;
    }

    return (
      plainText: plainBuf.toString().replaceAll(RegExp(r'\s+'), ' ').trim(),
      words: foundKaraokeTag ? words : const [],
    );
  }

  static List<String> _splitAssFields(String payload, int fieldCount) {
    final result = <String>[];
    var start = 0;
    for (var i = 0; i < fieldCount - 1; i++) {
      final comma = payload.indexOf(',', start);
      if (comma < 0) break;
      result.add(payload.substring(start, comma));
      start = comma + 1;
    }
    result.add(payload.substring(start));
    return result;
  }

  static String _escapeAssText(String text) =>
      text.replaceAll('\r\n', r'\N').replaceAll('\n', r'\N');

  static String _unescapeAssText(String text) =>
      text.replaceAll(r'\N', ' ').replaceAll(r'\n', ' ').replaceAll(r'\h', ' ');

  static bool _needsSpace(String a, String b) {
    if (a.isEmpty || b.isEmpty) return false;
    final last = a.runes.last;
    final first = b.runes.first;
    final isAsciiA = (last >= 0x21 && last <= 0x7E);
    final isAsciiB = (first >= 0x21 && first <= 0x7E);
    return isAsciiA && isAsciiB;
  }
}
