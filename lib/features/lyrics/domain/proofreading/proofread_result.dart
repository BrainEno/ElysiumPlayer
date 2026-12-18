import '../../../project/domain/models/lyric_document.dart';
import 'lyric_line_break_analyzer.dart';
import 'lyric_line_merge_analyzer.dart';

enum ProofreadVerdict { locked, green, amber }

enum ProofreadReason {
  asrAgreement,
  asrDisagreement,
  asrComparisonUnavailable,
  lowConfidence,
  referenceCorrection,
  ambiguousAlignment,
  structuralMismatch,
  repeatedSegment,
  suspectedHallucination,
  missingReferenceLine,
  interpolatedTiming,
  estimatedTiming,
  timingAdjusted,
  timingConflict,
  protectedLine,
  importWarning,
  noTimingEvidence,
  lineBreakSplit,
  fragmentMerge,
}

enum ProofreadRisk { low, medium, high }

enum ProofreadTimeSource {
  primaryAsr,
  secondaryAsr,
  forcedAligner,
  reference,
  interpolated,
  manual,
}

/// A validated token/span returned by an explicit forced-alignment backend.
/// This is evidence for review only; it never changes a LyricLine by itself.
class ProofreadAlignmentSpan {
  final String text;
  final Duration start;
  final Duration end;

  ProofreadAlignmentSpan({
    required this.text,
    required this.start,
    required this.end,
  }) {
    if (text.trim().isEmpty) {
      throw ArgumentError.value(text, 'text', 'Must not be empty.');
    }
    if (start.isNegative) {
      throw ArgumentError.value(start, 'start', 'Must be non-negative.');
    }
    if (end <= start) {
      throw ArgumentError.value(end, 'end', 'Must be greater than start.');
    }
  }
}

/// A validated half-open interval in the audio timeline: [start, end).
class ProofreadTimeInterval {
  final Duration start;
  final Duration end;

  ProofreadTimeInterval({required this.start, required this.end}) {
    if (start.isNegative) {
      throw ArgumentError.value(start, 'start', 'Must be non-negative.');
    }
    if (end <= start) {
      throw ArgumentError.value(end, 'end', 'Must be greater than start.');
    }
  }

  Duration get duration => end - start;
}

/// Word/token-level timing evidence.
///
/// Confidence is normalized to 0..100 when the source provides a value;
/// null means the backend did not expose a calibrated confidence score.
class TimedLyricToken {
  final String text;
  final ProofreadTimeInterval interval;
  final int? confidence;
  final ProofreadTimeSource source;

  TimedLyricToken({
    required this.text,
    required this.interval,
    required this.confidence,
    required this.source,
  }) {
    if (text.trim().isEmpty) {
      throw ArgumentError.value(text, 'text', 'Must not be empty.');
    }
    final confidenceValue = confidence;
    if (confidenceValue != null &&
        (confidenceValue < 0 || confidenceValue > 100)) {
      throw ArgumentError.value(
        confidenceValue,
        'confidence',
        'Must be in 0..100.',
      );
    }
  }
}

class ProofreadLineResult {
  final String? lineId;
  final LyricLine line;
  final ProofreadVerdict verdict;
  final Set<ProofreadReason> reasons;
  final ProofreadRisk risk;
  final List<TimedLyricToken> tokens;

  /// 重新分行提案（T5）：行内停顿拆行的后半行随行携带；不为空时
  /// [line] 为前半行，本行强制琥珀复核。提案绝不自动应用。
  final LyricLineSplitProposal? splitProposal;

  /// 碎片合并提案（T6）：后行碎片并入本行；不为空时本行强制琥珀复核，
  /// 被并行（[LyricLineMergeProposal.absorbedIndex]）的复核项由装配层
  /// 抑制，与本项同生共死。提案绝不自动应用。
  final LyricLineMergeProposal? mergeProposal;

  ProofreadLineResult({
    required this.lineId,
    required this.line,
    required this.verdict,
    required Set<ProofreadReason> reasons,
    required this.risk,
    List<TimedLyricToken> tokens = const [],
    this.splitProposal,
    this.mergeProposal,
  }) : reasons = Set.unmodifiable(reasons),
       tokens = List.unmodifiable(tokens);
}

class ProofreadDroppedLine {
  final int sourceIndex;
  final LyricLine line;
  final Set<ProofreadReason> reasons;

  ProofreadDroppedLine({
    required this.sourceIndex,
    required this.line,
    required Set<ProofreadReason> reasons,
  }) : reasons = Set.unmodifiable(reasons) {
    if (sourceIndex < 0) {
      throw ArgumentError.value(
        sourceIndex,
        'sourceIndex',
        'Must be non-negative.',
      );
    }
  }
}

class ProofreadAdlib {
  final String text;
  final ProofreadTimeInterval interval;
  final int confidence;
  final ProofreadTimeSource source;

  ProofreadAdlib({
    required this.text,
    required this.interval,
    required this.confidence,
    required this.source,
  }) {
    if (text.trim().isEmpty) {
      throw ArgumentError.value(text, 'text', 'Must not be empty.');
    }
    if (confidence < 0 || confidence > 100) {
      throw ArgumentError.value(confidence, 'confidence', 'Must be in 0..100.');
    }
  }
}

/// Summary of how much ForcedAligner span evidence mapped to lyric lines.
///
/// Line indices are zero-based in this domain object. UI-facing consumers can
/// use [unmatchedLineNumbers] to show conventional one-based line numbers.
class ProofreadAlignmentDiagnostics {
  final int totalLineCount;
  final int matchedLineCount;
  final int skippedSpanCount;
  final List<int> unmatchedLineIndices;

  ProofreadAlignmentDiagnostics({
    required this.totalLineCount,
    required this.matchedLineCount,
    required this.skippedSpanCount,
    required List<int> unmatchedLineIndices,
  }) : unmatchedLineIndices = List.unmodifiable(unmatchedLineIndices) {
    if (totalLineCount < 0 ||
        matchedLineCount < 0 ||
        matchedLineCount > totalLineCount ||
        skippedSpanCount < 0) {
      throw ArgumentError('Invalid ForcedAligner diagnostic counts.');
    }
    final indices = unmatchedLineIndices.toSet();
    if (indices.length != unmatchedLineIndices.length ||
        unmatchedLineIndices.any(
          (index) => index < 0 || index >= totalLineCount,
        ) ||
        unmatchedLineIndices.length != totalLineCount - matchedLineCount) {
      throw ArgumentError(
        'Unmatched line indices must uniquely describe every unmatched row.',
      );
    }
  }

  double get lineCoverage =>
      totalLineCount == 0 ? 1 : matchedLineCount / totalLineCount;

  List<int> get unmatchedLineNumbers =>
      unmatchedLineIndices.map((index) => index + 1).toList(growable: false);

  bool get hasUnmatchedLines => unmatchedLineIndices.isNotEmpty;
  bool get hasSkippedSpans => skippedSpanCount > 0;
  bool get isComplete => !hasUnmatchedLines && !hasSkippedSpans;
}

/// Shared, immutable output contract for both proofreading strategies.
///
/// Constructing a result never persists or applies changes to the source
/// document.
class ProofreadResult {
  final LyricDocument proposedDocument;
  final List<ProofreadLineResult> lines;
  final List<ProofreadDroppedLine> droppedLines;
  final List<ProofreadAdlib> adlibs;
  final List<String> notes;
  final double referenceCoverage;
  final bool autoFellBackToAsr;
  final ProofreadAlignmentDiagnostics? alignmentDiagnostics;

  ProofreadResult({
    required this.proposedDocument,
    required List<ProofreadLineResult> lines,
    List<ProofreadDroppedLine> droppedLines = const [],
    List<ProofreadAdlib> adlibs = const [],
    List<String> notes = const [],
    required this.referenceCoverage,
    this.autoFellBackToAsr = false,
    this.alignmentDiagnostics,
  }) : lines = List.unmodifiable(lines),
       droppedLines = List.unmodifiable(droppedLines),
       adlibs = List.unmodifiable(adlibs),
       notes = List.unmodifiable(notes) {
    if (!referenceCoverage.isFinite ||
        referenceCoverage < 0 ||
        referenceCoverage > 1) {
      throw ArgumentError.value(
        referenceCoverage,
        'referenceCoverage',
        'Must be in 0..1.',
      );
    }
    if (lines.length != proposedDocument.lines.length) {
      throw ArgumentError(
        'Each proposed document line must have exactly one verdict.',
      );
    }
    for (var index = 0; index < lines.length; index++) {
      if (!_sameLine(lines[index].line, proposedDocument.lines[index])) {
        throw ArgumentError(
          'Line verdict at index $index must describe the corresponding '
          'proposed document line.',
        );
      }
    }
    final ids = lines.map((row) => row.lineId).whereType<String>().toList();
    if (ids.toSet().length != ids.length) {
      throw ArgumentError('Non-null line IDs must be unique.');
    }
  }

  static bool _sameLine(LyricLine left, LyricLine right) {
    return left.id == right.id &&
        left.text == right.text &&
        left.startTime == right.startTime &&
        left.endTime == right.endTime &&
        left.isChorus == right.isChorus &&
        left.confidence == right.confidence;
  }

  List<ProofreadLineResult> get greenLines {
    return lines
        .where((row) => row.verdict == ProofreadVerdict.green)
        .toList(growable: false);
  }

  List<ProofreadLineResult> get amberLines {
    return lines
        .where((row) => row.verdict == ProofreadVerdict.amber)
        .toList(growable: false);
  }

  List<ProofreadLineResult> get lockedLines {
    return lines
        .where((row) => row.verdict == ProofreadVerdict.locked)
        .toList(growable: false);
  }
}
