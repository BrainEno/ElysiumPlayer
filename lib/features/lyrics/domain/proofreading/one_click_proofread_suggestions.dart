/// The grey-zone suggestions of one one-click proofread pass (P1 of
/// `docs/lyric_proofread_judgment_plan.md`).
///
/// Rows the online lyric would change but the automatic rule did not dare
/// to (similarity below the auto-replace threshold but still worth showing)
/// become suggestions here, so one batch decision replaces N per-row
/// confirmations. A suggestion never carries its own timing: accepting one
/// replaces text on the local row and keeps the recording's timeline
/// (D-052).
library;

import 'package:lyric_forge_ktv/features/lyrics/domain/models/timing_provenance.dart';

/// What a suggestion proposes for its row or gap.
enum ProofreadSuggestionKind {
  /// Replace one draft row's text with the lyric's.
  correction,

  /// Insert one lyric row the recogniser missed.
  insertion,
}

/// One grey-zone suggestion, keyed stably within its pass.
class ProofreadSuggestion {
  const ProofreadSuggestion({
    required this.key,
    required this.kind,
    required this.referenceIndex,
    required this.proposedText,
    required this.similarity,
    this.draftText,
    this.rowNumber,
    this.startTime,
    this.targetLineId,
    this.anchorLineId,
    this.insertionStart,
    this.insertionEnd,
    this.insertionTimingProvenance,
    this.hasTimelineConflictRisk = false,
  });

  /// `r<referenceIndex>` for corrections, `m<referenceIndex>` for
  /// insertions; see [keyFor].
  final String key;
  final ProofreadSuggestionKind kind;

  /// Position in the reference's line list; the key's suffix.
  final int referenceIndex;

  /// The lyric's text for this row.
  final String proposedText;

  /// Normalised character similarity of the alignment (0..1); 0 for
  /// insertions.
  final double similarity;

  /// The draft row's current text; null for insertions.
  final String? draftText;

  /// 1-based position of the draft row (or of the row the insertion lands
  /// before), for display only.
  final int? rowNumber;

  /// The mapped recording time of the row, for display only.
  final Duration? startTime;

  /// The draft row this correction targets (its line id in the id-assigned
  /// draft the pass ran on); null for insertions. Compiled into
  /// `ProofreadRowDecision`s so the batch screen and the MCP agent share one
  /// propose/apply path (D-091).
  final String? targetLineId;

  /// The row this insertion goes before (its line id); null appends.
  final String? anchorLineId;

  /// The alignment's mapped recording span of an insertion, injected into
  /// the shared apply path so the batch keeps the plan's mapped timing.
  final Duration? insertionStart;
  final Duration? insertionEnd;

  /// Where the mapped span came from (reference timestamp, gap
  /// interpolation, tail estimate); the timeline auto-repair only
  /// redistributes estimated/interpolated rows, never reference-timed ones.
  final LyricTimingProvenance? insertionTimingProvenance;

  /// True when an insertion overlaps an existing draft line and should NOT be
  /// pre-selected in the batch dialog.
  final bool hasTimelineConflictRisk;

  static String keyFor(ProofreadSuggestionKind kind, int referenceIndex) =>
      '${kind == ProofreadSuggestionKind.correction ? 'r' : 'm'}$referenceIndex';
}

/// The suggestion list of one pass plus the two index sets
/// `OneClickProofreadUseCase.build` needs to force-accept chosen keys.
class ProofreadSuggestionBatch {
  const ProofreadSuggestionBatch(this.suggestions);

  /// Rows below this normalised similarity are not worth a suggestion and
  /// stay in 建议复核 for the per-row review. The judgment plan calls the
  /// suggested band 0.5–0.8; 0.8 is the auto-replace threshold
  /// (`LyricAlignmentService.defaultAutoReplaceThreshold`).
  static const double suggestionFloor = 0.5;

  /// Corrections first (by row), then insertions (by row), all keys
  /// unique.
  final List<ProofreadSuggestion> suggestions;

  bool get isEmpty => suggestions.isEmpty;
  bool get isNotEmpty => suggestions.isNotEmpty;
  int get length => suggestions.length;
}
