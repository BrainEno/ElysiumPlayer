import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/navigation/routes.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_empty_state.dart';
import '../../../../core/widgets/app_error_state.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/lyric_timing.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../domain/models/recognition_review_summary.dart';
import '../../domain/models/secondary_only_suggestion.dart';
import '../../domain/services/lyric_draft_health_service.dart';
import '../../domain/services/lyric_line_batch_service.dart';
import '../../domain/services/lyric_review_decision_service.dart';
import '../controllers/lyric_batch_edit_flow.dart';
import '../controllers/lyric_editor_document_controller.dart';
import 'line_inspector_sheet.dart';
import 'lyric_batch_selection_bar.dart';
import 'lyric_batch_text_edit.dart';
import 'lyric_editor_actions.dart';
import 'lyric_editor_atoms.dart';
import 'lyric_editor_review_controls.dart';
import 'lyric_editor_toolbar.dart';
import 'lyric_edit_shortcuts.dart';
import 'lyric_inspector_pane.dart';
import 'lyric_line_jump.dart';
import 'lyric_list_pane.dart';
import 'lyric_proofread_menu_button.dart';
import 'lyric_recognition_summary_card.dart';
import 'lyric_tap_sync_prompt_card.dart';
import 'unsaved_lyric_edits_dialog.dart';

class LyricEditorLoadingState extends StatelessWidget {
  const LyricEditorLoadingState({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(title: const Text('歌词校对')),
      body: const Center(child: CircularProgressIndicator()),
    );
  }
}

class LyricEditorErrorState extends StatelessWidget {
  final VoidCallback onRetry;

  const LyricEditorErrorState({super.key, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(title: const Text('歌词校对')),
      body: AppErrorState(
        title: '加载歌词工程失败',
        message: '歌词工程暂时无法读取，可以重新加载一次。',
        onRetry: onRetry,
      ),
    );
  }
}

class LyricEditorContent extends StatelessWidget {
  final ProjectManifest project;
  final LyricDocument document;
  final bool hasChanges;

  /// Completes with `true` only when the current draft reached disk and the
  /// editor is clean; the save-and-leave path waits for it before popping.
  final Future<bool> Function() onSave;

  /// A save is in flight: save actions are disabled and leaving waits.
  final bool isSaving;

  // Grouped inputs, see lyric_editor_actions.dart and
  // lyric_editor_review_controls.dart (audit E-04).
  final LyricPlaybackControls player;
  final LyricReviewControls review;
  final LyricUndoRedoControls history;
  final LyricProofreadActions proofread;
  final LyricLineEditActions edits;
  final LyricAuditionControls audition;
  final VoidCallback onExport;
  final VoidCallback? onRetranscribe;
  final VoidCallback? onClearLyrics;
  final int focusRequestId;
  final int? focusLineIndex;
  final Set<int> manuallyEditedLineIndices;

  /// The editor, for choosing rows and editing them together (D-066). Null
  /// leaves batch edits out.
  final LyricEditorDocumentController? editor;

  const LyricEditorContent({
    super.key,
    required this.project,
    required this.document,
    required this.hasChanges,
    required this.onSave,
    this.isSaving = false,
    required this.player,
    required this.review,
    required this.history,
    this.proofread = LyricProofreadActions.none,
    required this.edits,
    required this.audition,
    required this.onExport,
    this.onRetranscribe,
    this.onClearLyrics,
    required this.focusRequestId,
    required this.focusLineIndex,
    this.manuallyEditedLineIndices = const {},
    this.editor,
  });

  Map<String, dynamic>? _fallbackCandidateFor(int index) {
    final raw = document.metadata['fallbackCandidates'];
    if (raw is! List) return null;
    for (final item in raw) {
      if (item is! Map) continue;
      final candidate = Map<String, dynamic>.from(item);
      if (candidate['lineIndex'] == index) return candidate;
    }
    return null;
  }

  bool _isLineReviewed(int index) =>
      const LyricReviewDecisionService().isReviewed(document, index);

  Duration get _offset => document.globalOffset ?? Duration.zero;

  /// The row at the playhead, or null when the player is on another song.
  int? _currentPlaybackLineIndex() {
    final starts = [for (final line in document.lines) line.startTime];
    return player.lineAt(starts, offset: _offset);
  }

  Future<void> _showInspectorSheet(
    BuildContext context,
    int index, {
    bool autofocusText = false,
  }) async {
    if (index < 0 || index >= document.lines.length) return;
    review.onSelectLine(index);
    final spec = AppResponsive.of(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.bgElevated,
      builder: (sheetContext) {
        final isReviewed = _isLineReviewed(index);
        final canRecordDecision = review.canRecordDecision(
          index,
          isReviewed: isReviewed,
        );
        return LineInspectorSheet(
          editingText: autofocusText,
          previousLine: index > 0 ? document.lines[index - 1].text : null,
          nextLine: index + 1 < document.lines.length
              ? document.lines[index + 1].text
              : null,
          inspectorBuilder: (scrollController) => Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: spec.isCompact ? double.infinity : 720,
              ),
              child: LineInspector(
                key: ValueKey('sheet_inspector_$index'),
                scrollController: scrollController,
                index: index,
                line: document.lines[index],
                fallbackCandidate: _fallbackCandidateFor(index),
                secondarySuggestion: SecondaryOnlySuggestion.resolve(
                  document,
                )[index],
                isReviewed: isReviewed,
                onReviewDecision: canRecordDecision
                    ? (reviewed) {
                        review.onDecision(index, reviewed);
                        Navigator.of(sheetContext).pop();
                      }
                    : null,
                isCurrentPlaybackLine: _currentPlaybackLineIndex() == index,
                isPlaying: player.isPlaying,
                autofocusText: autofocusText,
                onUpdate: (updated) => edits.onUpdateLine(index, updated),
                onDelete: () {
                  edits.onDeleteLine(index);
                  Navigator.of(sheetContext).pop();
                },
                // The sheet shows one row; after a structural edit it would
                // describe a row that changed shape, so it closes like delete.
                onSplit: _splitLine == null
                    ? null
                    : (textOffset) {
                        _splitLine!(index, textOffset);
                        Navigator.of(sheetContext).pop();
                      },
                onMergeWithNext: _mergeWithNextFor(index) == null
                    ? null
                    : () {
                        edits.onMergeLineWithNext!(index);
                        Navigator.of(sheetContext).pop();
                      },
                onPreview: () => audition.onPreviewLine(index),
                onUsePlaybackAsStart: player.belongsToProject
                    ? () => edits.onSetStartFromPlayback(index)
                    : null,
                onUsePlaybackAsEnd: player.belongsToProject
                    ? () => edits.onSetEndFromPlayback(index)
                    : null,
                onSeekToTime: player.belongsToProject
                    ? (time) => player.onSeek(time + _offset)
                    : null,
                onEditWordTiming: proofread.onBatchTextTool == null
                    ? null
                    : () {
                        Navigator.of(sheetContext).pop();
                        proofread.onBatchTextTool!(
                          LyricBatchTextTool.wordTimingEdit,
                        );
                      },
              ),
            ),
          ),
        );
      },
    );
  }

  void _requestSave() {
    unawaited(onSave());
  }

  /// The split callback the panes use. A paused playhead of this project is
  /// passed along as the audible break; while audio plays it is not, because
  /// a moving playhead says nothing about where the line should end.
  void Function(int index, int? textOffset)? get _splitLine {
    final split = edits.onSplitLine;
    if (split == null) return null;
    return (index, textOffset) =>
        split(index, textOffset, player.pausedPlayhead(offset: _offset));
  }

  /// Merge is offered only when there is a next row.
  ValueChanged<int>? _mergeWithNextFor(int index) =>
      index + 1 < document.lines.length ? edits.onMergeLineWithNext : null;

  /// Pops this editor once. A second completion (for example a shared save
  /// finishing for two back requests) must not pop the route below it.
  static void _popIfStillCurrent(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    Navigator.of(context).pop();
  }

  /// A menu callback for [tool], or null when the tools are unavailable.
  VoidCallback? _batchTool(LyricBatchTextTool tool) {
    final open = proofread.onBatchTextTool;
    return open == null ? null : () => open(tool);
  }

  /// Batch edits on the editor's chosen rows.
  LyricBatchEditFlow _batchFlow(LyricEditorDocumentController editor) =>
      LyricBatchEditFlow(
        editor: editor,
        onUndo: history.onUndo,
        onEdit: edits.onBatchEdit,
        audioDuration: project.audioAsset?.duration,
        auditionLineIndex: audition.activeLineIndex,
      );

  /// 跳到行 (D-067): asks for a row number or a time, then shows that row.
  /// A row the filter hides brings every row back first.
  Future<void> _jumpToLine(
    BuildContext context,
    LyricLineJumpController jump,
  ) async {
    if (document.lines.isEmpty) return;
    final target = await showLyricJumpToLineDialog(
      context,
      document: document,
      current: review.selectionWithin(document.lines.length),
    );
    if (target == null || !context.mounted) return;
    if (!review.visibleIndices(document.lines.length).contains(target)) {
      review.onFilterChanged(LyricReviewFilter.all);
    }
    review.onSelectLine(target);
    jump.jumpTo(target);
  }

  void _stepReview(int? currentIndex, int delta) {
    final items = review.queue.items;
    if (items.isEmpty) return;
    final indices = [for (final item in items) item.lineIndex];
    final currentPos = currentIndex == null
        ? -1
        : indices.indexOf(currentIndex);
    final nextPos = currentPos < 0
        ? (delta >= 0 ? 0 : indices.length - 1)
        : (currentPos + delta + indices.length) % indices.length;
    review.onSelectLine(indices[nextPos]);
  }

  void _confirmAndNextReview(int index) {
    final items = review.queue.items;
    final indices = [for (final item in items) item.lineIndex];
    final currentPos = indices.indexOf(index);
    int? nextTarget;
    if (indices.length > 1) {
      if (currentPos >= 0) {
        nextTarget = indices[(currentPos + 1) % indices.length];
      } else {
        nextTarget = indices.first;
      }
    }
    review.onDecision(index, true);
    if (nextTarget != null && nextTarget != index) {
      review.onSelectLine(nextTarget);
    }
  }

  void _nudgeLine(int index, Duration delta) {
    if (index < 0 || index >= document.lines.length) return;
    final line = document.lines[index];
    final shiftedStart = line.startTime + delta;
    final newStart = shiftedStart.isNegative ? Duration.zero : shiftedStart;
    final actualDelta = newStart - line.startTime;
    if (actualDelta == Duration.zero) return;
    final shiftedEnd = line.endTime + actualDelta;
    final minEnd = newStart + const Duration(milliseconds: 100);
    final newEnd = shiftedEnd > minEnd ? shiftedEnd : minEnd;
    final newWords = line.words.isEmpty
        ? line.words
        : [
            for (final w in line.words)
              LyricWordTiming(
                text: w.text,
                start: (w.start + actualDelta).isNegative
                    ? Duration.zero
                    : w.start + actualDelta,
                end: (w.end + actualDelta).isNegative
                    ? Duration.zero
                    : w.end + actualDelta,
              ),
          ];
    edits.onUpdateLine(
      index,
      line.copyWith(startTime: newStart, endTime: newEnd, words: newWords),
    );
  }

  Future<void> _showShortcutsDialog(BuildContext context) async {
    const shortcuts = <(String, String)>[
      ('F4', '试听 / 重播当前选中行'),
      ('Ctrl / Cmd + Enter', '确认当前行并跳至下一待复核'),
      ('Alt + ↑ / ↓', '切换上一条 / 下一条待复核'),
      ('Alt + ← / →', '当前行时间整体微调 ±100 ms'),
      ('Ctrl / Cmd + G', '跳转到指定行'),
      ('Ctrl / Cmd + H', '查找与替换（macOS 为 Cmd+Shift+H）'),
      ('Ctrl / Cmd + Z', '撤销上一步修改'),
      ('Ctrl + Shift + Z / Ctrl + Y', '重做修改'),
      ('Ctrl / Cmd + S', '保存当前修改'),
      ('Esc', '退出批量选择模式'),
    ];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('校对快捷键'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (keys, desc) in shortcuts)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          desc,
                          style: Theme.of(dialogContext).textTheme.bodyMedium,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.bgElevated,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: AppColors.borderSubtle),
                        ),
                        child: Text(
                          keys,
                          style: Theme.of(dialogContext).textTheme.labelSmall,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  /// Rebuilt when the batch choice changes as well as with the document.
  @override
  Widget build(BuildContext context) {
    final editor = this.editor;
    return LyricLineJumpHost(
      builder: (context, jump) => editor == null
          ? _build(context, null, jump)
          : ListenableBuilder(
              listenable: editor,
              builder: (context, _) => _build(context, editor, jump),
            ),
    );
  }

  Widget _batchBar(
    BuildContext context,
    LyricEditorDocumentController editor,
    List<int> visibleIndices,
  ) {
    final flow = _batchFlow(editor);
    final chosen = editor.batchSelection;
    final reviewed = const LyricReviewDecisionService().reviewedIndices(
      document,
    );
    final everyShownChosen = visibleIndices.every(chosen.contains);
    return LyricBatchActionBar(
      count: chosen.length,
      allReviewed: chosen.isNotEmpty && chosen.every(reviewed.contains),
      canMerge:
          chosen.length >= 2 && LyricLineBatchService.isContiguous(chosen),
      onEnd: editor.endBatch,
      onSelectAll: everyShownChosen
          ? null
          : () => editor.selectAllBatch(visibleIndices),
      onMarkReviewed: (value) => flow.markReviewed(context, reviewed: value),
      onShift: () => unawaited(flow.shift(context)),
      onMerge: () => flow.merge(context),
      onCopy: () => flow.copy(context),
      onDelete: () => flow.delete(context),
    );
  }

  Widget _build(
    BuildContext context,
    LyricEditorDocumentController? editor,
    LyricLineJumpController jump,
  ) {
    final spec = AppResponsive.of(context);
    final currentPlaybackLine = _currentPlaybackLineIndex();
    final visibleIndices = review.visibleIndices(document.lines.length);
    final secondarySuggestions = SecondaryOnlySuggestion.resolve(document);
    final recognitionSummary = RecognitionReviewSummary.fromDocument(
      document,
      review.queue,
    );
    final selectedIndex = review.selectionWithin(document.lines.length);
    final firstQueued = review.firstQueuedLine;
    final batch = editor == null
        ? null
        : LyricBatchControls.of(
            editor,
            onDelete: () => _batchFlow(editor).delete(context),
          );
    final choosing = batch != null && batch.active;
    final VoidCallback? jumpToLine = document.lines.isEmpty
        ? null
        : () => unawaited(_jumpToLine(context, jump));
    final VoidCallback? auditionCurrentLine =
        selectedIndex != null && project.audioAsset != null
        ? () => audition.onPreviewLine(selectedIndex)
        : null;
    final VoidCallback? nextReviewAction = review.queue.isEmpty
        ? null
        : () => _stepReview(selectedIndex, 1);
    final VoidCallback? previousReviewAction = review.queue.isEmpty
        ? null
        : () => _stepReview(selectedIndex, -1);
    final VoidCallback? confirmAndNextReviewAction =
        selectedIndex != null &&
            review.canRecordDecision(
              selectedIndex,
              isReviewed: _isLineReviewed(selectedIndex),
            )
        ? () => _confirmAndNextReview(selectedIndex)
        : null;
    final VoidCallback? nudgeEarlierAction = selectedIndex == null
        ? null
        : () => _nudgeLine(selectedIndex, const Duration(milliseconds: -100));
    final VoidCallback? nudgeLaterAction = selectedIndex == null
        ? null
        : () => _nudgeLine(selectedIndex, const Duration(milliseconds: 100));

    return PopScope(
      canPop: !hasChanges && !isSaving && !choosing,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        // Back first leaves batch mode, as on a phone's photo picker.
        if (choosing) {
          editor?.endBatch();
          return;
        }
        // A pending write decides whether leaving is safe; asking again while
        // it runs could pop twice or race the conflict dialog.
        if (isSaving) return;
        if (!hasChanges) return;
        final decision = await confirmUnsavedLyricEdits(context);
        if (!context.mounted) return;
        switch (decision) {
          // "保存并返回" leaves only after the write succeeded. A failure,
          // conflict, or newer edit keeps the editor and its draft open.
          case UnsavedLyricEditsDecision.save:
            final saved = await onSave();
            if (!saved || !context.mounted) return;
            _popIfStillCurrent(context);
          case UnsavedLyricEditsDecision.discard:
            _popIfStillCurrent(context);
          case UnsavedLyricEditsDecision.stay:
            break;
        }
      },
      child: LyricEditShortcuts(
        onUndo: history.onUndo,
        onRedo: history.onRedo,
        onSave: isSaving ? null : _requestSave,
        onFindReplace: _batchTool(LyricBatchTextTool.findReplace),
        onEndBatch: choosing ? editor?.endBatch : null,
        onJumpToLine: jumpToLine,
        onAuditionCurrentLine: auditionCurrentLine,
        onConfirmAndNextReview: confirmAndNextReviewAction,
        onNextReview: nextReviewAction,
        onPreviousReview: previousReviewAction,
        onNudgeLineEarlier: nudgeEarlierAction,
        onNudgeLineLater: nudgeLaterAction,
        child: Scaffold(
          backgroundColor: AppColors.bgBase,
          appBar: AppBar(
            backgroundColor: AppColors.bgBase,
            titleSpacing: AppSpacing.sm,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('歌词校对'),
                Text(
                  project.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: AppColors.textTertiary,
                  ),
                ),
              ],
            ),
            actions: [
              if (!spec.isCompact) ...[
                IconButton(
                  key: const ValueKey('lyric_editor_appbar_undo'),
                  tooltip: history.canUndo
                      ? '撤销：${history.availableUndoLabel ?? '上一步修改'}（Ctrl+Z）'
                      : '没有可撤销的修改',
                  onPressed: history.undoOrNull,
                  icon: const Icon(Icons.undo_rounded),
                ),
                IconButton(
                  key: const ValueKey('lyric_editor_appbar_redo'),
                  tooltip: history.canRedo
                      ? '重做：${history.availableRedoLabel ?? '上一步撤销'}（Ctrl+Shift+Z）'
                      : '没有可重做的修改',
                  onPressed: history.redoOrNull,
                  icon: const Icon(Icons.redo_rounded),
                ),
                IconButton(
                  key: const ValueKey('lyric_editor_appbar_shortcuts'),
                  tooltip: '校对快捷键说明',
                  onPressed: () => _showShortcutsDialog(context),
                  icon: const Icon(Icons.keyboard_rounded),
                ),
              ],
              if (spec.isCompactOrMedium || spec.isShort)
                LyricProofreadMenuButton.forActions(
                  proofread,
                  compact: true,
                  simplifiedMenu: true,
                ),
              LyricEditorOverflowMenu(
                onUndo: history.undoOrNull,
                onRedo: history.redoOrNull,
                undoLabel: history.availableUndoLabel,
                redoLabel: history.availableRedoLabel,
                canExport: document.lines.isNotEmpty,
                onExport: onExport,
                onRetranscribe: onRetranscribe,
                onClearLyrics: document.lines.isNotEmpty ? onClearLyrics : null,
                onJumpToLine: jumpToLine,
                onInsertAtPlayback: player.belongsToProject
                    ? edits.onInsertAtPlayback
                    : null,
                onOpenPlayer: project.canPlay
                    ? () => Navigator.pushNamed(
                        context,
                        Routes.playerPath(project.id),
                      )
                    : null,
              ),
              Padding(
                padding: const EdgeInsets.only(right: AppSpacing.sm),
                child: spec.isCompact
                    ? (hasChanges || isSaving
                          ? IconButton.filledTonal(
                              key: const ValueKey('lyric_editor_save_action'),
                              tooltip: isSaving ? '正在保存…' : '保存修改（Ctrl+S）',
                              onPressed: isSaving ? null : _requestSave,
                              icon: isSaving
                                  ? const _SavingIndicator()
                                  : const Icon(Icons.save_rounded),
                            )
                          : IconButton(
                              key: const ValueKey('lyric_editor_save_action'),
                              tooltip: '当前修改已保存（Ctrl+S）',
                              onPressed: null,
                              icon: const Icon(Icons.check_rounded),
                            ))
                    : (hasChanges || isSaving
                          ? Tooltip(
                              message: isSaving ? '正在保存…' : '保存修改（Ctrl+S）',
                              child: FilledButton.icon(
                                key: const ValueKey('lyric_editor_save_action'),
                                onPressed: isSaving ? null : _requestSave,
                                icon: isSaving
                                    ? const _SavingIndicator()
                                    : const Icon(Icons.save_rounded, size: 18),
                                label: Text(isSaving ? '正在保存…' : '保存修改'),
                              ),
                            )
                          : Tooltip(
                              message: '当前修改已保存（Ctrl+S）',
                              child: OutlinedButton.icon(
                                key: const ValueKey('lyric_editor_save_action'),
                                onPressed: null,
                                icon: const Icon(Icons.check_rounded, size: 18),
                                label: const Text('已保存'),
                              ),
                            )),
              ),
            ],
          ),
          body: SafeArea(
            child: Column(
              children: [
                LyricEditorToolbar(
                  document: document,
                  player: player,
                  review: review,
                  onUpdateOffset: edits.onUpdateOffset,
                  audition: audition,
                  proofread: proofread,
                ),
                Expanded(
                  child: document.lines.isEmpty
                      ? _EmptyLyricsState(
                          onAddLine: edits.onAddLine,
                          onRetranscribe: onRetranscribe,
                          onReplaceOnlineLyrics:
                              proofread.onReplaceOnlineLyrics,
                        )
                      : LayoutBuilder(
                          builder: (context, constraints) {
                            final layout = AppResponsive.fromConstraints(
                              constraints,
                            );
                            final twoPane = layout.supportsTwoPane;
                            // The summary lives inside the list column, after
                            // the pane decision, so it can never push a desktop
                            // window into the single-pane layout.
                            // Untimed words (D-054) need 打轴 before anything
                            // else; the recognition summary has nothing to say.
                            final Widget? summaryCard = document.isUntimed
                                ? LyricTapSyncPromptCard(
                                    lineCount: document.lines.length,
                                    hasAudio: project.audioAsset != null,
                                    onStartTapSync: _batchTool(
                                      LyricBatchTextTool.tapSync,
                                    ),
                                  )
                                : recognitionSummary.hasRecognitionData
                                ? LyricRecognitionSummaryCard(
                                    summary: recognitionSummary,
                                    health: proofread.onBatchTextTool == null
                                        ? null
                                        : const LyricDraftHealthService()
                                              .cached(document),
                                    onOpenBatchTool: proofread.onBatchTextTool,
                                    onAutoProofread: proofread.onAutoProofread,
                                    onVocalCheckAction:
                                        proofread.onVocalCheckAction,
                                    onRetranscribe: onRetranscribe,
                                    showAutoProofreadButton:
                                        spec.isCompactOrMedium || spec.isShort,
                                    // Through the unsaved-edits check.
                                    onBackToProject:
                                        Navigator.of(context).canPop()
                                        ? () => Navigator.of(context).maybePop()
                                        : null,
                                    onStartReview: firstQueued == null
                                        ? null
                                        : () {
                                            review.onFilterChanged(
                                              LyricReviewFilter.suggested,
                                            );
                                            if (twoPane) {
                                              review.onSelectLine(firstQueued);
                                            } else {
                                              unawaited(
                                                _showInspectorSheet(
                                                  context,
                                                  firstQueued,
                                                ),
                                              );
                                            }
                                          },
                                  )
                                : null;
                            final listPane = LyricListPane(
                              document: document,
                              visibleIndices: visibleIndices,
                              review: review,
                              currentPlaybackLine: currentPlaybackLine,
                              focusRequestId: focusRequestId,
                              focusLineIndex: focusLineIndex,
                              fallbackCandidateFor: _fallbackCandidateFor,
                              secondarySuggestionIndices: secondarySuggestions
                                  .keys
                                  .toSet(),
                              activeAuditionLineIndex: audition.activeLineIndex,
                              auditionPlaying: audition.playing,
                              onPreviewLine: project.audioAsset == null
                                  ? null
                                  : audition.onPreviewLine,
                              onInsertedLineFocus: twoPane
                                  ? review.onSelectLine
                                  : (index) => _showInspectorSheet(
                                      context,
                                      index,
                                      autofocusText: true,
                                    ),
                              onSelectLine: twoPane
                                  ? review.onSelectLine
                                  : (index) =>
                                        _showInspectorSheet(context, index),
                              onUpdateLine: edits.onUpdateLine,
                              onDeleteLine: edits.onDeleteLine,
                              onSplitLine: _splitLine,
                              onMergeLineWithNext: edits.onMergeLineWithNext,
                              onSetStartFromPlayback: project.audioAsset == null
                                  ? null
                                  : edits.onSetStartFromPlayback,
                              onSetEndFromPlayback: project.audioAsset == null
                                  ? null
                                  : edits.onSetEndFromPlayback,
                              manuallyEditedLineIndices:
                                  manuallyEditedLineIndices,
                              batch: batch,
                              jump: jump,
                            );
                            final list = summaryCard == null
                                ? listPane
                                : Column(
                                    children: [
                                      summaryCard,
                                      Expanded(child: listPane),
                                    ],
                                  );

                            if (!twoPane) return list;

                            return Row(
                              children: [
                                Expanded(child: list),
                                const VerticalDivider(width: 1),
                                SizedBox(
                                  width: layout.sidePanelWidth,
                                  child: InspectorPane(
                                    document: document,
                                    review: review,
                                    player: player,
                                    fallbackCandidate: selectedIndex == null
                                        ? null
                                        : _fallbackCandidateFor(selectedIndex),
                                    secondarySuggestion: selectedIndex == null
                                        ? null
                                        : secondarySuggestions[selectedIndex],
                                    edits: edits,
                                    onSplitLine: _splitLine,
                                    onPreviewLine: audition.onPreviewLine,
                                    onEditWordTiming: _batchTool(
                                      LyricBatchTextTool.wordTimingEdit,
                                    ),
                                    autofocusText:
                                        selectedIndex != null &&
                                        selectedIndex == focusLineIndex,
                                    focusRequestId: focusRequestId,
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                ),
                if (choosing)
                  _batchBar(context, editor!, visibleIndices)
                else
                  _BottomBar(
                    totalLines: document.lines.length,
                    visibleLines: visibleIndices.length,
                    hasChanges: hasChanges,
                    isSaving: isSaving,
                    onSave: isSaving ? null : _requestSave,
                    onAddLine: edits.onAddLine,
                    onStartBatch: editor == null || document.lines.isEmpty
                        ? null
                        : editor.startBatch,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A static marker rather than a spinner: a save can wait on the conflict
/// dialog, and an endless animation there would keep frames scheduled.
class _SavingIndicator extends StatelessWidget {
  const _SavingIndicator();

  @override
  Widget build(BuildContext context) {
    return const Icon(Icons.hourglass_top_rounded, size: 18);
  }
}

class _BottomBar extends StatelessWidget {
  final int totalLines;
  final int visibleLines;
  final bool hasChanges;
  final bool isSaving;
  final VoidCallback? onSave;
  final VoidCallback onAddLine;

  /// Turns batch mode on (D-066); null hides the 多选 button.
  final VoidCallback? onStartBatch;
  const _BottomBar({
    required this.totalLines,
    required this.visibleLines,
    required this.hasChanges,
    this.isSaving = false,
    this.onSave,
    required this.onAddLine,
    this.onStartBatch,
  });

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final horizontalPadding = spec.pageGutter.clamp(12, 24).toDouble();
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: horizontalPadding,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: AppColors.bgElevated,
        border: Border(top: BorderSide(color: AppColors.borderSubtle)),
      ),
      child: Row(
        children: [
          Flexible(
            child: Text(
              visibleLines == totalLines
                  ? '$totalLines 行歌词'
                  : '显示 $visibleLines / $totalLines 行',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.labelSmall?.copyWith(color: AppColors.textTertiary),
            ),
          ),
          if (hasChanges && !spec.isCompact) ...[
            const SizedBox(width: AppSpacing.sm),
            const LyricTinyBadge(label: '有未保存修改', warning: true),
            if (onSave != null) ...[
              const SizedBox(width: AppSpacing.sm),
              FilledButton.tonalIcon(
                onPressed: isSaving ? null : onSave,
                icon: const Icon(Icons.save_outlined, size: 16),
                label: const Text('保存'),
              ),
            ],
          ],
          const Spacer(),
          if (onStartBatch case final start?)
            Padding(
              padding: const EdgeInsets.only(right: AppSpacing.sm),
              child: spec.isCompact
                  ? IconButton(
                      key: LyricBatchActionBar.startKey,
                      tooltip: LyricBatchStrings.startTooltip(),
                      onPressed: start,
                      icon: const Icon(Icons.checklist_rounded),
                    )
                  : Tooltip(
                      message: LyricBatchStrings.startTooltip(),
                      child: TextButton.icon(
                        key: LyricBatchActionBar.startKey,
                        onPressed: start,
                        icon: const Icon(Icons.checklist_rounded, size: 18),
                        label: const Text(LyricBatchStrings.start),
                      ),
                    ),
            ),
          if (spec.isCompact)
            IconButton.filledTonal(
              tooltip: '添加歌词行',
              onPressed: onAddLine,
              icon: const Icon(Icons.add_rounded),
            )
          else
            FilledButton.tonalIcon(
              onPressed: onAddLine,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('添加歌词行'),
            ),
        ],
      ),
    );
  }
}

class _EmptyLyricsState extends StatelessWidget {
  final VoidCallback onAddLine;
  final VoidCallback? onRetranscribe;
  final VoidCallback? onReplaceOnlineLyrics;

  const _EmptyLyricsState({
    required this.onAddLine,
    this.onRetranscribe,
    this.onReplaceOnlineLyrics,
  });

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final retranscribe = onRetranscribe;
    final onlineLyrics = onReplaceOnlineLyrics;
    final minSize = Size(
      spec.minimumInteractiveExtent,
      spec.minimumInteractiveExtent,
    );
    final hasOnline = onlineLyrics != null;
    final hasRetranscribe = retranscribe != null;
    return AppEmptyState(
      icon: Icons.lyrics_outlined,
      title: '这个工程还没有歌词',
      message: hasOnline
          ? '可以直接联网一键配词（优先带时间轴），也可以本地识别或手动建立第一行歌词。'
          : hasRetranscribe
          ? '可以直接在这里重新识别整首歌词，或手动建立第一行歌词。'
          : '可以先返回工程页运行自动识别，也可以从这里手动建立第一行歌词。',
      actions: [
        if (hasOnline)
          FilledButton.icon(
            key: const ValueKey('lyric_editor_empty_online_lyrics'),
            onPressed: onlineLyrics,
            icon: const Icon(Icons.travel_explore_rounded),
            label: const Text('联网一键配词'),
            style: FilledButton.styleFrom(minimumSize: minSize),
          ),
        if (hasRetranscribe)
          hasOnline
              ? OutlinedButton.icon(
                  key: const ValueKey('lyric_editor_empty_retranscribe'),
                  onPressed: retranscribe,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('本地识别歌词'),
                  style: OutlinedButton.styleFrom(minimumSize: minSize),
                )
              : FilledButton.icon(
                  key: const ValueKey('lyric_editor_empty_retranscribe'),
                  onPressed: retranscribe,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('重新识别歌词'),
                  style: FilledButton.styleFrom(minimumSize: minSize),
                ),
        if (hasOnline || hasRetranscribe)
          OutlinedButton.icon(
            onPressed: onAddLine,
            icon: const Icon(Icons.add_rounded),
            label: const Text('添加第一行'),
            style: OutlinedButton.styleFrom(minimumSize: minSize),
          )
        else
          FilledButton.icon(
            onPressed: onAddLine,
            icon: const Icon(Icons.add_rounded),
            label: const Text('添加第一行'),
            style: FilledButton.styleFrom(minimumSize: minSize),
          ),
      ],
    );
  }
}
