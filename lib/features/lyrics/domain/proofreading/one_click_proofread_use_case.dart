import '../../../project/domain/models/lyric_document.dart';
import '../models/chinese_script_preference.dart';
import '../online/online_lyric_matcher.dart';
import '../services/chinese_script_unification_service.dart';
import '../services/lyric_alignment_service.dart';
import '../services/lyric_asr_loop_detector.dart';
import '../services/lyric_manual_edit_marker_service.dart';
import '../services/lyric_repetition_consistency_service.dart';
import '../services/lyric_text_cleanup_service.dart';
import '../services/lyric_timeline_repair_planner.dart';
import '../services/reference_alignment_batch_selector.dart';
import '../services/reference_slot_replacement_resolver.dart';
import '../services/reference_timeline_completion_service.dart';
import 'apply_reference_alignment_use_case.dart';
import 'one_click_proofread_preview.dart';
import 'one_click_proofread_suggestions.dart';

/// Metadata key recording which online lyric a one-click pass used.
const String kOneClickProofreadMetadataKey = 'oneClickProofread';

/// What one pass of 一键校对 did, for the summary and the review that follows.
class OneClickProofreadResult {
  /// The proofread document; equal to the draft when nothing changed.
  final LyricDocument document;

  /// The online lyric that corrected the text; null without one.
  final OnlineLyricMatch? reference;

  /// Rows whose text the lyric corrected.
  final int correctedLines;

  /// Rows the recogniser missed, filled in from the lyric.
  final int insertedLines;

  /// Rows already spelt exactly as in the lyric; now trusted.
  final int verifiedLines;

  /// Rows the mechanical clean-up rewrote (punctuation, [音乐] marks …).
  final int cleanedLines;

  /// Rows written in the minority Chinese script (a 繁體 row in a 简体
  /// draft) converted to the script the rest of the draft uses.
  final int scriptFixes;

  /// Rows deleted as recogniser output that is not lyrics: captions such as
  /// 谢谢观看 and rows repeated by a recognition loop.
  final int removedLines;

  /// Rows the loop check shortened (deleted rows count as [removedLines]).
  final int loopFixes;

  /// Rows unified with the majority spelling of their repeats (only without
  /// a lyric, which is better evidence).
  final int repetitionFixes;

  /// Row timings repaired by rule (overlaps, zero lengths, short gaps).
  final int timelineFixes;

  /// Lyric rows that could not be applied safely and need a person: weak or
  /// ambiguous matches and missed rows without a safe slot.
  final int uncertainLines;

  /// Draft rows the lyric does not contain (ad-libs, or recogniser output
  /// the other steps could not prove wrong).
  final int unmatchedDraftLines;

  /// Rows left alone because they were edited by hand.
  final int skippedProtectedLines;

  /// Text-level differences against the draft, for the apply preview that
  /// shows the changes before they are saved.
  final OneClickProofreadChangeSet changes;

  /// Grey-zone suggestions for the batch decision screen (P1 of the
  /// judgment plan); null without an applied online lyric to suggest from.
  final ProofreadSuggestionBatch? suggestions;

  /// Only the confident rows of a candidate that failed the coverage gate
  /// were applied (build's highConfidenceOnly); nothing was inserted and the
  /// provenance records the low coverage.
  final bool highConfidenceOnly;

  /// A lyric was found but applying it would have broken the timeline, so
  /// only the clean-up steps ran.
  final bool referenceRejected;

  /// The first row this pass changed, to select in the editor.
  final int? firstChangedIndex;

  /// Line ids of the manually edited rows, resolved on the id-assigned draft
  /// the pass ran on. The batch follow-up hands these to the shared propose/
  /// apply path so its manual-row rejection matches this pass exactly.
  final Set<String> manualLineIds;

  const OneClickProofreadResult({
    required this.document,
    required this.reference,
    this.correctedLines = 0,
    this.insertedLines = 0,
    this.verifiedLines = 0,
    this.cleanedLines = 0,
    this.scriptFixes = 0,
    this.removedLines = 0,
    this.loopFixes = 0,
    this.repetitionFixes = 0,
    this.timelineFixes = 0,
    this.uncertainLines = 0,
    this.unmatchedDraftLines = 0,
    this.skippedProtectedLines = 0,
    this.changes = const OneClickProofreadChangeSet([]),
    this.suggestions,
    this.highConfidenceOnly = false,
    this.referenceRejected = false,
    this.firstChangedIndex,
    this.manualLineIds = const {},
  });

  bool get usedReference => reference != null && !referenceRejected;

  /// Whether the document differs from the draft in text, rows or timing.
  bool get hasChanges =>
      correctedLines > 0 ||
      insertedLines > 0 ||
      verifiedLines > 0 ||
      cleanedLines > 0 ||
      scriptFixes > 0 ||
      removedLines > 0 ||
      loopFixes > 0 ||
      repetitionFixes > 0 ||
      timelineFixes > 0;

  /// Rows that still deserve a look after the pass.
  int get remainingReviewCount => uncertainLines + unmatchedDraftLines;
}

/// 一键校对: every safe correction in one undoable pass.
///
/// With an online lyric that matched the draft ([OnlineLyricMatch.accepted]):
/// the reference alignment's safe batch (D-006/D-010) corrects confidently
/// matched rows and fills missed rows into safe gaps, keeping the recording's
/// own timing (D-052); rows spelt exactly like the lyric are marked as
/// trusted. Then, with or without a lyric: the default text clean-up, the
/// simplified/traditional unification (D-053), the strong recognition-loop
/// fixes, (without a lyric) the clear repetition
/// unifications, and the confident timeline repairs. Rows edited by hand are
/// never changed. Anything uncertain is counted, not guessed.
///
/// With `highConfidenceOnly` (the noMatch fallback), a candidate that failed
/// the coverage gate may still correct the rows it matches confidently —
/// nothing is inserted, the offline steps still run, and the provenance
/// records that the coverage was low.
class OneClickProofreadUseCase {
  const OneClickProofreadUseCase();

  static const LyricManualEditMarkerService _markers =
      LyricManualEditMarkerService();

  /// [scriptPreference] decides the Chinese script rows are unified to; by
  /// default the one recognition last unified to (see
  /// [scriptPreferenceFor]).
  OneClickProofreadResult build({
    required LyricDocument draft,
    OnlineLyricMatch? reference,
    Set<int> protectedIndices = const {},
    Duration? audioDuration,
    ChineseScriptPreference? scriptPreference,
    bool highConfidenceOnly = false,
    required DateTime appliedAt,
  }) {
    // Stable ids let protection and the first changed row follow rows
    // through insertions and deletions.
    var document = _markers.assignMissingLineIds(draft);
    final original = document;
    final protectedIds = <String>{
      for (final index in protectedIndices)
        if (index >= 0 && index < document.lines.length)
          ?document.lines[index].id,
    };
    Set<int> protectedNow() => {
      for (var index = 0; index < document.lines.length; index++)
        if (protectedIds.contains(document.lines[index].id)) index,
    };
    final changedIds = <String>{};
    void markChanged(int index) {
      if (index < 0 || index >= document.lines.length) return;
      final id = document.lines[index].id;
      if (id != null) changedIds.add(id);
    }

    var corrected = 0;
    var inserted = 0;
    var verified = 0;
    var uncertain = 0;
    var unmatched = 0;
    var referenceRejected = false;
    var referenceTimelineRepairs = 0;
    ProofreadSuggestionBatch? suggestions;
    final skippedProtected = <String>{};

    // Mechanical clean-up: punctuation, full-width letters, [音乐] marks and
    // caption boilerplate (谢谢观看) the recogniser invents on silence.
    final cleanup = const LyricTextCleanupService().plan(
      document,
      protectedIndices: protectedNow(),
    );
    for (final index in cleanup.skippedProtectedIndices) {
      if (document.lines[index].id case final id?) skippedProtected.add(id);
    }
    var removed = cleanup.removals.length;
    if (cleanup.hasChanges) {
      for (final change in cleanup.changes) {
        markChanged(change.index);
      }
      document = cleanup.applyTo(document);
    }

    // Simplified/traditional: recognisers mix both in one song. Only the
    // rows in the minority script change (or every row, when recognition
    // was told to output one script), so a consistent draft is untouched.
    final script = const ChineseScriptUnificationService().plan(
      document,
      preference: scriptPreference ?? scriptPreferenceFor(document),
      protectedIndices: protectedNow(),
    );
    for (final index in script.skippedProtectedIndices) {
      if (document.lines[index].id case final id?) skippedProtected.add(id);
    }
    if (script.hasChanges) {
      for (final change in script.changes) {
        markChanged(change.index);
      }
      document = script.applyTo(document);
    }

    // Recognition loops: only findings far beyond what songs repeat.
    const loopDetector = LyricAsrLoopDetector();
    final loops = loopDetector.plan(document, protectedIndices: protectedNow());
    final loopPositions = loops.defaultPositions.toSet();
    var loopFixes = 0;
    if (loopPositions.isNotEmpty) {
      final counts = loops.countFor(loopPositions);
      loopFixes = counts.rewritten;
      removed += counts.removed;
      for (final position in loopPositions) {
        final issue = loops.issues[position];
        if (!issue.removesRows) markChanged(issue.index);
      }
      document = loops.applyTo(document, loopPositions);
    }

    if (reference != null && (reference.accepted || highConfidenceOnly)) {
      final plan = const ApplyReferenceAlignmentUseCase().prepare(
        draft: document,
        input: reference.input,
        protectedLineIndices: protectedNow(),
        audioDuration: audioDuration,
      );
      final completion = const ReferenceTimelineCompletionService().buildPlan(
        document: document,
        alignment: plan.alignment,
        audioDuration: audioDuration,
      );
      final selection = const ReferenceAlignmentBatchSelector().select(
        alignment: plan.alignment,
        completionPlan: completion,
        minimumSimilarity: plan.minimumSimilarity,
        protectedLineIndices: plan.protectedLineIndices,
      );
      const slotResolver = ReferenceSlotReplacementResolver();
      final slotResolution = slotResolver.resolve(
        draft: document,
        alignment: plan.alignment,
        completionPlan: completion,
        protectedLineIndices: plan.protectedLineIndices,
      );
      // A candidate that failed the coverage gate may still correct rows it
      // matches confidently, but it must not add rows: an insertion from an
      // untrusted lyric is a structural guess (P0 of the judgment plan).
      // Also never auto-insert missing rows already resolved by in-place slot
      // replacement or flagged as overlapping an existing draft line.
      final acceptedReference = selection.safeReferenceIndices;
      var acceptedMissing = highConfidenceOnly
          ? const <int>{}
          : selection.safeMissingReferenceIndices
                .difference(slotResolution.consumedReferenceIndices)
                .difference(slotResolution.conflictingMissingReferenceIndices);
      var proposal = plan.apply(
        acceptedReferenceIndices: acceptedReference,
        acceptedMissingReferenceIndices: acceptedMissing,
        overriddenAsrLineIndices: const {},
        applyReferenceTiming: false,
      );
      if (_breaksTimeline(proposal) && acceptedMissing.isNotEmpty) {
        acceptedMissing = const {};
        proposal = plan.apply(
          acceptedReferenceIndices: acceptedReference,
          acceptedMissingReferenceIndices: acceptedMissing,
          overriddenAsrLineIndices: const {},
          applyReferenceTiming: false,
        );
      }
      if (_breaksTimeline(proposal)) {
        referenceRejected = true;
      } else {
        final result = proposal.result;
        final before = document;
        if (result.hasChanges) {
          document = proposal.materialize(appliedAt: appliedAt);
        }
        corrected = result.corrections.length;
        inserted = result.insertions.length;
        referenceTimelineRepairs = result.timelineRepairs.length;
        for (final correction in result.corrections) {
          markChanged(
            result.appliedIndexByOriginalIndex[correction.asrLineIndex] ??
                correction.asrLineIndex,
          );
        }
        for (final insertion in result.insertions) {
          markChanged(insertion.appliedLineIndex);
        }
        for (final index in result.skippedManuallyEditedIndices) {
          if (before.lines[index].id case final id?) skippedProtected.add(id);
        }

        // Apply safe in-place slot replacements (replace / splitReplace /
        // mergeReplace) using remapped indices so they never duplicate rows.
        final safeSlotActions = slotResolution.safeActions;
        if (safeSlotActions.isNotEmpty) {
          final remapped = <ReferenceSlotAction>[];
          for (final action in safeSlotActions) {
            final mappedIndices = <int>[
              for (final idx in action.asrLineIndices)
                result.appliedIndexByOriginalIndex[idx] ?? idx,
            ];
            if (mappedIndices.any(
              (idx) => idx < 0 || idx >= document.lines.length,
            )) {
              continue;
            }
            if (action.kind == ReferenceSlotActionKind.mergeReplace) {
              var contiguous = true;
              for (var i = 1; i < mappedIndices.length; i++) {
                if (mappedIndices[i] != mappedIndices[i - 1] + 1) {
                  contiguous = false;
                  break;
                }
              }
              if (!contiguous) continue;
            }
            for (final idx in mappedIndices) {
              markChanged(idx);
            }
            remapped.add(
              ReferenceSlotAction(
                kind: action.kind,
                asrLineIndices: mappedIndices,
                referenceIndices: action.referenceIndices,
                replacementTexts: action.replacementTexts,
                similarity: action.similarity,
                confidence: action.confidence,
                safeForAutoApply: action.safeForAutoApply,
                reason: action.reason,
              ),
            );
          }
          if (remapped.isNotEmpty) {
            document = _markers.assignMissingLineIds(
              slotResolver.applySlotActions(
                document: document,
                actions: remapped,
              ),
            );
            for (final action in remapped) {
              corrected += action.replacementTexts.length;
            }
          }
        }

        // Rows the lyric confirms word for word are as trustworthy as rows
        // it corrected (which the applier sets to 100).
        final lines = List<LyricLine>.of(document.lines);
        for (final entry in plan.alignment.entries) {
          final asrIndex = entry.asrLineIndex;
          if (asrIndex == null ||
              entry.status != ReferenceLineAlignmentStatus.identical ||
              entry.ambiguous ||
              entry.structuralMismatch ||
              plan.protectedLineIndices.contains(asrIndex)) {
            continue;
          }
          final index =
              result.appliedIndexByOriginalIndex[asrIndex] ?? asrIndex;
          if (index >= lines.length) continue;
          final line = lines[index];
          if (!line.hasConfidenceScore || line.confidence >= 100) continue;
          lines[index] = line.copyWith(confidence: 100);
          verified++;
        }
        if (verified > 0) document = document.copyWith(lines: lines);

        final protectedReferences = {
          for (final entry in plan.alignment.entries)
            if (entry.asrLineIndex case final index?
                when plan.protectedLineIndices.contains(index))
              entry.referenceIndex,
        };
        final reviewReplaceCount = slotResolution.reviewActions
            .where((action) => action.kind == ReferenceSlotActionKind.replace)
            .length;
        uncertain =
            selection.uncertainReferenceIndices
                .difference(protectedReferences)
                .length +
            reviewReplaceCount +
            selection.uncertainMissingReferenceIndices
                .difference(slotResolution.consumedReferenceIndices)
                .length +
            selection.safeMissingReferenceIndices
                .difference(acceptedMissing)
                .difference(slotResolution.consumedReferenceIndices)
                .length;
        if (!highConfidenceOnly) {
          suggestions = _suggestionsFor(
            plan: plan,
            selection: selection,
            completion: completion,
            slotResolution: slotResolution,
            appliedMissing: acceptedMissing,
          );
        }
        unmatched = plan.alignment.unmatchedAsrIndices
            .where((idx) => !slotResolution.consumedAsrIndices.contains(idx))
            .length;
        document = document.copyWith(
          metadata: {
            ...document.metadata,
            kOneClickProofreadMetadataKey: _provenance(
              reference,
              appliedAt,
              highConfidenceOnly: highConfidenceOnly,
            ),
          },
        );
      }
    }

    // Without a lyric, the other repeats of a chorus are the best evidence.
    var repetitionFixes = 0;
    if (reference == null || !reference.accepted || referenceRejected) {
      final report = const LyricRepetitionConsistencyService().analyze(
        document,
        protectedIndices: protectedNow(),
      );
      final choices = <int, int>{
        for (var index = 0; index < report.groups.length; index++)
          if (report.groups[index].selectedByDefault)
            index: report.groups[index].recommendedVariant!,
      };
      final changes = report.changesFor(document, choices);
      if (changes.isNotEmpty) {
        repetitionFixes = changes.length;
        for (final change in changes) {
          markChanged(change.index);
        }
        document = LyricRepetitionReport.apply(document, changes);
      }
    }

    // Timing repairs that follow from the neighbours; re-slotting a row out
    // of order is a judgement and is left to the timeline check.
    final timeline = const LyricTimelineRepairPlanner().plan(
      document,
      protectedIndices: protectedNow(),
      audioDuration: audioDuration,
    );
    final timelinePositions = {
      for (var position = 0; position < timeline.fixes.length; position++)
        if (timeline.fixes[position].confident) position,
    };
    if (timelinePositions.isNotEmpty) {
      for (final position in timelinePositions) {
        markChanged(timeline.fixes[position].index);
      }
      document = timeline.applyTo(document, timelinePositions);
    }

    int? firstChanged;
    for (var index = 0; index < document.lines.length; index++) {
      if (changedIds.contains(document.lines[index].id)) {
        firstChanged = index;
        break;
      }
    }

    final result = OneClickProofreadResult(
      document: document,
      reference: reference != null && (reference.accepted || highConfidenceOnly)
          ? reference
          : null,
      correctedLines: corrected,
      insertedLines: inserted,
      verifiedLines: verified,
      cleanedLines: cleanup.changes.length,
      scriptFixes: script.changes.length,
      removedLines: removed,
      loopFixes: loopFixes,
      repetitionFixes: repetitionFixes,
      timelineFixes: timelinePositions.length + referenceTimelineRepairs,
      uncertainLines: uncertain,
      unmatchedDraftLines: unmatched,
      skippedProtectedLines: skippedProtected.length,
      changes: OneClickProofreadChangeSet.diff(
        before: original,
        after: document,
      ),
      suggestions: suggestions,
      highConfidenceOnly: highConfidenceOnly,
      referenceRejected: referenceRejected,
      firstChangedIndex: firstChanged,
      manualLineIds: Set.unmodifiable(protectedIds),
    );
    // Nothing changed: hand back the caller's own document, without ids.
    if (!result.hasChanges) {
      return OneClickProofreadResult(
        document: draft,
        reference: result.reference,
        uncertainLines: uncertain,
        unmatchedDraftLines: unmatched,
        skippedProtectedLines: skippedProtected.length,
        suggestions: suggestions,
        highConfidenceOnly: highConfidenceOnly,
        referenceRejected: referenceRejected,
      );
    }
    return result;
  }

  /// The grey-zone suggestions of one pass (P1 of the judgment plan):
  /// uncertain replace rows worth showing (similarity at least
  /// [ProofreadSuggestionBatch.suggestionFloor], no structural mismatch, not
  /// manually edited) plus the insertions that need confirmation. Each
  /// suggestion carries the apply identity (target/anchor line id, mapped
  /// insertion span) the shared propose/apply path compiles (D-095).
  static ProofreadSuggestionBatch _suggestionsFor({
    required ReferenceAlignmentPlan plan,
    required ReferenceAlignmentBatchSelection selection,
    required ReferenceLineCompletionPlan completion,
    required ReferenceSlotResolution slotResolution,
    required Set<int> appliedMissing,
  }) {
    final uncertainRefs = selection.uncertainReferenceIndices;
    final uncertainMissing = selection.uncertainMissingReferenceIndices;
    final threshold = LyricAlignmentService.defaultAutoReplaceThreshold;
    final suggestions = <ProofreadSuggestion>[];
    for (final entry in plan.alignment.entries) {
      final asrIndex = entry.asrLineIndex;
      if (asrIndex == null) continue;
      if (!uncertainRefs.contains(entry.referenceIndex)) continue;
      if (plan.protectedLineIndices.contains(asrIndex)) continue;
      if (entry.structuralMismatch) continue;
      if (entry.similarity < ProofreadSuggestionBatch.suggestionFloor) {
        continue;
      }
      if (entry.similarity >= threshold) continue;
      final row = plan.draft.lines[asrIndex];
      suggestions.add(
        ProofreadSuggestion(
          key: ProofreadSuggestion.keyFor(
            ProofreadSuggestionKind.correction,
            entry.referenceIndex,
          ),
          kind: ProofreadSuggestionKind.correction,
          referenceIndex: entry.referenceIndex,
          proposedText: entry.referenceText,
          similarity: entry.similarity,
          draftText: row.text,
          rowNumber: asrIndex + 1,
          startTime: entry.startTime ?? row.startTime,
          targetLineId: row.id,
        ),
      );
    }
    // Surface review-level slot replacements as corrections (never insertions).
    for (final action in slotResolution.reviewActions) {
      if (action.kind != ReferenceSlotActionKind.replace) continue;
      final asrIndex = action.asrLineIndices.first;
      if (plan.protectedLineIndices.contains(asrIndex)) continue;
      final row = plan.draft.lines[asrIndex];
      final refIndex = action.referenceIndices.first;
      suggestions.add(
        ProofreadSuggestion(
          key: ProofreadSuggestion.keyFor(
            ProofreadSuggestionKind.correction,
            refIndex,
          ),
          kind: ProofreadSuggestionKind.correction,
          referenceIndex: refIndex,
          proposedText: action.replacementTexts.first,
          similarity: action.similarity,
          draftText: row.text,
          rowNumber: asrIndex + 1,
          startTime: row.startTime,
          targetLineId: row.id,
        ),
      );
    }
    final draftLines = plan.draft.lines.length;
    for (final insertion in completion.insertions) {
      if (slotResolution.consumedReferenceIndices.contains(
        insertion.referenceIndex,
      )) {
        continue;
      }
      if (!uncertainMissing.contains(insertion.referenceIndex) &&
          !slotResolution.conflictingMissingReferenceIndices.contains(
            insertion.referenceIndex,
          )) {
        continue;
      }
      if (appliedMissing.contains(insertion.referenceIndex)) continue;
      final appends = insertion.insertBeforeAsrLineIndex >= draftLines;
      final hasConflict = slotResolution.conflictingMissingReferenceIndices
          .contains(insertion.referenceIndex);
      suggestions.add(
        ProofreadSuggestion(
          key: ProofreadSuggestion.keyFor(
            ProofreadSuggestionKind.insertion,
            insertion.referenceIndex,
          ),
          kind: ProofreadSuggestionKind.insertion,
          referenceIndex: insertion.referenceIndex,
          proposedText: insertion.text,
          similarity: 0,
          rowNumber: appends ? null : insertion.insertBeforeAsrLineIndex + 1,
          startTime: insertion.startTime,
          anchorLineId: appends
              ? null
              : plan.draft.lines[insertion.insertBeforeAsrLineIndex].id,
          insertionStart: insertion.startTime,
          insertionEnd: insertion.endTime,
          insertionTimingProvenance: insertion.timingProvenance,
          hasTimelineConflictRisk: hasConflict,
        ),
      );
    }
    return ProofreadSuggestionBatch(List.unmodifiable(suggestions));
  }

  /// The script preference recorded by the last unification (recognition
  /// applies the user's 中文字形 setting and records it), else automatic.
  static ChineseScriptPreference scriptPreferenceFor(LyricDocument document) {
    final record = ChineseScriptUnificationRecord.tryParse(
      document.metadata[ChineseScriptUnificationService.metadataKey],
    );
    if (record == null || record.preference == ChineseScriptPreference.keep) {
      return ChineseScriptPreference.auto;
    }
    return record.preference;
  }

  static bool _breaksTimeline(ReferenceAlignmentProposal proposal) =>
      proposal.result.timelineComparison?.hasIntroducedSeriousIssues == true;

  static Map<String, dynamic> _provenance(
    OnlineLyricMatch match,
    DateTime appliedAt, {
    required bool highConfidenceOnly,
  }) => <String, dynamic>{
    'appliedAt': appliedAt.toIso8601String(),
    if (highConfidenceOnly) 'highConfidenceOnly': true,
    'source': match.candidate.source.name,
    'sourceId': match.candidate.sourceId,
    'title': match.candidate.title,
    'artist': match.candidate.artist,
    'draftCoverage': double.parse(match.draftCoverage.toStringAsFixed(3)),
    'referenceCoverage': double.parse(
      match.referenceCoverage.toStringAsFixed(3),
    ),
    'timed': match.input.timed,
    if (match.timingOffset != null)
      'timingOffsetMs': match.timingOffset!.inMilliseconds,
    'timingDropped': match.timingDropped,
  };
}
