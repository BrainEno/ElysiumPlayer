// Copyright (c) 2026, the lyric-forge-ktv project authors.
//
// 批次屏收编（D-095）：把一键校对灰区批次屏接受的建议键编译进共用
// propose/apply 词汇（`ProofreadProposal`/`ProofreadProposalApplier`），
// 与 MCP 代理走同一套落盘原语。forced-keys 重放语义退役，语义等价链：
//
// * 改词=replace（文本替换，行时间原样，D-052）；
// * 补行=insert + 对齐映射时长注入（applier 的 span 注入通道）；
// * 映射时长先交时间轴 auto-repair（只重排 estimated/interpolated 补行，
//   reference-timed 与本地行不动），再用同一时间轴比对器验收；仍有
//   严重问题则丢弃本批全部补行、只落改词（与旧 _breaksTimeline 级联
//   等价：安全行已在第一遍落定，被丢弃的只有本批补行）；
// * 每次应用=一个备份快照+一条来源记录（actor=user:batch），
//   手动编辑行永不修改；
// * 口径沿用旧批次屏：appliedCount=落定的建议数，
//   droppedCount=接受但未落定的建议数（补行与时间轴冲突等）。
library;

import 'package:lyric_forge_ktv/features/lyrics/domain/models/timing_provenance.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/one_click_proofread_suggestions.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_proposal.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_manual_edit_marker_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_timeline_auto_repair_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_timeline_validator.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

/// The materialized batch apply: new document plus the audit trail.
class ProofreadSuggestionApplyResult {
  final LyricDocument document;
  final List<ProofreadDecisionOutcome> outcomes;

  /// Accepted suggestions that landed (replace or insert).
  final int appliedCount;

  /// Accepted suggestions that did not land (missing target row, manual-row
  /// rejection, or an insertion dropped by the timeline gate).
  final int droppedCount;

  /// The first output row this apply changed, to select in the editor.
  final int? firstChangedIndex;

  const ProofreadSuggestionApplyResult({
    required this.document,
    required this.outcomes,
    required this.appliedCount,
    required this.droppedCount,
    this.firstChangedIndex,
  });
}

class ProofreadSuggestionBatchApplier {
  const ProofreadSuggestionBatchApplier();

  /// Compiles the accepted suggestion keys into row decisions and applies
  /// them through [ProofreadProposalApplier]. [draft] is the current
  /// document (the id universe the suggestions were built in);
  /// [backupBase] is the pre-proofread document, so one undo restores
  /// everything the two passes changed.
  ProofreadSuggestionApplyResult apply({
    required LyricDocument draft,
    required LyricDocument? backupBase,
    required ProofreadSuggestionBatch batch,
    required Set<String> acceptedKeys,
    Set<String> manualLineIds = const {},
    required DateTime appliedAt,
    String actor = 'user:batch',
    String? evidence,
  }) {
    final withIds = const LyricManualEditMarkerService().assignMissingLineIds(
      draft,
    );
    final accepted = [
      for (final suggestion in batch.suggestions)
        if (acceptedKeys.contains(suggestion.key)) suggestion,
    ];
    ProofreadSuggestionApplyResult settle(
      List<ProofreadDecisionOutcome> outcomes,
      LyricDocument document,
    ) {
      final applied = outcomes
          .where((outcome) => outcome.status == ProofreadDecisionStatus.applied)
          .length;
      return ProofreadSuggestionApplyResult(
        document: document,
        outcomes: List.unmodifiable(outcomes),
        appliedCount: applied,
        droppedCount: accepted.length - applied,
        firstChangedIndex: _firstChanged(withIds, document),
      );
    }

    final decisions = <ProofreadRowDecision>[];
    final insertionSpans = <int, ({Duration start, Duration end})>{};
    final insertionProvenance = <int, LyricTimingProvenance>{};
    for (final suggestion in accepted) {
      switch (suggestion.kind) {
        case ProofreadSuggestionKind.correction:
          final lineId = suggestion.targetLineId;
          if (lineId == null) continue;
          decisions.add(
            ProofreadRowDecision(
              kind: ProofreadDecisionKind.replace,
              lineId: lineId,
              text: suggestion.proposedText,
              reason: 'batch-suggestion:${suggestion.key}',
            ),
          );
        case ProofreadSuggestionKind.insertion:
          decisions.add(
            ProofreadRowDecision(
              kind: ProofreadDecisionKind.insert,
              anchorLineId: suggestion.anchorLineId,
              text: suggestion.proposedText,
              reason: 'batch-suggestion:${suggestion.key}',
            ),
          );
          final index = decisions.length - 1;
          final start = suggestion.insertionStart;
          final end = suggestion.insertionEnd;
          if (start != null && end != null) {
            insertionSpans[index] = (start: start, end: end);
          }
          insertionProvenance[index] =
              suggestion.insertionTimingProvenance ??
              LyricTimingProvenance.interpolated;
      }
    }
    if (decisions.isEmpty) return settle(const [], withIds);

    final proposal = ProofreadProposal(
      actor: actor,
      evidence: evidence,
      decisions: decisions,
    );
    final first = const ProofreadProposalApplier().apply(
      draft: withIds,
      backupBase: backupBase,
      proposal: proposal,
      appliedAt: appliedAt,
      manualLineIds: manualLineIds,
      insertionSpans: insertionSpans,
    );
    if (!first.changed) return settle(first.outcomes, first.document);

    // The auto-repair may redistribute estimated/interpolated inserted rows
    // whose mapped span conflicts with lyric order; reference-timed rows and
    // local rows keep their times. Manual rows are protected throughout.
    final beforeById = {
      for (final line in withIds.lines)
        if (line.id != null) line.id!: line,
    };
    final changedIndices = <int>{};
    final manualIndices = <int>{};
    final provenanceByIndex = <int, LyricTimingProvenance>{};
    // Applied insert decisions, in decision order — the applier produced one
    // new row per applied insert, in the same order.
    final appliedInserts = <int>[];
    for (var index = 0; index < first.outcomes.length; index++) {
      final outcome = first.outcomes[index];
      if (outcome.decision.kind != ProofreadDecisionKind.insert ||
          outcome.status != ProofreadDecisionStatus.applied) {
        continue;
      }
      for (
        var decisionIndex = 0;
        decisionIndex < decisions.length;
        decisionIndex++
      ) {
        if (identical(decisions[decisionIndex], outcome.decision)) {
          appliedInserts.add(decisionIndex);
          break;
        }
      }
    }
    var insertedSeen = 0;
    for (var index = 0; index < first.document.lines.length; index++) {
      final line = first.document.lines[index];
      final id = line.id;
      if (id != null && manualLineIds.contains(id)) {
        manualIndices.add(index);
      }
      final previous = id == null ? null : beforeById[id];
      final isNew = previous == null;
      if (isNew ||
          previous.text != line.text ||
          previous.startTime != line.startTime ||
          previous.endTime != line.endTime) {
        changedIndices.add(index);
      }
      if (isNew && insertedSeen < appliedInserts.length) {
        provenanceByIndex[index] =
            insertionProvenance[appliedInserts[insertedSeen]] ??
            LyricTimingProvenance.interpolated;
      }
      if (isNew) insertedSeen++;
    }
    final repaired = const LyricTimelineAutoRepairService().repair(
      lines: first.document.lines,
      changedLineIndices: changedIndices,
      timingProvenanceByLineIndex: provenanceByIndex,
      protectedLineIndices: manualIndices,
    );
    final repairedDocument = first.document.copyWith(lines: repaired.lines);

    final comparison = const LyricTimelineValidator().compare(
      before: withIds.lines,
      after: repaired.lines,
      globalOffset: withIds.globalOffset ?? Duration.zero,
    );
    if (!comparison.hasIntroducedSeriousIssues || insertionSpans.isEmpty) {
      return settle(first.outcomes, repairedDocument);
    }

    // The forced insertions broke the timeline even after the repair pass:
    // drop only those and keep the replacements (the old replay cascade's
    // first stage — the safe rows of the first pass are already committed).
    final outcomes = <ProofreadDecisionOutcome>[
      for (final outcome in first.outcomes)
        outcome.decision.kind == ProofreadDecisionKind.insert &&
                outcome.status == ProofreadDecisionStatus.applied
            ? ProofreadDecisionOutcome(
                decision: outcome.decision,
                status: ProofreadDecisionStatus.rejectedTimelineConflict,
              )
            : outcome,
    ];
    final keptDecisions = [
      for (final decision in decisions)
        if (decision.kind != ProofreadDecisionKind.insert) decision,
    ];
    if (keptDecisions.isEmpty) return settle(outcomes, withIds);
    final second = const ProofreadProposalApplier().apply(
      draft: withIds,
      backupBase: backupBase,
      proposal: ProofreadProposal(
        actor: actor,
        evidence: evidence,
        decisions: keptDecisions,
      ),
      appliedAt: appliedAt,
      manualLineIds: manualLineIds,
    );
    final finalOutcomes = <ProofreadDecisionOutcome>[
      for (final outcome in outcomes)
        outcome.decision.kind == ProofreadDecisionKind.insert
            ? outcome
            : second.outcomes.firstWhere(
                (candidate) => identical(candidate.decision, outcome.decision),
                orElse: () => outcome,
              ),
    ];
    return settle(finalOutcomes, second.document);
  }

  static int? _firstChanged(LyricDocument before, LyricDocument after) {
    final beforeIds = {
      for (final line in before.lines)
        if (line.id != null) line.id,
    };
    for (var index = 0; index < after.lines.length; index++) {
      final line = after.lines[index];
      final id = line.id;
      if (id == null || !beforeIds.contains(id)) return index;
    }
    for (
      var index = 0;
      index < after.lines.length && index < before.lines.length;
      index++
    ) {
      if (after.lines[index].text != before.lines[index].text) return index;
    }
    return null;
  }
}
