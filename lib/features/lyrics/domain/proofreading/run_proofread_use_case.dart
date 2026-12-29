import '../../../project/domain/models/audio_asset.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../models/reference_lyric_input.dart';
import '../services/lyric_review_decision_service.dart';
import 'asr_first_pipeline.dart';
import 'chorus_and_phonetic_proofreader.dart';
import 'dual_track_alignment_router.dart';
import 'forced_alignment_language.dart';
import 'forced_alignment_proofread_service.dart';
import 'proofread_result.dart';
import 'proofread_review_proposal.dart';
import 'proofread_strategy_selector.dart';
import 'proofread_review_assembler.dart';
import 'reference_first_pipeline.dart';
import 'reference_forced_alignment_planner.dart';
import 'reference_token_aligner.dart';

/// A forced-alignment request lacks a usable audio source or duration.
class ProofreadMissingAudioException implements Exception {
  const ProofreadMissingAudioException();
}

/// An uncommitted proposal and the structured information needed to review it.
class ProofreadRunResult {
  final ProofreadStrategyDecision decision;
  final ProofreadReviewAssembly assembly;
  final LyricProofreadReviewSummary summary;

  /// Dual-track routing diagnostics (Track 1 forced-alignment gate vs Track 2
  /// ASR-first fallback, acoustic veto conflicts, honest reference gaps).
  final DualTrackRoutingResult? dualTrackRouting;

  /// Reversible cross-chorus repairs and suggestion-only phonetic candidates.
  final List<AppliedLineCorrection> proofreadCorrections;

  /// Prioritized P1..P4 focused human review queue keyed by stable `lineId`.
  final List<FocusedReviewItem> focusedReviewQueue;

  const ProofreadRunResult({
    required this.decision,
    required this.assembly,
    required this.summary,
    this.dualTrackRouting,
    this.proofreadCorrections = const [],
    this.focusedReviewQueue = const [],
  });
}

/// Builds a smart proofreading proposal without mutating the draft or
/// persisting any result.
///
/// The caller owns cancellation, editor revision checks, review, timeline
/// confirmation, and committing the accepted changes. Reference alignment is
/// separate review evidence and never changes proposed or accepted timestamps.
class RunProofreadUseCase {
  final ForcedAlignmentRunner runner;
  final DualTrackAlignmentRouter dualTrackRouter;
  final CrossChorusConsistencyRepairer chorusRepairer;
  final PhoneticConstrainedProofreader phoneticProofreader;
  final FocusedConflictReviewQueueBuilder reviewQueueBuilder;

  const RunProofreadUseCase({
    required this.runner,
    this.dualTrackRouter = const DualTrackAlignmentRouter(),
    this.chorusRepairer = const CrossChorusConsistencyRepairer(),
    this.phoneticProofreader = const PhoneticConstrainedProofreader(),
    this.reviewQueueBuilder = const FocusedConflictReviewQueueBuilder(),
  });

  Future<ProofreadRunResult> build({
    required LyricDocument draft,
    required LyricSourceStrategy strategy,
    AudioAsset? audioAsset,
    ReferenceLyricInput? reference,
    LyricDocument? secondary,
    bool useForcedAlignment = false,
    Set<int> manuallyEditedIndices = const {},
  }) async {
    final coverage = reference == null
        ? null
        : const ReferenceTokenAligner()
              .align(
                referenceText: reference.lines
                    .map((line) => line.text)
                    .join(' '),
                draftText: draft.lines.map((line) => line.text).join(' '),
              )
              .referenceCoverage;
    final decision = const ProofreadStrategySelector().select(
      requestedStrategy: strategy,
      hasReference: reference != null,
      referenceCoverage: coverage,
    );
    final protectedIndices = <int>{
      ...manuallyEditedIndices,
      ...const LyricReviewDecisionService().reviewedIndices(draft),
    };
    const assembler = ProofreadReviewAssembler();
    late final ProofreadReviewAssembly assembly;
    if (decision.effectiveStrategy == LyricSourceStrategy.referenceFirst) {
      final result = const ReferenceFirstPipeline().build(
        draft: draft,
        reference: reference!,
        protectedDraftIndices: protectedIndices,
        audioDuration: audioAsset?.duration,
      );
      ReferenceForcedAlignmentPlan? referenceAlignmentPlan;
      if (useForcedAlignment) {
        final duration = audioAsset?.duration;
        if (audioAsset == null ||
            duration == null ||
            duration <= Duration.zero) {
          throw const ProofreadMissingAudioException();
        }
        final language = ForcedAlignmentLanguage.resolve(draft.language);
        referenceAlignmentPlan =
            await ReferenceForcedAlignmentService(runner: runner).build(
              reference: reference,
              audioPath: audioAsset.vocalPath ?? audioAsset.originalPath,
              language: language,
              audioDuration: duration,
            );
      }
      assembly = assembler.referenceFirst(
        draft: draft,
        requestedStrategy: strategy,
        referenceAlignmentPlan: referenceAlignmentPlan,
        hasSecondaryTranscript: secondary != null,
        result: result,
      );
    } else {
      ForcedAlignmentProofreadOutcome? alignmentOutcome;
      late final ProofreadResult result;
      if (useForcedAlignment) {
        final duration = audioAsset?.duration;
        if (audioAsset == null ||
            duration == null ||
            duration <= Duration.zero) {
          throw const ProofreadMissingAudioException();
        }
        final language = ForcedAlignmentLanguage.resolve(draft.language);
        alignmentOutcome = await ForcedAlignmentProofreadService(runner: runner)
            .buildReview(
              draft: draft,
              audioPath: audioAsset.vocalPath ?? audioAsset.originalPath,
              referenceText: draft.lines.map((line) => line.text).join('\n'),
              language: language,
              audioDuration: duration,
              secondary: secondary,
              protectedDraftIndices: protectedIndices,
            );
        result = alignmentOutcome.result;
      } else {
        result = const AsrFirstPipeline().build(
          draft: draft,
          secondary: secondary,
          protectedDraftIndices: protectedIndices,
          audioDuration: audioAsset?.duration,
        );
      }
      assembly = assembler.asrFirst(
        draft: draft,
        result: result,
        usedForcedAlignment: useForcedAlignment,
        hasSecondaryTranscript: secondary != null,
        autoFellBackToAsr: decision.autoFellBackToAsr,
        hasReference: reference != null,
        alignmentOutcome: alignmentOutcome,
      );
    }

    // Wire dual-track routing, cross-chorus repair, suggestion-only phonetic
    // hints, and prioritized P1..P4 focused review queue into production
    // proofreading without mutating the caller's draft.
    final dualTrackRouting = dualTrackRouter.route(
      asrDraft: draft,
      reference: reference,
    );
    final chorusResult = chorusRepairer.repair(
      dualTrackRouting.document,
      protectedIndices: protectedIndices,
    );
    final phoneticResult = phoneticProofreader.repair(
      chorusResult.document,
      protectedIndices: protectedIndices,
    );
    final allCorrections = <AppliedLineCorrection>[
      ...chorusResult.corrections,
      ...phoneticResult.corrections,
    ];
    final focusedQueue = reviewQueueBuilder.build(
      routing: dualTrackRouting,
      corrections: allCorrections,
    );

    return ProofreadRunResult(
      decision: decision,
      assembly: assembly,
      summary: assembler.summary(
        effectiveStrategy: decision.effectiveStrategy,
        items: assembly.items,
        droppedItems: assembly.droppedItems,
        referenceCoverage: coverage,
      ),
      dualTrackRouting: dualTrackRouting,
      proofreadCorrections: List<AppliedLineCorrection>.unmodifiable(
        allCorrections,
      ),
      focusedReviewQueue: List<FocusedReviewItem>.unmodifiable(focusedQueue),
    );
  }
}
