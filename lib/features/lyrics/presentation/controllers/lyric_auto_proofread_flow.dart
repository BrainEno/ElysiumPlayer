import 'package:flutter/material.dart';

import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../domain/models/reference_lyric_input.dart';
import '../../domain/online/online_lyric_query.dart';
import '../../domain/online/song_tags.dart';
import '../../domain/proofreading/auto_proofread_service.dart';
import '../../domain/proofreading/one_click_proofread_use_case.dart';
import '../../domain/proofreading/proofread_outcome_journal.dart';
import '../auto_proofread/auto_proofread_suggestion_batch_dialog.dart';
import '../widgets/auto_proofread_dialogs.dart';
import 'lyric_editor_proofreading_coordinator.dart';

/// The interaction around [AutoProofreadService]: search, ask only when no
/// lyric matched, preview the changes once before applying them as one
/// undoable change, and offer the review of what stayed uncertain.
///
/// Every finished run also lands one content-free record in the
/// [ProofreadOutcomeJournal] (round 69): the landing/status distribution is
/// the evidence the judgment plan asks for before its thresholds are tuned.
class LyricAutoProofreadFlow {
  final LyricEditorProofreadFlowHost host;
  final AutoProofreadService service;

  /// Opens the reference review for [input] on [document]; used for the rows
  /// the online lyric could not settle.
  final Future<void> Function({
    required LyricDocument document,
    required int revision,
    required ReferenceLyricInput input,
  })
  reviewReference;

  /// Opens the paste-a-lyric flow on [document].
  final Future<void> Function({
    required LyricDocument document,
    required int revision,
  })
  pasteReference;
  final DateTime Function() clock;

  /// Reads the audio file's tags for a second search when the project name
  /// finds nothing (D-055); null searches by the project name only.
  final SongTagReader? tagReader;

  /// Where finished runs leave their landing record; null records nothing.
  final ProofreadOutcomeJournal? outcomeJournal;

  LyricAutoProofreadFlow({
    required this.host,
    required this.service,
    required this.reviewReference,
    required this.pasteReference,
    this.tagReader,
    this.outcomeJournal,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  static bool _asksForFallback(AutoProofreadLyricStatus status) =>
      status == AutoProofreadLyricStatus.noTitle ||
      status == AutoProofreadLyricStatus.notFound ||
      status == AutoProofreadLyricStatus.noMatch;

  Future<void> run({
    required ProjectManifest project,
    required LyricDocument document,
    required int revision,
  }) async {
    ProofreadRunRecord record;
    try {
      record = await _runInner(
        project: project,
        document: document,
        revision: revision,
      );
    } on Object {
      // The screen shows the P0 failure message; the journal keeps the
      // landing so 「校对落点」 also counts the runs that died.
      await _record(_base(landing: ProofreadRunLanding.error, status: null));
      rethrow;
    }
    await _record(record);
  }

  Future<void> _record(ProofreadRunRecord record) async {
    final journal = outcomeJournal;
    if (journal == null) return;
    try {
      await journal.record(record);
    } on Object {
      // The journal must never break the run it describes.
    }
  }

  ProofreadRunRecord _base({
    required ProofreadRunLanding landing,
    required AutoProofreadLyricStatus? status,
    AutoProofreadOutcome? outcome,
    OneClickProofreadResult? result,
    int greyAccepted = 0,
    int greyDropped = 0,
    bool openedReferenceReview = false,
  }) {
    final best = outcome?.bestCandidate;
    final counts = result ?? outcome?.result;
    return ProofreadRunRecord(
      at: clock().toUtc(),
      landing: landing,
      status: status,
      correctedLines: counts?.correctedLines ?? 0,
      insertedLines: counts?.insertedLines ?? 0,
      verifiedLines: counts?.verifiedLines ?? 0,
      cleanedLines: counts?.cleanedLines ?? 0,
      scriptFixes: counts?.scriptFixes ?? 0,
      removedLines: counts?.removedLines ?? 0,
      loopFixes: counts?.loopFixes ?? 0,
      uncertainLines: counts?.uncertainLines ?? 0,
      greyAccepted: greyAccepted,
      greyDropped: greyDropped,
      openedReferenceReview: openedReferenceReview,
      bestDraftCoverage: best?.draftCoverage,
      bestReferenceCoverage: best?.referenceCoverage,
      failedSources: [
        if (outcome != null)
          for (final kind in outcome.failures.keys) kind.name,
      ],
    );
  }

  Future<ProofreadRunRecord> _runInner({
    required ProjectManifest project,
    required LyricDocument document,
    required int revision,
  }) async {
    final context = host.proofreadContext;
    final messenger = ScaffoldMessenger.of(context);
    final queries = await _queries(project);
    if (!context.mounted || !host.proofreadIsCurrent(revision)) {
      return _base(landing: ProofreadRunLanding.abandoned, status: null);
    }
    var query = queries.first;
    final untried = queries.skip(1).toList();
    while (true) {
      final outcome = await _search(messenger, document, query);
      if (!context.mounted || !host.proofreadIsCurrent(revision)) {
        return _base(
          landing: ProofreadRunLanding.abandoned,
          status: outcome.lyricStatus,
          outcome: outcome,
        );
      }
      // The audio tags name the song differently: try them before asking.
      if (_asksForFallback(outcome.lyricStatus) &&
          service.canSearch &&
          untried.isNotEmpty) {
        query = untried.removeAt(0);
        continue;
      }
      final bestCandidate = outcome.bestCandidate;
      final canDirectAdoptRejected =
          outcome.lyricStatus == AutoProofreadLyricStatus.rejected &&
          bestCandidate != null &&
          RegExp(r'\[\d+:\d+').hasMatch(bestCandidate.candidate.lyricText);
      if (_asksForFallback(outcome.lyricStatus) || canDirectAdoptRejected) {
        final choice = await showAutoProofreadFallbackDialog(
          context,
          outcome: outcome,
        );
        if (!context.mounted || !host.proofreadIsCurrent(revision)) {
          return _base(
            landing: ProofreadRunLanding.abandoned,
            status: outcome.lyricStatus,
            outcome: outcome,
          );
        }
        switch (choice) {
          case null:
            return _base(
              landing: ProofreadRunLanding.cancelled,
              status: outcome.lyricStatus,
              outcome: outcome,
            );
          case AutoProofreadRetry(query: final retry):
            query = retry;
            untried.clear();
            continue;
          case AutoProofreadPaste():
            await pasteReference(document: document, revision: revision);
            return _base(
              landing: ProofreadRunLanding.pasted,
              status: outcome.lyricStatus,
              outcome: outcome,
            );
          case AutoProofreadOfflineOnly():
            break;
          case AutoProofreadHighConfidenceOnly():
            return _runHighConfidenceOnly(
              context,
              messenger,
              outcome,
              document,
              revision,
            );
          case AutoProofreadAdoptOnline():
            return _runDirectAdoptOnline(
              messenger,
              outcome,
              document,
              revision,
            );
        }
      }
      if (!context.mounted) {
        return _base(
          landing: ProofreadRunLanding.abandoned,
          status: outcome.lyricStatus,
          outcome: outcome,
        );
      }
      return _apply(context, messenger, outcome, document, revision);
    }
  }

  Future<ProofreadRunRecord> _runDirectAdoptOnline(
    ScaffoldMessengerState messenger,
    AutoProofreadOutcome outcome,
    LyricDocument document,
    int revision,
  ) async {
    final best = outcome.bestCandidate;
    if (best == null || !host.proofreadIsCurrent(revision)) {
      return _base(
        landing: ProofreadRunLanding.nothingToDo,
        status: outcome.lyricStatus,
        outcome: outcome,
      );
    }
    final adopted = service.buildDirectOnlineDocument(
      draft: document,
      candidate: best.candidate,
      appliedAt: clock(),
      audioDuration: outcome.query.duration,
    );
    if (adopted == null) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('这份在线歌词缺少可用时间轴，无法直接采用。'),
          duration: Duration(seconds: 5),
        ),
      );
      return _base(
        landing: ProofreadRunLanding.nothingToDo,
        status: outcome.lyricStatus,
        outcome: outcome,
      );
    }
    final summary =
        '已直接采用${best.candidate.source.label}「${best.candidate.title}」'
        '（${adopted.lines.length} 行），可随时撤销。';
    host.applyProofreadDocument(
      document: adopted,
      label: AutoProofreadStrings.adoptOnlineLabel,
      selectedLineIndex: 0,
      isReferenceProofread: true,
      message: summary,
    );
    return _base(
      landing: ProofreadRunLanding.applied,
      status: AutoProofreadLyricStatus.applied,
      outcome: outcome,
    );
  }

  /// The fallback choice that keeps only what the closest candidate proves
  /// confidently; the preview and apply steps are the normal ones.
  Future<ProofreadRunRecord> _runHighConfidenceOnly(
    BuildContext context,
    ScaffoldMessengerState messenger,
    AutoProofreadOutcome outcome,
    LyricDocument document,
    int revision,
  ) async {
    final best = outcome.bestCandidate;
    if (best == null) {
      return _base(
        landing: ProofreadRunLanding.nothingToDo,
        status: outcome.lyricStatus,
        outcome: outcome,
      );
    }
    final degraded = service.applyHighConfidenceOnly(
      draft: document,
      query: outcome.query,
      best: best,
      protectedIndices: host.proofreadManuallyEditedLineIndices,
      appliedAt: clock(),
      failures: outcome.failures,
    );
    if (!context.mounted || !host.proofreadIsCurrent(revision)) {
      return _base(
        landing: ProofreadRunLanding.abandoned,
        status: degraded.lyricStatus,
        outcome: degraded,
      );
    }
    return _apply(
      context,
      messenger,
      degraded,
      document,
      revision,
      highConfidenceOnly: true,
    );
  }

  /// The project name first, then the audio tags when they differ; never
  /// empty, so an unsearchable project still reaches the fallback dialog.
  Future<List<OnlineLyricQuery>> _queries(ProjectManifest project) async {
    final primary = AutoProofreadService.queryFor(
      projectName: project.name,
      artist: project.artist,
      audioDuration: project.audioAsset?.duration,
    );
    if (!service.canSearch) return [primary];
    final tags = await readSongTagsSafely(
      tagReader,
      project.audioAsset?.originalPath,
    );
    final candidates = OnlineLyricQuery.candidatesFor(
      name: project.name,
      artist: project.artist,
      duration: project.audioAsset?.duration,
      tags: tags,
    );
    return candidates.isEmpty ? [primary] : candidates;
  }

  Future<AutoProofreadOutcome> _search(
    ScaffoldMessengerState messenger,
    LyricDocument document,
    OnlineLyricQuery query,
  ) async {
    final searching = service.canSearch && query.isSearchable;
    if (searching) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text(AutoProofreadStrings.searching(query)),
          duration: const Duration(seconds: 30),
        ),
      );
    }
    try {
      return await service.run(
        draft: document,
        query: query,
        protectedIndices: host.proofreadManuallyEditedLineIndices,
        appliedAt: clock(),
      );
    } finally {
      if (searching) messenger.hideCurrentSnackBar();
    }
  }

  Future<ProofreadRunRecord> _apply(
    BuildContext context,
    ScaffoldMessengerState messenger,
    AutoProofreadOutcome outcome,
    LyricDocument document,
    int revision, {
    bool highConfidenceOnly = false,
  }) async {
    final result = outcome.result;
    final appliedLanding = highConfidenceOnly
        ? ProofreadRunLanding.appliedHighConfidenceOnly
        : ProofreadRunLanding.applied;
    if (!result.hasChanges) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(AutoProofreadStrings.nothingToDo(outcome)),
          duration: const Duration(seconds: 5),
        ),
      );
    } else {
      // One confirmation, with the word-level differences, replaces the
      // per-row review: the user sees exactly what changes before saving.
      final confirmed = await showAutoProofreadPreviewDialog(
        context,
        outcome: outcome,
      );
      if (!context.mounted || !host.proofreadIsCurrent(revision)) {
        return _base(
          landing: ProofreadRunLanding.abandoned,
          status: outcome.lyricStatus,
          outcome: outcome,
        );
      }
      if (!confirmed) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text(AutoProofreadStrings.cancelled),
            duration: Duration(seconds: 5),
          ),
        );
        return _base(
          landing: ProofreadRunLanding.cancelled,
          status: outcome.lyricStatus,
          outcome: outcome,
        );
      }
      host.applyProofreadDocument(
        document: result.document,
        label: AutoProofreadStrings.actionTitle,
        selectedLineIndex:
            result.firstChangedIndex ?? host.proofreadSelectedLineIndex,
        isReferenceProofread: false,
        message: AutoProofreadStrings.summary(outcome),
      );
    }

    final reference = result.reference;
    if (reference == null ||
        !result.usedReference ||
        result.uncertainLines == 0) {
      return _base(
        landing: result.hasChanges
            ? appliedLanding
            : ProofreadRunLanding.nothingToDo,
        status: outcome.lyricStatus,
        outcome: outcome,
      );
    }
    // The pass is applied by now: guard the review against edits made while
    // its dialog is open, not against the run that is already delivered.
    final appliedRevision = host.proofreadDocumentRevision;
    // P1 of the judgment plan: one batch decision for the grey-zone rows
    // replaces the per-row review treadmill.
    final suggestions = result.suggestions;
    if (suggestions != null && suggestions.isNotEmpty) {
      final accepted = await showAutoProofreadSuggestionBatchDialog(
        context,
        suggestions: suggestions,
        leftoverReviewCount: result.remainingReviewCount - suggestions.length,
      );
      if (accepted == null ||
          accepted.isEmpty ||
          !context.mounted ||
          !host.proofreadIsCurrent(appliedRevision)) {
        return _base(
          landing: appliedLanding,
          status: outcome.lyricStatus,
          outcome: outcome,
        );
      }
      // 批次屏收编（D-095）：接受的建议编译进共用 propose/apply 词汇，
      // 与 MCP 代理同一套落盘原语（一备份快照+来源记录，手动行永不改，
      // 补行带对齐映射时长，时间轴冲突的补行整批让位）。
      final sourceName = reference.candidate.source.name;
      final evidence = '$sourceName:${reference.candidate.title}';
      final merged = service.applySuggestionBatch(
        draft: result.document,
        backupBase: document,
        batch: suggestions,
        acceptedKeys: accepted,
        manualLineIds: result.manualLineIds,
        appliedAt: clock(),
        evidence: evidence,
      );
      final appliedCount = merged.appliedCount;
      final droppedCount = merged.droppedCount;
      final message = droppedCount == 0
          ? '灰区建议已应用（$appliedCount 条）。'
          : '灰区建议已应用（$appliedCount 条）；$droppedCount 条补行与时间轴冲突。';
      host.applyProofreadDocument(
        document: merged.document,
        label: '应用灰区建议',
        selectedLineIndex:
            merged.firstChangedIndex ?? host.proofreadSelectedLineIndex,
        isReferenceProofread: false,
        message: message,
      );
      return _base(
        landing: appliedLanding,
        status: outcome.lyricStatus,
        outcome: outcome,
        greyAccepted: merged.appliedCount,
        greyDropped: merged.droppedCount,
      );
    }
    final review = await showAutoProofreadUncertainDialog(
      context,
      outcome: outcome,
    );
    if (!review ||
        !context.mounted ||
        !host.proofreadIsCurrent(appliedRevision)) {
      return _base(
        landing: appliedLanding,
        status: outcome.lyricStatus,
        outcome: outcome,
      );
    }
    await reviewReference(
      document: result.document,
      revision: appliedRevision,
      input: reference.input,
    );
    return _base(
      landing: appliedLanding,
      status: outcome.lyricStatus,
      outcome: outcome,
      openedReferenceReview: true,
    );
  }
}
