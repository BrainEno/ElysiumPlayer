import '../../../project/domain/models/lyric_document.dart';
import 'dual_track_alignment_router.dart';

enum ProofreadCorrectionKind { crossChorusConsistency, phoneticConstrained }

class AppliedLineCorrection {
  final int lineIndex;

  /// Stable [LyricLine.id] so edits and reverts remain immune to line
  /// insertions, deletions, or reordering.
  final String? lineId;
  final ProofreadCorrectionKind kind;
  final String beforeText;
  final String afterText;
  final String reason;

  /// Whether this correction was already written into the returned document.
  /// Suggestion-only proofreaders emit `applied: false` so the user confirms
  /// before mutating lyric text.
  final bool applied;

  /// Optional donor chorus confidence recorded separately instead of inflating
  /// the repaired target line's own acoustic confidence.
  final int? donorConfidence;

  const AppliedLineCorrection({
    required this.lineIndex,
    this.lineId,
    required this.kind,
    required this.beforeText,
    required this.afterText,
    required this.reason,
    this.applied = true,
    this.donorConfidence,
  });

  /// Resolves the current index of this correction in [document], preferring
  /// stable [lineId] over the original [lineIndex] snapshot.
  int? resolveCurrentIndex(LyricDocument document) {
    final id = lineId;
    if (id != null && id.isNotEmpty) {
      for (var i = 0; i < document.lines.length; i++) {
        if (document.lines[i].id == id) return i;
      }
    }
    if (lineIndex >= 0 && lineIndex < document.lines.length) {
      return lineIndex;
    }
    return null;
  }

  /// Reverts this correction on [document], restoring [beforeText] on the
  /// resolved line without modifying unrelated lines.
  LyricDocument revert(LyricDocument document) {
    if (!applied) return document;
    final idx = resolveCurrentIndex(document);
    if (idx == null) return document;
    final lines = [...document.lines];
    final current = lines[idx];
    if (current.text == beforeText) return document;
    lines[idx] = current.copyWith(text: beforeText);
    return LyricDocument(
      language: document.language,
      lines: lines,
      metadata: document.metadata,
      globalOffset: document.globalOffset,
    );
  }
}

class ChorusAndPhoneticResult {
  final LyricDocument document;
  final List<AppliedLineCorrection> corrections;

  ChorusAndPhoneticResult({
    required this.document,
    required List<AppliedLineCorrection> corrections,
  }) : corrections = List<AppliedLineCorrection>.unmodifiable(corrections);

  /// Reverts every applied correction in reverse order, restoring the
  /// pre-correction texts even if lines were reordered afterward.
  LyricDocument revertAll([LyricDocument? targetDocument]) {
    var current = targetDocument ?? document;
    for (final correction in corrections.reversed) {
      current = correction.revert(current);
    }
    return current;
  }
}

/// Dual-lock cross-chorus self-repairer for Track 2 (reference-free ASR).
///
/// Exploits the strong structural repetition prior of songs while preventing
/// false overwrites of intentional chorus variations:
/// - **Lock 1 (Confidence gap)**: Target line must be low-confidence
///   (`< targetMaxConfidence`) while donor occurrence is high-confidence
///   (`>= donorMinConfidence`).
/// - **Lock 2 (Edit proximity)**: Normalized edit distance between target and
///   donor must be small (`<= maxCharEdits` and similarity `>= minSimilarity`).
///   Clear high-confidence chorus variations are never overwritten.
/// - **Honest confidence**: The repaired target line keeps its original
///   acoustic [LyricLine.confidence]; donor confidence is recorded separately
///   on [AppliedLineCorrection.donorConfidence].
class CrossChorusConsistencyRepairer {
  final int donorMinConfidence;
  final int targetMaxConfidence;
  final Duration minChorusSeparation;
  final double minSimilarity;
  final int maxCharEdits;

  const CrossChorusConsistencyRepairer({
    this.donorMinConfidence = 90,
    this.targetMaxConfidence = 75,
    this.minChorusSeparation = const Duration(seconds: 10),
    this.minSimilarity = 0.72,
    this.maxCharEdits = 2,
  });

  ChorusAndPhoneticResult repair(
    LyricDocument document, {
    Set<int> protectedIndices = const {},
  }) {
    final lines = [...document.lines];
    final corrections = <AppliedLineCorrection>[];

    for (var i = 0; i < lines.length; i++) {
      if (protectedIndices.contains(i)) continue;
      final target = lines[i];
      if (!target.hasConfidenceScore) continue;
      final targetConf = target.confidence;
      if (targetConf >= targetMaxConfidence) continue;
      final targetNorm = _norm(target.text);
      if (targetNorm.runes.length < 4) continue;

      LyricLine? bestDonor;
      var bestDist = maxCharEdits + 1;
      var bestSim = 0.0;

      for (var j = 0; j < lines.length; j++) {
        if (i == j) continue;
        final donor = lines[j];
        if (!donor.hasConfidenceScore) continue;
        if (donor.confidence < donorMinConfidence) continue;
        final separation = (target.startTime - donor.startTime).abs();
        if (separation < minChorusSeparation) continue;

        final donorNorm = _norm(donor.text);
        if (donorNorm == targetNorm || donorNorm.runes.length < 4) continue;

        final dist = _levenshtein(
          targetNorm.runes.toList(),
          donorNorm.runes.toList(),
        );
        final maxLen = targetNorm.runes.length > donorNorm.runes.length
            ? targetNorm.runes.length
            : donorNorm.runes.length;
        final sim = 1.0 - (dist / maxLen);
        if (dist <= maxCharEdits &&
            sim >= minSimilarity &&
            (dist < bestDist || (dist == bestDist && sim > bestSim))) {
          bestDonor = donor;
          bestDist = dist;
          bestSim = sim;
        }
      }

      if (bestDonor != null) {
        final stableId = target.id ?? 'chorus-line-$i';
        corrections.add(
          AppliedLineCorrection(
            lineIndex: i,
            lineId: stableId,
            kind: ProofreadCorrectionKind.crossChorusConsistency,
            beforeText: target.text,
            afterText: bestDonor.text,
            reason:
                'cross-chorus donor (donorConf=${bestDonor.confidence}, targetConf=$targetConf, dist=$bestDist)',
            applied: true,
            donorConfidence: bestDonor.confidence,
          ),
        );
        // Preserve target's original acoustic confidence; do not inflate it
        // with the donor's confidence.
        lines[i] = target.copyWith(
          id: stableId,
          text: bestDonor.text,
          confidence: target.confidence,
          confidenceSource: target.confidenceSource,
        );
      }
    }

    return ChorusAndPhoneticResult(
      document: LyricDocument(
        language: document.language,
        lines: lines,
        metadata: document.metadata,
        globalOffset: document.globalOffset,
      ),
      corrections: corrections,
    );
  }
}

/// Phonetic-constrained Mandarin singing homophone proofreader.
///
/// Only permits strictly unambiguous homophonic typo substitutions backed by
/// an explicit confusion table. Defaults to suggestion-only (`autoApply: false`)
/// so automatic proofreading never silently alters valid poetic lyrics.
class PhoneticConstrainedProofreader {
  final int maxConfidenceToRepair;

  /// Defaults to `false` (suggestion-only) so callers surface candidates in
  /// the focused review queue instead of mutating lyric text silently.
  final bool autoApply;

  const PhoneticConstrainedProofreader({
    this.maxConfidenceToRepair = 82,
    this.autoApply = false,
  });

  /// Unambiguous Mandarin typo/homophone mishearings (`wrong -> right`).
  /// Context-dependent poetic words (such as 风尘里/夜落/留连/向往是/再见一面试/
  /// 人海茫茫在) are intentionally excluded to prevent false rewrites.
  static const Map<String, String> defaultHomophoneRules = {
    '在次': '再次',
    '在见': '再见',
    '以经': '已经',
    '象你': '像你',
    '回意': '回忆',
    '等代': '等待',
    '孤单的城是': '孤单的城市',
  };

  final Map<String, String> customRules = const {};

  ChorusAndPhoneticResult repair(
    LyricDocument document, {
    Map<String, String> extraRules = const {},
    Set<int> protectedIndices = const {},
    bool? autoApplyOverride,
  }) {
    final shouldApply = autoApplyOverride ?? autoApply;
    final rules = <String, String>{
      ...defaultHomophoneRules,
      ...customRules,
      ...extraRules,
    };
    final lines = [...document.lines];
    final corrections = <AppliedLineCorrection>[];

    for (var i = 0; i < lines.length; i++) {
      if (protectedIndices.contains(i)) continue;
      final line = lines[i];
      if (!line.hasConfidenceScore) continue;
      if (line.confidence > maxConfidenceToRepair) continue;
      var updated = line.text;
      final appliedRules = <String>[];
      for (final entry in rules.entries) {
        if (entry.key == entry.value) continue;
        if (updated.contains(entry.key)) {
          updated = updated.replaceAll(entry.key, entry.value);
          appliedRules.add('${entry.key}->${entry.value}');
        }
      }
      if (updated != line.text) {
        final stableId = line.id ?? 'phonetic-line-$i';
        corrections.add(
          AppliedLineCorrection(
            lineIndex: i,
            lineId: stableId,
            kind: ProofreadCorrectionKind.phoneticConstrained,
            beforeText: line.text,
            afterText: updated,
            reason:
                '${shouldApply ? "phonetic rules" : "phonetic suggestion"}: ${appliedRules.join(", ")}',
            applied: shouldApply,
          ),
        );
        if (shouldApply) {
          lines[i] = line.copyWith(id: stableId, text: updated);
        } else if (line.id == null) {
          lines[i] = line.copyWith(id: stableId);
        }
      }
    }

    return ChorusAndPhoneticResult(
      document: LyricDocument(
        language: document.language,
        lines: lines,
        metadata: document.metadata,
        globalOffset: document.globalOffset,
      ),
      corrections: corrections,
    );
  }
}

/// 4-tier priority queue for rapid human-in-the-loop closure to 100% accuracy.
enum FocusedReviewPriority {
  /// P1: High-confidence ASR contradicts reference lyric (Acoustic Veto).
  p1AcousticVetoConflict,

  /// P2: Unanchored Track 2 fallback / Live extra chorus / honest gap.
  p2AnchorGapFallback,

  /// P3: Automatic cross-chorus or phonetic repair/suggestion awaiting 1-click verify.
  p3AutoRepairedVerification,

  /// P4: Remaining isolated low-confidence line.
  p4LowConfidenceIsolated,
}

class FocusedReviewItem {
  final int lineIndex;

  /// Stable [LyricLine.id] so review items survive line insertion/reordering.
  final String? lineId;
  final FocusedReviewPriority priority;
  final Duration auditionStart;
  final Duration auditionEnd;
  final String currentText;
  final String? alternativeText;
  final String reason;

  const FocusedReviewItem({
    required this.lineIndex,
    this.lineId,
    required this.priority,
    required this.auditionStart,
    required this.auditionEnd,
    required this.currentText,
    this.alternativeText,
    required this.reason,
  });

  /// Resolves the current line index in [document] using stable [lineId] first.
  int? resolveCurrentIndex(LyricDocument document) {
    final id = lineId;
    if (id != null && id.isNotEmpty) {
      for (var i = 0; i < document.lines.length; i++) {
        if (document.lines[i].id == id) return i;
      }
    }
    if (lineIndex >= 0 && lineIndex < document.lines.length) {
      return lineIndex;
    }
    return null;
  }
}

class FocusedConflictReviewQueueBuilder {
  final int lowConfidenceThreshold;
  final Duration auditionPad;

  const FocusedConflictReviewQueueBuilder({
    this.lowConfidenceThreshold = 78,
    this.auditionPad = const Duration(milliseconds: 500),
  });

  List<FocusedReviewItem> build({
    required DualTrackRoutingResult routing,
    List<AppliedLineCorrection> corrections = const [],
  }) {
    final items = <FocusedReviewItem>[];
    final seenLineKeys = <String>{};

    Duration padStart(Duration d) =>
        d > auditionPad ? d - auditionPad : Duration.zero;

    String keyFor(int idx, String? id) =>
        (id != null && id.isNotEmpty) ? 'id:$id' : 'idx:$idx';

    for (var i = 0; i < routing.decisions.length; i++) {
      final d = routing.decisions[i];
      final lineId = d.lineId ?? d.line.id;
      final key = keyFor(i, lineId);
      if (d.disposition == DualTrackLineDisposition.acousticVetoConflict) {
        seenLineKeys.add(key);
        items.add(
          FocusedReviewItem(
            lineIndex: i,
            lineId: lineId,
            priority: FocusedReviewPriority.p1AcousticVetoConflict,
            auditionStart: padStart(d.line.startTime),
            auditionEnd: d.line.endTime + auditionPad,
            currentText: d.line.text,
            alternativeText: d.referenceText,
            reason: '高置信实唱与在线参考冲突 (sim=${d.similarity.toStringAsFixed(2)})',
          ),
        );
      } else if (d.disposition ==
              DualTrackLineDisposition.track2DivergentAsrFallback ||
          d.disposition == DualTrackLineDisposition.honestReferenceGap) {
        seenLineKeys.add(key);
        items.add(
          FocusedReviewItem(
            lineIndex: i,
            lineId: lineId,
            priority: FocusedReviewPriority.p2AnchorGapFallback,
            auditionStart: padStart(d.line.startTime),
            auditionEnd: d.line.endTime + auditionPad,
            currentText: d.line.text,
            alternativeText: d.referenceText,
            reason: d.disposition == DualTrackLineDisposition.honestReferenceGap
                ? '参考歌词缺口行 (Honest Gap)'
                : 'Anchor-Gap 降级实唱段 (Live/变体或未锚定)',
          ),
        );
      }
    }

    for (final c in corrections) {
      final resolvedIdx = c.resolveCurrentIndex(routing.document);
      if (resolvedIdx == null) continue;
      final line = routing.document.lines[resolvedIdx];
      final lineId = c.lineId ?? line.id;
      final key = keyFor(resolvedIdx, lineId);
      if (seenLineKeys.contains(key)) continue;
      seenLineKeys.add(key);
      items.add(
        FocusedReviewItem(
          lineIndex: resolvedIdx,
          lineId: lineId,
          priority: FocusedReviewPriority.p3AutoRepairedVerification,
          auditionStart: padStart(line.startTime),
          auditionEnd: line.endTime + auditionPad,
          currentText: c.applied ? c.afterText : c.beforeText,
          alternativeText: c.applied ? c.beforeText : c.afterText,
          reason: c.reason,
        ),
      );
    }

    for (var i = 0; i < routing.document.lines.length; i++) {
      final line = routing.document.lines[i];
      final key = keyFor(i, line.id);
      if (seenLineKeys.contains(key)) continue;
      if (line.isLowConfidence(lowConfidenceThreshold)) {
        items.add(
          FocusedReviewItem(
            lineIndex: i,
            lineId: line.id,
            priority: FocusedReviewPriority.p4LowConfidenceIsolated,
            auditionStart: padStart(line.startTime),
            auditionEnd: line.endTime + auditionPad,
            currentText: line.text,
            reason: '低置信孤立行 (conf=${line.confidence})',
          ),
        );
      }
    }

    items.sort((a, b) {
      final p = a.priority.index.compareTo(b.priority.index);
      if (p != 0) return p;
      return a.lineIndex.compareTo(b.lineIndex);
    });
    return items;
  }
}

String _norm(String text) => text.toLowerCase().replaceAll(
  RegExp(r'[\s\p{P}\p{S}]+', unicode: true),
  '',
);

int _levenshtein(List<int> a, List<int> b) {
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  var curr = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    curr[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      final del = prev[j] + 1;
      final ins = curr[j - 1] + 1;
      final sub = prev[j - 1] + cost;
      var minVal = del < ins ? del : ins;
      if (sub < minVal) minVal = sub;
      curr[j] = minVal;
    }
    final tmp = prev;
    prev = curr;
    curr = tmp;
  }
  return prev[b.length];
}
