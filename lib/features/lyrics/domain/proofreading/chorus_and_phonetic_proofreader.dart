import '../../../project/domain/models/lyric_document.dart';
import 'dual_track_alignment_router.dart';

enum ProofreadCorrectionKind { crossChorusConsistency, phoneticConstrained }

class AppliedLineCorrection {
  final int lineIndex;
  final ProofreadCorrectionKind kind;
  final String beforeText;
  final String afterText;
  final String reason;

  const AppliedLineCorrection({
    required this.lineIndex,
    required this.kind,
    required this.beforeText,
    required this.afterText,
    required this.reason,
  });
}

class ChorusAndPhoneticResult {
  final LyricDocument document;
  final List<AppliedLineCorrection> corrections;

  ChorusAndPhoneticResult({
    required this.document,
    required List<AppliedLineCorrection> corrections,
  }) : corrections = List<AppliedLineCorrection>.unmodifiable(corrections);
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

  ChorusAndPhoneticResult repair(LyricDocument document) {
    final lines = [...document.lines];
    final corrections = <AppliedLineCorrection>[];

    for (var i = 0; i < lines.length; i++) {
      final target = lines[i];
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
        corrections.add(
          AppliedLineCorrection(
            lineIndex: i,
            kind: ProofreadCorrectionKind.crossChorusConsistency,
            beforeText: target.text,
            afterText: bestDonor.text,
            reason:
                'cross-chorus donor (conf=${bestDonor.confidence}, dist=$bestDist)',
          ),
        );
        lines[i] = LyricLine(
          text: bestDonor.text,
          startTime: target.startTime,
          endTime: target.endTime,
          confidence: bestDonor.confidence,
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
/// Only permits strictly homophonic / near-homophonic phrase substitutions
/// backed by an explicit confusion table, preventing free-form LLM rewrites
/// from hallucinating lyrics.
class PhoneticConstrainedProofreader {
  final int maxConfidenceToRepair;

  const PhoneticConstrainedProofreader({this.maxConfidenceToRepair = 82});

  /// High-frequency Mandarin singing homophone mishearings (`wrong -> right`)
  /// where both sides share identical pinyin syllables.
  static const Map<String, String> defaultHomophoneRules = {
    '再见一面试': '再见一面是',
    '不再回头望': '不再回头望',
    '在次': '再次',
    '在见': '再见',
    '以经': '已经',
    '象你': '像你',
    '向往是': '向往着',
    '风尘里': '风城里',
    '夜落': '叶落',
    '心声跳': '心声跳',
    '回意': '回忆',
    '等代': '等待',
    '留连': '留恋',
    '孤单的城是': '孤单的城市',
    '人海茫茫在': '人海茫茫再',
  };

  final Map<String, String> customRules = const {};

  ChorusAndPhoneticResult repair(
    LyricDocument document, {
    Map<String, String> extraRules = const {},
  }) {
    final rules = <String, String>{
      ...defaultHomophoneRules,
      ...customRules,
      ...extraRules,
    };
    final lines = [...document.lines];
    final corrections = <AppliedLineCorrection>[];

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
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
        corrections.add(
          AppliedLineCorrection(
            lineIndex: i,
            kind: ProofreadCorrectionKind.phoneticConstrained,
            beforeText: line.text,
            afterText: updated,
            reason: 'phonetic rules: ${appliedRules.join(", ")}',
          ),
        );
        lines[i] = LyricLine(
          text: updated,
          startTime: line.startTime,
          endTime: line.endTime,
          confidence: line.confidence,
          confidenceSource: line.confidenceSource,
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

/// 4-tier priority queue for rapid human-in-the-loop closure to 100% accuracy.
enum FocusedReviewPriority {
  /// P1: High-confidence ASR contradicts reference lyric (Acoustic Veto).
  p1AcousticVetoConflict,

  /// P2: Unanchored Track 2 fallback / Live extra chorus / honest gap.
  p2AnchorGapFallback,

  /// P3: Automatic cross-chorus or phonetic repair awaiting 1-click verify.
  p3AutoRepairedVerification,

  /// P4: Remaining isolated low-confidence line.
  p4LowConfidenceIsolated,
}

class FocusedReviewItem {
  final int lineIndex;
  final FocusedReviewPriority priority;
  final Duration auditionStart;
  final Duration auditionEnd;
  final String currentText;
  final String? alternativeText;
  final String reason;

  const FocusedReviewItem({
    required this.lineIndex,
    required this.priority,
    required this.auditionStart,
    required this.auditionEnd,
    required this.currentText,
    this.alternativeText,
    required this.reason,
  });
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
    final seenLines = <int>{};

    Duration padStart(Duration d) =>
        d > auditionPad ? d - auditionPad : Duration.zero;

    for (var i = 0; i < routing.decisions.length; i++) {
      final d = routing.decisions[i];
      if (d.disposition == DualTrackLineDisposition.acousticVetoConflict) {
        seenLines.add(i);
        items.add(
          FocusedReviewItem(
            lineIndex: i,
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
        seenLines.add(i);
        items.add(
          FocusedReviewItem(
            lineIndex: i,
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
      if (seenLines.contains(c.lineIndex)) continue;
      if (c.lineIndex < 0 || c.lineIndex >= routing.document.lines.length) {
        continue;
      }
      final line = routing.document.lines[c.lineIndex];
      seenLines.add(c.lineIndex);
      items.add(
        FocusedReviewItem(
          lineIndex: c.lineIndex,
          priority: FocusedReviewPriority.p3AutoRepairedVerification,
          auditionStart: padStart(line.startTime),
          auditionEnd: line.endTime + auditionPad,
          currentText: c.afterText,
          alternativeText: c.beforeText,
          reason: c.reason,
        ),
      );
    }

    for (var i = 0; i < routing.document.lines.length; i++) {
      if (seenLines.contains(i)) continue;
      final line = routing.document.lines[i];
      if (line.confidence < lowConfidenceThreshold) {
        items.add(
          FocusedReviewItem(
            lineIndex: i,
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
