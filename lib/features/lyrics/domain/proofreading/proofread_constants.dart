/// Shared parameters currently consumed by the proofreading pipelines.
/// Similarity and coverage are ratios in [0, 1], not confidence percentages.
class ProofreadConstants {
  const ProofreadConstants._();

  // Anchor lengths and limits are counts, not time or confidence values.
  static const anchorKLatin = 3;
  static const anchorKCjk = 4;
  static const maxOccurrencesPerKey = 12;
  static const maxChainCandidates = 4000;
  static const maxNwCells = 4000000;

  /// Minimum token similarity ratio in [0, 1] for a soft alignment match.
  static const softMatchMinSimilarityRatio = 0.67;

  /// Minimum reference coverage ratio in [0, 1] for automatic reference-first.
  static const autoReferenceCoverageMinRatio = 0.25;

  // 重新分行提案（asrFirst）阈值。
  /// 拆出的每一半允许的最小文本长度（字符）。触发拆行检查的行文本
  /// 下限为其两倍。
  static const lineBreakMinSegmentChars = 6;

  /// 拆行点所需最小词间停顿（毫秒）。
  static const lineBreakMinGapMs = 600;

  /// 拆出的每一半允许的最小持续时长（毫秒），对齐 I2 的 0.30s 下限。
  static const lineBreakMinSegmentMs = 300;
}
