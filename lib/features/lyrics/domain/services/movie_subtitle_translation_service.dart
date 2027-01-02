import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/movie_subtitle_models.dart';
import '../formats/lyric_format_codec.dart';
import '../formats/srt_and_vtt_codec.dart';

/// One numbered batch of subtitle lines stripped of timestamps for LLM/Agent
/// translation without risking timecode corruption (#626).
class SubtitleTranslationBatch {
  const SubtitleTranslationBatch({
    required this.batchIndex,
    required this.totalBatches,
    required this.startIndex,
    required this.endIndex,
    required this.promptText,
    required this.linesText,
  });

  /// 0-based batch index.
  final int batchIndex;
  final int totalBatches;

  /// 1-based inclusive line numbers.
  final int startIndex;
  final int endIndex;

  /// System/user prompt instructions + film metadata + glossary.
  final String promptText;

  /// Numbered dialogue lines (`[0001] ...`).
  final String linesText;

  /// Combined ready-to-paste payload for Gemini / ChatGPT / external Agent.
  String get fullClipboardPayload => '$promptText\n\n$linesText';
}

/// Diagnostic report returned after parsing and backfilling pasted translations.
class SubtitleBackfillReport {
  const SubtitleBackfillReport({
    required this.updatedDocument,
    required this.matchedCount,
    required this.totalLines,
    required this.missingIndices,
    required this.extraIndices,
    required this.longLineWarnings,
  });

  final LyricDocument updatedDocument;
  final int matchedCount;
  final int totalLines;

  /// 1-based line indices that had no translation in the pasted text.
  final List<int> missingIndices;

  /// 1-based line indices present in the pasted text but out of document bounds.
  final List<int> extraIndices;

  /// 1-based line indices whose translation exceeds comfortable subtitle width.
  final List<int> longLineWarnings;
}

/// Contiguous range of untranslated subtitle lines for resumable translation.
class UntranslatedSubtitleRange {
  const UntranslatedSubtitleRange({
    required this.startIndex,
    required this.endIndex,
    required this.startLineId,
    required this.endLineId,
  });

  /// 1-based inclusive index.
  final int startIndex;
  final int endIndex;
  final String startLineId;
  final String endLineId;

  int get count => endIndex - startIndex + 1;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'startIndex': startIndex,
    'endIndex': endIndex,
    'startLineId': startLineId,
    'endLineId': endLineId,
    'count': count,
  };
}

/// Summary of subtitle translation progress on a [LyricDocument].
class SubtitleTranslationStatus {
  const SubtitleTranslationStatus({
    required this.totalLines,
    required this.translatedLines,
    required this.untranslatedRanges,
  });

  final int totalLines;
  final int translatedLines;
  final List<UntranslatedSubtitleRange> untranslatedRanges;

  int get untranslatedLines => totalLines - translatedLines;
  double get progress => totalLines == 0 ? 0.0 : translatedLines / totalLines;
}

/// Pure domain service for movie subtitle translation packs, backfill
/// validation, status computation, and `.srt` / `.vtt` bilingual export (#626).
class MovieSubtitleTranslationService {
  const MovieSubtitleTranslationService();

  static const int defaultBatchSize = 150;
  static const int maxRecommendedCjkChars = 36;
  static const int maxRecommendedLatinChars = 76;

  /// Ensures every line in [document] has a deterministic `sub-0001` ID.
  static LyricDocument ensureLineIds(LyricDocument document) {
    var changed = false;
    final updated = <LyricLine>[];
    for (var i = 0; i < document.lines.length; i++) {
      final line = document.lines[i];
      if (line.id != null && line.id!.trim().isNotEmpty) {
        updated.add(line);
      } else {
        changed = true;
        updated.add(line.copyWith(id: formatLineId(i + 1)));
      }
    }
    return changed ? document.copyWith(lines: updated) : document;
  }

  static String formatLineId(int oneBasedIndex) =>
      'sub-${oneBasedIndex.toString().padLeft(4, '0')}';

  static String formatBracketIndex(int oneBasedIndex) =>
      '[${oneBasedIndex.toString().padLeft(4, '0')}]';

  /// Splits [document] into numbered, timestamp-free batches ready to hand to
  /// Gemini / ChatGPT / external LLMs.
  static List<SubtitleTranslationBatch> exportTranslationBatches(
    LyricDocument document, {
    int batchSize = defaultBatchSize,
    SubtitleGlossary? glossary,
    String sourceLanguage = 'auto',
    String targetLanguage = 'zh',
  }) {
    if (document.lines.isEmpty) return const <SubtitleTranslationBatch>[];
    final safeBatchSize = batchSize.clamp(10, 500);
    final totalBatches =
        (document.lines.length + safeBatchSize - 1) ~/ safeBatchSize;
    final batches = <SubtitleTranslationBatch>[];

    for (var b = 0; b < totalBatches; b++) {
      final startZero = b * safeBatchSize;
      final endExclusive = (startZero + safeBatchSize).clamp(
        0,
        document.lines.length,
      );
      final prompt = buildTranslationPrompt(
        glossary: glossary,
        sourceLanguage: sourceLanguage,
        targetLanguage: targetLanguage,
        batchIndex: b,
        totalBatches: totalBatches,
        startIndex: startZero + 1,
        endIndex: endExclusive,
      );
      final linesBuffer = StringBuffer();
      for (var i = startZero; i < endExclusive; i++) {
        if (i > startZero) linesBuffer.writeln();
        linesBuffer.write(
          '${formatBracketIndex(i + 1)} ${document.lines[i].text}',
        );
      }
      batches.add(
        SubtitleTranslationBatch(
          batchIndex: b,
          totalBatches: totalBatches,
          startIndex: startZero + 1,
          endIndex: endExclusive,
          promptText: prompt,
          linesText: linesBuffer.toString(),
        ),
      );
    }
    return List<SubtitleTranslationBatch>.unmodifiable(batches);
  }

  /// Builds a concise, strict film-subtitle translation prompt template.
  static String buildTranslationPrompt({
    SubtitleGlossary? glossary,
    String sourceLanguage = 'auto',
    String targetLanguage = 'zh',
    int batchIndex = 0,
    int totalBatches = 1,
    int? startIndex,
    int? endIndex,
  }) {
    final targetName = targetLanguage.toLowerCase().startsWith('zh')
        ? '自然流畅的简体中文'
        : targetLanguage;
    final buf = StringBuffer()
      ..writeln('你是一位专业电影字幕译者，请将以下电影对白逐行翻译为$targetName。');
    if (glossary != null && !glossary.isEmpty) {
      buf.writeln();
      buf.writeln('影片信息：');
      if (glossary.filmTitle != null) {
        buf.writeln('- 片名：${glossary.filmTitle}');
      }
      if (glossary.director != null) {
        buf.writeln('- 导演：${glossary.director}');
      }
      if (glossary.year != null) {
        buf.writeln('- 年代：${glossary.year}');
      }
      if (sourceLanguage.isNotEmpty && sourceLanguage != 'auto') {
        buf.writeln('- 原声语种：$sourceLanguage');
      }
      if (glossary.styleNotes != null) {
        buf.writeln('- 风格要求：${glossary.styleNotes}');
      }
      if (glossary.terms.isNotEmpty) {
        buf.writeln('- 固定译名 / 术语表：');
        for (final entry in glossary.terms.entries) {
          buf.writeln('  * ${entry.key} -> ${entry.value}');
        }
      }
    }
    buf.writeln();
    buf.writeln('输出格式要求（务必严格遵守）：');
    buf.writeln('1. 每一行必须原样保留行首编号，格式为 `[0001] 译文`。');
    buf.writeln('2. 不要合并、删减或跳号，不要输出时间轴或额外解释文字。');
    buf.writeln('3. 口语化、贴合时代与人物身份，单行尽量简洁易读（中文建议不超过 28 字）。');
    if (totalBatches > 1 && startIndex != null && endIndex != null) {
      buf.writeln(
        '4. 当前为第 ${batchIndex + 1}/$totalBatches 批（第 $startIndex–$endIndex 行）。',
      );
    }
    return buf.toString().trimRight();
  }

  /// Parses numbered LLM output (`[0001] 译文`, `0001. 译文`, `1: 译文`) and
  /// writes translations onto [LyricLine.translation] without altering source
  /// text or timestamps.
  static SubtitleBackfillReport parseAndBackfillTranslations(
    LyricDocument document,
    String pastedResponse, {
    int? expectedStartIndex,
    int? expectedEndIndex,
  }) {
    final parsedMap = parseNumberedTranslations(pastedResponse);
    final total = document.lines.length;
    final extraIndices = <int>[];
    final longLineWarnings = <int>[];
    var matchedCount = 0;

    final updatedLines = <LyricLine>[];
    for (var i = 0; i < total; i++) {
      final oneBased = i + 1;
      final translated = parsedMap[oneBased];
      if (translated != null && translated.isNotEmpty) {
        matchedCount++;
        if (_isOverlongSubtitle(translated)) {
          longLineWarnings.add(oneBased);
        }
        updatedLines.add(document.lines[i].copyWith(translation: translated));
      } else {
        updatedLines.add(document.lines[i]);
      }
    }

    for (final idx in parsedMap.keys) {
      if (idx < 1 || idx > total) {
        extraIndices.add(idx);
      }
    }
    extraIndices.sort();

    final checkStart = (expectedStartIndex ?? 1).clamp(
      1,
      total == 0 ? 1 : total,
    );
    final checkEnd = (expectedEndIndex ?? total).clamp(0, total);
    final missingIndices = <int>[];
    for (var idx = checkStart; idx <= checkEnd; idx++) {
      if (!parsedMap.containsKey(idx)) {
        missingIndices.add(idx);
      }
    }

    return SubtitleBackfillReport(
      updatedDocument: document.copyWith(lines: updatedLines),
      matchedCount: matchedCount,
      totalLines: total,
      missingIndices: List<int>.unmodifiable(missingIndices),
      extraIndices: List<int>.unmodifiable(extraIndices),
      longLineWarnings: List<int>.unmodifiable(longLineWarnings),
    );
  }

  /// Extracts `1-based index -> translated text` from pasted LLM output.
  static Map<int, String> parseNumberedTranslations(String raw) {
    final result = <int, String>{};
    final lineRegex = RegExp(
      r'^\s*(?:\[(\d{1,5})\]|(\d{1,5})[.):：、])\s*(.+?)\s*$',
    );
    for (final rawLine in raw.replaceAll('\r\n', '\n').split('\n')) {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty || trimmed.startsWith('```')) continue;
      final match = lineRegex.firstMatch(trimmed);
      if (match == null) continue;
      final numStr = match.group(1) ?? match.group(2);
      final text = match.group(3)?.trim() ?? '';
      final index = int.tryParse(numStr ?? '');
      if (index != null && index > 0 && text.isNotEmpty) {
        result[index] = text;
      }
    }
    return result;
  }

  /// Computes translated / untranslated counts and contiguous missing ranges.
  static SubtitleTranslationStatus computeStatus(LyricDocument document) {
    var translated = 0;
    final ranges = <UntranslatedSubtitleRange>[];
    int? rangeStart;

    for (var i = 0; i < document.lines.length; i++) {
      final hasTrans =
          (document.lines[i].translation?.trim().isNotEmpty ?? false);
      if (hasTrans) {
        translated++;
        if (rangeStart != null) {
          final startIdx = rangeStart;
          final endIdx = i;
          ranges.add(
            UntranslatedSubtitleRange(
              startIndex: startIdx,
              endIndex: endIdx,
              startLineId:
                  document.lines[startIdx - 1].id ?? formatLineId(startIdx),
              endLineId: document.lines[endIdx - 1].id ?? formatLineId(endIdx),
            ),
          );
          rangeStart = null;
        }
      } else {
        rangeStart ??= i + 1;
      }
    }

    if (rangeStart != null) {
      final endIdx = document.lines.length;
      ranges.add(
        UntranslatedSubtitleRange(
          startIndex: rangeStart,
          endIndex: endIdx,
          startLineId:
              document.lines[rangeStart - 1].id ?? formatLineId(rangeStart),
          endLineId: document.lines[endIdx - 1].id ?? formatLineId(endIdx),
        ),
      );
    }

    return SubtitleTranslationStatus(
      totalLines: document.lines.length,
      translatedLines: translated,
      untranslatedRanges: List<UntranslatedSubtitleRange>.unmodifiable(ranges),
    );
  }

  /// Serializes [document] as `.srt` or `.vtt` in the requested [mode].
  static String serializeSubtitle(
    LyricDocument document, {
    LyricFileFormat format = LyricFileFormat.srt,
    MovieSubtitleExportMode mode =
        MovieSubtitleExportMode.bilingualTranslatedTop,
  }) {
    final projectedLines = <LyricLine>[
      for (final line in document.lines)
        line.copyWith(text: _composeExportText(line, mode)),
    ];
    final projectedDoc = document.copyWith(lines: projectedLines);
    return switch (format) {
      LyricFileFormat.vtt => const WebVttLyricCodec().serialize(projectedDoc),
      _ => const SrtLyricCodec().serialize(projectedDoc),
    };
  }

  /// Suggests a player-friendly sibling output path next to [sourceVideoPath]
  /// (e.g. `/movies/Daisies.1966.mkv` -> `/movies/Daisies.1966.zh-bilingual.srt`).
  static String? suggestOutputPath({
    String? sourceVideoPath,
    String? projectDirectory,
    String fallbackBaseName = 'subtitles',
    LyricFileFormat format = LyricFileFormat.srt,
    MovieSubtitleExportMode mode =
        MovieSubtitleExportMode.bilingualTranslatedTop,
    String targetLanguage = 'zh',
  }) {
    final ext = format == LyricFileFormat.vtt ? 'vtt' : 'srt';
    final suffix = mode.fileSuffix(targetLanguage);

    final video = sourceVideoPath?.trim();
    if (video != null && video.isNotEmpty) {
      final sep = video.contains(r'\') && !video.contains('/') ? r'\' : '/';
      final lastSep = video.lastIndexOf(sep);
      final dir = lastSep >= 0 ? video.substring(0, lastSep) : '';
      final fileName = lastSep >= 0 ? video.substring(lastSep + 1) : video;
      final dot = fileName.lastIndexOf('.');
      final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
      final prefix = dir.isEmpty ? '' : '$dir$sep';
      return '$prefix$stem.$suffix.$ext';
    }

    final dir = projectDirectory?.trim();
    if (dir != null && dir.isNotEmpty) {
      final sep = dir.contains(r'\') && !dir.contains('/') ? r'\' : '/';
      final cleanDir = dir.endsWith(sep)
          ? dir.substring(0, dir.length - 1)
          : dir;
      final safeBase = fallbackBaseName.trim().replaceAll(
        RegExp(r'[\\/:*?"<>|]+'),
        '_',
      );
      return '$cleanDir$sep${safeBase.isEmpty ? 'subtitles' : safeBase}.$suffix.$ext';
    }
    return null;
  }

  static String _composeExportText(
    LyricLine line,
    MovieSubtitleExportMode mode,
  ) {
    final orig = line.text.trim();
    final trans = line.translation?.trim() ?? '';
    return switch (mode) {
      MovieSubtitleExportMode.originalOnly => orig,
      MovieSubtitleExportMode.translatedOnly => trans.isNotEmpty ? trans : orig,
      MovieSubtitleExportMode.bilingualTranslatedTop =>
        trans.isNotEmpty ? '$trans\n$orig' : orig,
      MovieSubtitleExportMode.bilingualOriginalTop =>
        trans.isNotEmpty ? '$orig\n$trans' : orig,
    };
  }

  static bool _isOverlongSubtitle(String text) {
    final hasCjk = RegExp(
      r'[\u4E00-\u9FFF\u3040-\u30FF\uAC00-\uD7AF]',
    ).hasMatch(text);
    return hasCjk
        ? text.length > maxRecommendedCjkChars
        : text.length > maxRecommendedLatinChars;
  }
}
