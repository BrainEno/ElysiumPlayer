// Copyright (c) 2026, the lyric-forge-ktv project authors.
//
// T6 碎片行合并提案（asrFirst）：对「一句被识别停顿切出碎片」的相邻行，
// 提议把碎片并入相邻行。复用编辑器「整理断行」同一套碎片启发
// （[LyricStructureAdvisor] 的 mergeFragment 建议）与同一套行合并构造
// （[LyricLineStructureService.merge]），手动工具与校对复核给出的建议
// 永远一致。纯提案、保守：
//
// * 碎片判定、间隔上限、排除（空行/样板/注释/「建议补入」行）全部沿用
//   advisor 的既有口径，不另立阈值；
// * 任一行带 T5 拆行提案时放弃该对（拆行提案优先，一行只被一种结构
//   提案触碰）；手动编辑行由 advisor 原样跳过；
// * 合并行沿用前行 id（`structure.merge` 契约），词级时序随行拼接；
//   提案只进复核数据，proposedDocument 不动，强制琥珀复核，绝不自动
//   应用——被并行的复核项由装配层抑制，与本项同生共死。
library;

import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_line_structure_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_structure_advisor.dart';

/// 一次碎片合并提案：[merged] 为前行与被并行合成的一行，
/// [absorbedIndex] 为被并行（后行）在草稿中的行号。
class LyricLineMergeProposal {
  final LyricLine merged;
  final int absorbedIndex;

  const LyricLineMergeProposal({
    required this.merged,
    required this.absorbedIndex,
  });
}

/// 在草稿相邻行间寻找碎片合并提案的分析器。
class LyricLineMergeAnalyzer {
  const LyricLineMergeAnalyzer({
    this.advisor = const LyricStructureAdvisor(),
    this.structure = const LyricLineStructureService(),
  });

  final LyricStructureAdvisor advisor;
  final LyricLineStructureService structure;

  /// 对 [draft] 提议碎片合并；键=前行（较早行）的行号。
  ///
  /// [protectedIndices] 为手动编辑行，永不出提案；[hasSplitProposal]
  /// 判定某行是否携带 T5 拆行提案，命中即放弃该对。
  Map<int, LyricLineMergeProposal> proposeMerges({
    required LyricDocument draft,
    Set<int> protectedIndices = const {},
    bool Function(int index)? hasSplitProposal,
  }) {
    final plan = advisor.analyze(draft, protectedIndices: protectedIndices);
    final lines = draft.lines;
    final proposals = <int, LyricLineMergeProposal>{};
    for (final suggestion in plan.suggestions) {
      if (suggestion.kind != LyricStructureSuggestionKind.mergeFragment) {
        continue;
      }
      final first = suggestion.index;
      final second = first + 1;
      if (first < 0 || second >= lines.length) continue;
      if (hasSplitProposal != null &&
          (hasSplitProposal(first) || hasSplitProposal(second))) {
        continue;
      }
      proposals[first] = LyricLineMergeProposal(
        merged: structure.merge(lines[first], lines[second]),
        absorbedIndex: second,
      );
    }
    return proposals;
  }
}
