import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/lyric_timing.dart';
import '../../domain/models/lyric_edit_history.dart';
import '../../domain/services/lyric_indexed_review_metadata.dart';
import '../../domain/services/lyric_line_batch_service.dart';
import '../../domain/services/lyric_line_structure_service.dart';
import '../../domain/services/lyric_manual_edit_marker_service.dart';
import '../../domain/services/lyric_metadata_json_sanitizer.dart';
import '../../domain/services/lyric_review_decision_service.dart';
import '../../domain/services/lyric_timeline_insertion_service.dart';
import '../../domain/services/reference_alignment_restore_service.dart';

/// A whole-editor state capture, used by "undo the last batch change".
///
/// Applying a reference alignment or a proofreading proposal replaces the
/// document wholesale and also moves the session's manual-edit marks and the
/// dirty flag, so undoing it needs more than the document: undoing only the
/// document would leave rows marked as manually edited that no longer were.
class LyricEditorSnapshot {
  final LyricDocument document;
  final Set<String> manuallyEditedLineIds;
  final int? selectedLineIndex;
  final bool hasChanges;

  /// Alignment and proofreading both guard this snapshot, but only a reference
  /// alignment has a before/after view worth opening.
  final bool isReferenceProofread;

  LyricEditorSnapshot({
    required this.document,
    required Set<String> manuallyEditedLineIds,
    required this.selectedLineIndex,
    required this.hasChanges,
    this.isReferenceProofread = false,
  }) : manuallyEditedLineIds = Set.unmodifiable(manuallyEditedLineIds);
}

/// What an edit did, for the little bit of UI the caller still has to do.
class LyricEditResult {
  /// False when the edit was a no-op (nothing to undo, index out of range, the
  /// review flag did not actually change).
  final bool applied;

  /// The edit replaced the whole document or moved the row the audition is
  /// playing, so the caller must drop the audition highlight. Whether playback
  /// also needs pausing depends on the player, which the caller owns.
  final bool clearsAudition;

  /// A message to show the user (undo/redo labels, or why nothing happened).
  final String? hint;

  /// Index of a freshly inserted row, so the list can focus it.
  final int? insertedLineIndex;

  const LyricEditResult({
    this.applied = true,
    this.clearsAudition = false,
    this.hint,
    this.insertedLineIndex,
  });

  const LyricEditResult.notApplied({String? message})
    : applied = false,
      clearsAudition = false,
      hint = message,
      insertedLineIndex = null;
}

/// Owns the lyric document being edited and everything that travels with it:
/// the dirty flag, the selected row, the set of manually edited line ids, and
/// the undo/redo history.
///
/// This used to be six fields spread across a 2,000-line `State`, where the
/// rules could only be checked by driving the whole editor. The rules worth
/// stating are all here:
///
/// * only a *text* change marks a row as manually edited — nudging a timestamp
///   is not an edit to protect from alignment;
/// * deleting a row also drops its manual-edit mark;
/// * the selection after a delete follows the row that took the deleted one's
///   place, and never points past the end;
/// * typing in one row collapses into a single undo step, while different rows
///   stay separate steps;
/// * undo/redo never restore a selection that no longer exists;
/// * any ordinary edit invalidates the batch-change snapshot, because undoing a
///   batch on top of a later edit would silently discard that edit.
class LyricEditorDocumentController extends ChangeNotifier {
  LyricEditorDocumentController({
    this.markerService = const LyricManualEditMarkerService(),
    this.reviewDecisionService = const LyricReviewDecisionService(),
    this.insertionService = const LyricTimelineInsertionService(),
    this.structureService = const LyricLineStructureService(),
    this.batchService = const LyricLineBatchService(),
    LyricEditHistory? history,
    DateTime Function()? clock,
  }) : history = history ?? LyricEditHistory(),
       _clock = clock ?? DateTime.now;

  final LyricManualEditMarkerService markerService;
  final LyricReviewDecisionService reviewDecisionService;
  final LyricTimelineInsertionService insertionService;
  final LyricLineStructureService structureService;
  final LyricLineBatchService batchService;
  final LyricEditHistory history;
  final DateTime Function() _clock;

  static const LyricDocument _emptyDocument = LyricDocument(
    language: 'zh',
    lines: <LyricLine>[],
  );

  LyricDocument? _document;
  int _documentRevision = 0;
  bool _hasChanges = false;
  int? _selectedLineIndex;
  final Set<String> _manuallyEditedLineIds = <String>{};
  LyricEditorSnapshot? _alignmentSnapshot;

  /// The rows chosen for a batch edit, by stable line id (D-066), so the
  /// choice keeps describing the same rows across edits, undo and redo.
  final Set<String> _batchIds = <String>{};
  String? _batchAnchorId;
  bool _batchMode = false;

  LyricDocument? get document => _document;

  /// Monotonic in-memory generation for document and manual protection state.
  /// Selection and save bookkeeping do not invalidate an asynchronous proposal.
  int get documentRevision => _documentRevision;

  bool get hasChanges => _hasChanges;

  int? get selectedLineIndex => _selectedLineIndex;

  /// Line ids the user edited by hand in this session (or restored from the
  /// document's metadata). Reference alignment and proofreading skip them.
  Set<String> get manuallyEditedLineIds =>
      UnmodifiableSetView(_manuallyEditedLineIds);

  /// Current indices of the protected rows, resolved through stable line ids.
  Set<int> get protectedIndices {
    final document = _document;
    if (document == null) return const <int>{};
    return markerService.protectedIndices(document, _manuallyEditedLineIds);
  }

  /// The batch change that can still be undone as a unit, if any.
  LyricEditorSnapshot? get alignmentSnapshot => _alignmentSnapshot;

  bool get canUndo => history.canUndo;

  bool get canRedo => history.canRedo;

  String? get undoLabel => history.undoLabel;

  String? get redoLabel => history.redoLabel;

  void select(int? index) {
    if (_selectedLineIndex == index) return;
    _selectedLineIndex = index;
    notifyListeners();
  }

  /// Whether the list is choosing rows for a batch edit (D-066). The mode
  /// can be on with nothing chosen yet, right after the 多选 button.
  bool get batchMode => _batchMode;

  /// The chosen rows that still exist, ascending.
  List<int> get batchSelection {
    final document = _document;
    if (document == null || _batchIds.isEmpty) return const <int>[];
    return [
      for (var index = 0; index < document.lines.length; index++)
        if (_batchIds.contains(document.lines[index].id)) index,
    ];
  }

  /// Turns batch mode on, choosing row [index] when given.
  void startBatch([int? index]) {
    _batchMode = true;
    if (index != null) _chooseBatch([index], replace: false, anchor: index);
    notifyListeners();
  }

  /// Adds row [index] to the batch, or takes it out again.
  ///
  /// [includeCurrent] (a Ctrl/Cmd+click) also chooses the row that was
  /// selected before batch mode began, as a file manager does.
  void toggleBatchLine(int index, {bool includeCurrent = false}) {
    final id = _idAt(index);
    if (id == null) return;
    if (!_batchMode && includeCurrent) {
      final current = _selectedLineIndex;
      if (current != null && current != index) {
        _chooseBatch([current], replace: false, anchor: current);
      }
    }
    _batchMode = true;
    if (!_batchIds.remove(id)) _batchIds.add(id);
    _batchAnchorId = id;
    _selectedLineIndex = index;
    notifyListeners();
  }

  /// Chooses every row of [order] (the rows as the list shows them) from
  /// the anchor (the row chosen last, or the selected row) to [index], as
  /// Shift+click and Shift+arrow do. Replaces the earlier choice.
  void selectBatchRange(int index, List<int> order) {
    final anchorIndex = _indexOfId(_batchAnchorId) ?? _selectedLineIndex;
    final to = order.indexOf(index);
    if (to < 0) return;
    final from = anchorIndex == null ? -1 : order.indexOf(anchorIndex);
    final range = from < 0
        ? [index]
        : order.sublist(from < to ? from : to, (from < to ? to : from) + 1);
    _batchMode = true;
    _chooseBatch(range, replace: true, anchor: from < 0 ? index : anchorIndex);
    _selectedLineIndex = index;
    notifyListeners();
  }

  /// Chooses every row of [order], the rows the list shows.
  void selectAllBatch(List<int> order) {
    _batchMode = true;
    _chooseBatch(order, replace: true, anchor: _batchAnchor);
    notifyListeners();
  }

  /// Leaves batch mode and forgets the choice.
  void endBatch() {
    if (!_batchMode && _batchIds.isEmpty) return;
    _clearBatch();
    notifyListeners();
  }

  int? get _batchAnchor => _indexOfId(_batchAnchorId);

  void _clearBatch() {
    _batchMode = false;
    _batchIds.clear();
    _batchAnchorId = null;
  }

  void _chooseBatch(
    Iterable<int> indices, {
    required bool replace,
    required int? anchor,
  }) {
    _ensureLineIds();
    if (replace) _batchIds.clear();
    for (final index in indices) {
      final id = _idAt(index);
      if (id != null) _batchIds.add(id);
    }
    if (anchor != null) _batchAnchorId = _idAt(anchor) ?? _batchAnchorId;
  }

  /// Gives id-less rows an id so they can be chosen. Not an edit: the text
  /// and timing stay, so neither the history nor the dirty flag moves.
  void _ensureLineIds() {
    final document = _document;
    if (document == null) return;
    if (document.lines.every((line) => line.id != null)) return;
    _document = markerService.assignMissingLineIds(document);
  }

  String? _idAt(int index) {
    _ensureLineIds();
    final document = _document;
    if (document == null || index < 0 || index >= document.lines.length) {
      return null;
    }
    return document.lines[index].id;
  }

  int? _indexOfId(String? id) {
    final document = _document;
    if (document == null || id == null) return null;
    final index = document.lines.indexWhere((line) => line.id == id);
    return index < 0 ? null : index;
  }

  /// A freshly loaded document is a new baseline: undo must never walk back into
  /// a different song, so history is cleared here rather than by the caller.
  LyricDocument load(LyricDocument loaded) {
    final document = markerService.assignMissingLineIds(loaded);
    _document = document;
    _documentRevision++;
    _hasChanges = false;
    _alignmentSnapshot = null;
    _clearBatch();
    history.clear();
    _manuallyEditedLineIds
      ..clear()
      ..addAll(markerService.restore(document));
    if (document.lines.isEmpty) {
      _selectedLineIndex = null;
    } else if (_selectedLineIndex == null ||
        _selectedLineIndex! >= document.lines.length) {
      _selectedLineIndex = 0;
    }
    notifyListeners();
    return document;
  }

  void markSaved() {
    if (!_hasChanges && _alignmentSnapshot == null) return;
    _hasChanges = false;
    final document = _document;
    if (document != null) {
      history.markSaved(document, _manuallyEditedLineIds);
    }
    _alignmentSnapshot = null;
    notifyListeners();
  }

  /// Marks the editor saved only when no mutation happened since
  /// [savedDocumentRevision] was read for the write. Returns whether the editor
  /// is now clean; a later edit stays unsaved so leaving can still warn.
  bool markSavedIfUnchanged(int savedDocumentRevision) {
    if (savedDocumentRevision != _documentRevision) return false;
    markSaved();
    return true;
  }

  /// The document as it should be written to disk, with this session's manual
  /// edit marks persisted into its metadata.
  ///
  /// The metadata is passed through [LyricMetadataJsonSanitizer]: a tool that
  /// left a `Set` or an enum in it must not make a proofread draft unsavable.
  LyricDocument documentForSave() {
    final document = _document;
    if (document == null) {
      throw StateError('Nothing to save: no document is loaded.');
    }
    final metadata = markerService.persist(document, _manuallyEditedLineIds);
    return document.copyWith(
      metadata: const LyricMetadataJsonSanitizer().sanitize(metadata),
    );
  }

  LyricEditResult undo() {
    final current = _document;
    if (current == null) return const LyricEditResult.notApplied();
    final snapshot = history.undo(
      current,
      manuallyEditedLineIds: _manuallyEditedLineIds,
      hasChanges: _hasChanges,
      now: _clock(),
    );
    if (snapshot == null) {
      return const LyricEditResult.notApplied(message: '没有可撤销的修改');
    }
    _restoreHistoryEntry(snapshot);
    notifyListeners();
    return LyricEditResult(hint: '已撤销：${snapshot.label}', clearsAudition: true);
  }

  LyricEditResult redo() {
    final current = _document;
    if (current == null) return const LyricEditResult.notApplied();
    final snapshot = history.redo(
      current,
      manuallyEditedLineIds: _manuallyEditedLineIds,
      hasChanges: _hasChanges,
      now: _clock(),
    );
    if (snapshot == null) {
      return const LyricEditResult.notApplied(message: '没有可重做的修改');
    }
    _restoreHistoryEntry(snapshot);
    notifyListeners();
    return LyricEditResult(hint: '已重做：${snapshot.label}', clearsAudition: true);
  }

  /// Appends an empty row after the last one, or at five seconds when the
  /// document is empty.
  LyricEditResult addLine() {
    final current = _document ?? _emptyDocument;
    final lines = List<LyricLine>.from(current.lines);
    final lastEndTime = lines.isNotEmpty
        ? lines.last.endTime
        : const Duration(seconds: 5);

    _recordEdit('添加歌词行');
    final insertedIndex = lines.length;
    lines.add(
      LyricLine(
        text: '',
        startTime: lastEndTime,
        endTime: lastEndTime + const Duration(seconds: 5),
      ),
    );
    _document = markerService.assignMissingLineIds(
      current.copyWith(
        lines: lines,
        metadata: LyricIndexedReviewMetadata.afterRowInserted(
          current.metadata,
          insertedIndex,
        ),
      ),
    );
    _selectedLineIndex = lines.length - 1;
    _markEdited();
    notifyListeners();
    return const LyricEditResult();
  }

  /// Inserts a row at [position], keeping the doc sorted by start time.
  LyricEditResult insertLineAt(Duration position, {Duration? audioDuration}) {
    final current = _document ?? _emptyDocument;
    final insertion = insertionService.insertAtPlayback(
      lines: current.lines,
      position: position,
      audioDuration: audioDuration,
    );
    final lines = List<LyricLine>.from(current.lines)
      ..insert(insertion.index, insertion.line);

    _recordEdit('在播放位置插入一行');
    _document = markerService.assignMissingLineIds(
      current.copyWith(
        lines: lines,
        metadata: LyricIndexedReviewMetadata.afterRowInserted(
          current.metadata,
          insertion.index,
        ),
      ),
    );
    _selectedLineIndex = insertion.index;
    _markEdited();
    notifyListeners();
    return LyricEditResult(insertedLineIndex: insertion.index);
  }

  /// Replaces one row.
  ///
  /// [auditionTarget] tells the controller whether this row is the one the
  /// bounded audition is playing; only a *timing* change to that row makes the
  /// audition stale, because the highlight refers to a window that no longer
  /// matches the line.
  LyricEditResult updateLine(
    int index,
    LyricLine updatedLine, {
    bool auditionTarget = false,
  }) {
    final document = _document;
    if (document == null || index < 0 || index >= document.lines.length) {
      return const LyricEditResult.notApplied();
    }

    final previousLine = document.lines[index];
    final textChanged = previousLine.text != updatedLine.text;
    final timingChanged =
        previousLine.startTime != updatedLine.startTime ||
        previousLine.endTime != updatedLine.endTime;
    final invalidateAudition = auditionTarget && timingChanged;

    // Repeated edits to one line inside the merge window are a single undo
    // step: retyping a lyric should not cost one undo per keystroke burst.
    _recordEdit('修改第 ${index + 1} 行', mergeKey: 'line:$index');
    if (textChanged && previousLine.id != null) {
      _manuallyEditedLineIds.add(previousLine.id!);
    }
    final lines = List<LyricLine>.from(document.lines);
    lines[index] = updatedLine;
    _document = document.copyWith(lines: lines);
    _markEdited();
    notifyListeners();
    return LyricEditResult(clearsAudition: invalidateAudition);
  }

  LyricEditResult deleteLine(int index, {bool auditionTarget = false}) {
    final document = _document;
    if (document == null || index < 0 || index >= document.lines.length) {
      return const LyricEditResult.notApplied();
    }

    final removedLine = document.lines[index];
    _recordEdit('删除第 ${index + 1} 行');
    final lines = List<LyricLine>.from(document.lines)..removeAt(index);
    _document = document.copyWith(
      lines: lines,
      // Shift, rather than drop, the other rows' engine candidates: rejecting
      // one suggested row must not erase every remaining disagreement.
      metadata: LyricIndexedReviewMetadata.afterRowRemoved(
        document.metadata,
        index,
      ),
    );
    if (removedLine.id != null) {
      _manuallyEditedLineIds.remove(removedLine.id);
    }

    if (lines.isEmpty) {
      _selectedLineIndex = null;
    } else if (_selectedLineIndex == index) {
      _selectedLineIndex = index.clamp(0, lines.length - 1).toInt();
    } else if (_selectedLineIndex != null && _selectedLineIndex! > index) {
      _selectedLineIndex = _selectedLineIndex! - 1;
    }
    _markEdited();
    notifyListeners();
    return LyricEditResult(clearsAudition: auditionTarget);
  }

  /// Splits the row at [index] into two consecutive rows.
  ///
  /// [textOffset] is where the second half begins (a text field's cursor);
  /// null picks the natural break nearest the sung middle. [playbackPosition]
  /// is a timeline position the caller trusts as the audible break (a paused
  /// playhead); it is ignored when it falls outside the row.
  ///
  /// Both halves count as hand-edited: the user decided where the line ends,
  /// and alignment must not undo that. The second half is selected so the
  /// user can keep splitting a long run.
  LyricEditResult splitLine(
    int index, {
    int? textOffset,
    Duration? playbackPosition,
    bool auditionTarget = false,
  }) {
    final document = _document;
    if (document == null || index < 0 || index >= document.lines.length) {
      return const LyricEditResult.notApplied();
    }
    final result = structureService.split(
      document.lines[index],
      textOffset: textOffset,
      playbackPosition: playbackPosition,
    );
    final split = result.split;
    if (split == null) {
      return LyricEditResult.notApplied(
        message: splitFailureMessage(result.failure!),
      );
    }

    _recordEdit('拆分第 ${index + 1} 行');
    final lines = List<LyricLine>.from(document.lines)
      ..[index] = split.first
      ..insert(index + 1, split.second);
    final updated = markerService.assignMissingLineIds(
      document.copyWith(
        lines: lines,
        metadata: LyricIndexedReviewMetadata.afterRowSplit(
          document.metadata,
          index,
        ),
      ),
    );
    _document = updated;
    for (final line in [updated.lines[index], updated.lines[index + 1]]) {
      if (line.id != null) _manuallyEditedLineIds.add(line.id!);
    }
    _selectedLineIndex = index + 1;
    _markEdited();
    notifyListeners();
    final how = switch (split.timingSource) {
      LyricSplitTimingSource.playback => '分界取暂停位置',
      LyricSplitTimingSource.wordTiming => '分界取逐字时间',
      LyricSplitTimingSource.textProportion => '分界按字数比例估算，可再微调',
    };
    return LyricEditResult(
      clearsAudition: auditionTarget,
      hint: '已拆分第 ${index + 1} 行（$how）',
    );
  }

  /// Merges the row at [index] with the one after it.
  ///
  /// The merged row keeps the first row's id and is marked hand-edited; the
  /// second row's mark goes with it.
  LyricEditResult mergeLineWithNext(int index, {bool auditionTarget = false}) {
    final document = _document;
    if (document == null || index < 0 || index >= document.lines.length) {
      return const LyricEditResult.notApplied();
    }
    if (index + 1 >= document.lines.length) {
      return const LyricEditResult.notApplied(message: '已经是最后一行，没有可合并的下一行');
    }
    final first = document.lines[index];
    final second = document.lines[index + 1];

    _recordEdit('合并第 ${index + 1}–${index + 2} 行');
    final merged = structureService.merge(first, second);
    final lines = List<LyricLine>.from(document.lines)
      ..[index] = merged
      ..removeAt(index + 1);
    final updated = markerService.assignMissingLineIds(
      document.copyWith(
        lines: lines,
        metadata: LyricIndexedReviewMetadata.afterRowsMerged(
          document.metadata,
          index,
        ),
      ),
    );
    _document = updated;
    if (second.id != null) _manuallyEditedLineIds.remove(second.id);
    final mergedId = updated.lines[index].id;
    if (mergedId != null) _manuallyEditedLineIds.add(mergedId);

    final selected = _selectedLineIndex;
    if (selected != null && selected > index) {
      _selectedLineIndex = selected == index + 1 ? index : selected - 1;
    }
    _markEdited();
    notifyListeners();
    return LyricEditResult(
      clearsAudition: auditionTarget,
      hint: '已合并第 ${index + 1}–${index + 2} 行',
    );
  }

  /// User-facing reason a split did not happen.
  static String splitFailureMessage(LyricLineSplitFailure failure) =>
      switch (failure) {
        LyricLineSplitFailure.emptyPart => '光标两侧都要有歌词才能拆分：请把光标放在要断开的位置',
        LyricLineSplitFailure.tooShortToSplit => '这一行太短，拆分后每段不足 0.2 秒',
        LyricLineSplitFailure.noNaturalBreak =>
          '没有找到自然断点：请在歌词文本中把光标放到要断开的位置再拆分',
      };

  LyricEditResult updateGlobalOffset(Duration offset) {
    _recordEdit('调整全局偏移', mergeKey: 'offset');
    _document = _document?.copyWith(globalOffset: offset);
    _markEdited();
    notifyListeners();
    return const LyricEditResult(clearsAudition: true);
  }

  /// Flips the review flag of one row. Marking review is a user-visible change,
  /// so it is undoable like any other edit.
  LyricEditResult setLineReviewed(int index, {required bool reviewed}) {
    final document = _document;
    if (document == null || index < 0 || index >= document.lines.length) {
      return const LyricEditResult.notApplied();
    }
    // Re-marking a row that is already in the requested state is not an edit:
    // the decision service would still return a fresh document (new timestamp),
    // which used to become a phantom undo step.
    if (reviewDecisionService.isReviewed(document, index) == reviewed) {
      return const LyricEditResult.notApplied();
    }
    final updated = reviewDecisionService.setReviewed(
      document,
      index,
      reviewed: reviewed,
    );
    if (identical(updated, document)) return const LyricEditResult.notApplied();

    _recordEdit(
      reviewed ? '标记第 ${index + 1} 行为已复核' : '取消第 ${index + 1} 行的复核标记',
    );
    _document = updated;
    _markEdited();
    notifyListeners();
    return const LyricEditResult();
  }

  /// Marks every row of [indices] as reviewed, or clears their marks, as
  /// one undo step, and leaves batch mode.
  LyricEditResult setLinesReviewed(
    List<int> indices, {
    required bool reviewed,
  }) {
    final document = _document;
    if (document == null) return const LyricEditResult.notApplied();
    final rows = [
      for (final index in LyricLineBatchService.normalize(document, indices))
        if (reviewDecisionService.isReviewed(document, index) != reviewed)
          index,
    ];
    if (rows.isEmpty) {
      return LyricEditResult.notApplied(
        message: reviewed ? '选中的行都已经复核过了' : '选中的行都没有复核标记',
      );
    }
    final now = _clock();
    var updated = document;
    for (final index in rows) {
      updated = reviewDecisionService.setReviewed(
        updated,
        index,
        reviewed: reviewed,
        reviewedAt: now,
      );
    }
    if (identical(updated, document)) return const LyricEditResult.notApplied();

    final count = rows.length;
    final label = reviewed ? '标记 $count 行为已复核' : '取消 $count 行的复核标记';
    _recordEdit(label);
    _document = updated;
    _clearBatch();
    _markEdited();
    notifyListeners();
    return LyricEditResult(
      hint: reviewed ? '已将 $count 行标记为已复核' : '已取消 $count 行的复核标记',
    );
  }

  /// Deletes every row of [indices] as one undo step and leaves batch mode.
  /// The selection moves to the row that took the first deleted one's place.
  LyricEditResult deleteLines(
    List<int> indices, {
    bool auditionTarget = false,
  }) {
    final document = _document;
    if (document == null) return const LyricEditResult.notApplied();
    final rows = LyricLineBatchService.normalize(document, indices);
    if (rows.isEmpty) return const LyricEditResult.notApplied();

    final count = rows.length;
    _recordEdit('删除 $count 行');
    final updated = batchService.delete(document, rows);
    for (final index in rows) {
      final id = document.lines[index].id;
      if (id != null) _manuallyEditedLineIds.remove(id);
    }
    _document = updated;
    final remaining = updated.lines.length;
    final selected = _selectedLineIndex;
    if (remaining == 0) {
      _selectedLineIndex = null;
    } else if (selected != null) {
      final before = rows.where((index) => index < selected).length;
      _selectedLineIndex = rows.contains(selected)
          ? rows.first.clamp(0, remaining - 1).toInt()
          : selected - before;
    }
    _clearBatch();
    _markEdited();
    notifyListeners();
    return LyricEditResult(
      clearsAudition: auditionTarget,
      hint: '已删除 $count 行',
    );
  }

  /// Joins the consecutive rows of [indices] into one row, as one undo
  /// step, and leaves batch mode. The joined row counts as hand-edited.
  LyricEditResult mergeLines(List<int> indices, {bool auditionTarget = false}) {
    final document = _document;
    if (document == null) return const LyricEditResult.notApplied();
    final rows = LyricLineBatchService.normalize(document, indices);
    if (rows.length < 2) {
      return const LyricEditResult.notApplied(message: '至少选两行才能合并');
    }
    final merged = batchService.merge(document, rows);
    if (merged == null) {
      return const LyricEditResult.notApplied(message: '只能合并相邻的行，请选连续的几行');
    }

    final range = '第 ${rows.first + 1}–${rows.last + 1} 行';
    _recordEdit('合并$range');
    final updated = markerService.assignMissingLineIds(merged);
    for (final index in rows.skip(1)) {
      final id = document.lines[index].id;
      if (id != null) _manuallyEditedLineIds.remove(id);
    }
    final mergedId = updated.lines[rows.first].id;
    if (mergedId != null) _manuallyEditedLineIds.add(mergedId);
    _document = updated;
    final selected = _selectedLineIndex;
    if (selected != null && selected > rows.first) {
      _selectedLineIndex = selected <= rows.last
          ? rows.first
          : selected - (rows.length - 1);
    }
    _clearBatch();
    _markEdited();
    notifyListeners();
    return LyricEditResult(
      clearsAudition: auditionTarget,
      hint: '已把$range合并成一行',
    );
  }

  /// Moves every row of [indices] by [delta] as one undo step. Batch mode
  /// stays on, so the same rows can be nudged again.
  LyricEditResult shiftLines(
    List<int> indices,
    Duration delta, {
    Duration? audioDuration,
    bool auditionTarget = false,
  }) {
    final document = _document;
    if (document == null) return const LyricEditResult.notApplied();
    final result = batchService.shift(
      document,
      indices,
      delta,
      audioDuration: audioDuration,
    );
    final updated = result.document;
    if (updated == null) {
      return const LyricEditResult.notApplied(message: '时间没有变化');
    }
    final count = result.changedCount;
    _recordEdit('平移 $count 行的时间');
    _document = updated;
    _markEdited();
    notifyListeners();
    return LyricEditResult(
      clearsAudition: auditionTarget,
      hint: lyricBatchShiftMessage(count, delta, result.clampedCount),
    );
  }

  /// Swaps in a document produced elsewhere (alignment, proofreading, restore).
  ///
  /// [keepBatchSnapshot] keeps the pre-change state so the batch can be undone
  /// as one unit; any later ordinary edit drops it again.
  LyricEditResult replaceDocument(
    LyricDocument after, {
    required String label,
    required int? selectedLineIndex,
    bool keepBatchSnapshot = false,
    bool isReferenceProofread = false,
    Set<String> markManuallyEditedLineIds = const {},
  }) {
    final snapshot = keepBatchSnapshot && _document != null
        ? _captureSnapshot(isReferenceProofread: isReferenceProofread)
        : null;
    _recordEdit(label);
    // Rows whose text the user chose explicitly (find-and-replace, picking a
    // spelling) are protected like hand edits; undo restores the old marks
    // from the history entry and the batch snapshot captured above.
    _manuallyEditedLineIds.addAll(markManuallyEditedLineIds);
    _document = after;
    _selectedLineIndex = selectedLineIndex;
    _markEdited();
    _alignmentSnapshot = snapshot;
    notifyListeners();
    return const LyricEditResult(clearsAudition: true);
  }

  /// Restores the single-slot alignment backup, keeping only the manual-edit
  /// marks that still describe a surviving row.
  LyricEditResult restoreDocument(
    LyricDocument restored, {
    required String label,
  }) {
    _recordEdit(label);
    final document = markerService.assignMissingLineIds(restored);
    // 备份文档保留了各行的稳定标识：会话内标记按标识取交集继续生效，
    // 备份元数据中持久化的标记一并恢复；旧版本备份没有标识时自然失配。
    final sessionSurvivors = markerService.prune(
      document,
      _manuallyEditedLineIds,
    );
    _manuallyEditedLineIds
      ..clear()
      ..addAll(sessionSurvivors)
      ..addAll(markerService.restore(document));
    _document = document;
    _markEdited();

    if (document.lines.isEmpty) {
      _selectedLineIndex = null;
    } else if (_selectedLineIndex != null) {
      _selectedLineIndex = _selectedLineIndex!
          .clamp(0, document.lines.length - 1)
          .toInt();
    }
    notifyListeners();
    return const LyricEditResult(clearsAudition: true);
  }

  /// Reverts the batch change captured by [replaceDocument].
  LyricEditResult undoBatchChange() {
    final snapshot = _alignmentSnapshot;
    if (snapshot == null) return const LyricEditResult.notApplied();
    // The reversal is itself an edit, so it can be redone with the history.
    _recordEdit('撤销参考对齐');
    _document = snapshot.document;
    _manuallyEditedLineIds
      ..clear()
      ..addAll(snapshot.manuallyEditedLineIds);
    _selectedLineIndex = snapshot.selectedLineIndex;
    _hasChanges = snapshot.hasChanges;
    _alignmentSnapshot = null;
    _documentRevision++;
    notifyListeners();
    return const LyricEditResult(clearsAudition: true);
  }

  /// Clears all lyric lines in one undoable step, resetting the offset and
  /// dropping stale recognition/candidate metadata while keeping any saved
  /// alignment backup so the user can still recover it if desired.
  LyricEditResult clearLines() {
    final current = _document;
    if (current == null || current.lines.isEmpty) {
      return const LyricEditResult.notApplied(message: '当前没有可清空的歌词');
    }
    _recordEdit('清空当前歌词');
    final metadata = <String, dynamic>{
      if (current.metadata.containsKey('alignmentBackup'))
        'alignmentBackup': current.metadata['alignmentBackup'],
    };
    _document = current.copyWith(
      lines: const <LyricLine>[],
      globalOffset: Duration.zero,
      metadata: metadata,
    );
    _manuallyEditedLineIds.clear();
    _clearBatch();
    _selectedLineIndex = null;
    _markEdited();
    notifyListeners();
    return const LyricEditResult(clearsAudition: true);
  }

  /// Replaces the entire lyric document in one undoable step, preserving a
  /// single-slot [kReferenceAlignmentBackupKey] snapshot when the previous
  /// document had lyrics so the user can restore via the proofread menu too.
  LyricEditResult replaceWithBackup(
    LyricDocument replacement, {
    required String label,
    String reason = 'online-replace',
  }) {
    final current = _document ?? _emptyDocument;
    _recordEdit(label);
    final nextMetadata = Map<String, dynamic>.from(replacement.metadata);
    if (current.lines.isNotEmpty) {
      final cleanPreviousMeta = Map<String, dynamic>.from(current.metadata)
        ..remove(kReferenceAlignmentBackupKey);
      final backupDoc = LyricDocument(
        language: current.language,
        lines: current.lines,
        globalOffset: current.globalOffset,
        metadata: cleanPreviousMeta,
      );
      nextMetadata[kReferenceAlignmentBackupKey] = <String, dynamic>{
        'createdAt': _clock().toUtc().toIso8601String(),
        'reason': reason,
        'source': '${replacement.metadata['onlineSource'] ?? 'online'}',
        'format': replacement.isTimed ? 'lrc' : 'txt',
        'timed': replacement.isTimed,
        'referenceOffsetMs': 0,
        'lineCount': backupDoc.lines.length,
        'document': backupDoc.toJson(),
      };
    } else if (current.metadata.containsKey(kReferenceAlignmentBackupKey)) {
      nextMetadata[kReferenceAlignmentBackupKey] =
          current.metadata[kReferenceAlignmentBackupKey];
    }
    final assigned = markerService.assignMissingLineIds(
      replacement.copyWith(metadata: nextMetadata),
    );
    _document = assigned;
    _manuallyEditedLineIds.clear();
    _clearBatch();
    _selectedLineIndex = assigned.lines.isEmpty ? null : 0;
    _markEdited();
    notifyListeners();
    return const LyricEditResult(clearsAudition: true);
  }

  /// Drops `fallbackCandidates` and its counts.
  ///
  /// Row edits now shift those entries with [LyricIndexedReviewMetadata]; this
  /// remains for callers that replace rows wholesale and cannot map indices.
  static Map<String, dynamic> clearIndexedReviewMetadata(
    Map<String, dynamic> metadata,
  ) => LyricIndexedReviewMetadata.clear(metadata);

  void _restoreHistoryEntry(LyricEditSnapshot snapshot) {
    _documentRevision++;
    _document = snapshot.document;
    final index = snapshot.selectedLineIndex;
    _selectedLineIndex =
        index != null && index >= 0 && index < snapshot.document.lines.length
        ? index
        : null;
    _manuallyEditedLineIds
      ..clear()
      ..addAll(snapshot.manuallyEditedLineIds);
    _hasChanges = snapshot.hasChanges;
    _alignmentSnapshot = null;
  }

  void _markEdited() {
    _documentRevision++;
    _hasChanges = true;
    _alignmentSnapshot = null;
  }

  void _recordEdit(String label, {String? mergeKey}) {
    final document = _document;
    if (document == null) return;
    history.record(
      document,
      label: label,
      mergeKey: mergeKey,
      selectedLineIndex: _selectedLineIndex,
      manuallyEditedLineIds: _manuallyEditedLineIds,
      hasChanges: _hasChanges,
      now: _clock(),
    );
  }

  LyricEditorSnapshot _captureSnapshot({bool isReferenceProofread = false}) {
    return LyricEditorSnapshot(
      document: _document!,
      manuallyEditedLineIds: _manuallyEditedLineIds,
      selectedLineIndex: _selectedLineIndex,
      hasChanges: _hasChanges,
      isReferenceProofread: isReferenceProofread,
    );
  }
}

/// e.g. "已把 3 行的时间推后 0.50 秒", noting rows held at an edge.
String lyricBatchShiftMessage(int rows, Duration delta, int clamped) {
  final seconds = (delta.inMilliseconds.abs() / 1000).toStringAsFixed(2);
  final direction = delta.isNegative ? '提前' : '推后';
  final edge = clamped == 0 ? '' : '（$clamped 行已到开头或结尾，停在边界）';
  return '已把 $rows 行的时间$direction $seconds 秒$edge';
}
