// Copyright (c) 2026, the lyric-forge-ktv project authors.
//
// T5 重新分行提案（asrFirst）：对「一行吞两句」的 ASR 错合并行，在行内
// 词间停顿处提议拆为两行。纯函数、保守：
//
// * 只在行内存在 ≥ [ProofreadConstants.lineBreakMinGapMs] 的词间停顿，
//   且两侧文本长度、时长都达标时提议；
// * 词序必须能逐词回配到行文本（游标匹配），回配失败即放弃——绝不猜；
// * 两侧新行不带行 id（由装配后的 composer 统一分配新 id），不继承任何
//   时间来源标注；拆行属结构性变更，由上游强制琥珀复核，绝不自动应用；
// * 第一行沿用原行开始时间，结束时间=停顿前词尾；第二行开始时间=停顿后
//   词头，沿用原行结束时间。停顿保证 first.end ≤ second.start（I1），
//   两侧时长下限守住 I2 的 0.30s。
library;

import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_constants.dart';

/// 一次拆行提案：同一原行拆出的前后两半。
class LyricLineSplitProposal {
  final LyricLine first;
  final LyricLine second;

  const LyricLineSplitProposal({required this.first, required this.second});
}

/// 从行内词间停顿寻找拆行点的分析器。
class LyricLineBreakAnalyzer {
  const LyricLineBreakAnalyzer();

  /// 拆行点两侧文本之外，允许被并入前半行的行尾符号。
  static const _trailingSeparators = ' \t　，。！？、,.!?;；:：…—-';

  /// 对 [line] 提议一次拆行；条件不满足或无法回配时返回 null。
  LyricLineSplitProposal? proposeSplit(LyricLine line) {
    final words = line.words;
    if (words.length < 2) return null;
    final text = line.text;
    if (text.length < ProofreadConstants.lineBreakMinSegmentChars * 2) {
      return null;
    }

    // 逐词游标回配：每个词必须能在行文本中、上一词之后找到。
    final spans = <(int, int)>[];
    var cursor = 0;
    for (final word in words) {
      final found = text.indexOf(word.text, cursor);
      if (found < 0) return null;
      spans.add((found, found + word.text.length));
      cursor = found + word.text.length;
    }

    // 收集合格停顿，取最靠近文本中点的一处。
    (int, int)? best;
    var bestDistance = 1 << 62;
    final middle = text.length / 2;
    for (var index = 0; index + 1 < words.length; index++) {
      final gapMs =
          words[index + 1].start.inMilliseconds - words[index].end.inMilliseconds;
      if (gapMs < ProofreadConstants.lineBreakMinGapMs) continue;

      var splitOffset = spans[index].$2;
      while (splitOffset < text.length &&
          _trailingSeparators.contains(text[splitOffset])) {
        splitOffset++;
      }
      final leftLength = splitOffset;
      final rightLength = text.length - splitOffset;
      if (leftLength < ProofreadConstants.lineBreakMinSegmentChars ||
          rightLength < ProofreadConstants.lineBreakMinSegmentChars) {
        continue;
      }
      final leftMs =
          words[index].end.inMilliseconds - line.startTime.inMilliseconds;
      final rightMs =
          line.endTime.inMilliseconds - words[index + 1].start.inMilliseconds;
      if (leftMs < ProofreadConstants.lineBreakMinSegmentMs ||
          rightMs < ProofreadConstants.lineBreakMinSegmentMs) {
        continue;
      }

      final distance = (leftLength - middle).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        best = (index, splitOffset);
      }
    }
    if (best == null) return null;

    final (splitIndex, splitOffset) = best;
    final first = LyricLine(
      text: text.substring(0, splitOffset),
      startTime: line.startTime,
      endTime: words[splitIndex].end,
      isChorus: line.isChorus,
      confidence: line.confidence,
      confidenceSource: line.confidenceSource,
      words: words.sublist(0, splitIndex + 1),
    );
    final second = LyricLine(
      text: text.substring(splitOffset),
      startTime: words[splitIndex + 1].start,
      endTime: line.endTime,
      isChorus: line.isChorus,
      confidence: line.confidence,
      confidenceSource: line.confidenceSource,
      words: words.sublist(splitIndex + 1),
    );
    return LyricLineSplitProposal(first: first, second: second);
  }
}
