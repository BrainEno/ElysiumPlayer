import '../../../project/domain/models/lyric_document.dart';
import '../models/vocal_activity.dart';
import '../services/vocal_activity_analyzer.dart';
import 'acoustic_confidence_recalibrator.dart';
import 'lyric_hallucination_and_bleed_guard.dart';
import 'timeline_overlap_and_gap_resolver.dart';
import 'vocal_envelope_boundary_snapper.dart';

/// Named preset profiles for [TranscriptionPostprocessPipeline].
enum PostprocessPreset {
  /// General-purpose balance suitable for pop, folk, indie, and acoustic tracks.
  balanced,

  /// Tuned for dense heavy rock / blues-rock arrangements (e.g. Roadhouse Blues)
  /// with strong guitar/drum bleed and sustained belted endings.
  heavyRock,

  /// Minimal-movement preset for already well-aligned studio vocals.
  conservative,

  /// Strict vocal-stem mode: enforces tighter voiced thresholds and energy-
  /// minimum overlap splits.
  vocalStemStrict,
}

/// Complete configuration for [TranscriptionPostprocessPipeline].
class PostprocessPipelineConfig {
  final bool enableHallucinationGuard;
  final bool enableBoundarySnapping;
  final bool enableOverlapResolution;
  final bool enableConfidenceRecalibration;
  final HallucinationGuardConfig guardConfig;
  final BoundarySnapConfig snapConfig;
  final TimelineSanitizationConfig sanitizationConfig;
  final ConfidenceRecalibrationConfig recalibrationConfig;
  final VocalActivityAnalyzer activityAnalyzer;

  const PostprocessPipelineConfig({
    this.enableHallucinationGuard = true,
    this.enableBoundarySnapping = true,
    this.enableOverlapResolution = true,
    this.enableConfidenceRecalibration = true,
    this.guardConfig = const HallucinationGuardConfig(),
    this.snapConfig = const BoundarySnapConfig(),
    this.sanitizationConfig = const TimelineSanitizationConfig(),
    this.recalibrationConfig = const ConfidenceRecalibrationConfig(),
    this.activityAnalyzer = const VocalActivityAnalyzer(),
  });

  factory PostprocessPipelineConfig.fromPreset(PostprocessPreset preset) {
    switch (preset) {
      case PostprocessPreset.balanced:
        return const PostprocessPipelineConfig();
      case PostprocessPreset.heavyRock:
        return const PostprocessPipelineConfig(
          guardConfig: HallucinationGuardConfig(
            mode: HallucinationGuardMode.drop,
            unvoicedGhostThreshold: 0.06,
            protectedHighConfidence: 85,
          ),
          snapConfig: BoundarySnapConfig.heavyRock,
          sanitizationConfig: TimelineSanitizationConfig(
            minInterLineGap: Duration(milliseconds: 25),
            overlapStrategy: OverlapSplitStrategy.energyMinimum,
          ),
          recalibrationConfig: ConfidenceRecalibrationConfig(
            unvoicedThreshold: 0.10,
            lowVoicedThreshold: 0.36,
          ),
        );
      case PostprocessPreset.conservative:
        return const PostprocessPipelineConfig(
          guardConfig: HallucinationGuardConfig(
            mode: HallucinationGuardMode.downgradeConfidence,
          ),
          snapConfig: BoundarySnapConfig.conservative,
          sanitizationConfig: TimelineSanitizationConfig(
            minInterLineGap: Duration(milliseconds: 15),
            overlapStrategy: OverlapSplitStrategy.confidenceWeighted,
          ),
        );
      case PostprocessPreset.vocalStemStrict:
        return const PostprocessPipelineConfig(
          guardConfig: HallucinationGuardConfig(
            mode: HallucinationGuardMode.drop,
            unvoicedGhostThreshold: 0.10,
            protectedHighConfidence: 90,
          ),
          snapConfig: BoundarySnapConfig(
            maxLeadPull: Duration(milliseconds: 400),
            maxStartTrim: Duration(milliseconds: 700),
            maxEndTrim: Duration(milliseconds: 800),
            maxTailExtend: Duration(milliseconds: 450),
            onsetSlopeDb: 4.0,
            onsetMarginDb: 2.5,
          ),
          sanitizationConfig: TimelineSanitizationConfig(
            minInterLineGap: Duration(milliseconds: 30),
            bridgeMicroGapThreshold: Duration(milliseconds: 60),
            overlapStrategy: OverlapSplitStrategy.energyMinimum,
          ),
          recalibrationConfig: ConfidenceRecalibrationConfig(
            unvoicedThreshold: 0.18,
            lowVoicedThreshold: 0.50,
            unvoicedPenalty: 40,
          ),
        );
    }
  }
}

/// Before/after diagnostic report produced by [TranscriptionPostprocessPipeline].
class PostprocessPipelineReport {
  final TimelineIntegrityMetrics initialMetrics;
  final TimelineIntegrityMetrics finalMetrics;
  final VocalActivityProfile? vocalProfile;
  final HallucinationGuardResult? hallucinationGuard;
  final BoundarySnapResult? boundarySnap;
  final TimelineSanitizationResult? sanitization;
  final ConfidenceRecalibrationResult? confidenceRecalibration;
  final Duration elapsed;

  const PostprocessPipelineReport({
    required this.initialMetrics,
    required this.finalMetrics,
    required this.vocalProfile,
    required this.hallucinationGuard,
    required this.boundarySnap,
    required this.sanitization,
    required this.confidenceRecalibration,
    required this.elapsed,
  });

  int get overlapsEliminated =>
      initialMetrics.overlapCount - finalMetrics.overlapCount;

  int get linesQuarantined => hallucinationGuard?.flaggedCount ?? 0;

  int get linesSnapped => boundarySnap?.modifiedLineCount ?? 0;

  int get highPriorityReviewCount =>
      confidenceRecalibration?.highPriorityCount ?? 0;

  bool get timelineIsClean => finalMetrics.isClean;

  Map<String, Object?> toJson() => {
    'elapsedMs': elapsed.inMilliseconds,
    'initialMetrics': initialMetrics.toJson(),
    'finalMetrics': finalMetrics.toJson(),
    'overlapsEliminated': overlapsEliminated,
    'linesQuarantined': linesQuarantined,
    'linesSnapped': linesSnapped,
    'highPriorityReviewCount': highPriorityReviewCount,
    'timelineIsClean': timelineIsClean,
    if (vocalProfile != null) 'vocalProfile': vocalProfile!.summaryJson(),
    if (hallucinationGuard != null)
      'hallucinationGuard': hallucinationGuard!.summaryJson(),
    if (boundarySnap != null) 'boundarySnap': boundarySnap!.summaryJson(),
    if (sanitization != null) 'sanitization': sanitization!.summaryJson(),
    if (confidenceRecalibration != null)
      'confidenceRecalibration': confidenceRecalibration!.summaryJson(),
  };
}

/// Final output of [TranscriptionPostprocessPipeline.process].
class PostprocessPipelineOutput {
  final LyricDocument document;
  final PostprocessPipelineReport report;

  const PostprocessPipelineOutput({
    required this.document,
    required this.report,
  });
}

/// Orchestrates the v2 acoustic & timeline post-processing pipeline:
///
/// 1. Pre-sanitization timeline integrity audit.
/// 2. Initial overlap/inversion cleanup so downstream stages operate on sane
///    neighbor bounds.
/// 3. Hallucination & instrumental bleed guard (boilerplate, non-vocal tags,
///    chunk-boundary echoes, unvoiced ghosts).
/// 4. Acoustic vocal-envelope onset/offset boundary snapping (when a
///    [VocalEnergyEnvelope] is supplied).
/// 5. Final zero-overlap + word-containment enforcement.
/// 6. Acoustic + linguistic confidence recalibration & proofread queue ranking.
/// 7. Post-pipeline integrity audit & structured telemetry report.
class TranscriptionPostprocessPipeline {
  final PostprocessPipelineConfig config;

  const TranscriptionPostprocessPipeline({
    this.config = const PostprocessPipelineConfig(),
  });

  factory TranscriptionPostprocessPipeline.preset(PostprocessPreset preset) =>
      TranscriptionPostprocessPipeline(
        config: PostprocessPipelineConfig.fromPreset(preset),
      );

  PostprocessPipelineOutput process({
    required LyricDocument document,
    VocalEnergyEnvelope? vocalEnvelope,
    VocalActivityProfile? vocalProfile,
    Duration? audioDuration,
  }) {
    final stopwatch = Stopwatch()..start();

    final resolver = TimelineOverlapAndGapResolver(
      config: config.sanitizationConfig,
    );
    final initialMetrics = resolver.audit(document);

    var currentDoc = document;
    final resolvedProfile =
        vocalProfile ??
        (vocalEnvelope != null
            ? config.activityAnalyzer.analyze(vocalEnvelope)
            : null);
    final effectiveAudioDuration =
        audioDuration ?? vocalEnvelope?.duration ?? resolvedProfile?.duration;

    // Pre-pass: ensure sorted, non-inverted bounds before snapping.
    if (config.enableOverlapResolution &&
        (initialMetrics.unsortedPairCount > 0 ||
            initialMetrics.invertedLineCount > 0 ||
            initialMetrics.negativeStartCount > 0)) {
      currentDoc = resolver
          .sanitize(
            currentDoc,
            envelope: vocalEnvelope,
            audioDuration: effectiveAudioDuration,
          )
          .document;
    }

    // Stage 0: Hallucination & instrumental bleed guard.
    HallucinationGuardResult? guardResult;
    if (config.enableHallucinationGuard) {
      final guard = LyricHallucinationAndBleedGuard(config: config.guardConfig);
      guardResult = guard.inspect(
        document: currentDoc,
        vocalProfile: resolvedProfile,
      );
      currentDoc = guardResult.document;
    }

    // Stage 1: Acoustic vocal-envelope boundary snapping.
    BoundarySnapResult? snapResult;
    if (config.enableBoundarySnapping && vocalEnvelope != null) {
      final snapper = VocalEnvelopeBoundarySnapper(config: config.snapConfig);
      snapResult = snapper.snapDocument(
        document: currentDoc,
        envelope: vocalEnvelope,
        profile: resolvedProfile,
      );
      currentDoc = snapResult.document;
    }

    // Stage 2: Final zero-overlap + word-containment guarantee.
    TimelineSanitizationResult? sanitizationResult;
    if (config.enableOverlapResolution) {
      sanitizationResult = resolver.sanitize(
        currentDoc,
        envelope: vocalEnvelope,
        audioDuration: effectiveAudioDuration,
      );
      currentDoc = sanitizationResult.document;
    }

    // Stage 3: Acoustic & linguistic confidence recalibration.
    ConfidenceRecalibrationResult? recalibrationResult;
    if (config.enableConfidenceRecalibration) {
      final recalibrator = AcousticConfidenceRecalibrator(
        config: config.recalibrationConfig,
      );
      recalibrationResult = recalibrator.recalibrate(
        document: currentDoc,
        vocalProfile: resolvedProfile,
      );
      currentDoc = recalibrationResult.document;
    }

    final finalMetrics = resolver.audit(currentDoc);
    stopwatch.stop();

    return PostprocessPipelineOutput(
      document: currentDoc,
      report: PostprocessPipelineReport(
        initialMetrics: initialMetrics,
        finalMetrics: finalMetrics,
        vocalProfile: resolvedProfile,
        hallucinationGuard: guardResult,
        boundarySnap: snapResult,
        sanitization: sanitizationResult,
        confidenceRecalibration: recalibrationResult,
        elapsed: stopwatch.elapsed,
      ),
    );
  }
}
