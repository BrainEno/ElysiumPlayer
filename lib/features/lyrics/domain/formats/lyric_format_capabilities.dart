import '../../../project/domain/models/lyric_document.dart';
import 'lyric_format_codec.dart';

/// Data attributes whose preservation varies across lyric/subtitle formats.
enum LyricDataAttribute {
  lineTiming,
  wordTiming,
  songMetadata,
  language,
  chorusMarker,
  multilineText,
}

/// Format-specific capability descriptor for the 6 supported lyric formats.
class LyricFormatCapability {
  final LyricFileFormat format;
  final bool supportsLineTiming;
  final bool supportsWordTiming;
  final bool supportsSongMetadata;
  final bool supportsLanguage;
  final bool supportsChorusMarker;
  final bool supportsMultilineText;

  const LyricFormatCapability({
    required this.format,
    required this.supportsLineTiming,
    required this.supportsWordTiming,
    required this.supportsSongMetadata,
    required this.supportsLanguage,
    required this.supportsChorusMarker,
    required this.supportsMultilineText,
  });

  bool supports(LyricDataAttribute attribute) {
    switch (attribute) {
      case LyricDataAttribute.lineTiming:
        return supportsLineTiming;
      case LyricDataAttribute.wordTiming:
        return supportsWordTiming;
      case LyricDataAttribute.songMetadata:
        return supportsSongMetadata;
      case LyricDataAttribute.language:
        return supportsLanguage;
      case LyricDataAttribute.chorusMarker:
        return supportsChorusMarker;
      case LyricDataAttribute.multilineText:
        return supportsMultilineText;
    }
  }
}

/// Authoritative capability matrix for all 6 supported lyric formats.
abstract final class LyricFormatCapabilities {
  static const Map<LyricFileFormat, LyricFormatCapability> matrix = {
    LyricFileFormat.lrc: LyricFormatCapability(
      format: LyricFileFormat.lrc,
      supportsLineTiming: true,
      supportsWordTiming: false,
      supportsSongMetadata: true,
      supportsLanguage: false,
      supportsChorusMarker: false,
      supportsMultilineText: false,
    ),
    LyricFileFormat.enhancedLrc: LyricFormatCapability(
      format: LyricFileFormat.enhancedLrc,
      supportsLineTiming: true,
      supportsWordTiming: true,
      supportsSongMetadata: true,
      supportsLanguage: false,
      supportsChorusMarker: false,
      supportsMultilineText: false,
    ),
    LyricFileFormat.ass: LyricFormatCapability(
      format: LyricFileFormat.ass,
      supportsLineTiming: true,
      supportsWordTiming: true,
      supportsSongMetadata: true,
      supportsLanguage: true,
      supportsChorusMarker: true,
      supportsMultilineText: true,
    ),
    LyricFileFormat.srt: LyricFormatCapability(
      format: LyricFileFormat.srt,
      supportsLineTiming: true,
      supportsWordTiming: false,
      supportsSongMetadata: false,
      supportsLanguage: false,
      supportsChorusMarker: false,
      supportsMultilineText: true,
    ),
    LyricFileFormat.vtt: LyricFormatCapability(
      format: LyricFileFormat.vtt,
      supportsLineTiming: true,
      supportsWordTiming: true,
      supportsSongMetadata: false,
      supportsLanguage: false,
      supportsChorusMarker: false,
      supportsMultilineText: true,
    ),
    LyricFileFormat.ttml: LyricFormatCapability(
      format: LyricFileFormat.ttml,
      supportsLineTiming: true,
      supportsWordTiming: true,
      supportsSongMetadata: true,
      supportsLanguage: true,
      supportsChorusMarker: true,
      supportsMultilineText: true,
    ),
  };

  static LyricFormatCapability of(LyricFileFormat format) => matrix[format]!;

  /// Evaluates whether [attribute] can be preserved losslessly when converting
  /// from [source] to [target].
  static bool canPreserve(
    LyricFileFormat source,
    LyricFileFormat target,
    LyricDataAttribute attribute,
  ) {
    final s = of(source).supports(attribute);
    final t = of(target).supports(attribute);
    return !s || t;
  }

  /// Inspects a concrete [document] and [metadata] to detect every attribute
  /// that is present in the source document but cannot be faithfully encoded by
  /// [targetFormat] (never silently drops information).
  static List<LyricConversionLoss> detectDataLosses({
    required LyricDocument document,
    required LyricFileFormat targetFormat,
    LyricFormatMetadata? metadata,
    bool includeWordTimings = true,
  }) {
    final cap = of(targetFormat);
    final meta = metadata ?? LyricFormatMetadata.fromDocument(document);
    final losses = <LyricConversionLoss>[];

    final timedWordLines = document.lines
        .where((l) => l.words.isNotEmpty)
        .length;
    if (timedWordLines > 0 &&
        (!cap.supportsWordTiming || !includeWordTimings)) {
      losses.add(
        LyricConversionLoss(
          attribute: LyricDataAttribute.wordTiming,
          code: 'LOSS_WORD_TIMING',
          affectedCount: timedWordLines,
          message:
              '${targetFormat.displayName} does not preserve word-level timings '
              '($timedWordLines line(s) downgraded to line-level timing)',
        ),
      );
    }

    final hasMeta =
        (meta.title != null && meta.title!.isNotEmpty) ||
        (meta.artist != null && meta.artist!.isNotEmpty) ||
        (meta.album != null && meta.album!.isNotEmpty) ||
        (meta.author != null && meta.author!.isNotEmpty);
    if (hasMeta && !cap.supportsSongMetadata) {
      losses.add(
        LyricConversionLoss(
          attribute: LyricDataAttribute.songMetadata,
          code: 'LOSS_SONG_METADATA',
          affectedCount: 1,
          message:
              '${targetFormat.displayName} does not support structured song metadata headers',
        ),
      );
    }

    final lang = meta.language ?? document.language;
    if (lang.isNotEmpty && lang != 'und' && !cap.supportsLanguage) {
      losses.add(
        LyricConversionLoss(
          attribute: LyricDataAttribute.language,
          code: 'LOSS_LANGUAGE',
          affectedCount: 1,
          message:
              '${targetFormat.displayName} does not carry a document language tag ("$lang")',
        ),
      );
    }

    final chorusCount = document.lines.where((l) => l.isChorus).length;
    if (chorusCount > 0 && !cap.supportsChorusMarker) {
      losses.add(
        LyricConversionLoss(
          attribute: LyricDataAttribute.chorusMarker,
          code: 'LOSS_CHORUS_MARKER',
          affectedCount: chorusCount,
          message:
              '${targetFormat.displayName} does not support chorus role markers '
              '($chorusCount chorus line(s))',
        ),
      );
    }

    final multilineCount = document.lines
        .where((l) => l.text.contains('\n'))
        .length;
    if (multilineCount > 0 && !cap.supportsMultilineText) {
      losses.add(
        LyricConversionLoss(
          attribute: LyricDataAttribute.multilineText,
          code: 'LOSS_MULTILINE_TEXT',
          affectedCount: multilineCount,
          message:
              '${targetFormat.displayName} is single-line per timestamp '
              '($multilineCount multi-line lyric(s) flattened)',
        ),
      );
    }

    return losses;
  }
}

/// Structured report entry for an attribute lost during cross-format conversion.
class LyricConversionLoss {
  final LyricDataAttribute attribute;
  final String code;
  final int affectedCount;
  final String message;

  const LyricConversionLoss({
    required this.attribute,
    required this.code,
    required this.affectedCount,
    required this.message,
  });

  Map<String, Object?> toJson() => {
    'attribute': attribute.name,
    'code': code,
    'affectedCount': affectedCount,
    'message': message,
  };
}
