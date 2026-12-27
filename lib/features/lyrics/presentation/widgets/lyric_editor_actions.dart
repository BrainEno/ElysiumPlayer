import 'package:flutter/foundation.dart';

import '../../../project/domain/models/audio_asset.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../controllers/lyric_editor_document_controller.dart';
import 'lyric_batch_text_edit.dart';
import 'lyric_vocal_check_request.dart';

// Groups of LyricEditorContent inputs that belong together.
//
// The editor content took 50 constructor arguments, and the screen built it
// with one 110-line call in which undo, proofreading, row edits and audition
// were interleaved (audit E-04). Each group below is one concern; the screen
// assembles them and the content reads `history.onUndo`,
// `proofread.onReferenceAlignment` and so on.

/// Undo and redo, with the labels shown in their tooltips.
@immutable
class LyricUndoRedoControls {
  const LyricUndoRedoControls({
    required this.onUndo,
    required this.onRedo,
    this.canUndo = false,
    this.canRedo = false,
    this.undoLabel,
    this.redoLabel,
  });

  final VoidCallback onUndo;
  final VoidCallback onRedo;
  final bool canUndo;
  final bool canRedo;

  /// What undo would revert, as shown in its tooltip; null when nothing.
  final String? undoLabel;
  final String? redoLabel;

  /// [onUndo] when there is something to undo, otherwise null, so a button
  /// built from it is disabled.
  VoidCallback? get undoOrNull => canUndo ? onUndo : null;
  VoidCallback? get redoOrNull => canRedo ? onRedo : null;

  /// The tooltip labels, only while the action is available.
  String? get availableUndoLabel => canUndo ? undoLabel : null;
  String? get availableRedoLabel => canRedo ? redoLabel : null;
}

/// Whole-document proofreading tools. Each is null while it is unavailable,
/// for example while there are no lyrics or no alignment to undo.
@immutable
class LyricProofreadActions {
  const LyricProofreadActions({
    this.onAutoProofread,
    this.autoProofreadRunning = false,
    this.onReplaceOnlineLyrics,
    this.onReferenceAlignment,
    this.onSmartProofread,
    this.onAgentWorkbench,
    this.onUndoReferenceAlignment,
    this.onViewAlignmentComparison,
    this.onRestoreAlignment,
    this.onBatchTextTool,
    this.onVocalCheckAction,
  });

  /// Nothing available, as for a project without lyrics.
  static const LyricProofreadActions none = LyricProofreadActions();

  /// The tools for the current document. The text tools need lyrics, smart
  /// proofreading and 一键校对 run one pass at a time, and the alignment follow-ups
  /// depend only on the applied [alignment], so they stay available after
  /// every row was deleted. Only a reference alignment, not a proofreading
  /// pass, has a before/after comparison.
  factory LyricProofreadActions.forDocument({
    required bool hasLines,
    bool smartProofreadRunning = false,
    LyricEditorSnapshot? alignment,
    bool canRestore = false,
    VoidCallback? replaceOnlineLyrics,
    required VoidCallback referenceAlignment,
    required VoidCallback smartProofread,
    VoidCallback? autoProofread,
    VoidCallback? agentWorkbench,
    required VoidCallback undoAlignment,
    required VoidCallback viewComparison,
    required VoidCallback restoreAlignment,
    required ValueChanged<LyricBatchTextTool> batchTextTool,
    ValueChanged<LyricVocalCheckRequest>? vocalCheckAction,
  }) {
    final comparable = alignment != null && !alignment.isReferenceProofread;
    return LyricProofreadActions(
      onAutoProofread: hasLines && !smartProofreadRunning
          ? autoProofread
          : null,
      autoProofreadRunning: smartProofreadRunning,
      onReplaceOnlineLyrics: replaceOnlineLyrics,
      onReferenceAlignment: hasLines ? referenceAlignment : null,
      onSmartProofread: hasLines && !smartProofreadRunning
          ? smartProofread
          : null,
      onAgentWorkbench: agentWorkbench,
      onUndoReferenceAlignment: alignment == null ? null : undoAlignment,
      onViewAlignmentComparison: comparable ? viewComparison : null,
      onRestoreAlignment: canRestore ? restoreAlignment : null,
      onBatchTextTool: hasLines ? batchTextTool : null,
      onVocalCheckAction: hasLines ? vocalCheckAction : null,
    );
  }

  /// 一键校对: online lyric plus every safe correction in one undoable pass.
  final VoidCallback? onAutoProofread;

  /// A proofreading pass is running; the toolbar shows progress instead of
  /// the 一键校对 button.
  final bool autoProofreadRunning;

  /// Searches and previews an online timed lyric to replace the whole document.
  final VoidCallback? onReplaceOnlineLyrics;

  final VoidCallback? onReferenceAlignment;

  /// 本地代理校对工作台 (MCP): opens the workbench where the user supervises
  /// the agent's proofreading (round 68).
  final VoidCallback? onAgentWorkbench;
  final VoidCallback? onSmartProofread;
  final VoidCallback? onUndoReferenceAlignment;
  final VoidCallback? onViewAlignmentComparison;
  final VoidCallback? onRestoreAlignment;

  /// Opens one of the batch text tools (find-and-replace, repeated-line
  /// consistency, text clean-up, word timing).
  final ValueChanged<LyricBatchTextTool>? onBatchTextTool;

  /// Runs a one-click follow-up of the vocal check from the recognition
  /// summary (D-045): recognise a given stretch, restore removed rows.
  final ValueChanged<LyricVocalCheckRequest>? onVocalCheckAction;
}

/// Edits to single rows and to the document offset.
@immutable
class LyricLineEditActions {
  const LyricLineEditActions({
    required this.onAddLine,
    required this.onInsertAtPlayback,
    required this.onUpdateLine,
    required this.onDeleteLine,
    this.onSplitLine,
    this.onMergeLineWithNext,
    required this.onUpdateOffset,
    required this.onSetStartFromPlayback,
    required this.onSetEndFromPlayback,
    this.onNudgeLineStart,
    this.onNudgeLineEnd,
    this.onBatchEdit,
  });

  final VoidCallback onAddLine;
  final VoidCallback onInsertAtPlayback;
  final void Function(int index, LyricLine line) onUpdateLine;
  final ValueChanged<int> onDeleteLine;

  /// Splits a row at a text offset (null: the natural break nearest the sung
  /// middle). The third argument is the paused playhead on the timeline when
  /// this project's audio is paused, which then marks the audible break.
  final void Function(int index, int? textOffset, Duration? playhead)?
  onSplitLine;

  /// Merges a row with the one after it.
  final ValueChanged<int>? onMergeLineWithNext;
  final ValueChanged<Duration> onUpdateOffset;
  final ValueChanged<int> onSetStartFromPlayback;
  final ValueChanged<int> onSetEndFromPlayback;

  /// Nudges a row's start timestamp by [delta] and immediately auditions it.
  final void Function(int index, Duration delta)? onNudgeLineStart;

  /// Nudges a row's end timestamp by [delta] and immediately auditions it.
  final void Function(int index, Duration delta)? onNudgeLineEnd;

  /// Told about a batch edit the content made on the editor (D-066), so the
  /// screen can drop an audition of a row that moved or went away.
  final ValueChanged<LyricEditResult>? onBatchEdit;

  /// Clamps a new start time to `[0, line.endTime - minGap]`.
  static LyricLine clampedStart(
    LyricLine line,
    Duration target, {
    Duration minGap = const Duration(milliseconds: 10),
  }) {
    var next = target;
    final latest = line.endTime - minGap;
    if (next > latest) next = latest;
    if (next.isNegative) next = Duration.zero;
    return line.copyWith(startTime: next);
  }

  /// Clamps a new end time to at least `line.startTime + minGap`.
  static LyricLine clampedEnd(
    LyricLine line,
    Duration target, {
    Duration minGap = const Duration(milliseconds: 10),
  }) {
    final earliest = line.startTime + minGap;
    return line.copyWith(endTime: target < earliest ? earliest : target);
  }

  /// Nudges [line]'s start time by [delta] within `[0, line.endTime - 50ms]`,
  /// returning null when the clamped timestamp does not change.
  static LyricLine? nudgedStartLine(LyricLine line, Duration delta) {
    final updated = clampedStart(
      line,
      line.startTime + delta,
      minGap: const Duration(milliseconds: 50),
    );
    return updated.startTime == line.startTime ? null : updated;
  }

  /// Nudges [line]'s end time by [delta] to at least `line.startTime + 50ms`,
  /// returning null when the clamped timestamp does not change.
  static LyricLine? nudgedEndLine(LyricLine line, Duration delta) {
    final updated = clampedEnd(
      line,
      line.endTime + delta,
      minGap: const Duration(milliseconds: 50),
    );
    return updated.endTime == line.endTime ? null : updated;
  }

  /// Applies [transform] to row [index] of [lines], calling [onCommit] when
  /// the row actually changes.
  static bool applyLineTransform(
    List<LyricLine>? lines,
    int index,
    LyricLine? Function(LyricLine line) transform,
    void Function(int index, LyricLine updated) onCommit,
  ) {
    if (lines == null || index < 0 || index >= lines.length) return false;
    final updated = transform(lines[index]);
    if (updated == null) return false;
    onCommit(index, updated);
    return true;
  }

  /// Builds [LyricLineEditActions] with clamped playback-time and nudge
  /// handlers backed by [lines] and [playhead].
  factory LyricLineEditActions.withTiming({
    required VoidCallback onAddLine,
    required VoidCallback onInsertAtPlayback,
    required void Function(int index, LyricLine line) onUpdateLine,
    required ValueChanged<int> onDeleteLine,
    void Function(int index, int? textOffset, Duration? playhead)? onSplitLine,
    ValueChanged<int>? onMergeLineWithNext,
    required ValueChanged<Duration> onUpdateOffset,
    ValueChanged<LyricEditResult>? onBatchEdit,
    required List<LyricLine>? Function() lines,
    required Duration Function() playhead,
    required ValueChanged<int> onNudgeAudition,
  }) {
    return LyricLineEditActions(
      onAddLine: onAddLine,
      onInsertAtPlayback: onInsertAtPlayback,
      onUpdateLine: onUpdateLine,
      onDeleteLine: onDeleteLine,
      onSplitLine: onSplitLine,
      onMergeLineWithNext: onMergeLineWithNext,
      onUpdateOffset: onUpdateOffset,
      onSetStartFromPlayback: (i) => applyLineTransform(
        lines(),
        i,
        (l) => clampedStart(l, playhead()),
        onUpdateLine,
      ),
      onSetEndFromPlayback: (i) => applyLineTransform(
        lines(),
        i,
        (l) => clampedEnd(l, playhead()),
        onUpdateLine,
      ),
      onNudgeLineStart: (i, delta) {
        if (applyLineTransform(
          lines(),
          i,
          (l) => nudgedStartLine(l, delta),
          onUpdateLine,
        )) {
          onNudgeAudition(i);
        }
      },
      onNudgeLineEnd: (i, delta) {
        if (applyLineTransform(
          lines(),
          i,
          (l) => nudgedEndLine(l, delta),
          onUpdateLine,
        )) {
          onNudgeAudition(i);
        }
      },
      onBatchEdit: onBatchEdit,
    );
  }
}

/// Playing one row on its own while proofreading.
@immutable
class LyricAuditionControls {
  const LyricAuditionControls({
    required this.onPreviewLine,
    this.activeLineIndex,
    this.playing = false,
    this.loopCurrentLine = false,
    required this.onLoopCurrentLineChanged,
    this.autoAuditionOnEdit = false,
    this.onAutoAuditionOnEditChanged,
    this.auditionSource,
    this.onAuditionSourceChanged,
  });

  final ValueChanged<int> onPreviewLine;

  /// The row being auditioned, if any.
  final int? activeLineIndex;

  /// The project's audio is playing.
  final bool playing;

  /// Repeat the auditioned row until the user moves on.
  final bool loopCurrentLine;
  final ValueChanged<bool> onLoopCurrentLineChanged;

  /// Automatically replay a line's audio slice right after editing it.
  final bool autoAuditionOnEdit;
  final ValueChanged<bool>? onAutoAuditionOnEditChanged;

  /// Currently selected audition audio source (`original` or `vocals`).
  final AudioSourceType? auditionSource;

  /// Called when the user toggles between original and vocal audition; null
  /// hides the toggle (e.g., when no healthy vocal stem exists).
  final ValueChanged<AudioSourceType>? onAuditionSourceChanged;
}
