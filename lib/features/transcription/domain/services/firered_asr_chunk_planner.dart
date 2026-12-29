import '../../../project/domain/models/lyric_document.dart';

/// Supported FireRedASR model variants and their documented hard input limits:
/// - `FireRedASR-AED`: up to 60 s (>60 s risks hallucination; >200 s triggers
///   positional encoding errors).
/// - `FireRedASR-LLM`: up to 30 s.
///
/// Production slicing targets 20-25 s chunks with a strict safety cap below
/// each variant's documented upper bound.
enum FireRedAsrVariant {
  aed(recommendedChunkSeconds: 25, hardMaxSeconds: 55),
  llm(recommendedChunkSeconds: 22, hardMaxSeconds: 28);

  final int recommendedChunkSeconds;
  final int hardMaxSeconds;

  const FireRedAsrVariant({
    required this.recommendedChunkSeconds,
    required this.hardMaxSeconds,
  });

  Duration get recommendedChunkDuration =>
      Duration(seconds: recommendedChunkSeconds);
  Duration get hardMaxDuration => Duration(seconds: hardMaxSeconds);
}

enum FireRedEnhancementReason {
  lowConfidenceMandarin,
  dualEngineDisagreement,
  uncoveredVocalGap,
}

/// One VAD-bounded audio slice scheduled for optional FireRedASR Mandarin
/// singing enhancement.
class FireRedAsrEnhancementChunk {
  final Duration start;
  final Duration end;
  final List<int> targetLineIndices;
  final Set<FireRedEnhancementReason> reasons;
  final String language;

  FireRedAsrEnhancementChunk({
    required this.start,
    required this.end,
    required List<int> targetLineIndices,
    required Set<FireRedEnhancementReason> reasons,
    required this.language,
  }) : targetLineIndices = List<int>.unmodifiable(targetLineIndices),
       reasons = Set<FireRedEnhancementReason>.unmodifiable(reasons);

  Duration get duration => end - start;
}

/// Output produced by an executable [FireRedAsrChunkExecutor] for one chunk.
class FireRedAsrChunkTranscript {
  final FireRedAsrEnhancementChunk chunk;
  final String text;
  final int? confidence;

  const FireRedAsrChunkTranscript({
    required this.chunk,
    required this.text,
    this.confidence,
  });
}

enum FireRedEnhancementStatus {
  /// No chunks needed enhancement or document language is unsupported.
  notNeeded,

  /// FireRedASR runtime/weights are not installed; skipped honestly.
  unavailable,

  /// Executed one or more chunks through a real [FireRedAsrChunkExecutor].
  executed,
}

class FireRedEnhancementRunResult {
  final FireRedEnhancementStatus status;
  final List<FireRedAsrEnhancementChunk> plannedChunks;
  final List<FireRedAsrChunkTranscript> transcripts;
  final String? reason;

  FireRedEnhancementRunResult({
    required this.status,
    required List<FireRedAsrEnhancementChunk> plannedChunks,
    List<FireRedAsrChunkTranscript> transcripts = const [],
    this.reason,
  }) : plannedChunks = List<FireRedAsrEnhancementChunk>.unmodifiable(
         plannedChunks,
       ),
       transcripts = List<FireRedAsrChunkTranscript>.unmodifiable(transcripts);
}

/// Executable runtime contract for transcribing bounded chunks with FireRedASR.
abstract class FireRedAsrChunkExecutor {
  bool get isAvailable;
  String get unavailableReason;

  Future<FireRedAsrChunkTranscript?> transcribeChunk({
    required String audioPath,
    required FireRedAsrEnhancementChunk chunk,
  });
}

/// Default honest fallback executor used when no local FireRedASR binary or
/// model weights are installed.
class UnavailableFireRedAsrChunkExecutor implements FireRedAsrChunkExecutor {
  @override
  final String unavailableReason;

  const UnavailableFireRedAsrChunkExecutor({
    this.unavailableReason =
        'FireRedASR runtime/weights are not installed in this environment.',
  });

  @override
  bool get isAvailable => false;

  @override
  Future<FireRedAsrChunkTranscript?> transcribeChunk({
    required String audioPath,
    required FireRedAsrEnhancementChunk chunk,
  }) async => null;
}

/// Coordinates planning + execution of FireRedASR enhancement chunks with
/// strict honesty when the local backend is unavailable.
class FireRedAsrEnhancementRunner {
  final FireRedAsrChunkPlanner planner;
  final FireRedAsrChunkExecutor executor;

  const FireRedAsrEnhancementRunner({
    this.planner = const FireRedAsrChunkPlanner(),
    this.executor = const UnavailableFireRedAsrChunkExecutor(),
  });

  Future<FireRedEnhancementRunResult> run({
    required String audioPath,
    required LyricDocument document,
    Set<int> contestedLineIndices = const {},
    List<({Duration start, Duration end})> uncoveredVocalSpans = const [],
    Duration? audioDuration,
    String? language,
  }) async {
    final chunks = planner.plan(
      document: document,
      contestedLineIndices: contestedLineIndices,
      uncoveredVocalSpans: uncoveredVocalSpans,
      audioDuration: audioDuration,
      language: language,
    );
    if (chunks.isEmpty) {
      return FireRedEnhancementRunResult(
        status: FireRedEnhancementStatus.notNeeded,
        plannedChunks: const [],
        reason: 'No eligible Mandarin low-confidence or contested chunks.',
      );
    }
    if (!executor.isAvailable) {
      return FireRedEnhancementRunResult(
        status: FireRedEnhancementStatus.unavailable,
        plannedChunks: chunks,
        reason: executor.unavailableReason,
      );
    }
    final transcripts = <FireRedAsrChunkTranscript>[];
    for (final chunk in chunks) {
      final result = await executor.transcribeChunk(
        audioPath: audioPath,
        chunk: chunk,
      );
      if (result != null && result.text.trim().isNotEmpty) {
        transcripts.add(result);
      }
    }
    return FireRedEnhancementRunResult(
      status: FireRedEnhancementStatus.executed,
      plannedChunks: chunks,
      transcripts: transcripts,
    );
  }
}

/// Plans bounded 20-30 s VAD-aligned audio slices for optional FireRedASR
/// Mandarin/dialect singing enhancement alongside Qwen3-ASR + ForcedAligner.
///
/// Guarantees:
/// 1. Only runs for Mandarin/Chinese/bilingual singing tracks (skips pure
///    non-Chinese/non-English tracks gracefully).
/// 2. No planned chunk ever exceeds [FireRedAsrVariant.hardMaxDuration].
/// 3. Adjacent low-confidence spans are coalesced up to the target window so
///    FireRedASR runs in sequential short bursts without competing for VRAM.
class FireRedAsrChunkPlanner {
  final FireRedAsrVariant variant;
  final int lowConfidenceThreshold;
  final Duration padding;
  final Duration splitOverlap;

  const FireRedAsrChunkPlanner({
    this.variant = FireRedAsrVariant.llm,
    this.lowConfidenceThreshold = 78,
    this.padding = const Duration(milliseconds: 600),
    this.splitOverlap = const Duration(milliseconds: 1200),
  });

  static final RegExp _cjkPattern = RegExp(r'[\u3400-\u9FFF]');

  /// Returns whether [language] / [document] qualifies for FireRedASR
  /// Mandarin/dialect singing enhancement.
  static bool supportsDocument(LyricDocument document, {String? language}) {
    final lang = (language ?? document.language).trim().toLowerCase();
    if (lang.startsWith('zh') ||
        lang == 'chinese' ||
        lang == 'mandarin' ||
        lang == 'yue' ||
        lang == 'cantonese') {
      return true;
    }
    if (lang.isEmpty || lang == 'auto' || lang == 'mixed') {
      return document.lines.any((line) => _cjkPattern.hasMatch(line.text));
    }
    return false;
  }

  /// Plans bounded enhancement chunks for low-confidence or contested spans.
  List<FireRedAsrEnhancementChunk> plan({
    required LyricDocument document,
    Set<int> contestedLineIndices = const {},
    List<({Duration start, Duration end})> uncoveredVocalSpans = const [],
    Duration? audioDuration,
    String? language,
  }) {
    if (!supportsDocument(document, language: language)) {
      return const [];
    }

    final rawSpans = <_RawTarget>[];
    for (var i = 0; i < document.lines.length; i++) {
      final line = document.lines[i];
      if (line.endTime <= line.startTime) continue;
      final reasons = <FireRedEnhancementReason>{};
      final conf = line.confidence;
      if (line.hasConfidenceScore && conf < lowConfidenceThreshold) {
        reasons.add(FireRedEnhancementReason.lowConfidenceMandarin);
      }
      if (contestedLineIndices.contains(i)) {
        reasons.add(FireRedEnhancementReason.dualEngineDisagreement);
      }
      if (reasons.isEmpty) continue;
      rawSpans.add(
        _RawTarget(
          start: _clampStart(line.startTime - padding),
          end: _clampEnd(line.endTime + padding, audioDuration),
          lineIndices: {i},
          reasons: reasons,
        ),
      );
    }

    for (final gap in uncoveredVocalSpans) {
      if (gap.end <= gap.start) continue;
      rawSpans.add(
        _RawTarget(
          start: _clampStart(gap.start - padding),
          end: _clampEnd(gap.end + padding, audioDuration),
          lineIndices: const {},
          reasons: const {FireRedEnhancementReason.uncoveredVocalGap},
        ),
      );
    }

    if (rawSpans.isEmpty) return const [];
    rawSpans.sort((a, b) => a.start.compareTo(b.start));

    final targetMax = variant.recommendedChunkDuration;
    final hardMax = variant.hardMaxDuration;
    final merged = <_RawTarget>[];

    for (final span in rawSpans) {
      if (merged.isEmpty) {
        merged.add(span);
        continue;
      }
      final prev = merged.last;
      final combinedEnd = span.end > prev.end ? span.end : prev.end;
      final combinedDuration = combinedEnd - prev.start;
      final gapBetween = span.start - prev.end;
      if (gapBetween <= const Duration(seconds: 3) &&
          combinedDuration <= targetMax) {
        merged[merged.length - 1] = _RawTarget(
          start: prev.start,
          end: combinedEnd,
          lineIndices: {...prev.lineIndices, ...span.lineIndices},
          reasons: {...prev.reasons, ...span.reasons},
        );
      } else {
        merged.add(span);
      }
    }

    final resolvedLang = (language ?? document.language).trim();
    final chunks = <FireRedAsrEnhancementChunk>[];
    for (final item in merged) {
      if (item.end - item.start <= hardMax) {
        chunks.add(
          FireRedAsrEnhancementChunk(
            start: item.start,
            end: item.end,
            targetLineIndices: item.lineIndices.toList()..sort(),
            reasons: item.reasons,
            language: resolvedLang.isEmpty ? 'zh' : resolvedLang,
          ),
        );
        continue;
      }
      // Split any span exceeding the variant's hard duration cap with safe
      // overlap so FireRedASR never hits 30s/60s hallucination limits.
      var cursor = item.start;
      final step = targetMax - splitOverlap;
      while (cursor < item.end) {
        final sliceEnd = cursor + targetMax < item.end
            ? cursor + targetMax
            : item.end;
        final coveredLines = [
          for (final idx in item.lineIndices)
            if (idx < document.lines.length &&
                document.lines[idx].endTime > cursor &&
                document.lines[idx].startTime < sliceEnd)
              idx,
        ]..sort();
        chunks.add(
          FireRedAsrEnhancementChunk(
            start: cursor,
            end: sliceEnd,
            targetLineIndices: coveredLines,
            reasons: item.reasons,
            language: resolvedLang.isEmpty ? 'zh' : resolvedLang,
          ),
        );
        if (sliceEnd >= item.end) break;
        cursor += step;
      }
    }
    return chunks;
  }

  static Duration _clampStart(Duration value) =>
      value < Duration.zero ? Duration.zero : value;

  static Duration _clampEnd(Duration value, Duration? audioDuration) {
    if (audioDuration == null || value <= audioDuration) return value;
    return audioDuration;
  }
}

class _RawTarget {
  final Duration start;
  final Duration end;
  final Set<int> lineIndices;
  final Set<FireRedEnhancementReason> reasons;

  const _RawTarget({
    required this.start,
    required this.end,
    required this.lineIndices,
    required this.reasons,
  });
}
