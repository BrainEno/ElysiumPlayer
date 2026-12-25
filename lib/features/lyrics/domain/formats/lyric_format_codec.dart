import '../../../project/domain/models/lyric_document.dart';
import 'ass_karaoke_codec.dart';
import 'enhanced_lrc_codec.dart';
import 'lyric_format_capabilities.dart';
import 'srt_and_vtt_codec.dart';
import 'ttml_lyric_codec.dart';

/// Supported bidirectional lyric and subtitle file formats.
enum LyricFileFormat {
  /// Standard line-timed LRC (`[mm:ss.xx]text`).
  lrc('.lrc', 'LRC', supportsWordTiming: false),

  /// Enhanced LRC with inline `<mm:ss.xx>` karaoke word timestamps.
  enhancedLrc('.lrc', 'Enhanced LRC', supportsWordTiming: true),

  /// Advanced SubStation Alpha with `\kf`/`\ko`/`\k` karaoke sweep tags.
  ass('.ass', 'ASS Karaoke', supportsWordTiming: true),

  /// SubRip subtitle format (`HH:MM:SS,mmm --> HH:MM:SS,mmm`).
  srt('.srt', 'SubRip (SRT)', supportsWordTiming: false),

  /// WebVTT subtitle format with optional inline cue timestamps.
  vtt('.vtt', 'WebVTT', supportsWordTiming: true),

  /// W3C Timed Text Markup Language / Apple Music word-timed XML lyrics.
  ttml('.ttml', 'TTML (XML)', supportsWordTiming: true);

  final String defaultExtension;
  final String displayName;
  final bool supportsWordTiming;

  const LyricFileFormat(
    this.defaultExtension,
    this.displayName, {
    required this.supportsWordTiming,
  });
}

/// Severity of a non-fatal diagnostic emitted while parsing a lyric file.
enum LyricDiagnosticSeverity { info, warning, error }

/// A single structured parser/validator diagnostic pointing to a source line.
class LyricFormatDiagnostic {
  final int lineNumber;
  final LyricDiagnosticSeverity severity;
  final String code;
  final String message;

  const LyricFormatDiagnostic({
    required this.lineNumber,
    required this.severity,
    required this.code,
    required this.message,
  });

  Map<String, Object?> toJson() => {
    'lineNumber': lineNumber,
    'severity': severity.name,
    'code': code,
    'message': message,
  };
}

/// Song-level metadata parsed from or written into lyric headers.
class LyricFormatMetadata {
  final String? title;
  final String? artist;
  final String? album;
  final String? author;
  final String? language;
  final Duration? offset;
  final Map<String, String> extraTags;

  const LyricFormatMetadata({
    this.title,
    this.artist,
    this.album,
    this.author,
    this.language,
    this.offset,
    this.extraTags = const {},
  });

  Map<String, dynamic> toDocumentMetadata() => {
    if (title != null && title!.isNotEmpty) 'title': title,
    if (artist != null && artist!.isNotEmpty) 'artist': artist,
    if (album != null && album!.isNotEmpty) 'album': album,
    if (author != null && author!.isNotEmpty) 'author': author,
    if (extraTags.isNotEmpty) 'formatTags': Map<String, String>.of(extraTags),
  };

  factory LyricFormatMetadata.fromDocument(LyricDocument doc) {
    final m = doc.metadata;
    final rawExtra = m['formatTags'];
    final extra = <String, String>{};
    if (rawExtra is Map) {
      for (final entry in rawExtra.entries) {
        if (entry.key is String && entry.value is String) {
          extra[entry.key as String] = entry.value as String;
        }
      }
    }
    return LyricFormatMetadata(
      title: m['title'] as String?,
      artist: m['artist'] as String?,
      album: m['album'] as String?,
      author: m['author'] as String?,
      language: doc.language.isNotEmpty ? doc.language : null,
      offset: doc.globalOffset,
      extraTags: extra,
    );
  }
}

/// Output of [LyricFormatCodec.parse].
class LyricParseResult {
  final LyricDocument document;
  final LyricFileFormat detectedFormat;
  final LyricFormatMetadata metadata;
  final List<LyricFormatDiagnostic> diagnostics;

  const LyricParseResult({
    required this.document,
    required this.detectedFormat,
    required this.metadata,
    this.diagnostics = const [],
  });

  bool get hasErrors =>
      diagnostics.any((d) => d.severity == LyricDiagnosticSeverity.error);

  bool get hasWordTimings =>
      document.lines.any((line) => line.words.isNotEmpty);

  int get warningCount => diagnostics
      .where((d) => d.severity == LyricDiagnosticSeverity.warning)
      .length;
}

/// Shared options controlling lyric serialization across formats.
class LyricSerializeOptions {
  /// Optional metadata overrides (defaults to fields in [LyricDocument.metadata]).
  final LyricFormatMetadata? metadata;

  /// Whether to emit word-level karaoke timing when the format supports it and
  /// lines carry [LyricLine.words].
  final bool includeWordTimings;

  /// Whether to bake [LyricDocument.globalOffset] into serialized timestamps
  /// rather than keeping it only as a header tag.
  final bool applyGlobalOffset;

  /// Line ending style (`\n` or `\r\n`).
  final String lineSeparator;

  /// Default duration assigned to trailing LRC lines whose endTime equals startTime.
  final Duration defaultTailDuration;

  const LyricSerializeOptions({
    this.metadata,
    this.includeWordTimings = true,
    this.applyGlobalOffset = false,
    this.lineSeparator = '\n',
    this.defaultTailDuration = const Duration(seconds: 4),
  });
}

/// Abstract bidirectional codec for a specific lyric/subtitle file format.
abstract class LyricFormatCodec {
  LyricFileFormat get format;

  LyricParseResult parse(String input, {String defaultLanguage = 'und'});

  String serialize(
    LyricDocument document, {
    LyricSerializeOptions options = const LyricSerializeOptions(),
  });
}

/// Central registry for format sniffing, parsing, serialization, and lossless
/// cross-format conversion across LRC, Enhanced LRC, ASS, SRT, WebVTT, and TTML.
class LyricFormatRegistry {
  final EnhancedLrcCodec lrcCodec;
  final AssKaraokeCodec assCodec;
  final SrtLyricCodec srtCodec;
  final WebVttLyricCodec vttCodec;
  final TtmlLyricCodec ttmlCodec;

  const LyricFormatRegistry({
    this.lrcCodec = const EnhancedLrcCodec(),
    this.assCodec = const AssKaraokeCodec(),
    this.srtCodec = const SrtLyricCodec(),
    this.vttCodec = const WebVttLyricCodec(),
    this.ttmlCodec = const TtmlLyricCodec(),
  });

  /// Returns the codec for [format].
  LyricFormatCodec codecFor(LyricFileFormat format) {
    switch (format) {
      case LyricFileFormat.lrc:
        return EnhancedLrcCodec(
          preferEnhancedOutput: false,
          defaultTailDuration: lrcCodec.defaultTailDuration,
        );
      case LyricFileFormat.enhancedLrc:
        return lrcCodec;
      case LyricFileFormat.ass:
        return assCodec;
      case LyricFileFormat.srt:
        return srtCodec;
      case LyricFileFormat.vtt:
        return vttCodec;
      case LyricFileFormat.ttml:
        return ttmlCodec;
    }
  }

  /// Detects [LyricFileFormat] from file extension and/or raw content.
  LyricFileFormat detectFormat({String? fileName, String? content}) {
    final trimmed = content != null ? stripUtf8Bom(content).trimLeft() : '';

    if (trimmed.isNotEmpty) {
      if (trimmed.startsWith('WEBVTT')) return LyricFileFormat.vtt;
      if (trimmed.startsWith('<?xml') ||
          trimmed.contains('<tt ') ||
          trimmed.contains('<tt>')) {
        return LyricFileFormat.ttml;
      }
      if (trimmed.contains('[Script Info]') ||
          trimmed.contains('[Events]') ||
          trimmed.contains('Dialogue:')) {
        return LyricFileFormat.ass;
      }
      if (RegExp(
        r'\d{2}:\d{2}:\d{2},\d{3}\s*-->\s*\d{2}:\d{2}:\d{2},\d{3}',
      ).hasMatch(trimmed)) {
        return LyricFileFormat.srt;
      }
      if (RegExp(
        r'\d{2}:\d{2}(?::\d{2})?\.\d{3}\s*-->\s*\d{2}:\d{2}(?::\d{2})?\.\d{3}',
      ).hasMatch(trimmed)) {
        return LyricFileFormat.vtt;
      }
      if (RegExp(r'<\d{1,2}:\d{2}[.:]\d{2,3}>').hasMatch(trimmed)) {
        return LyricFileFormat.enhancedLrc;
      }
      if (RegExp(r'\[\d{1,2}:\d{2}[.:]\d{2,3}\]').hasMatch(trimmed)) {
        return LyricFileFormat.lrc;
      }
    }

    if (fileName != null && fileName.isNotEmpty) {
      final lower = fileName.toLowerCase();
      if (lower.endsWith('.ass') || lower.endsWith('.ssa')) {
        return LyricFileFormat.ass;
      }
      if (lower.endsWith('.srt')) return LyricFileFormat.srt;
      if (lower.endsWith('.vtt')) return LyricFileFormat.vtt;
      if (lower.endsWith('.ttml') || lower.endsWith('.xml')) {
        return LyricFileFormat.ttml;
      }
      if (lower.endsWith('.elrc')) return LyricFileFormat.enhancedLrc;
      if (lower.endsWith('.lrc')) return LyricFileFormat.lrc;
    }

    return LyricFileFormat.lrc;
  }

  /// Auto-detects format and parses [content] into a [LyricParseResult].
  LyricParseResult parseAuto(
    String content, {
    String? fileName,
    String defaultLanguage = 'und',
  }) {
    final detected = detectFormat(fileName: fileName, content: content);
    return codecFor(detected).parse(content, defaultLanguage: defaultLanguage);
  }

  /// Converts raw lyric text from [sourceFormat] (or auto-detected) into
  /// [targetFormat] in one step and explicitly reports any attribute loss
  /// caused by format capability differences (never silently drops data).
  ({
    LyricParseResult parsed,
    String serialized,
    LyricFileFormat sourceFormat,
    LyricFileFormat targetFormat,
    List<LyricConversionLoss> losses,
  })
  convertWithReport({
    required String content,
    required LyricFileFormat targetFormat,
    LyricFileFormat? sourceFormat,
    String? fileName,
    String defaultLanguage = 'und',
    LyricSerializeOptions options = const LyricSerializeOptions(),
  }) {
    final resolvedSource =
        sourceFormat ?? detectFormat(fileName: fileName, content: content);
    final parsed = codecFor(
      resolvedSource,
    ).parse(content, defaultLanguage: defaultLanguage);
    final mergedMeta = options.metadata ?? parsed.metadata;
    final mergedOptions = LyricSerializeOptions(
      metadata: mergedMeta,
      includeWordTimings: options.includeWordTimings,
      applyGlobalOffset: options.applyGlobalOffset,
      lineSeparator: options.lineSeparator,
      defaultTailDuration: options.defaultTailDuration,
    );
    final losses = LyricFormatCapabilities.detectDataLosses(
      document: parsed.document,
      targetFormat: targetFormat,
      metadata: mergedMeta,
      includeWordTimings: mergedOptions.includeWordTimings,
    );
    final serialized = codecFor(
      targetFormat,
    ).serialize(parsed.document, options: mergedOptions);
    return (
      parsed: parsed,
      serialized: serialized,
      sourceFormat: resolvedSource,
      targetFormat: targetFormat,
      losses: losses,
    );
  }

  /// Converts raw lyric text from [sourceFormat] (or auto-detected) into
  /// [targetFormat] in one step.
  ({LyricParseResult parsed, String serialized}) convert({
    required String content,
    required LyricFileFormat targetFormat,
    LyricFileFormat? sourceFormat,
    String? fileName,
    String defaultLanguage = 'und',
    LyricSerializeOptions options = const LyricSerializeOptions(),
  }) {
    final report = convertWithReport(
      content: content,
      targetFormat: targetFormat,
      sourceFormat: sourceFormat,
      fileName: fileName,
      defaultLanguage: defaultLanguage,
      options: options,
    );
    return (parsed: report.parsed, serialized: report.serialized);
  }

  /// Strips a leading UTF-8 BOM (`\uFEFF`) if present.
  static String stripUtf8Bom(String input) =>
      input.startsWith('\uFEFF') ? input.substring(1) : input;

  /// Shifts [time] by [offset], clamping to [Duration.zero].
  static Duration applyOffset(Duration time, Duration? offset) {
    if (offset == null || offset == Duration.zero) return time;
    final shifted = time + offset;
    return shifted < Duration.zero ? Duration.zero : shifted;
  }
}
