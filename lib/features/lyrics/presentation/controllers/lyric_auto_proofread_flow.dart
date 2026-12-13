import 'package:flutter/material.dart';

import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../domain/models/reference_lyric_input.dart';
import '../../domain/online/online_lyric_query.dart';
import '../../domain/online/song_tags.dart';
import '../../domain/proofreading/auto_proofread_service.dart';
import '../auto_proofread/auto_proofread_suggestion_batch_dialog.dart';
import '../widgets/auto_proofread_dialogs.dart';
import 'lyric_editor_proofreading_coordinator.dart';

/// The interaction around [AutoProofreadService]: search, ask only when no
/// lyric matched, preview the changes once before applying them as one
/// undoable change, and offer the review of what stayed uncertain.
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

  LyricAutoProofreadFlow({
    required this.host,
    required this.service,
    required this.reviewReference,
    required this.pasteReference,
    this.tagReader,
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
    final context = host.proofreadContext;
    final messenger = ScaffoldMessenger.of(context);
    final queries = await _queries(project);
    if (!context.mounted || !host.proofreadIsCurrent(revision)) return;
    var query = queries.first;
    final untried = queries.skip(1).toList();
    while (true) {
      final outcome = await _search(messenger, document, query);
      if (!context.mounted || !host.proofreadIsCurrent(revision)) return;
      // The audio tags name the song differently: try them before asking.
      if (_asksForFallback(outcome.lyricStatus) &&
          service.canSearch &&
          untried.isNotEmpty) {
        query = untried.removeAt(0);
        continue;
      }
      if (_asksForFallback(outcome.lyricStatus)) {
        final choice = await showAutoProofreadFallbackDialog(
          context,
          outcome: outcome,
        );
        if (!context.mounted || !host.proofreadIsCurrent(revision)) return;
        switch (choice) {
          case null:
            return;
          case AutoProofreadRetry(query: final retry):
            query = retry;
            untried.clear();
            continue;
          case AutoProofreadPaste():
            await pasteReference(document: document, revision: revision);
            return;
          case AutoProofreadOfflineOnly():
            break;
          case AutoProofreadHighConfidenceOnly():
            await _runHighConfidenceOnly(
              context,
              messenger,
              outcome,
              document,
              revision,
            );
            return;
        }
      }
      if (!context.mounted) return;
      await _apply(context, messenger, outcome, document, revision);
      return;
    }
  }

  /// The fallback choice that keeps only what the closest candidate proves
  /// confidently; the preview and apply steps are the normal ones.
  Future<void> _runHighConfidenceOnly(
    BuildContext context,
    ScaffoldMessengerState messenger,
    AutoProofreadOutcome outcome,
    LyricDocument document,
    int revision,
  ) async {
    final best = outcome.bestCandidate;
    if (best == null) return;
    final degraded = service.applyHighConfidenceOnly(
      draft: document,
      query: outcome.query,
      best: best,
      protectedIndices: host.proofreadManuallyEditedLineIndices,
      appliedAt: clock(),
      failures: outcome.failures,
    );
    if (!context.mounted || !host.proofreadIsCurrent(revision)) return;
    await _apply(context, messenger, degraded, document, revision);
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

  Future<void> _apply(
    BuildContext context,
    ScaffoldMessengerState messenger,
    AutoProofreadOutcome outcome,
    LyricDocument document,
    int revision,
  ) async {
    // The rows the user marked as edited, snapshotted before the apply
    // below shifts line indices (the batch follow-up replays the pass on
    // the same draft and needs the same protection).
    final protectedIndices = host.proofreadManuallyEditedLineIndices;
    final result = outcome.result;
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
      if (!context.mounted || !host.proofreadIsCurrent(revision)) return;
      if (!confirmed) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text(AutoProofreadStrings.cancelled),
            duration: Duration(seconds: 5),
          ),
        );
        return;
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
      return;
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
        return;
      }
      final merged = service.applySuggestions(
        draft: document,
        query: outcome.query,
        best: reference,
        acceptedSuggestionKeys: accepted,
        protectedIndices: protectedIndices,
        appliedAt: clock(),
      );
      final mergedSuggestions = merged.suggestions?.suggestions ?? const [];
      final open = {for (final row in mergedSuggestions) row.key};
      final appliedCount = accepted.difference(open).length;
      final droppedCount = accepted.length - appliedCount;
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
      return;
    }
    final review = await showAutoProofreadUncertainDialog(
      context,
      outcome: outcome,
    );
    if (!review ||
        !context.mounted ||
        !host.proofreadIsCurrent(appliedRevision)) {
      return;
    }
    await reviewReference(
      document: result.document,
      revision: appliedRevision,
      input: reference.input,
    );
  }
}
