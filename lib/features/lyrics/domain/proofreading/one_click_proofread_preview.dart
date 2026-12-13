import '../../../project/domain/models/lyric_document.dart';

/// How one draft row changed in a one-click pass.
enum OneClickProofreadChangeKind {
  /// The row's text was corrected in place; its timing stays the recording's.
  corrected,

  /// A row the recogniser missed was inserted into a safe gap.
  inserted,

  /// A row was deleted as recogniser output that is not lyrics.
  removed,
}

/// One text-level difference between the draft and the proofread document,
/// for the apply preview that shows the changes before they are saved.
class OneClickProofreadChange {
  const OneClickProofreadChange({
    required this.kind,
    this.before,
    this.after,
    this.beforeNumber,
    this.afterNumber,
  });

  final OneClickProofreadChangeKind kind;

  /// The draft row; null for [OneClickProofreadChangeKind.inserted].
  final LyricLine? before;

  /// The proofread row; null for [OneClickProofreadChangeKind.removed].
  final LyricLine? after;

  /// 1-based position in the draft; null for inserted rows.
  final int? beforeNumber;

  /// 1-based position in the proofread document; null for removed rows.
  final int? afterNumber;
}

/// The text-level differences of one pass, keyed by line id.
///
/// Line ids survive the pass (insertions receive fresh ones), so rows that
/// only changed timing or confidence do not show up here; the summary counts
/// those. `OneClickProofreadChangeSet.diff` needs the same id assignment the
/// pass used, so `OneClickProofreadUseCase.build` computes it while both
/// documents still share ids.
class OneClickProofreadChangeSet {
  const OneClickProofreadChangeSet(this.rows);

  final List<OneClickProofreadChange> rows;

  bool get isEmpty => rows.isEmpty;

  bool get isNotEmpty => rows.isNotEmpty;

  /// Diffs [before] against [after] by line id: corrections and insertions in
  /// the order of [after], deletions from [before] at the end.
  factory OneClickProofreadChangeSet.diff({
    required LyricDocument before,
    required LyricDocument after,
  }) {
    final beforeById = <String, (LyricLine, int)>{};
    for (var index = 0; index < before.lines.length; index++) {
      final line = before.lines[index];
      final id = line.id;
      if (id != null) beforeById[id] = (line, index + 1);
    }
    final rows = <OneClickProofreadChange>[];
    final seen = <String>{};
    for (var index = 0; index < after.lines.length; index++) {
      final line = after.lines[index];
      final id = line.id;
      final match = id == null ? null : beforeById[id];
      if (id != null) seen.add(id);
      if (match == null) {
        rows.add(
          OneClickProofreadChange(
            kind: OneClickProofreadChangeKind.inserted,
            after: line,
            afterNumber: index + 1,
          ),
        );
      } else if (match.$1.text != line.text) {
        rows.add(
          OneClickProofreadChange(
            kind: OneClickProofreadChangeKind.corrected,
            before: match.$1,
            after: line,
            beforeNumber: match.$2,
            afterNumber: index + 1,
          ),
        );
      }
    }
    for (var index = 0; index < before.lines.length; index++) {
      final line = before.lines[index];
      final id = line.id;
      if (id != null && seen.contains(id)) continue;
      rows.add(
        OneClickProofreadChange(
          kind: OneClickProofreadChangeKind.removed,
          before: line,
          beforeNumber: index + 1,
        ),
      );
    }
    return OneClickProofreadChangeSet(rows);
  }
}
