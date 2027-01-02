import '../../../project/domain/models/lyric_document.dart';
import '../models/transcription_models.dart';

/// Movie dialogue recognition preset and subtitle post-processor (#626).
///
/// Unlike music lyrics:
/// - Skips Demucs vocal separation (slow on 2-hour films and hurts whispered dialogue).
/// - Uses Whisper single-engine (`whisperOnly`) with [WhisperDecodingProfile.standard]
///   so cross-window dialogue context is preserved across 99 languages (e.g. `cs`, `fr`).
/// - Normalizes cue durations (split >7s multi-sentence cues, clamp tiny cues),
///   deduplicates chunk-overlap repeats, filters obvious silence-loop hallucinations,
///   and assigns deterministic `sub-0001` IDs for MCP & manual translation backfill.
class MovieSubtitlePostProcessor {
  const MovieSubtitlePostProcessor();

  static const Duration minCueDuration = Duration(milliseconds: 800);
  static const Duration maxCueDuration = Duration(milliseconds: 7000);
  static const Duration overlapDedupWindow = Duration(milliseconds: 1800);

  /// Derives a movie-dialogue [TranscriptionConfig] from the user's base config.
  static TranscriptionConfig buildMovieDialogueConfig(
    TranscriptionConfig base, {
    required String language,
  }) {
    final normalizedLang = language.trim().isEmpty
        ? 'auto'
        : language.trim().toLowerCase();
    return base.copyWith(
      mode: TranscriptionMode.whisperOnly,
      whisperDecodingProfile: WhisperDecodingProfile.standard,
      vocalSeparation: VocalSeparationPreference.off,
      vocalGapFill: VocalGapFillPreference.off,
      language: normalizedLang,
    );
  }

  /// Cleans, deduplicates, splits overly long cues, and assigns deterministic
  /// `sub-0001` line IDs.
  static List<LyricLine> normalize(List<LyricLine> rawLines) {
    if (rawLines.isEmpty) return const <LyricLine>[];

    final sorted = [...rawLines]
      ..sort((a, b) => a.startTime.compareTo(b.startTime));

    // 1. Filter empty / punctuation-only / obvious silence-loop hallucinations.
    final cleaned = <LyricLine>[];
    for (final line in sorted) {
      final text = _collapseSpaces(line.text);
      if (text.isEmpty || _isPurePunctuation(text)) continue;
      if (_isObviousLoopHallucination(text)) continue;
      cleaned.add(line.copyWith(text: text));
    }

    // 2. Deduplicate near-identical overlapping lines (common at chunk boundaries)
    //    and drop 4+ consecutive identical short-phrase repeats.
    final deduped = <LyricLine>[];
    var consecutiveSameCount = 0;
    for (final line in cleaned) {
      if (deduped.isNotEmpty) {
        final prev = deduped.last;
        final prevNorm = _normalizeForCompare(prev.text);
        final currNorm = _normalizeForCompare(line.text);
        final nearBoundary =
            (line.startTime - prev.startTime).abs() <= overlapDedupWindow ||
            line.startTime <= prev.endTime;

        if (prevNorm == currNorm) {
          if (nearBoundary) {
            // Merge overlapping duplicate from chunk overlap.
            final mergedEnd = line.endTime > prev.endTime
                ? line.endTime
                : prev.endTime;
            deduped[deduped.length - 1] = prev.copyWith(endTime: mergedEnd);
            continue;
          }
          consecutiveSameCount++;
          if (consecutiveSameCount >= 3 && currNorm.length <= 24) {
            // Suppress Whisper silence hallucination loops.
            continue;
          }
        } else {
          consecutiveSameCount = 0;
        }
      }
      deduped.add(line);
    }

    // 3. Split overly long (>7s) multi-sentence cues proportionally.
    final split = <LyricLine>[];
    for (final line in deduped) {
      final duration = line.endTime - line.startTime;
      if (duration > maxCueDuration) {
        split.addAll(_splitLongCue(line));
      } else {
        split.add(line);
      }
    }

    // 4. Enforce non-overlapping monotonic timestamps + minimum readable duration
    //    and assign deterministic `sub-0001` IDs.
    final result = <LyricLine>[];
    for (var i = 0; i < split.length; i++) {
      final current = split[i];
      var start = current.startTime < Duration.zero
          ? Duration.zero
          : current.startTime;
      if (result.isNotEmpty && start < result.last.endTime) {
        start = result.last.endTime;
      }
      var end = current.endTime > start
          ? current.endTime
          : start + minCueDuration;
      if (end - start < minCueDuration) {
        end = start + minCueDuration;
      }
      if (i + 1 < split.length && end > split[i + 1].startTime) {
        final nextStart = split[i + 1].startTime;
        if (nextStart > start + const Duration(milliseconds: 200)) {
          end = nextStart;
        }
      }

      final id = 'sub-${(i + 1).toString().padLeft(4, '0')}';
      result.add(current.copyWith(id: id, startTime: start, endTime: end));
    }

    return List<LyricLine>.unmodifiable(result);
  }

  static List<LyricLine> _splitLongCue(LyricLine line) {
    final sentences = _splitBySentencePunctuation(line.text);
    if (sentences.length <= 1) return <LyricLine>[line];

    final totalChars = sentences.fold<int>(0, (sum, s) => sum + s.length);
    if (totalChars == 0) return <LyricLine>[line];

    final totalMs = (line.endTime - line.startTime).inMilliseconds;
    final parts = <LyricLine>[];
    var cursorMs = line.startTime.inMilliseconds;

    for (var i = 0; i < sentences.length; i++) {
      final sentence = sentences[i];
      final isLast = i == sentences.length - 1;
      final shareMs = isLast
          ? line.endTime.inMilliseconds - cursorMs
          : ((totalMs * sentence.length) / totalChars).round().clamp(
              minCueDuration.inMilliseconds,
              totalMs,
            );
      final endMs = isLast
          ? line.endTime.inMilliseconds
          : (cursorMs + shareMs).clamp(
              cursorMs + 200,
              line.endTime.inMilliseconds,
            );
      parts.add(
        line.copyWith(
          text: sentence,
          startTime: Duration(milliseconds: cursorMs),
          endTime: Duration(milliseconds: endMs),
        ),
      );
      cursorMs = endMs;
    }
    return parts;
  }

  static List<String> _splitBySentencePunctuation(String text) {
    final matches = RegExp(r'[^.?!。？！]+(?:[.?!。？！]+|$)').allMatches(text);
    final raw = <String>[
      for (final m in matches)
        if (m.group(0)!.trim().isNotEmpty) m.group(0)!.trim(),
    ];
    if (raw.length <= 1) return raw;

    // Merge tiny trailing fragments (< 6 chars) back into the previous sentence.
    final merged = <String>[];
    for (final segment in raw) {
      if (merged.isNotEmpty && segment.length < 6) {
        merged[merged.length - 1] = '${merged.last} $segment';
      } else {
        merged.add(segment);
      }
    }
    return merged;
  }

  static String _collapseSpaces(String text) =>
      text.replaceAll(RegExp(r'\s+'), ' ').trim();

  static bool _isPurePunctuation(String text) =>
      RegExp(r'^[\p{P}\p{S}\s♪♫]+$', unicode: true).hasMatch(text);

  static bool _isObviousLoopHallucination(String text) {
    // e.g. "la la la la la la" or "tak, tak, tak, tak, tak, tak"
    final tokens = text
        .toLowerCase()
        .split(RegExp(r'[\s,，。.!?？！]+'))
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.length < 6) return false;
    final unique = tokens.toSet();
    return unique.length == 1;
  }

  static String _normalizeForCompare(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r'[\p{P}\p{S}\s]+', unicode: true), '');
}
