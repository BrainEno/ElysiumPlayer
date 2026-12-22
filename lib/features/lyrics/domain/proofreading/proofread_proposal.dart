/// The shared propose/apply primitives of the judgment plan (§5.2 of
/// `docs/lyric_proofread_judgment_plan.md`): one decision vocabulary for the
/// batch screen's reference proposals and for an agent's row-level
/// adjudication over MCP.
///
/// Three invariants hold by construction:
/// - decisions carry no timing fields, so the timeline stays the recording's
///   own (D-052);
/// - rows the user edited by hand are never modified;
/// - every apply writes one backup snapshot (the existing
///   `kReferenceAlignmentBackupKey` convention, restorable through
///   `ReferenceAlignmentRestoreService`) and one provenance record naming
///   the actor and each reason.
library;

import '../../../project/domain/models/lyric_document.dart';
import '../services/lyric_manual_edit_marker_service.dart';
import '../services/reference_alignment_restore_service.dart';
import '../services/reference_slot_replacement_resolver.dart';

/// Provenance key written by [ProofreadProposalApplier].
const String kProofreadProposalProvenanceKey = 'agentProofread';

/// What a decision proposes for one row or one gap.
enum ProofreadDecisionKind {
  /// Replace the row's text; the row keeps its local timing.
  replace,

  /// Replace one merged row with multiple lines split proportionally inside
  /// the row's exact `[startTime, endTime]` span.
  splitReplace,

  /// Replace contiguous fragmented rows with one line spanning
  /// `[first.startTime, last.endTime]`.
  mergeReplace,

  /// Leave the row as it is; recorded for the audit trail.
  keep,

  /// Insert a row before [ProofreadRowDecision.anchorLineId] (or append).
  insert,

  /// Remove the row.
  delete,
}

/// One adjudication. Text and row structure only — never timing.
class ProofreadRowDecision {
  const ProofreadRowDecision({
    required this.kind,
    this.lineId,
    this.lineIds,
    this.anchorLineId,
    this.text,
    this.texts,
    this.reason,
  });

  static const _forbiddenTimingKeys = <String>{
    'startTimeMs',
    'endTimeMs',
    'startTime',
    'endTime',
    'offsetMs',
    'globalOffsetMs',
  };

  /// Parses one tool argument row; returns the error message when the shape
  /// is wrong, so the caller can reject per row instead of failing the batch.
  static ProofreadRowDecision? tryParse(
    Map<String, dynamic> raw,
    List<String> errors,
  ) {
    final timingKeys = raw.keys.where(_forbiddenTimingKeys.contains).toList();
    if (timingKeys.isNotEmpty) {
      errors.add(
        'decisions must not carry timing fields (${timingKeys.join(', ')}): '
        'the recording keeps the timeline',
      );
      return null;
    }
    final kind = switch (raw['kind']) {
      'replace' => ProofreadDecisionKind.replace,
      'split_replace' || 'splitReplace' => ProofreadDecisionKind.splitReplace,
      'merge_replace' || 'mergeReplace' => ProofreadDecisionKind.mergeReplace,
      'keep' => ProofreadDecisionKind.keep,
      'insert' => ProofreadDecisionKind.insert,
      'delete' => ProofreadDecisionKind.delete,
      _ => null,
    };
    if (kind == null) {
      errors.add('unknown kind: ${raw['kind']}');
      return null;
    }
    final lineId = raw['lineId'];
    final lineIdsRaw = raw['lineIds'];
    final anchorLineId = raw['anchorLineId'];
    final text = raw['text'];
    final textsRaw = raw['texts'];
    final reason = raw['reason'];

    List<String>? lineIds;
    if (lineIdsRaw is List) {
      if (lineIdsRaw.every((item) => item is String && item.isNotEmpty)) {
        lineIds = lineIdsRaw.cast<String>();
      } else {
        errors.add('lineIds must be an array of non-empty strings');
        return null;
      }
    }
    List<String>? texts;
    if (textsRaw is List) {
      if (textsRaw.every((item) => item is String)) {
        texts = textsRaw.cast<String>();
      } else {
        errors.add('texts must be an array of strings');
        return null;
      }
    }

    if (kind == ProofreadDecisionKind.splitReplace) {
      if (lineId is! String || lineId.isEmpty) {
        errors.add('split_replace needs a lineId');
        return null;
      }
      if (texts == null || texts.length < 2) {
        errors.add('split_replace needs texts with at least 2 items');
        return null;
      }
    } else if (kind == ProofreadDecisionKind.mergeReplace) {
      if (lineIds == null || lineIds.length < 2) {
        errors.add('merge_replace needs lineIds with at least 2 items');
        return null;
      }
      if (text is! String) {
        errors.add('merge_replace needs text');
        return null;
      }
    } else {
      if (kind != ProofreadDecisionKind.insert && lineId is! String) {
        errors.add('kind ${kind.name} needs a lineId');
        return null;
      }
      if (kind == ProofreadDecisionKind.insert && text is! String) {
        errors.add('insert needs text');
        return null;
      }
      if (kind == ProofreadDecisionKind.replace && text is! String) {
        errors.add('replace needs text');
        return null;
      }
    }
    return ProofreadRowDecision(
      kind: kind,
      lineId: lineId is String ? lineId : null,
      lineIds: lineIds == null ? null : List.unmodifiable(lineIds),
      anchorLineId: anchorLineId is String ? anchorLineId : null,
      text: text is String ? text : null,
      texts: texts == null ? null : List.unmodifiable(texts),
      reason: reason is String ? reason : null,
    );
  }

  final ProofreadDecisionKind kind;

  /// Target row id for replace/splitReplace/keep/delete.
  final String? lineId;

  /// Target row ids (contiguous) for mergeReplace.
  final List<String>? lineIds;

  /// Insert position: the new row goes before this row; null appends.
  final String? anchorLineId;

  /// The replacement or inserted text.
  final String? text;

  /// Replacement texts for splitReplace.
  final List<String>? texts;

  /// Why the actor decided this; recorded in provenance.
  final String? reason;

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.name,
    if (lineId != null) 'lineId': lineId,
    if (lineIds != null) 'lineIds': lineIds,
    if (anchorLineId != null) 'anchorLineId': anchorLineId,
    if (text != null) 'text': text,
    if (texts != null) 'texts': texts,
    if (reason != null) 'reason': reason,
  };
}

/// One adjudication round: who decided, on what evidence, and what they
/// decided per row.
class ProofreadProposal {
  const ProofreadProposal({
    required this.actor,
    required this.decisions,
    this.evidence,
  });

  /// Who judged, e.g. `mcp:claude-desktop`; lands in provenance.
  final String actor;

  /// What the decisions were based on, e.g. the candidate that was examined.
  final String? evidence;

  final List<ProofreadRowDecision> decisions;
}

/// What one decision did; feeds the provenance record and the tool reply.
enum ProofreadDecisionStatus {
  applied,
  kept,
  rejectedManualEdit,
  rejectedMissingRow,
  rejectedInvalid,

  /// The decision was valid but applying it would have introduced serious
  /// timeline issues (the batch screen's forced insertions, dropped by the
  /// compile-time timeline gate).
  rejectedTimelineConflict,
}

/// One applied (or refused) decision with its outcome.
class ProofreadDecisionOutcome {
  const ProofreadDecisionOutcome({
    required this.decision,
    required this.status,
  });

  final ProofreadRowDecision decision;
  final ProofreadDecisionStatus status;

  Map<String, Object?> toJson() => <String, Object?>{
    ...decision.toJson(),
    'status': status.name,
  };
}

/// The materialized apply: new document plus the audit trail.
class ProofreadProposalResult {
  const ProofreadProposalResult({
    required this.document,
    required this.outcomes,
    required this.changed,
  });

  final LyricDocument document;
  final List<ProofreadDecisionOutcome> outcomes;

  /// False for an all-keep proposal: no backup or provenance is written.
  final bool changed;

  int get appliedCount =>
      outcomes.where((o) => o.status == ProofreadDecisionStatus.applied).length;

  List<ProofreadDecisionOutcome> get rejected => [
    for (final outcome in outcomes)
      if (outcome.status == ProofreadDecisionStatus.rejectedManualEdit ||
          outcome.status == ProofreadDecisionStatus.rejectedMissingRow ||
          outcome.status == ProofreadDecisionStatus.rejectedInvalid)
        outcome,
  ];
}

/// Applies a [ProofreadProposal] to a draft document.
class ProofreadProposalApplier {
  const ProofreadProposalApplier();

  static const Duration _tailDuration = Duration(seconds: 5);

  ProofreadProposalResult apply({
    required LyricDocument draft,
    required LyricDocument? backupBase,
    required ProofreadProposal proposal,
    required DateTime appliedAt,
    Set<String> manualLineIds = const {},

    /// Mapped recording spans for insert decisions, keyed by the decision's
    /// index in [ProofreadProposal.decisions]. A decision with a span is
    /// inserted exactly at that span (the batch screen injects the alignment's
    /// mapped timing); a decision without one keeps the mid-gap rule below,
    /// which is the agent path — agents never author timing (D-052).
    Map<int, ({Duration start, Duration end})> insertionSpans = const {},
  }) {
    final withIds = const LyricManualEditMarkerService().assignMissingLineIds(
      draft,
    );
    final manual = const LyricManualEditMarkerService().prune(
      withIds,
      manualLineIds.toSet(),
    );
    final rows = List<LyricLine>.of(withIds.lines);
    final outcomes = <ProofreadDecisionOutcome>[];
    final insertedAt = <int>[];
    final decisions = proposal.decisions;
    for (
      var decisionIndex = 0;
      decisionIndex < decisions.length;
      decisionIndex++
    ) {
      final decision = decisions[decisionIndex];
      final index = _indexOf(rows, decision.lineId);
      switch (decision.kind) {
        case ProofreadDecisionKind.keep:
          outcomes.add(
            ProofreadDecisionOutcome(
              decision: decision,
              status: index == null
                  ? ProofreadDecisionStatus.rejectedMissingRow
                  : ProofreadDecisionStatus.kept,
            ),
          );
        case ProofreadDecisionKind.replace:
          if (index == null) {
            outcomes.add(
              _reject(decision, ProofreadDecisionStatus.rejectedMissingRow),
            );
            continue;
          }
          if (manual.contains(decision.lineId)) {
            outcomes.add(
              _reject(decision, ProofreadDecisionStatus.rejectedManualEdit),
            );
            continue;
          }
          rows[index] = rows[index].copyWith(text: decision.text!);
          outcomes.add(_applied(decision));
        case ProofreadDecisionKind.splitReplace:
          if (index == null) {
            outcomes.add(
              _reject(decision, ProofreadDecisionStatus.rejectedMissingRow),
            );
            continue;
          }
          if (manual.contains(decision.lineId)) {
            outcomes.add(
              _reject(decision, ProofreadDecisionStatus.rejectedManualEdit),
            );
            continue;
          }
          final texts = decision.texts;
          if (texts == null || texts.length < 2) {
            outcomes.add(
              _reject(decision, ProofreadDecisionStatus.rejectedInvalid),
            );
            continue;
          }
          final splitRows =
              ReferenceSlotReplacementResolver.splitLineAcrossSpan(
                rows[index],
                texts,
              );
          rows.replaceRange(index, index + 1, splitRows);
          // Shift any later pending mid-gap insertion positions.
          final delta = splitRows.length - 1;
          if (delta != 0) {
            for (var p = 0; p < insertedAt.length; p++) {
              if (insertedAt[p] > index) insertedAt[p] += delta;
            }
          }
          outcomes.add(_applied(decision));
        case ProofreadDecisionKind.mergeReplace:
          final ids = decision.lineIds;
          if (ids == null || ids.length < 2) {
            outcomes.add(
              _reject(decision, ProofreadDecisionStatus.rejectedInvalid),
            );
            continue;
          }
          final found = <int>[];
          var missingAny = false;
          var manualHit = false;
          for (final id in ids) {
            final rowIdx = _indexOf(rows, id);
            if (rowIdx == null) {
              missingAny = true;
              break;
            }
            if (manual.contains(id)) manualHit = true;
            found.add(rowIdx);
          }
          if (missingAny) {
            outcomes.add(
              _reject(decision, ProofreadDecisionStatus.rejectedMissingRow),
            );
            continue;
          }
          if (manualHit) {
            outcomes.add(
              _reject(decision, ProofreadDecisionStatus.rejectedManualEdit),
            );
            continue;
          }
          found.sort();
          final contiguous = List.generate(
            found.length,
            (i) => found.first + i,
          ).every((v) => found.contains(v));
          if (!contiguous) {
            outcomes.add(
              _reject(decision, ProofreadDecisionStatus.rejectedInvalid),
            );
            continue;
          }
          final first = found.first;
          final last = found.last;
          final merged = LyricLine(
            id: rows[first].id,
            text: decision.text!,
            startTime: rows[first].startTime,
            endTime: rows[last].endTime,
            confidence: 100,
            isChorus: rows[first].isChorus,
          );
          rows.replaceRange(first, last + 1, [merged]);
          final delta = -(last - first);
          if (delta != 0) {
            for (var p = 0; p < insertedAt.length; p++) {
              if (insertedAt[p] > last) insertedAt[p] += delta;
            }
          }
          outcomes.add(_applied(decision));
        case ProofreadDecisionKind.delete:
          if (index == null) {
            outcomes.add(
              _reject(decision, ProofreadDecisionStatus.rejectedMissingRow),
            );
            continue;
          }
          if (manual.contains(decision.lineId)) {
            outcomes.add(
              _reject(decision, ProofreadDecisionStatus.rejectedManualEdit),
            );
            continue;
          }
          rows.removeAt(index);
          outcomes.add(_applied(decision));
        case ProofreadDecisionKind.insert:
          final anchor = _indexOf(rows, decision.anchorLineId);
          if (decision.anchorLineId != null && anchor == null) {
            outcomes.add(
              _reject(decision, ProofreadDecisionStatus.rejectedMissingRow),
            );
            continue;
          }
          final position = anchor ?? rows.length;
          final span = insertionSpans[decisionIndex];
          rows.insert(
            position,
            LyricLine(
              text: decision.text!,
              startTime: span?.start ?? Duration.zero,
              endTime: span?.end ?? Duration.zero,
            ),
          );
          // Span-injected rows are timed already; only the mid-gap
          // placeholders wait for `_interpolateInserted`.
          if (span == null) insertedAt.add(position);
          outcomes.add(_applied(decision));
      }
    }
    var changed = insertedAt.isNotEmpty;
    for (final outcome in outcomes) {
      if (outcome.status == ProofreadDecisionStatus.applied) {
        changed = true;
        break;
      }
    }
    if (!changed) {
      return ProofreadProposalResult(
        document: withIds,
        outcomes: List.unmodifiable(outcomes),
        changed: false,
      );
    }
    final timed = _interpolateInserted(withIds, rows, insertedAt);
    final withNewIds = const LyricManualEditMarkerService()
        .assignMissingLineIds(timed);
    final backupSource = backupBase ?? withIds;
    final backup = LyricDocument(
      language: backupSource.language,
      lines: backupSource.lines,
      globalOffset: backupSource.globalOffset,
      metadata: Map<String, dynamic>.from(backupSource.metadata)
        ..remove(kReferenceAlignmentBackupKey),
    );
    final metadata = Map<String, dynamic>.from(withIds.metadata)
      ..[kReferenceAlignmentBackupKey] = <String, dynamic>{
        'createdAt': appliedAt.toIso8601String(),
        'reason': 'agent-proposal',
        'source': 'mcp',
        'format': 'proposal',
        'timed': false,
        'referenceOffsetMs': 0,
        'lineCount': backup.lines.length,
        'document': backup.toJson(),
      }
      ..[kProofreadProposalProvenanceKey] = <String, dynamic>{
        'appliedAt': appliedAt.toIso8601String(),
        'actor': proposal.actor,
        if (proposal.evidence != null) 'evidence': proposal.evidence,
        'decisions': [for (final outcome in outcomes) outcome.toJson()],
      };
    return ProofreadProposalResult(
      document: withNewIds.copyWith(metadata: metadata),
      outcomes: List.unmodifiable(outcomes),
      changed: true,
    );
  }

  static ProofreadDecisionOutcome _applied(ProofreadRowDecision decision) =>
      ProofreadDecisionOutcome(
        decision: decision,
        status: ProofreadDecisionStatus.applied,
      );

  static ProofreadDecisionOutcome _reject(
    ProofreadRowDecision decision,
    ProofreadDecisionStatus status,
  ) => ProofreadDecisionOutcome(decision: decision, status: status);

  static int? _indexOf(List<LyricLine> rows, String? lineId) {
    if (lineId == null) return null;
    for (var index = 0; index < rows.length; index++) {
      if (rows[index].id == lineId) return index;
    }
    return null;
  }

  /// Inserts get a mid-gap time; the agent never authors timing (D-052).
  /// Rows sharing one gap split it evenly in order.
  static LyricDocument _interpolateInserted(
    LyricDocument base,
    List<LyricLine> rows,
    List<int> insertedAt,
  ) {
    if (insertedAt.isEmpty) return base.copyWith(lines: rows);
    final positions = insertedAt.toSet();
    final lines = <LyricLine>[];
    for (var index = 0; index < rows.length; index++) {
      if (!positions.contains(index)) {
        lines.add(rows[index]);
        continue;
      }
      var runEnd = index;
      while (runEnd + 1 < rows.length && positions.contains(runEnd + 1)) {
        runEnd++;
      }
      Duration? gapStart;
      for (var back = index - 1; back >= 0; back--) {
        if (!positions.contains(back)) {
          gapStart = rows[back].endTime;
          break;
        }
      }
      Duration? gapEnd;
      for (var next = runEnd + 1; next < rows.length; next++) {
        if (!positions.contains(next)) {
          gapEnd = rows[next].startTime;
          break;
        }
      }
      var start = gapStart ?? Duration.zero;
      if (gapEnd != null && gapEnd <= start) gapEnd = null;
      final end = gapEnd ?? start + _tailDuration;
      final runLength = runEnd - index + 1;
      final span = (end - start).inMicroseconds;
      for (var slot = 0; slot < runLength; slot++) {
        final slotStart =
            start + Duration(microseconds: span * slot ~/ runLength);
        var slotEnd =
            start + Duration(microseconds: span * (slot + 1) ~/ runLength);
        if (slotEnd <= slotStart) {
          slotEnd = slotStart + const Duration(milliseconds: 200);
        }
        lines.add(
          LyricLine(
            text: rows[index + slot].text,
            startTime: slotStart,
            endTime: slotEnd,
          ),
        );
      }
      index = runEnd;
    }
    return base.copyWith(lines: lines);
  }
}
