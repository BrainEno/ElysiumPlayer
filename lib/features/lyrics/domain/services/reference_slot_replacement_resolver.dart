import 'dart:math' as math;
import 'dart:typed_data';

import '../../../project/domain/models/lyric_document.dart';
import '../models/timing_provenance.dart';
import 'lyric_alignment_service.dart';
import 'lyric_line_structure_service.dart';
import 'reference_timeline_completion_service.dart';

/// How unmatched ASR line(s) in an anchor gap are replaced by missing
/// reference line(s) in place instead of inserting duplicate rows.
enum ReferenceSlotActionKind {
  /// One wrong ASR line is replaced by one reference line, keeping the local
  /// ASR timestamps.
  replace,

  /// One merged ASR line is split into 2–3 reference lines across its exact
  /// `[startTime, endTime]` interval.
  splitReplace,

  /// 2–3 fragmented ASR lines are merged into one reference line spanning
  /// `[first.startTime, last.endTime]`.
  mergeReplace,
}

/// One time-anchored / slot-based replacement plan.
class ReferenceSlotAction {
  final ReferenceSlotActionKind kind;

  /// Pre-application unmatched, non-protected ASR line indices (ascending).
  final List<int> asrLineIndices;

  /// Original reference line indices consumed by this action (ascending).
  final List<int> referenceIndices;

  /// Replacement line texts (1 for [replace]/[mergeReplace], N for [splitReplace]).
  final List<String> replacementTexts;

  /// Normalized text similarity (0..1) supporting this pairing.
  final double similarity;

  /// Confidence score combining similarity and temporal alignment (0..1).
  final double confidence;

  /// True when safe to apply automatically during 一键校对.
  final bool safeForAutoApply;

  /// Short diagnostic reason (written into logs/MCP payloads).
  final String reason;

  const ReferenceSlotAction({
    required this.kind,
    required this.asrLineIndices,
    required this.referenceIndices,
    required this.replacementTexts,
    required this.similarity,
    required this.confidence,
    required this.safeForAutoApply,
    required this.reason,
  });
}

/// Output of [ReferenceSlotReplacementResolver.resolve].
class ReferenceSlotResolution {
  final List<ReferenceSlotAction> actions;

  /// Reference indices consumed by any action (must NOT become insertions).
  final Set<int> consumedReferenceIndices;

  /// ASR indices consumed by any action.
  final Set<int> consumedAsrIndices;

  /// Remaining missing reference indices whose planned insertion would overlap
  /// an existing draft line (must NOT be auto-inserted; flagged risky).
  final Set<int> conflictingMissingReferenceIndices;

  const ReferenceSlotResolution({
    required this.actions,
    required this.consumedReferenceIndices,
    required this.consumedAsrIndices,
    required this.conflictingMissingReferenceIndices,
  });

  static const empty = ReferenceSlotResolution(
    actions: [],
    consumedReferenceIndices: {},
    consumedAsrIndices: {},
    conflictingMissingReferenceIndices: {},
  );

  List<ReferenceSlotAction> get safeActions => [
    for (final action in actions)
      if (action.safeForAutoApply) action,
  ];

  List<ReferenceSlotAction> get reviewActions => [
    for (final action in actions)
      if (!action.safeForAutoApply) action,
  ];
}

/// Resolves missing reference lines against unmatched ASR lines inside the
/// same anchor gap, preferring in-place replacement (1:1, 1:N split, N:1 merge)
/// over inserting duplicate rows that collide on the timeline.
class ReferenceSlotReplacementResolver {
  const ReferenceSlotReplacementResolver();

  static const int _maxGroupSize = 3;
  static const int _maxLongSplitGroupSize = 6;
  static const int _longSplitMinRunes = 45;
  static const int _longSplitMinDurationMs = 8000;
  static const int _maxSlotCount = 4;
  static const double _groupMatchFloor = 0.72;
  static const double _groupAutoFloor = 0.80;
  static const double _longSplitAutoFloor = 0.74;
  static const int _semiGlobalMinAsrRunes = 12;
  static const double _semiGlobalMinCoverage = 0.55;
  static const double _semiGlobalMatchFloor = 0.70;
  static const double _semiGlobalAutoFloor = 0.72;
  static const double _semiGlobalMemberMinRate = 0.45;
  static const double _semiGlobalMemberMinRefCoverage = 0.35;
  static const double _semiGlobalMargin = 0.05;
  static const double _unequalGapSimFloor = 0.55;
  static const double _unequalGapAutoFloor = 0.65;
  static const double _unequalGapMargin = 0.08;
  static const double _timedReplaceSimFloor = 0.45;
  static const double _slotReplaceSimFloor = 0.25;
  static const double _slotAutoSimFloor = 0.50;
  static const int _timeCloseMs = 2500;
  static const int _minOverlapMs = 100;
  static const int _insertionConflictOverlapMs = 50;
  static const Duration _defaultRefSpan = Duration(seconds: 4);
  static const Duration _minSplitDuration = Duration(milliseconds: 100);

  ReferenceSlotResolution resolve({
    required LyricDocument draft,
    required LyricAlignmentResult alignment,
    required ReferenceLineCompletionPlan completionPlan,
    Set<int> protectedLineIndices = const {},
  }) {
    if (!alignment.hasMissingReferences) return ReferenceSlotResolution.empty;

    final unmatchedSet = alignment.unmatchedAsrIndices.toSet();
    final actions = <ReferenceSlotAction>[];
    final consumedRefs = <int>{};
    final consumedAsr = <int>{};

    // Walk matched anchors in order, processing each gap between them.
    int? prevAsrIndex;
    final entries = alignment.entries;
    var entryIdx = 0;
    while (entryIdx < entries.length) {
      final entry = entries[entryIdx];
      if (entry.asrLineIndex != null) {
        prevAsrIndex = entry.asrLineIndex;
        entryIdx++;
        continue;
      }

      final gapStart = entryIdx;
      while (entryIdx < entries.length &&
          entries[entryIdx].asrLineIndex == null) {
        entryIdx++;
      }
      final nextAsrIndex = entryIdx < entries.length
          ? entries[entryIdx].asrLineIndex
          : null;
      final missingRefs = entries.sublist(gapStart, entryIdx);

      final unmatchedAsr = <int>[];
      final scanStart = prevAsrIndex == null ? 0 : prevAsrIndex + 1;
      final scanEnd = nextAsrIndex ?? draft.lines.length;
      for (var i = scanStart; i < scanEnd; i++) {
        if (!unmatchedSet.contains(i)) continue;
        if (protectedLineIndices.contains(i)) continue;
        if (LyricAlignmentService.normalizeLine(draft.lines[i].text).isEmpty) {
          continue;
        }
        unmatchedAsr.add(i);
      }

      if (unmatchedAsr.isNotEmpty) {
        _resolveGap(
          draft: draft,
          missingRefs: missingRefs,
          unmatchedAsr: unmatchedAsr,
          actions: actions,
          consumedRefs: consumedRefs,
          consumedAsr: consumedAsr,
        );
      }

      prevAsrIndex = nextAsrIndex ?? prevAsrIndex;
    }

    // Flag remaining missing insertions that overlap an existing draft line.
    final conflicting = <int>{};
    for (final insertion in completionPlan.insertions) {
      if (consumedRefs.contains(insertion.referenceIndex)) continue;
      if (_overlapsAnyLine(
        draft.lines,
        insertion.startTime,
        insertion.endTime,
        skipIndices: consumedAsr,
      )) {
        conflicting.add(insertion.referenceIndex);
      }
    }

    return ReferenceSlotResolution(
      actions: List.unmodifiable(actions),
      consumedReferenceIndices: Set.unmodifiable(consumedRefs),
      consumedAsrIndices: Set.unmodifiable(consumedAsr),
      conflictingMissingReferenceIndices: Set.unmodifiable(conflicting),
    );
  }

  void _resolveGap({
    required LyricDocument draft,
    required List<LyricAlignmentEntry> missingRefs,
    required List<int> unmatchedAsr,
    required List<ReferenceSlotAction> actions,
    required Set<int> consumedRefs,
    required Set<int> consumedAsr,
  }) {
    final freeRefs = List<LyricAlignmentEntry>.of(missingRefs);
    final freeAsr = List<int>.of(unmatchedAsr);

    // 1. 1-to-N splitReplace: one merged ASR row matches 2..N contiguous refs.
    for (var ai = 0; ai < freeAsr.length; ai++) {
      final asrIndex = freeAsr[ai];
      if (consumedAsr.contains(asrIndex)) continue;
      final asrLine = draft.lines[asrIndex];
      final asrText = asrLine.text;
      final asrRunes = LyricAlignmentService.normalizeLine(
        asrText,
      ).runes.length;
      final asrDurationMs =
          (asrLine.endTime - asrLine.startTime).inMilliseconds;
      final maxSplitLen =
          asrRunes >= _longSplitMinRunes ||
              asrDurationMs >= _longSplitMinDurationMs
          ? _maxLongSplitGroupSize
          : _maxGroupSize;
      double bestSim = 0;
      double secondSim = 0;
      String? bestNormalized;
      bool bestUsedSemiGlobal = false;
      bool bestSafe = false;
      String bestReason = 'merged-asr-split-replace';
      List<LyricAlignmentEntry>? bestGroup;
      for (var start = 0; start < freeRefs.length; start++) {
        if (consumedRefs.contains(freeRefs[start].referenceIndex)) continue;
        final texts = <String>[];
        final group = <LyricAlignmentEntry>[];
        for (var len = 1; len <= maxSplitLen; len++) {
          final ri = start + len - 1;
          if (ri >= freeRefs.length) break;
          final ref = freeRefs[ri];
          if (consumedRefs.contains(ref.referenceIndex)) break;
          texts.add(ref.referenceText);
          group.add(ref);
          if (len < 2) continue;
          final joinedText = texts.join(' ');
          final fullSim = LyricAlignmentService.lineSimilarity(
            joinedText,
            asrText,
          );
          double effectiveSim = fullSim;
          bool usedSemiGlobal = false;
          bool candidateSafe =
              fullSim >= _groupAutoFloor ||
              (len >= 4 && fullSim >= _longSplitAutoFloor);
          String candidateReason = 'merged-asr-split-replace';
          if (fullSim < _groupMatchFloor) {
            final sub = _semiGlobalSplitMatch(texts, asrText);
            if (sub == null) continue;
            effectiveSim = math.max(fullSim, sub.subSim);
            usedSemiGlobal = true;
            candidateSafe =
                fullSim >= _groupAutoFloor ||
                (sub.subSim >= _semiGlobalAutoFloor &&
                    sub.minMemberSim >= _semiGlobalMemberMinRate);
            candidateReason = 'truncated-merged-asr-split-replace';
          }
          final candidateNormalized = LyricAlignmentService.normalizeLine(
            joinedText,
          );
          if (effectiveSim > bestSim) {
            if (bestNormalized != null &&
                bestNormalized != candidateNormalized) {
              secondSim = math.max(secondSim, bestSim);
            }
            bestSim = effectiveSim;
            bestNormalized = candidateNormalized;
            bestUsedSemiGlobal = usedSemiGlobal;
            bestSafe = candidateSafe;
            bestReason = candidateReason;
            bestGroup = List.of(group);
          } else if (candidateNormalized != bestNormalized &&
              effectiveSim > secondSim) {
            secondSim = effectiveSim;
          }
        }
      }
      final requiredMargin = bestUsedSemiGlobal ? _semiGlobalMargin : 0.03;
      if (bestGroup != null && bestSim - secondSim >= requiredMargin) {
        final refIds = [for (final ref in bestGroup) ref.referenceIndex];
        consumedAsr.add(asrIndex);
        consumedRefs.addAll(refIds);
        actions.add(
          ReferenceSlotAction(
            kind: ReferenceSlotActionKind.splitReplace,
            asrLineIndices: [asrIndex],
            referenceIndices: refIds,
            replacementTexts: [for (final ref in bestGroup) ref.referenceText],
            similarity: bestSim,
            confidence: bestSim,
            safeForAutoApply: bestSafe,
            reason: bestReason,
          ),
        );
      }
    }

    // 2. N-to-1 mergeReplace: one ref matches 2..3 contiguous ASR fragments.
    for (final ref in freeRefs) {
      if (consumedRefs.contains(ref.referenceIndex)) continue;
      double bestSim = 0;
      double secondSim = 0;
      List<int>? bestAsr;
      for (var start = 0; start < freeAsr.length; start++) {
        if (consumedAsr.contains(freeAsr[start])) continue;
        final texts = <String>[];
        final group = <int>[];
        for (var len = 1; len <= _maxGroupSize; len++) {
          final ai = start + len - 1;
          if (ai >= freeAsr.length) break;
          final idx = freeAsr[ai];
          if (consumedAsr.contains(idx)) break;
          // Ensure contiguous in the original document.
          if (group.isNotEmpty && idx != group.last + 1) break;
          texts.add(draft.lines[idx].text);
          group.add(idx);
          if (len < 2) continue;
          final sim = LyricAlignmentService.lineSimilarity(
            ref.referenceText,
            texts.join(' '),
          );
          if (sim >= _groupMatchFloor) {
            if (sim > bestSim) {
              secondSim = bestSim;
              bestSim = sim;
              bestAsr = List.of(group);
            } else if (sim > secondSim) {
              secondSim = sim;
            }
          }
        }
      }
      if (bestAsr != null && bestSim - secondSim >= 0.03) {
        consumedRefs.add(ref.referenceIndex);
        consumedAsr.addAll(bestAsr);
        actions.add(
          ReferenceSlotAction(
            kind: ReferenceSlotActionKind.mergeReplace,
            asrLineIndices: bestAsr,
            referenceIndices: [ref.referenceIndex],
            replacementTexts: [ref.referenceText],
            similarity: bestSim,
            confidence: bestSim,
            safeForAutoApply: bestSim >= _groupAutoFloor,
            reason: 'split-asr-merge-replace',
          ),
        );
      }
    }

    // 3. Time-anchored 1-to-1 replace for timed references.
    final remRefs3 = [
      for (final ref in freeRefs)
        if (!consumedRefs.contains(ref.referenceIndex)) ref,
    ];
    final remAsr3 = [
      for (final idx in freeAsr)
        if (!consumedAsr.contains(idx)) idx,
    ];
    final equalCount = remRefs3.length == remAsr3.length;
    var asrCursor = 0;
    for (final ref in remRefs3) {
      if (!ref.referenceHasTimestamp || ref.startTime == null) continue;
      final refStart = ref.startTime!;
      final refEnd = ref.endTime != null && ref.endTime! > refStart
          ? ref.endTime!
          : refStart + _defaultRefSpan;
      int? bestAi;
      double bestScore = -1;
      double bestSim = 0;
      double bestOverlapRatio = 0;
      var bestOverlapMs = 0;
      var bestDeltaMs = 999999;

      for (var ai = asrCursor; ai < remAsr3.length; ai++) {
        final idx = remAsr3[ai];
        if (consumedAsr.contains(idx)) continue;
        final line = draft.lines[idx];
        final overlapMs = _overlapMs(
          refStart,
          refEnd,
          line.startTime,
          line.endTime,
        );
        final deltaMs = (refStart - line.startTime).inMilliseconds.abs();
        final sim = LyricAlignmentService.lineSimilarity(
          ref.referenceText,
          line.text,
        );
        final asrLen = math.max(
          1,
          (line.endTime - line.startTime).inMilliseconds,
        );
        final overlapRatio = overlapMs / asrLen;
        final temporalMatch =
            overlapMs > _minOverlapMs ||
            (deltaMs <= _timeCloseMs && sim >= _timedReplaceSimFloor);
        if (!temporalMatch) continue;
        final score = overlapRatio * 0.6 + sim * 0.4;
        if (score > bestScore) {
          bestScore = score;
          bestAi = ai;
          bestSim = sim;
          bestOverlapRatio = overlapRatio;
          bestOverlapMs = overlapMs;
          bestDeltaMs = deltaMs;
        }
      }

      if (bestAi != null) {
        final idx = remAsr3[bestAi];
        final safe =
            (bestSim >= _timedReplaceSimFloor &&
                (bestOverlapMs > _minOverlapMs ||
                    bestDeltaMs <= _timeCloseMs)) ||
            (equalCount && bestOverlapRatio >= 0.5);
        consumedRefs.add(ref.referenceIndex);
        consumedAsr.add(idx);
        asrCursor = bestAi + 1;
        actions.add(
          ReferenceSlotAction(
            kind: ReferenceSlotActionKind.replace,
            asrLineIndices: [idx],
            referenceIndices: [ref.referenceIndex],
            replacementTexts: [ref.referenceText],
            similarity: bestSim,
            confidence: math.max(bestSim, bestOverlapRatio).clamp(0.0, 1.0),
            safeForAutoApply: safe,
            reason: 'time-anchored-replace',
          ),
        );
      }
    }

    // 4. Exact 1-to-1 gap-slot replace when counts match between anchors.
    final remRefs4 = [
      for (final ref in freeRefs)
        if (!consumedRefs.contains(ref.referenceIndex)) ref,
    ];
    final remAsr4 = [
      for (final idx in freeAsr)
        if (!consumedAsr.contains(idx)) idx,
    ];
    if (remRefs4.isNotEmpty &&
        remRefs4.length == remAsr4.length &&
        remRefs4.length <= _maxSlotCount) {
      for (var i = 0; i < remRefs4.length; i++) {
        final ref = remRefs4[i];
        final idx = remAsr4[i];
        final line = draft.lines[idx];
        final sim = LyricAlignmentService.lineSimilarity(
          ref.referenceText,
          line.text,
        );
        final isShortLowConfFragment =
            line.confidence <= 50 &&
            (line.endTime - line.startTime).inMilliseconds < 1500;
        final floor = isShortLowConfFragment ? 0.65 : _slotReplaceSimFloor;
        if (sim < floor) continue;
        consumedRefs.add(ref.referenceIndex);
        consumedAsr.add(idx);
        actions.add(
          ReferenceSlotAction(
            kind: ReferenceSlotActionKind.replace,
            asrLineIndices: [idx],
            referenceIndices: [ref.referenceIndex],
            replacementTexts: [ref.referenceText],
            similarity: sim,
            confidence: sim,
            safeForAutoApply: sim >= _slotAutoSimFloor,
            reason: 'gap-slot-1to1-replace',
          ),
        );
      }
    } else if (remRefs4.isNotEmpty && remAsr4.isNotEmpty) {
      // 4b. Unequal-gap unambiguous monotonic 1-to-1 replace.
      var refCursor = 0;
      for (final idx in remAsr4) {
        if (consumedAsr.contains(idx)) continue;
        final line = draft.lines[idx];
        final isShortLowConfFragment =
            line.confidence <= 50 &&
            (line.endTime - line.startTime).inMilliseconds < 1500;
        final floor = isShortLowConfFragment ? 0.65 : _unequalGapSimFloor;
        double bestSim = 0;
        double secondSim = 0;
        String? bestNormalized;
        int? bestRi;
        for (var ri = refCursor; ri < remRefs4.length; ri++) {
          final ref = remRefs4[ri];
          if (consumedRefs.contains(ref.referenceIndex)) continue;
          final sim = LyricAlignmentService.lineSimilarity(
            ref.referenceText,
            line.text,
          );
          final candidateNormalized = LyricAlignmentService.normalizeLine(
            ref.referenceText,
          );
          if (sim > bestSim) {
            if (bestNormalized != null &&
                bestNormalized != candidateNormalized) {
              secondSim = math.max(secondSim, bestSim);
            }
            bestSim = sim;
            bestNormalized = candidateNormalized;
            bestRi = ri;
          } else if (candidateNormalized != bestNormalized && sim > secondSim) {
            secondSim = sim;
          }
        }
        if (bestRi != null &&
            bestSim >= floor &&
            bestSim - secondSim >= _unequalGapMargin) {
          final ref = remRefs4[bestRi];
          consumedRefs.add(ref.referenceIndex);
          consumedAsr.add(idx);
          refCursor = bestRi + 1;
          actions.add(
            ReferenceSlotAction(
              kind: ReferenceSlotActionKind.replace,
              asrLineIndices: [idx],
              referenceIndices: [ref.referenceIndex],
              replacementTexts: [ref.referenceText],
              similarity: bestSim,
              confidence: bestSim,
              safeForAutoApply: bestSim >= _unequalGapAutoFloor,
              reason: 'gap-unambiguous-replace',
            ),
          );
        }
      }
    }
  }

  /// Applies [actions] onto [document], keeping local recording timestamps and
  /// protecting line order. Actions use pre-application indices on [document].
  LyricDocument applySlotActions({
    required LyricDocument document,
    required List<ReferenceSlotAction> actions,
  }) {
    if (actions.isEmpty) return document;
    // Process from the end so earlier indices remain valid across split/merge.
    final sorted = List<ReferenceSlotAction>.of(
      actions,
    )..sort((a, b) => b.asrLineIndices.first.compareTo(a.asrLineIndices.first));
    final lines = List<LyricLine>.of(document.lines);
    final metadata = Map<String, dynamic>.from(document.metadata);
    final provenanceRaw = metadata[kLyricTimingProvenanceKey];
    final provenance = provenanceRaw is Map
        ? Map<String, dynamic>.from(provenanceRaw)
        : <String, dynamic>{};

    for (final action in sorted) {
      final indices = action.asrLineIndices;
      if (indices.isEmpty) continue;
      if (indices.any((i) => i < 0 || i >= lines.length)) continue;

      final conf = action.similarity >= 0.85
          ? 100
          : (action.similarity * 100).round().clamp(55, 90);
      switch (action.kind) {
        case ReferenceSlotActionKind.replace:
          final idx = indices.first;
          final current = lines[idx];
          lines[idx] = current.copyWith(
            text: action.replacementTexts.first,
            confidence: conf,
          );
        case ReferenceSlotActionKind.mergeReplace:
          final first = indices.first;
          final last = indices.last;
          final merged = LyricLine(
            id: lines[first].id,
            text: action.replacementTexts.first,
            startTime: lines[first].startTime,
            endTime: lines[last].endTime,
            confidence: conf,
            isChorus: lines[first].isChorus,
          );
          if (merged.id != null) {
            provenance[merged.id!] = LyricTimingProvenance.mappedAsr.name;
          }
          lines.replaceRange(first, last + 1, [merged]);
        case ReferenceSlotActionKind.splitReplace:
          final idx = indices.first;
          final source = lines[idx];
          final splitLines = splitLineAcrossSpan(
            source,
            action.replacementTexts,
            confidence: conf,
          );
          lines.replaceRange(idx, idx + 1, splitLines);
      }
    }

    if (provenance.isNotEmpty) {
      metadata[kLyricTimingProvenanceKey] = provenance;
    }
    return document.copyWith(lines: lines, metadata: metadata);
  }

  /// Splits [source]'s exact `[startTime, endTime]` span across [texts]
  /// proportionally by sung weight (keeping strict monotonicity and zero
  /// overlap with neighbors).
  static List<LyricLine> splitLineAcrossSpan(
    LyricLine source,
    List<String> texts, {
    int confidence = 100,
  }) {
    final count = texts.length;
    if (count == 0) return [source];
    if (count == 1) {
      return [source.copyWith(text: texts.first, confidence: confidence)];
    }

    final startUs = source.startTime.inMicroseconds;
    final endUs = source.endTime > source.startTime
        ? source.endTime.inMicroseconds
        : startUs + (_minSplitDuration.inMicroseconds * count);
    final totalUs = endUs - startUs;
    final weights = [
      for (final text in texts)
        math.max(1.0, const LyricLineStructureService().sungWeight(text)),
    ];
    final weightSum = weights.fold<double>(0, (sum, w) => sum + w);
    final minUs = math.min(
      _minSplitDuration.inMicroseconds,
      math.max(1, totalUs ~/ count),
    );

    final result = <LyricLine>[];
    var cursorUs = startUs;
    for (var i = 0; i < count; i++) {
      final remaining = count - i - 1;
      final maxEndUs = endUs - remaining * minUs;
      int nextEndUs;
      if (i == count - 1) {
        nextEndUs = endUs;
      } else {
        final shareUs = (totalUs * weights[i] / weightSum).round();
        nextEndUs = (cursorUs + shareUs).clamp(cursorUs + minUs, maxEndUs);
      }
      result.add(
        LyricLine(
          id: i == 0 ? source.id : null,
          text: texts[i],
          startTime: Duration(microseconds: cursorUs),
          endTime: Duration(microseconds: nextEndUs),
          confidence: confidence,
          isChorus: source.isChorus,
        ),
      );
      cursorUs = nextEndUs;
    }
    return result;
  }

  /// Semi-global substring match for a truncated merged ASR line covering 2..3
  /// contiguous reference lines. Requires strong evidence inside EVERY member
  /// line so unrelated adjacent lines are never dragged into a split.
  static ({double subSim, double minMemberSim})? _semiGlobalSplitMatch(
    List<String> refTexts,
    String asrText,
  ) {
    final asrNorm = LyricAlignmentService.normalizeLine(
      asrText,
    ).runes.toList(growable: false);
    if (asrNorm.length < _semiGlobalMinAsrRunes) return null;

    final joined = <int>[];
    final starts = <int>[];
    final ends = <int>[];
    for (final text in refTexts) {
      final norm = LyricAlignmentService.normalizeLine(
        text,
      ).runes.toList(growable: false);
      if (norm.isEmpty) return null;
      starts.add(joined.length);
      joined.addAll(norm);
      ends.add(joined.length);
    }
    if (joined.isEmpty) return null;
    if (asrNorm.length / joined.length < _semiGlobalMinCoverage) return null;

    final n = asrNorm.length;
    final m = joined.length;
    final stride = m + 1;
    final dp = Int32List((n + 1) * stride);
    // Row 0 stays 0 (free prefix skip on `joined`).
    final bt = Uint8List((n + 1) * stride); // 0=diag, 1=up, 2=left
    for (var i = 1; i <= n; i++) {
      final row = i * stride;
      final prevRow = (i - 1) * stride;
      dp[row] = i;
      bt[row] = 1;
      for (var j = 1; j <= m; j++) {
        final cost = asrNorm[i - 1] == joined[j - 1] ? 0 : 1;
        var best = dp[prevRow + j - 1] + cost;
        var dir = 0;
        final up = dp[prevRow + j] + 1;
        if (up < best) {
          best = up;
          dir = 1;
        }
        final left = dp[row + j - 1] + 1;
        if (left < best) {
          best = left;
          dir = 2;
        }
        dp[row + j] = best;
        bt[row + j] = dir;
      }
    }

    var bestJ = 0;
    var bestDist = dp[n * stride];
    for (var j = 1; j <= m; j++) {
      final d = dp[n * stride + j];
      if (d < bestDist) {
        bestDist = d;
        bestJ = j;
      }
    }
    final subSim = 1.0 - (bestDist / math.max(1, n));
    if (subSim < _semiGlobalMatchFloor) return null;

    int memberFor(int joinedIdx) {
      final clamped = joinedIdx.clamp(0, m - 1);
      for (var k = 0; k < starts.length; k++) {
        if (clamped >= starts[k] && clamped < ends[k]) return k;
      }
      return starts.length - 1;
    }

    final matched = List<int>.filled(refTexts.length, 0);
    final alignedAsr = List<int>.filled(refTexts.length, 0);
    var i = n;
    var j = bestJ;
    while (i > 0) {
      final dir = bt[i * stride + j];
      if (dir == 0 && j > 0) {
        final k = memberFor(j - 1);
        alignedAsr[k]++;
        if (asrNorm[i - 1] == joined[j - 1]) {
          matched[k]++;
        }
        i--;
        j--;
      } else if (dir == 1 || j == 0) {
        final k = memberFor(j > 0 ? j - 1 : 0);
        alignedAsr[k]++;
        i--;
      } else {
        j--;
      }
    }

    var minMemberSim = 1.0;
    for (var k = 0; k < refTexts.length; k++) {
      final refLen = ends[k] - starts[k];
      final minMatch = math.min(4, (refLen * 0.5).ceil());
      if (matched[k] < minMatch) return null;
      if (matched[k] / refLen < _semiGlobalMemberMinRefCoverage) return null;
      final localRate = alignedAsr[k] == 0 ? 0.0 : matched[k] / alignedAsr[k];
      if (localRate < _semiGlobalMemberMinRate) return null;
      if (localRate < minMemberSim) minMemberSim = localRate;
    }

    return (subSim: subSim, minMemberSim: minMemberSim);
  }

  static int _overlapMs(
    Duration aStart,
    Duration aEnd,
    Duration bStart,
    Duration bEnd,
  ) {
    final start = math.max(aStart.inMilliseconds, bStart.inMilliseconds);
    final end = math.min(aEnd.inMilliseconds, bEnd.inMilliseconds);
    return math.max(0, end - start);
  }

  static bool _overlapsAnyLine(
    List<LyricLine> lines,
    Duration start,
    Duration end, {
    Set<int> skipIndices = const {},
  }) {
    for (var i = 0; i < lines.length; i++) {
      if (skipIndices.contains(i)) continue;
      final line = lines[i];
      if (_overlapMs(start, end, line.startTime, line.endTime) >
          _insertionConflictOverlapMs) {
        return true;
      }
    }
    return false;
  }
}
