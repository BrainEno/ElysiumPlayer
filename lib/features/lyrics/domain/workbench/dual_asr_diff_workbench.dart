import 'dart:math' as math;

import '../../../project/domain/models/lyric_document.dart';

/// Difference classification for one paired row in the dual-engine ASR diff
/// workbench (e.g., Whisper vs. Qwen3-ASR).
enum DualAsrDiffStatus {
  /// Texts match (after normalization) and start/end timings agree closely.
  identical,

  /// Minor lexical difference (1–2 tokens or punctuation/homophone diff).
  minorTextDiff,

  /// Substantial lexical divergence between the two engines.
  majorTextDiff,

  /// Texts agree, but start or end timestamps drift beyond threshold.
  timingDrift,

  /// Only present in the primary engine (left column).
  primaryOnly,

  /// Only present in the secondary engine (right column).
  secondaryOnly,
}

/// Token-level diff operation for side-by-side highlighting.
enum WordDiffKind { equal, removed, added }

/// One diffed word or CJK character token.
class WordDiffToken {
  final String text;
  final WordDiffKind kind;

  const WordDiffToken({required this.text, required this.kind});
}

/// User adjudication choice for a single diff row.
enum DualAsrPick { primary, secondary, custom }

/// One row of the side-by-side dual-engine diff workbench.
class DualAsrDiffRow {
  final int rowIndex;
  final LyricLine? primaryLine;
  final LyricLine? secondaryLine;
  final DualAsrDiffStatus status;
  final List<WordDiffToken> tokens;

  /// `secondary.startTime - primary.startTime`, or null when unpaired.
  final Duration? startDelta;

  /// `secondary.endTime - primary.endTime`, or null when unpaired.
  final Duration? endDelta;

  /// Token-level Jaccard/LCS similarity (`0.0–1.0`).
  final double textSimilarity;

  /// Active pick (defaults to [DualAsrPick.primary] when primary exists, else
  /// [DualAsrPick.secondary]).
  final DualAsrPick pick;

  /// Optional custom edited line when [pick] is [DualAsrPick.custom].
  final LyricLine? customLine;

  const DualAsrDiffRow({
    required this.rowIndex,
    required this.primaryLine,
    required this.secondaryLine,
    required this.status,
    required this.tokens,
    required this.startDelta,
    required this.endDelta,
    required this.textSimilarity,
    required this.pick,
    this.customLine,
  });

  bool get isDifferent => status != DualAsrDiffStatus.identical;

  Duration get anchorStart =>
      primaryLine?.startTime ?? secondaryLine?.startTime ?? Duration.zero;

  Duration get anchorEnd =>
      primaryLine?.endTime ?? secondaryLine?.endTime ?? anchorStart;

  LyricLine? get resolvedLine => switch (pick) {
    DualAsrPick.primary => primaryLine ?? secondaryLine,
    DualAsrPick.secondary => secondaryLine ?? primaryLine,
    DualAsrPick.custom => customLine ?? primaryLine ?? secondaryLine,
  };

  DualAsrDiffRow copyWithPick(DualAsrPick nextPick, {LyricLine? custom}) =>
      DualAsrDiffRow(
        rowIndex: rowIndex,
        primaryLine: primaryLine,
        secondaryLine: secondaryLine,
        status: status,
        tokens: tokens,
        startDelta: startDelta,
        endDelta: endDelta,
        textSimilarity: textSimilarity,
        pick: nextPick,
        customLine: custom ?? customLine,
      );
}

/// Complete comparison report between two ASR [LyricDocument]s.
class DualAsrDiffReport {
  final String primaryLabel;
  final String secondaryLabel;
  final List<DualAsrDiffRow> rows;
  final int identicalCount;
  final int minorDiffCount;
  final int majorDiffCount;
  final int timingDriftCount;
  final int primaryOnlyCount;
  final int secondaryOnlyCount;
  final Duration? medianAbsStartDrift;

  const DualAsrDiffReport({
    required this.primaryLabel,
    required this.secondaryLabel,
    required this.rows,
    required this.identicalCount,
    required this.minorDiffCount,
    required this.majorDiffCount,
    required this.timingDriftCount,
    required this.primaryOnlyCount,
    required this.secondaryOnlyCount,
    required this.medianAbsStartDrift,
  });

  int get totalRows => rows.length;
  int get diffRowsCount => totalRows - identicalCount;

  /// Share of rows that are identical across both engines (`0.0–1.0`).
  double get agreementRate => totalRows == 0 ? 1.0 : identicalCount / totalRows;

  /// Returns a new [DualAsrDiffReport] with row [rowIndex] updated to [pick].
  DualAsrDiffReport withPick(
    int rowIndex,
    DualAsrPick pick, {
    LyricLine? customLine,
  }) {
    if (rowIndex < 0 || rowIndex >= rows.length) return this;
    final updated = [
      for (var i = 0; i < rows.length; i++)
        if (i == rowIndex)
          rows[i].copyWithPick(pick, custom: customLine)
        else
          rows[i],
    ];
    return DualAsrDiffReport(
      primaryLabel: primaryLabel,
      secondaryLabel: secondaryLabel,
      rows: List.unmodifiable(updated),
      identicalCount: identicalCount,
      minorDiffCount: minorDiffCount,
      majorDiffCount: majorDiffCount,
      timingDriftCount: timingDriftCount,
      primaryOnlyCount: primaryOnlyCount,
      secondaryOnlyCount: secondaryOnlyCount,
      medianAbsStartDrift: medianAbsStartDrift,
    );
  }

  /// Materializes the adjudicated [LyricDocument] sorted chronologically with
  /// strict non-overlapping line boundaries.
  LyricDocument applyAdjudications({required String language}) {
    final chosen = <LyricLine>[];
    for (final row in rows) {
      final line = row.resolvedLine;
      if (line == null || line.text.trim().isEmpty) continue;
      chosen.add(line);
    }
    chosen.sort((a, b) => a.startTime.compareTo(b.startTime));

    final sanitized = <LyricLine>[];
    for (final line in chosen) {
      if (sanitized.isNotEmpty) {
        final prev = sanitized.last;
        if (prev.endTime > line.startTime) {
          final clampedPrevEnd = line.startTime < prev.startTime
              ? prev.startTime
              : line.startTime;
          sanitized[sanitized.length - 1] = prev.copyWith(
            endTime: clampedPrevEnd,
          );
        }
      }
      final safeEnd = line.endTime < line.startTime
          ? line.startTime
          : line.endTime;
      sanitized.add(line.copyWith(endTime: safeEnd));
    }

    return LyricDocument(
      language: language,
      lines: List.unmodifiable(sanitized),
      metadata: {
        'adjudicatedFrom': '$primaryLabel vs $secondaryLabel',
        'agreementRate': double.parse(agreementRate.toStringAsFixed(4)),
      },
    );
  }
}

/// Pure-Dart alignment and token-level diff engine for comparing two ASR
/// transcripts side-by-side (e.g. Whisper Large-v3 vs Qwen3-ASR).
class DualAsrDiffWorkbench {
  /// Maximum midpoint time distance for pairing two lines from the two engines.
  final Duration maxPairingWindow;

  /// Timing drift threshold above which identical texts are flagged as
  /// [DualAsrDiffStatus.timingDrift].
  final Duration timingDriftThreshold;

  const DualAsrDiffWorkbench({
    this.maxPairingWindow = const Duration(milliseconds: 2200),
    this.timingDriftThreshold = const Duration(milliseconds: 350),
  });

  DualAsrDiffReport compare({
    required LyricDocument primary,
    required LyricDocument secondary,
    String primaryLabel = 'Whisper',
    String secondaryLabel = 'Qwen3-ASR',
  }) {
    final pLines = primary.lines;
    final sLines = secondary.lines;
    final usedSecondary = <int>{};
    final pairs = <(LyricLine?, LyricLine?)>[];

    for (var i = 0; i < pLines.length; i++) {
      final p = pLines[i];
      int? bestJ;
      var bestScore = -1.0;

      for (var j = 0; j < sLines.length; j++) {
        if (usedSecondary.contains(j)) continue;
        final s = sLines[j];
        final dist = _timeDistance(p, s);
        if (dist > maxPairingWindow) continue;
        final overlap = _overlapRatio(p, s);
        final sim = tokenSimilarity(tokenize(p.text), tokenize(s.text));
        final proximity =
            1.0 - (dist.inMilliseconds / maxPairingWindow.inMilliseconds);
        final combined = overlap * 0.45 + sim * 0.40 + proximity * 0.15;
        if (combined > bestScore &&
            (overlap > 0.05 ||
                sim >= 0.35 ||
                dist <= const Duration(milliseconds: 800))) {
          bestScore = combined;
          bestJ = j;
        }
      }

      if (bestJ != null) {
        usedSecondary.add(bestJ);
        pairs.add((p, sLines[bestJ]));
      } else {
        pairs.add((p, null));
      }
    }

    for (var j = 0; j < sLines.length; j++) {
      if (!usedSecondary.contains(j)) {
        pairs.add((null, sLines[j]));
      }
    }

    pairs.sort((a, b) {
      final aStart = a.$1?.startTime ?? a.$2?.startTime ?? Duration.zero;
      final bStart = b.$1?.startTime ?? b.$2?.startTime ?? Duration.zero;
      return aStart.compareTo(bStart);
    });

    final rows = <DualAsrDiffRow>[];
    var identicalCount = 0;
    var minorDiffCount = 0;
    var majorDiffCount = 0;
    var timingDriftCount = 0;
    var primaryOnlyCount = 0;
    var secondaryOnlyCount = 0;
    final absDriftsMs = <int>[];

    for (var idx = 0; idx < pairs.length; idx++) {
      final p = pairs[idx].$1;
      final s = pairs[idx].$2;

      if (p != null && s == null) {
        primaryOnlyCount++;
        rows.add(
          DualAsrDiffRow(
            rowIndex: idx,
            primaryLine: p,
            secondaryLine: null,
            status: DualAsrDiffStatus.primaryOnly,
            tokens: [
              for (final t in tokenize(p.text))
                WordDiffToken(text: t, kind: WordDiffKind.removed),
            ],
            startDelta: null,
            endDelta: null,
            textSimilarity: 0.0,
            pick: DualAsrPick.primary,
          ),
        );
        continue;
      }

      if (p == null && s != null) {
        secondaryOnlyCount++;
        rows.add(
          DualAsrDiffRow(
            rowIndex: idx,
            primaryLine: null,
            secondaryLine: s,
            status: DualAsrDiffStatus.secondaryOnly,
            tokens: [
              for (final t in tokenize(s.text))
                WordDiffToken(text: t, kind: WordDiffKind.added),
            ],
            startDelta: null,
            endDelta: null,
            textSimilarity: 0.0,
            pick: DualAsrPick.secondary,
          ),
        );
        continue;
      }

      final pTokens = tokenize(p!.text);
      final sTokens = tokenize(s!.text);
      final diffTokens = diffTokenLists(pTokens, sTokens);
      final sim = tokenSimilarity(pTokens, sTokens);
      final startDelta = s.startTime - p.startTime;
      final endDelta = s.endTime - p.endTime;
      absDriftsMs.add(startDelta.inMilliseconds.abs());

      final hasTextDiff = diffTokens.any((t) => t.kind != WordDiffKind.equal);
      final hasTimingDrift =
          startDelta.abs() > timingDriftThreshold ||
          endDelta.abs() > timingDriftThreshold;

      final DualAsrDiffStatus status;
      if (!hasTextDiff && !hasTimingDrift) {
        status = DualAsrDiffStatus.identical;
        identicalCount++;
      } else if (!hasTextDiff && hasTimingDrift) {
        status = DualAsrDiffStatus.timingDrift;
        timingDriftCount++;
      } else if (sim >= 0.65) {
        status = DualAsrDiffStatus.minorTextDiff;
        minorDiffCount++;
      } else {
        status = DualAsrDiffStatus.majorTextDiff;
        majorDiffCount++;
      }

      rows.add(
        DualAsrDiffRow(
          rowIndex: idx,
          primaryLine: p,
          secondaryLine: s,
          status: status,
          tokens: List.unmodifiable(diffTokens),
          startDelta: startDelta,
          endDelta: endDelta,
          textSimilarity: sim,
          pick: DualAsrPick.primary,
        ),
      );
    }

    Duration? medianDrift;
    if (absDriftsMs.isNotEmpty) {
      absDriftsMs.sort();
      medianDrift = Duration(
        milliseconds: absDriftsMs[absDriftsMs.length ~/ 2],
      );
    }

    return DualAsrDiffReport(
      primaryLabel: primaryLabel,
      secondaryLabel: secondaryLabel,
      rows: List.unmodifiable(rows),
      identicalCount: identicalCount,
      minorDiffCount: minorDiffCount,
      majorDiffCount: majorDiffCount,
      timingDriftCount: timingDriftCount,
      primaryOnlyCount: primaryOnlyCount,
      secondaryOnlyCount: secondaryOnlyCount,
      medianAbsStartDrift: medianDrift,
    );
  }

  /// Splits text into lowercase Latin word tokens and individual CJK runes.
  static List<String> tokenize(String text) {
    final tokens = <String>[];
    final buf = StringBuffer();
    void flush() {
      if (buf.isNotEmpty) {
        tokens.add(buf.toString().toLowerCase());
        buf.clear();
      }
    }

    for (final rune in text.runes) {
      if (_isCjk(rune)) {
        flush();
        tokens.add(String.fromCharCode(rune));
      } else if (_isLatinWordChar(rune)) {
        buf.writeCharCode(rune);
      } else {
        flush();
      }
    }
    flush();
    return tokens;
  }

  /// Computes an LCS-based token diff between [left] and [right].
  static List<WordDiffToken> diffTokenLists(
    List<String> left,
    List<String> right,
  ) {
    final m = left.length;
    final n = right.length;
    final dp = List.generate(m + 1, (_) => List<int>.filled(n + 1, 0));
    for (var i = m - 1; i >= 0; i--) {
      for (var j = n - 1; j >= 0; j--) {
        if (left[i] == right[j]) {
          dp[i][j] = dp[i + 1][j + 1] + 1;
        } else {
          dp[i][j] = math.max(dp[i + 1][j], dp[i][j + 1]);
        }
      }
    }

    final result = <WordDiffToken>[];
    var i = 0;
    var j = 0;
    while (i < m && j < n) {
      if (left[i] == right[j]) {
        result.add(WordDiffToken(text: left[i], kind: WordDiffKind.equal));
        i++;
        j++;
      } else if (dp[i + 1][j] >= dp[i][j + 1]) {
        result.add(WordDiffToken(text: left[i], kind: WordDiffKind.removed));
        i++;
      } else {
        result.add(WordDiffToken(text: right[j], kind: WordDiffKind.added));
        j++;
      }
    }
    while (i < m) {
      result.add(WordDiffToken(text: left[i++], kind: WordDiffKind.removed));
    }
    while (j < n) {
      result.add(WordDiffToken(text: right[j++], kind: WordDiffKind.added));
    }
    return result;
  }

  /// LCS-based normalized similarity in `[0.0, 1.0]`.
  static double tokenSimilarity(List<String> left, List<String> right) {
    if (left.isEmpty && right.isEmpty) return 1.0;
    if (left.isEmpty || right.isEmpty) return 0.0;
    final diff = diffTokenLists(left, right);
    final equalCount = diff.where((t) => t.kind == WordDiffKind.equal).length;
    return (2.0 * equalCount) / (left.length + right.length);
  }

  static Duration _timeDistance(LyricLine a, LyricLine b) {
    final aMid = (a.startTime.inMilliseconds + a.endTime.inMilliseconds) ~/ 2;
    final bMid = (b.startTime.inMilliseconds + b.endTime.inMilliseconds) ~/ 2;
    return Duration(milliseconds: (aMid - bMid).abs());
  }

  static double _overlapRatio(LyricLine a, LyricLine b) {
    final start = math.max(
      a.startTime.inMilliseconds,
      b.startTime.inMilliseconds,
    );
    final end = math.min(a.endTime.inMilliseconds, b.endTime.inMilliseconds);
    if (end <= start) return 0.0;
    final unionStart = math.min(
      a.startTime.inMilliseconds,
      b.startTime.inMilliseconds,
    );
    final unionEnd = math.max(
      a.endTime.inMilliseconds,
      b.endTime.inMilliseconds,
    );
    final union = unionEnd - unionStart;
    return union <= 0 ? 0.0 : (end - start) / union;
  }

  static bool _isCjk(int rune) =>
      (rune >= 0x4E00 && rune <= 0x9FFF) ||
      (rune >= 0x3400 && rune <= 0x4DBF) ||
      (rune >= 0x3040 && rune <= 0x30FF) ||
      (rune >= 0xAC00 && rune <= 0xD7AF);

  static bool _isLatinWordChar(int rune) =>
      (rune >= 0x30 && rune <= 0x39) ||
      (rune >= 0x41 && rune <= 0x5A) ||
      (rune >= 0x61 && rune <= 0x7A) ||
      rune == 0x27;
}
