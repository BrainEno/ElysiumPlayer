import '../../../project/domain/models/lyric_document.dart';
import '../services/lyric_alignment_service.dart';
import '../services/lyric_text_cleanup_service.dart';

/// Classification of a divergent region between an ASR draft and reference
/// lyrics, inspired by `karaoke-gen` anchor-and-gap review and `lyric-align`'s
/// honest-gap contract.
enum LyricGapKind {
  /// Reference and ASR lines aligned, but with low/partial similarity
  /// (typically homophones or singing mishearings).
  soundAlike,

  /// Split/merge or globally ambiguous alignment requiring human confirmation.
  structuralMismatch,

  /// Reference lyric line has no ASR match (honest gap — never smeared into
  /// instrumental intros/outros without explicit confirmation).
  missingInAsr,

  /// ASR line has no matching reference line (possible instrumental
  /// hallucination, ad-lib, or repeated chorus omitted by online lyrics).
  extraInAsr,
}

/// A contiguous run of high-confidence anchored lyric lines.
class LyricAnchorRun {
  final List<int> referenceIndices;
  final List<int> asrLineIndices;
  final double averageSimilarity;

  const LyricAnchorRun({
    required this.referenceIndices,
    required this.asrLineIndices,
    required this.averageSimilarity,
  });

  int get length => referenceIndices.length;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'referenceStart': referenceIndices.first,
    'referenceEnd': referenceIndices.last,
    'asrStart': asrLineIndices.first,
    'asrEnd': asrLineIndices.last,
    'lineCount': length,
    'averageSimilarity': double.parse(averageSimilarity.toStringAsFixed(3)),
  };
}

/// One divergent item needing reviewer or AI agent attention.
class LyricDivergentGap {
  final LyricGapKind kind;
  final int? referenceIndex;
  final int? asrLineIndex;
  final String? referenceText;
  final String? draftText;
  final double similarity;

  /// True when the gap is strictly unanchored (`missingInAsr` or `extraInAsr`)
  /// and should not be silently interpolated without explicit confirmation.
  final bool honestGap;

  const LyricDivergentGap({
    required this.kind,
    required this.similarity,
    required this.honestGap,
    this.referenceIndex,
    this.asrLineIndex,
    this.referenceText,
    this.draftText,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'kind': kind.name,
    'referenceIndex': referenceIndex,
    'asrLineIndex': asrLineIndex,
    'referenceText': referenceText,
    'draftText': draftText,
    'similarity': double.parse(similarity.toStringAsFixed(3)),
    'honestGap': honestGap,
  };
}

/// Complete anchor-and-gap diagnostic report for one draft/reference pair.
class LyricAnchorGapReport {
  final List<LyricAnchorRun> anchorRuns;
  final List<LyricDivergentGap> gaps;
  final int skippedAnnotationCount;

  const LyricAnchorGapReport({
    required this.anchorRuns,
    required this.gaps,
    required this.skippedAnnotationCount,
  });

  int get anchoredLineCount =>
      anchorRuns.fold<int>(0, (sum, run) => sum + run.length);

  int get honestGapCount => gaps.where((gap) => gap.honestGap).length;

  Map<String, int> get countsByKind {
    final counts = <String, int>{
      for (final kind in LyricGapKind.values) kind.name: 0,
    };
    for (final gap in gaps) {
      counts[gap.kind.name] = (counts[gap.kind.name] ?? 0) + 1;
    }
    return counts;
  }

  Map<String, dynamic> toSummaryJson({int maxGaps = 30}) => <String, dynamic>{
    'anchorRunCount': anchorRuns.length,
    'anchoredLineCount': anchoredLineCount,
    'gapCount': gaps.length,
    'honestGapCount': honestGapCount,
    'skippedAnnotationCount': skippedAnnotationCount,
    'countsByKind': countsByKind,
    'anchorRuns': [for (final run in anchorRuns) run.toJson()],
    'gaps': [for (final gap in gaps.take(maxGaps)) gap.toJson()],
    'gapsTruncated': gaps.length > maxGaps,
  };
}

/// Partitions a [LyricAlignmentResult] into high-confidence anchor runs and
/// classified divergent gaps so reviewers and MCP agents can jump directly to
/// problem lines while preserving honest gaps.
class LyricAnchorGapAnalyzer {
  /// Minimum similarity for a non-ambiguous matched line to count as an anchor.
  final double anchorSimilarityThreshold;
  final LyricTextCleanupService cleanup;

  const LyricAnchorGapAnalyzer({
    this.anchorSimilarityThreshold = 0.85,
    this.cleanup = const LyricTextCleanupService(),
  });

  LyricAnchorGapReport analyze({
    required LyricDocument draft,
    required LyricAlignmentResult alignment,
  }) {
    final anchorRuns = <LyricAnchorRun>[];
    final gaps = <LyricDivergentGap>[];
    var skippedAnnotations = 0;

    final currentRefRun = <int>[];
    final currentAsrRun = <int>[];
    var currentSimSum = 0.0;

    void flushAnchorRun() {
      if (currentRefRun.isEmpty) return;
      anchorRuns.add(
        LyricAnchorRun(
          referenceIndices: List<int>.unmodifiable(currentRefRun),
          asrLineIndices: List<int>.unmodifiable(currentAsrRun),
          averageSimilarity: currentSimSum / currentRefRun.length,
        ),
      );
      currentRefRun.clear();
      currentAsrRun.clear();
      currentSimSum = 0.0;
    }

    for (final entry in alignment.entries) {
      if (cleanup.isAnnotationOnly(entry.referenceText)) {
        skippedAnnotations++;
        continue;
      }

      final asrIndex = entry.asrLineIndex;
      final isAnchor =
          asrIndex != null &&
          !entry.ambiguous &&
          !entry.structuralMismatch &&
          (entry.status == ReferenceLineAlignmentStatus.identical ||
              (entry.status == ReferenceLineAlignmentStatus.replace &&
                  entry.similarity >= anchorSimilarityThreshold));

      if (isAnchor) {
        final contiguous =
            currentAsrRun.isEmpty || asrIndex == currentAsrRun.last + 1;
        if (!contiguous) {
          flushAnchorRun();
        }
        currentRefRun.add(entry.referenceIndex);
        currentAsrRun.add(asrIndex);
        currentSimSum += entry.similarity;
        continue;
      }

      flushAnchorRun();

      final draftText = asrIndex != null && asrIndex < draft.lines.length
          ? draft.lines[asrIndex].text
          : null;

      if (asrIndex == null ||
          entry.status == ReferenceLineAlignmentStatus.missing) {
        gaps.add(
          LyricDivergentGap(
            kind: LyricGapKind.missingInAsr,
            referenceIndex: entry.referenceIndex,
            referenceText: entry.referenceText,
            similarity: 0.0,
            honestGap: true,
          ),
        );
      } else if (entry.ambiguous ||
          entry.structuralMismatch ||
          entry.status == ReferenceLineAlignmentStatus.ambiguous) {
        gaps.add(
          LyricDivergentGap(
            kind: LyricGapKind.structuralMismatch,
            referenceIndex: entry.referenceIndex,
            asrLineIndex: asrIndex,
            referenceText: entry.referenceText,
            draftText: draftText,
            similarity: entry.similarity,
            honestGap: false,
          ),
        );
      } else {
        gaps.add(
          LyricDivergentGap(
            kind: LyricGapKind.soundAlike,
            referenceIndex: entry.referenceIndex,
            asrLineIndex: asrIndex,
            referenceText: entry.referenceText,
            draftText: draftText,
            similarity: entry.similarity,
            honestGap: false,
          ),
        );
      }
    }

    flushAnchorRun();

    for (final asr in alignment.asrLines) {
      if (asr.status != AsrLineAlignmentStatus.unmatched) continue;
      if (asr.asrLineIndex < 0 || asr.asrLineIndex >= draft.lines.length) {
        continue;
      }
      final draftText = draft.lines[asr.asrLineIndex].text;
      if (cleanup.isAnnotationOnly(draftText)) {
        skippedAnnotations++;
        continue;
      }
      gaps.add(
        LyricDivergentGap(
          kind: LyricGapKind.extraInAsr,
          asrLineIndex: asr.asrLineIndex,
          draftText: draftText,
          similarity: 0.0,
          honestGap: true,
        ),
      );
    }

    return LyricAnchorGapReport(
      anchorRuns: List<LyricAnchorRun>.unmodifiable(anchorRuns),
      gaps: List<LyricDivergentGap>.unmodifiable(gaps),
      skippedAnnotationCount: skippedAnnotations,
    );
  }
}
