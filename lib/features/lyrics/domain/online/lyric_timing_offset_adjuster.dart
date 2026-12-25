import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/lyric_timing.dart';
import '../services/lyric_file_import_service.dart';
import 'song_lyrics_lookup.dart';

/// Bounds and step increments for interactive lyric timing offset tuning.
class LyricTimingOffsetBounds {
  final Duration minOffset;
  final Duration maxOffset;
  final Duration fineStep;
  final Duration coarseStep;

  const LyricTimingOffsetBounds({
    this.minOffset = const Duration(seconds: -15),
    this.maxOffset = const Duration(seconds: 15),
    this.fineStep = const Duration(milliseconds: 100),
    this.coarseStep = const Duration(milliseconds: 500),
  });

  Duration clamp(Duration value) {
    if (value < minOffset) return minOffset;
    if (value > maxOffset) return maxOffset;
    return value;
  }
}

/// Result of materializing an offset shift onto a [LyricDocument].
class LyricTimingShiftPreview {
  final Duration offset;
  final LyricDocument document;

  /// Number of lines whose start time was clamped to `Duration.zero` because
  /// shifting earlier moved them before the start of the track.
  final int clampedLineCount;

  const LyricTimingShiftPreview({
    required this.offset,
    required this.document,
    required this.clampedLineCount,
  });
}

/// Pure-Dart stateful millisecond offset adjuster with undo/redo history.
///
/// Shifts both line-level (`startTime` / `endTime`) and word-level
/// (`LyricWordTiming.start` / `end`) timestamps safely while preserving
/// monotonic non-negative durations.
class LyricTimingOffsetAdjuster {
  final LyricDocument baseDocument;
  final LyricTimingOffsetBounds bounds;

  Duration _currentOffset;
  final List<Duration> _undoStack = [];
  final List<Duration> _redoStack = [];

  LyricTimingOffsetAdjuster({
    required this.baseDocument,
    Duration initialOffset = Duration.zero,
    this.bounds = const LyricTimingOffsetBounds(),
  }) : _currentOffset = bounds.clamp(initialOffset);

  Duration get currentOffset => _currentOffset;
  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;
  bool get hasChange => _currentOffset != Duration.zero;

  /// Sets an exact offset (clamped to [bounds]) and records an undo checkpoint.
  Duration setOffset(Duration next) {
    final clamped = bounds.clamp(next);
    if (clamped == _currentOffset) return _currentOffset;
    _undoStack.add(_currentOffset);
    _redoStack.clear();
    _currentOffset = clamped;
    return _currentOffset;
  }

  /// Adds [delta] to the current offset (e.g. `+100ms`, `-500ms`).
  Duration nudge(Duration delta) => setOffset(_currentOffset + delta);

  /// Nudges earlier by one fine step (default `-100ms`).
  Duration nudgeEarlierFine() => nudge(-bounds.fineStep);

  /// Nudges later by one fine step (default `+100ms`).
  Duration nudgeLaterFine() => nudge(bounds.fineStep);

  /// Nudges earlier by one coarse step (default `-500ms`).
  Duration nudgeEarlierCoarse() => nudge(-bounds.coarseStep);

  /// Nudges later by one coarse step (default `+500ms`).
  Duration nudgeLaterCoarse() => nudge(bounds.coarseStep);

  /// Resets offset back to zero (recorded in undo history).
  Duration reset() => setOffset(Duration.zero);

  /// Restores the previous offset from the undo stack.
  Duration undo() {
    if (_undoStack.isEmpty) return _currentOffset;
    _redoStack.add(_currentOffset);
    _currentOffset = _undoStack.removeLast();
    return _currentOffset;
  }

  /// Re-applies the last undone offset.
  Duration redo() {
    if (_redoStack.isEmpty) return _currentOffset;
    _undoStack.add(_currentOffset);
    _currentOffset = _redoStack.removeLast();
    return _currentOffset;
  }

  /// Materializes the shifted [LyricDocument] for live UI preview or saving.
  LyricTimingShiftPreview buildPreview() =>
      applyOffset(baseDocument, _currentOffset);

  /// Applies [currentOffset] to a [LyricImportResult].
  LyricImportResult applyToImportResult(
    LyricImportResult result, {
    bool materializeLineTimestamps = true,
  }) {
    if (_currentOffset == Duration.zero || result.document.isUntimed) {
      return result;
    }
    if (!materializeLineTimestamps) {
      return shiftedImportResult(result, _currentOffset);
    }
    final shifted = applyOffset(result.document, _currentOffset);
    return LyricImportResult(
      document: shifted.document.copyWith(
        metadata: {
          ...shifted.document.metadata,
          'manualOffsetMs': _currentOffset.inMilliseconds,
        },
      ),
      format: result.format,
      sourcePath: result.sourcePath,
      detectedEncoding: result.detectedEncoding,
      title: result.title,
      artist: result.artist,
      album: result.album,
      conflicts: result.conflicts,
    );
  }

  /// Pure function shifting every line and word timestamp in [document] by
  /// [offset], clamping negative timestamps to `Duration.zero` without
  /// inverting `endTime < startTime`.
  static LyricTimingShiftPreview applyOffset(
    LyricDocument document,
    Duration offset,
  ) {
    if (offset == Duration.zero || document.isUntimed) {
      return LyricTimingShiftPreview(
        offset: offset,
        document: document,
        clampedLineCount: 0,
      );
    }

    var clampedCount = 0;
    final shiftedLines = <LyricLine>[];
    for (final line in document.lines) {
      final rawStart = line.startTime + offset;
      final rawEnd = line.endTime + offset;
      final startClamped = rawStart.isNegative;
      if (startClamped) clampedCount++;

      final newStart = startClamped ? Duration.zero : rawStart;
      final newEnd = rawEnd < newStart ? newStart : rawEnd;

      final shiftedWords = line.words.isEmpty
          ? const <LyricWordTiming>[]
          : _shiftWords(line.words, offset, newStart, newEnd);

      shiftedLines.add(
        line.copyWith(
          startTime: newStart,
          endTime: newEnd,
          words: shiftedWords,
        ),
      );
    }

    return LyricTimingShiftPreview(
      offset: offset,
      document: document.copyWith(lines: List.unmodifiable(shiftedLines)),
      clampedLineCount: clampedCount,
    );
  }

  static List<LyricWordTiming> _shiftWords(
    List<LyricWordTiming> words,
    Duration offset,
    Duration lineStart,
    Duration lineEnd,
  ) {
    final result = <LyricWordTiming>[];
    for (final word in words) {
      var start = word.start + offset;
      var end = word.end + offset;
      if (start < lineStart) start = lineStart;
      if (end < start) end = start;
      if (lineEnd > lineStart && end > lineEnd) {
        end = lineEnd;
        if (start > end) start = end;
      }
      result.add(LyricWordTiming(text: word.text, start: start, end: end));
    }
    return List.unmodifiable(result);
  }

  /// Formats an offset as human-readable milliseconds/seconds (e.g. `+300 ms`,
  /// `-1.2 s`, `0 ms`).
  static String formatOffset(Duration offset) {
    final ms = offset.inMilliseconds;
    if (ms == 0) return '0 ms';
    final sign = ms > 0 ? '+' : '-';
    final absMs = ms.abs();
    if (absMs < 1000) return '$sign$absMs ms';
    final seconds = absMs / 1000.0;
    final formatted = seconds == seconds.roundToDouble()
        ? seconds.toStringAsFixed(0)
        : seconds.toStringAsFixed(1);
    return '$sign$formatted s';
  }

  /// Formats a lyric timestamp as `[mm:ss.xx]` for mobile preview rows.
  static String formatTimestamp(Duration time) {
    final safe = time.isNegative ? Duration.zero : time;
    final minutes = safe.inMinutes.toString().padLeft(2, '0');
    final seconds = (safe.inSeconds % 60).toString().padLeft(2, '0');
    final centiseconds = ((safe.inMilliseconds % 1000) ~/ 10)
        .toString()
        .padLeft(2, '0');
    return '[$minutes:$seconds.$centiseconds]';
  }
}
