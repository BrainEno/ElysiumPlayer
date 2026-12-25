import '../../../project/domain/models/lyric_document.dart';

/// Pure-Dart command interface for reversible edits on a [LyricDocument].
///
/// Each command transforms a document into a new immutable [LyricDocument]
/// without mutating inputs, and can optionally coalesce consecutive rapid
/// edits of the same kind (such as dragging a handle or typing).
abstract class LyricEditCommand {
  /// Short user-facing label shown in Undo/Redo menus (e.g. `修改第 3 行歌词`).
  String get description;

  /// Applies this command to [document] and returns the updated document.
  LyricDocument apply(LyricDocument document);

  /// Optional key used to coalesce rapid successive edits to the same target.
  String? get coalesceKey => null;

  /// Merges [newer] into `this` when both share a non-null [coalesceKey]
  /// within the history's coalesce window. Returns null if not mergeable.
  LyricEditCommand? tryCoalesceWith(LyricEditCommand newer) => null;
}

/// Edits the text of a single line at [lineIndex].
class EditLineTextCommand extends LyricEditCommand {
  final int lineIndex;
  final String newText;
  final bool preserveWordsOnEqualLength;

  EditLineTextCommand({
    required this.lineIndex,
    required this.newText,
    this.preserveWordsOnEqualLength = true,
  });

  @override
  String get description => '修改第 ${lineIndex + 1} 行歌词';

  @override
  String get coalesceKey => 'text:$lineIndex';

  @override
  LyricEditCommand? tryCoalesceWith(LyricEditCommand newer) {
    if (newer is EditLineTextCommand && newer.lineIndex == lineIndex) {
      return EditLineTextCommand(
        lineIndex: lineIndex,
        newText: newer.newText,
        preserveWordsOnEqualLength: newer.preserveWordsOnEqualLength,
      );
    }
    return null;
  }

  @override
  LyricDocument apply(LyricDocument document) {
    if (lineIndex < 0 || lineIndex >= document.lines.length) return document;
    final current = document.lines[lineIndex];
    if (current.text == newText) return document;
    final keepWords =
        preserveWordsOnEqualLength &&
        current.words.isNotEmpty &&
        _nonSpaceLength(current.text) == _nonSpaceLength(newText);
    final updated = [
      for (var i = 0; i < document.lines.length; i++)
        if (i == lineIndex)
          current.copyWith(
            text: newText,
            words: keepWords ? current.words : const [],
          )
        else
          document.lines[i],
    ];
    return document.copyWith(lines: List.unmodifiable(updated));
  }

  static int _nonSpaceLength(String text) =>
      text.replaceAll(RegExp(r'\s+'), '').runes.length;
}

/// Adjusts [startTime] and/or [endTime] of a single line, optionally rescaling
/// word-level timestamps proportionally onto the new span.
class AdjustLineTimingCommand extends LyricEditCommand {
  final int lineIndex;
  final Duration newStartTime;
  final Duration newEndTime;
  final bool rescaleWords;

  AdjustLineTimingCommand({
    required this.lineIndex,
    required this.newStartTime,
    required this.newEndTime,
    this.rescaleWords = true,
  });

  @override
  String get description => '微调第 ${lineIndex + 1} 行时间轴';

  @override
  String get coalesceKey => 'timing:$lineIndex';

  @override
  LyricEditCommand? tryCoalesceWith(LyricEditCommand newer) {
    if (newer is AdjustLineTimingCommand && newer.lineIndex == lineIndex) {
      return AdjustLineTimingCommand(
        lineIndex: lineIndex,
        newStartTime: newer.newStartTime,
        newEndTime: newer.newEndTime,
        rescaleWords: newer.rescaleWords,
      );
    }
    return null;
  }

  @override
  LyricDocument apply(LyricDocument document) {
    if (lineIndex < 0 || lineIndex >= document.lines.length) return document;
    final safeStart = newStartTime.isNegative ? Duration.zero : newStartTime;
    final safeEnd = newEndTime < safeStart ? safeStart : newEndTime;
    final current = document.lines[lineIndex];
    if (current.startTime == safeStart && current.endTime == safeEnd) {
      return document;
    }

    final rescaledWords = rescaleWords && current.words.isNotEmpty
        ? _rescaleWordTimings(
            current.words,
            oldStart: current.startTime,
            oldEnd: current.endTime,
            newStart: safeStart,
            newEnd: safeEnd,
          )
        : current.words;

    final updated = [
      for (var i = 0; i < document.lines.length; i++)
        if (i == lineIndex)
          current.copyWith(
            startTime: safeStart,
            endTime: safeEnd,
            words: rescaledWords,
          )
        else
          document.lines[i],
    ];
    return document.copyWith(lines: List.unmodifiable(updated));
  }

  static List<LyricWordTiming> _rescaleWordTimings(
    List<LyricWordTiming> words, {
    required Duration oldStart,
    required Duration oldEnd,
    required Duration newStart,
    required Duration newEnd,
  }) {
    final oldSpan = (oldEnd - oldStart).inMilliseconds;
    final newSpan = (newEnd - newStart).inMilliseconds;
    if (oldSpan <= 0 || newSpan <= 0) {
      final delta = newStart - oldStart;
      return List.unmodifiable([
        for (final w in words)
          LyricWordTiming(
            text: w.text,
            start: _clampDuration(w.start + delta, newStart, newEnd),
            end: _clampDuration(w.end + delta, newStart, newEnd),
          ),
      ]);
    }
    final scale = newSpan / oldSpan;
    final result = <LyricWordTiming>[];
    for (final word in words) {
      final relStart = (word.start - oldStart).inMilliseconds;
      final relEnd = (word.end - oldStart).inMilliseconds;
      var mappedStart =
          newStart + Duration(milliseconds: (relStart * scale).round());
      var mappedEnd =
          newStart + Duration(milliseconds: (relEnd * scale).round());
      mappedStart = _clampDuration(mappedStart, newStart, newEnd);
      mappedEnd = _clampDuration(mappedEnd, mappedStart, newEnd);
      result.add(
        LyricWordTiming(text: word.text, start: mappedStart, end: mappedEnd),
      );
    }
    return List.unmodifiable(result);
  }

  static Duration _clampDuration(Duration v, Duration min, Duration max) {
    if (v < min) return min;
    if (v > max) return max;
    return v;
  }
}

/// Splits one lyric line at [splitCharOffset] and [splitTime] into two lines,
/// partitioning word-level timings cleanly across the split boundary.
class SplitLineCommand extends LyricEditCommand {
  final int lineIndex;
  final int splitCharOffset;
  final Duration splitTime;

  SplitLineCommand({
    required this.lineIndex,
    required this.splitCharOffset,
    required this.splitTime,
  });

  @override
  String get description => '拆分第 ${lineIndex + 1} 行歌词';

  @override
  LyricDocument apply(LyricDocument document) {
    if (lineIndex < 0 || lineIndex >= document.lines.length) return document;
    final line = document.lines[lineIndex];
    if (splitCharOffset <= 0 || splitCharOffset >= line.text.length) {
      return document;
    }
    final leftText = line.text.substring(0, splitCharOffset).trim();
    final rightText = line.text.substring(splitCharOffset).trim();
    if (leftText.isEmpty || rightText.isEmpty) return document;

    final clampedSplit = splitTime < line.startTime
        ? line.startTime
        : (splitTime > line.endTime ? line.endTime : splitTime);

    final leftWords = <LyricWordTiming>[];
    final rightWords = <LyricWordTiming>[];
    for (final w in line.words) {
      if (w.end <= clampedSplit || w.start < clampedSplit) {
        leftWords.add(
          LyricWordTiming(
            text: w.text,
            start: w.start,
            end: w.end > clampedSplit ? clampedSplit : w.end,
          ),
        );
      } else {
        rightWords.add(w);
      }
    }

    final firstLine = line.copyWith(
      text: leftText,
      endTime: clampedSplit,
      words: List.unmodifiable(leftWords),
    );
    final secondLine = LyricLine(
      text: rightText,
      startTime: clampedSplit,
      endTime: line.endTime,
      isChorus: line.isChorus,
      confidence: line.confidence,
      confidenceSource: line.confidenceSource,
      words: List.unmodifiable(rightWords),
    );

    final updated = <LyricLine>[
      ...document.lines.sublist(0, lineIndex),
      firstLine,
      secondLine,
      ...document.lines.sublist(lineIndex + 1),
    ];
    return document.copyWith(lines: List.unmodifiable(updated));
  }
}

/// Merges two adjacent lines (`firstIndex` and `firstIndex + 1`) into one.
class MergeLinesCommand extends LyricEditCommand {
  final int firstIndex;
  final String separator;

  MergeLinesCommand({required this.firstIndex, this.separator = ' '});

  @override
  String get description => '合并第 ${firstIndex + 1}–${firstIndex + 2} 行歌词';

  @override
  LyricDocument apply(LyricDocument document) {
    if (firstIndex < 0 || firstIndex + 1 >= document.lines.length) {
      return document;
    }
    final first = document.lines[firstIndex];
    final second = document.lines[firstIndex + 1];
    final mergedText = _joinText(first.text, second.text, separator);
    final mergedEnd = second.endTime >= first.endTime
        ? second.endTime
        : first.endTime;
    final mergedWords = (first.words.isNotEmpty && second.words.isNotEmpty)
        ? List<LyricWordTiming>.unmodifiable([...first.words, ...second.words])
        : const <LyricWordTiming>[];
    final merged = first.copyWith(
      text: mergedText,
      endTime: mergedEnd,
      confidence: first.confidence < second.confidence
          ? first.confidence
          : second.confidence,
      words: mergedWords,
    );
    final updated = <LyricLine>[
      ...document.lines.sublist(0, firstIndex),
      merged,
      ...document.lines.sublist(firstIndex + 2),
    ];
    return document.copyWith(lines: List.unmodifiable(updated));
  }

  static String _joinText(String left, String right, String sep) {
    final l = left.trim();
    final r = right.trim();
    if (l.isEmpty) return r;
    if (r.isEmpty) return l;
    return '$l$sep$r';
  }
}

/// Inserts a new [line] at [insertIndex].
class InsertLineCommand extends LyricEditCommand {
  final int insertIndex;
  final LyricLine line;

  InsertLineCommand({required this.insertIndex, required this.line});

  @override
  String get description => '在第 ${insertIndex + 1} 行插入歌词';

  @override
  LyricDocument apply(LyricDocument document) {
    final idx = insertIndex.clamp(0, document.lines.length);
    final updated = <LyricLine>[
      ...document.lines.sublist(0, idx),
      line,
      ...document.lines.sublist(idx),
    ];
    return document.copyWith(lines: List.unmodifiable(updated));
  }
}

/// Deletes one or more lines by index.
class DeleteLinesCommand extends LyricEditCommand {
  final Set<int> lineIndices;

  DeleteLinesCommand(this.lineIndices);

  @override
  String get description => lineIndices.length == 1
      ? '删除第 ${lineIndices.first + 1} 行歌词'
      : '删除 ${lineIndices.length} 行歌词';

  @override
  LyricDocument apply(LyricDocument document) {
    if (lineIndices.isEmpty) return document;
    final updated = <LyricLine>[
      for (var i = 0; i < document.lines.length; i++)
        if (!lineIndices.contains(i)) document.lines[i],
    ];
    if (updated.length == document.lines.length) return document;
    return document.copyWith(lines: List.unmodifiable(updated));
  }
}

/// Shifts a subset of lines (or all lines when [lineIndices] is null) by [delta].
class BatchOffsetLinesCommand extends LyricEditCommand {
  final Duration delta;
  final Set<int>? lineIndices;

  BatchOffsetLinesCommand({required this.delta, this.lineIndices});

  @override
  String get description {
    final ms = delta.inMilliseconds;
    final sign = ms >= 0 ? '+' : '';
    final scope = lineIndices == null ? '全部行' : '${lineIndices!.length} 行';
    return '批量偏移 $scope（$sign${ms}ms）';
  }

  @override
  LyricDocument apply(LyricDocument document) {
    if (delta == Duration.zero) return document;
    final updated = <LyricLine>[];
    for (var i = 0; i < document.lines.length; i++) {
      final line = document.lines[i];
      if (lineIndices != null && !lineIndices!.contains(i)) {
        updated.add(line);
        continue;
      }
      final rawStart = line.startTime + delta;
      final rawEnd = line.endTime + delta;
      final start = rawStart.isNegative ? Duration.zero : rawStart;
      final end = rawEnd < start ? start : rawEnd;
      final words = line.words.isEmpty
          ? const <LyricWordTiming>[]
          : [
              for (final w in line.words)
                LyricWordTiming(
                  text: w.text,
                  start: (w.start + delta) < start ? start : (w.start + delta),
                  end: (w.end + delta) < start ? start : (w.end + delta),
                ),
            ];
      updated.add(
        line.copyWith(
          startTime: start,
          endTime: end,
          words: List.unmodifiable(words),
        ),
      );
    }
    return document.copyWith(lines: List.unmodifiable(updated));
  }
}

/// Groups multiple commands into one atomic undo/redo transaction.
class CompoundLyricEditCommand extends LyricEditCommand {
  @override
  final String description;
  final List<LyricEditCommand> commands;

  CompoundLyricEditCommand({required this.description, required this.commands});

  @override
  LyricDocument apply(LyricDocument document) {
    var current = document;
    for (final cmd in commands) {
      current = cmd.apply(current);
    }
    return current;
  }
}

/// Immutable entry stored in [LyricEditCommandHistory].
class LyricHistoryEntry {
  final int revision;
  final String label;
  final DateTime timestampUtc;
  final LyricDocument document;
  final LyricEditCommand? command;

  const LyricHistoryEntry({
    required this.revision,
    required this.label,
    required this.timestampUtc,
    required this.document,
    this.command,
  });
}

/// Bounded multi-step Undo/Redo command history stack for the desktop lyric
/// proofreading workbench.
///
/// Features:
/// - Coalesces rapid consecutive edits on the same line/handle within
///   [coalesceWindow] so dragging a waveform handle produces one clean Undo step.
/// - Tracks a saved checkpoint (`markSaved()` / `isDirty`) so navigating back
///   to the saved revision clears the unsaved indicator automatically.
/// - Supports jumping directly to any past/future revision (`jumpToIndex`).
class LyricEditCommandHistory {
  final int maxEntries;
  final Duration coalesceWindow;
  final DateTime Function() _clock;

  final List<LyricHistoryEntry> _entries = [];
  int _cursor = 0;
  int _nextRevision = 1;
  int _savedRevision = 0;

  LyricEditCommandHistory({
    required LyricDocument initialDocument,
    this.maxEntries = 100,
    this.coalesceWindow = const Duration(milliseconds: 800),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    _entries.add(
      LyricHistoryEntry(
        revision: 0,
        label: '初始状态',
        timestampUtc: _clock().toUtc(),
        document: initialDocument,
      ),
    );
  }

  LyricDocument get currentDocument => _entries[_cursor].document;
  int get currentIndex => _cursor;
  int get length => _entries.length;
  List<LyricHistoryEntry> get entries => List.unmodifiable(_entries);

  bool get canUndo => _cursor > 0;
  bool get canRedo => _cursor < _entries.length - 1;
  bool get isDirty => _entries[_cursor].revision != _savedRevision;

  String? get undoLabel => canUndo ? _entries[_cursor].label : null;
  String? get redoLabel => canRedo ? _entries[_cursor + 1].label : null;

  /// Marks the current revision as persisted to storage.
  void markSaved() {
    _savedRevision = _entries[_cursor].revision;
  }

  /// Executes [command] on [currentDocument] and records a new history entry
  /// (or coalesces with the top entry when applicable).
  LyricDocument execute(LyricEditCommand command) {
    final now = _clock().toUtc();
    final currentEntry = _entries[_cursor];

    // Check if we can coalesce with the current top entry (only when at tip
    // and current entry is not the saved checkpoint).
    if (_cursor == _entries.length - 1 &&
        _cursor > 0 &&
        currentEntry.revision != _savedRevision &&
        currentEntry.command != null &&
        currentEntry.command!.coalesceKey != null &&
        currentEntry.command!.coalesceKey == command.coalesceKey &&
        now.difference(currentEntry.timestampUtc) <= coalesceWindow) {
      final merged = currentEntry.command!.tryCoalesceWith(command);
      if (merged != null) {
        final baseDoc = _entries[_cursor - 1].document;
        final nextDoc = merged.apply(baseDoc);
        _entries[_cursor] = LyricHistoryEntry(
          revision: _nextRevision++,
          label: merged.description,
          timestampUtc: now,
          document: nextDoc,
          command: merged,
        );
        return nextDoc;
      }
    }

    final nextDoc = command.apply(currentEntry.document);
    if (identical(nextDoc, currentEntry.document)) {
      return currentEntry.document;
    }

    // Drop any redo tail when branching from an earlier revision.
    if (_cursor < _entries.length - 1) {
      _entries.removeRange(_cursor + 1, _entries.length);
    }

    _entries.add(
      LyricHistoryEntry(
        revision: _nextRevision++,
        label: command.description,
        timestampUtc: now,
        document: nextDoc,
        command: command,
      ),
    );
    _cursor = _entries.length - 1;

    // Trim oldest entries beyond maxEntries while keeping at least the base.
    while (_entries.length > maxEntries + 1) {
      _entries.removeAt(0);
      _cursor = (_cursor - 1).clamp(0, _entries.length - 1);
    }

    return nextDoc;
  }

  /// Steps one revision backward.
  LyricDocument undo() {
    if (!canUndo) return currentDocument;
    _cursor--;
    return currentDocument;
  }

  /// Steps one revision forward.
  LyricDocument redo() {
    if (!canRedo) return currentDocument;
    _cursor++;
    return currentDocument;
  }

  /// Jumps directly to [index] in [entries].
  LyricDocument jumpToIndex(int index) {
    if (index < 0 || index >= _entries.length) return currentDocument;
    _cursor = index;
    return currentDocument;
  }
}
