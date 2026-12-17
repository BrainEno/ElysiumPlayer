import '../../../project/domain/models/lyric_document.dart';
import 'proofread_result.dart';
import 'proofread_strategy_selector.dart';
import 'reference_forced_alignment_planner.dart';

/// How a single review row should be treated when the user confirms.
///
/// `locked` rows are applied without an explicit tick because the pipeline
/// decided the row must not be silently rewritten; `green`/`amber` rows only
/// apply when the dialog reports them as accepted.
enum LyricProofreadReviewVerdict { locked, green, amber }

/// Stable, locale-neutral reason codes for reference-first review rows.
enum LyricProofreadReferenceReason {
  lowConfidenceAlignment,
  ambiguousAlignment,
  structuralMismatch,
  referenceTimestamp,
  mappedAsrTiming,
  interpolatedTiming,
  estimatedTailTiming,
  timelineAdjusted,
  protectedLine,
  referenceImportWarning,
}

enum LyricProofreadAlignmentHint { wordTimingAvailable, wordTimingMissing }

enum LyricProofreadExplanationCode {
  automaticReferenceCoverage,
  referenceFirstGuidance,
  referenceAlignmentBudgetExceeded,
  referenceInputWarnings,
  secondaryTranscriptIgnoredByReference,
  referenceIgnoredByAsr,
  automaticFallbackToAsr,
  missingSecondaryTranscript,
  secondaryTranscriptEvidence,
  asrFirstConservativeTiming,
  forcedAlignmentEvidenceAvailable,
  forcedAlignmentUnavailable,
  forcedAlignmentDiagnosticsMissing,
}

/// A structured smart proofreading explanation for presentation to render.
class LyricProofreadExplanation {
  final LyricProofreadExplanationCode code;
  final int? referenceCoveragePercent;
  final int? referenceWarningCount;

  const LyricProofreadExplanation(
    this.code, {
    this.referenceCoveragePercent,
    this.referenceWarningCount,
  }) : assert(
         code != LyricProofreadExplanationCode.automaticReferenceCoverage ||
             referenceCoveragePercent != null,
       ),
       assert(
         code != LyricProofreadExplanationCode.referenceInputWarnings ||
             referenceWarningCount != null,
       );
}

/// Counts and strategy data for the smart proofreading dialog header.
class LyricProofreadReviewSummary {
  final LyricSourceStrategy effectiveStrategy;
  final int greenCount;
  final int amberCount;
  final int lockedCount;
  final int droppedCount;
  final double? referenceCoverage;

  const LyricProofreadReviewSummary({
    required this.effectiveStrategy,
    required this.greenCount,
    required this.amberCount,
    required this.lockedCount,
    required this.droppedCount,
    required this.referenceCoverage,
  });
}

/// One row of the proofread review dialog: a proposal paired with the draft
/// line it would replace.
///
/// This is a proposal only. Nothing here changes a document until the caller
/// hands a selection back to `ProofreadDocumentComposer`.
class LyricProofreadReviewItem {
  final int proposalIndex;
  final int? sourceIndex;
  final LyricLine proposedLine;
  final LyricLine? originalLine;
  final LyricProofreadReviewVerdict verdict;
  final Set<LyricProofreadReferenceReason> referenceReasons;
  final Set<ProofreadReason> proofreadReasons;
  final Set<LyricProofreadAlignmentHint> alignmentHints;
  final List<TimedLyricToken> alignmentTokens;

  /// Separate, absolute-time reference evidence; never part of proposedLine.
  final ReferenceForcedTimingProposal? referenceTimingEvidence;

  /// 重新分行提案随附的后续行（T5 拆行的后半行）。接受本项时这些行按
  /// 列表顺序紧随 [proposedLine] 插入，与本项同生共死（同一勾选）。
  final List<LyricLine> extraProposedLines;

  /// 碎片合并提案吸收的相邻行（T6）在草稿中的行号。接受本项时这些行
  /// 并入 [proposedLine] 后消失；拒绝时按草稿序原样放回；与本项同生共死。
  final List<int> absorbedSourceIndices;

  /// 复核卡片展示用文本：随附行存在时以换行拼出拆行预览。
  String get displayProposedLines => [
    proposedLine.text,
    for (final extra in extraProposedLines) extra.text,
  ].join('\n');

  LyricProofreadReviewItem({
    required this.proposalIndex,
    required this.sourceIndex,
    required this.proposedLine,
    required this.originalLine,
    required this.verdict,
    Set<LyricProofreadReferenceReason> referenceReasons = const {},
    Set<ProofreadReason> proofreadReasons = const {},
    Set<LyricProofreadAlignmentHint> alignmentHints = const {},
    this.alignmentTokens = const [],
    this.referenceTimingEvidence,
    List<LyricLine> extraProposedLines = const [],
    List<int> absorbedSourceIndices = const [],
  }) : referenceReasons = Set.unmodifiable(referenceReasons),
       proofreadReasons = Set.unmodifiable(proofreadReasons),
       alignmentHints = Set.unmodifiable(alignmentHints),
       extraProposedLines = List.unmodifiable(extraProposedLines),
       absorbedSourceIndices = List.unmodifiable(absorbedSourceIndices);

  bool get hasChange {
    final original = originalLine;
    if (original == null) return true;
    return original.text != proposedLine.text ||
        original.startTime != proposedLine.startTime ||
        original.endTime != proposedLine.endTime ||
        original.isChorus != proposedLine.isChorus ||
        original.confidence != proposedLine.confidence;
  }
}

/// A draft line the pipeline wanted to remove, kept visible in the dialog so
/// the user can restore it explicitly.
class LyricProofreadDroppedItem {
  final int sourceIndex;
  final LyricLine line;

  const LyricProofreadDroppedItem({
    required this.sourceIndex,
    required this.line,
  });
}

/// What the user confirmed in the review dialog.
class LyricProofreadSelection {
  final Set<int> acceptedProposalIndices;
  final Set<int> restoredDraftIndices;

  /// Explicit choices, separate from ordinary text/timing proposal acceptance.
  final Set<int> acceptedReferenceTimingIndices;

  LyricProofreadSelection({
    required Set<int> acceptedProposalIndices,
    required Set<int> restoredDraftIndices,
    Set<int> acceptedReferenceTimingIndices = const {},
  }) : acceptedReferenceTimingIndices = Set.unmodifiable(
         acceptedReferenceTimingIndices,
       ),
       acceptedProposalIndices = Set.unmodifiable(acceptedProposalIndices),
       restoredDraftIndices = Set.unmodifiable(restoredDraftIndices);
}
