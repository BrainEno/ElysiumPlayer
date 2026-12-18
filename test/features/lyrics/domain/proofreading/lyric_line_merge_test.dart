// T6 碎片行合并提案（asrFirst）测试：分析器启发（复用「整理断行」
// 同一套碎片口径）、管线携带、装配映射、合成原子应用/拒绝回退。
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/asr_first_pipeline.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/lyric_line_merge_analyzer.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_document_composer.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_result.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_review_assembler.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_review_proposal.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_strategy_selector.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

import 'shared_proofread_pipeline_invariants.dart';

void main() {
  const analyzer = LyricLineMergeAnalyzer();

  LyricLine line(
    String text,
    int start,
    int end, {
    String? id,
    List<LyricWordTiming> words = const [],
    bool isChorus = false,
  }) => LyricLine(
    text: text,
    startTime: Duration(milliseconds: start),
    endTime: Duration(milliseconds: end),
    words: words,
    id: id,
    isChorus: isChorus,
    confidence: 90,
    confidenceSource: LyricConfidenceSource.model,
  );

  // 前行整句 + 2 字碎片（2 字 sung weight ≤ 2 → 碎片候选），间隔 300ms
  // ≤ mergeMaximumGap(350ms)，后行整体在 700ms 时长闸内。
  final mainLine = line('城池的灯一盏盏亮起', 1000, 4000, id: 'main');
  final fragmentLine = line('啦啦', 4300, 5000, id: 'frag', isChorus: true);

  LyricDocument pair() =>
      LyricDocument(language: 'zh', lines: [mainLine, fragmentLine]);

  group('LyricLineMergeAnalyzer', () {
    test(
      'merges the fragment into one line keeping the earlier row identity',
      () {
        final proposals = analyzer.proposeMerges(draft: pair());
        expect(proposals.keys, [0]);
        final proposal = proposals[0]!;
        expect(proposal.absorbedIndex, 1);
        expect(proposal.merged.id, 'main');
        expect(proposal.merged.text, '城池的灯一盏盏亮起啦啦');
        expect(proposal.merged.startTime, const Duration(milliseconds: 1000));
        expect(proposal.merged.endTime, const Duration(milliseconds: 5000));
      },
    );

    test('skips pairs whose silence exceeds the merge gap', () {
      final draft = LyricDocument(
        language: 'zh',
        lines: [
          mainLine,
          line('啦啦', 4700, 5400, id: 'frag'),
        ],
      );
      expect(analyzer.proposeMerges(draft: draft), isEmpty);
    });

    test('skips protected rows', () {
      final proposals = analyzer.proposeMerges(
        draft: pair(),
        protectedIndices: const {1},
      );
      expect(proposals, isEmpty);
    });

    test('skips pairs when either row carries a split proposal', () {
      for (final splitRows in [
        const {0},
        const {1},
        const {0, 1},
      ]) {
        final proposals = analyzer.proposeMerges(
          draft: pair(),
          hasSplitProposal: splitRows.contains,
        );
        expect(proposals, isEmpty, reason: 'split rows $splitRows');
      }
    });
  });

  group('asrFirst pipeline carries merge proposals as review data', () {
    const pipeline = AsrFirstPipeline();

    test('marks the earlier row amber with the merge proposal and reason', () {
      final draft = pair();
      final originalSnapshot = snapshotLyricDocument(draft);
      final result = pipeline.build(draft: draft);

      final row = result.lines[0];
      expect(row.mergeProposal, isNotNull);
      expect(row.mergeProposal!.absorbedIndex, 1);
      expect(row.mergeProposal!.merged.text, '城池的灯一盏盏亮起啦啦');
      expect(row.reasons, contains(ProofreadReason.fragmentMerge));
      expect(row.verdict, ProofreadVerdict.amber);
      // 结构性提案不动 proposedDocument：仍逐字保留草稿行。
      expect(result.proposedDocument.lines[0].text, mainLine.text);
      expect(result.proposedDocument.lines[1].text, fragmentLine.text);

      expectProofreadPipelineInvariants(
        input: draft,
        inputSnapshot: originalSnapshot,
        proposedDocument: result.proposedDocument,
        verdictLines: result.lines.map((row) => row.line).toList(),
        lineIds: result.lines.map((row) => row.lineId).toList(),
        lockedVerdicts: result.lines
            .map((row) => row.verdict == ProofreadVerdict.locked)
            .toList(),
        sourceIndices: List<int>.generate(
          result.proposedDocument.lines.length,
          (index) => index,
        ),
        timingConflictVerdicts: result.lines
            .map((row) => row.reasons.contains(ProofreadReason.timingConflict))
            .toList(),
      );
    });

    test('never proposes merges on protected rows', () {
      const pipeline = AsrFirstPipeline();
      final result = pipeline.build(draft: pair(), protectedDraftIndices: {1});
      expect(result.lines[0].mergeProposal, isNull);
      expect(
        result.lines[0].reasons,
        isNot(contains(ProofreadReason.fragmentMerge)),
      );
      expect(result.lines[1].verdict, ProofreadVerdict.locked);
    });

    test('folds the absorbed row reasons into the merge item', () {
      // 被并行带时间轴冲突（零时长区间）时，其理由并入前项，信号不丢。
      final draft = LyricDocument(
        language: 'zh',
        lines: [
          mainLine,
          line('啦啦', 4300, 4300, id: 'frag'),
        ],
      );
      final result = const AsrFirstPipeline().build(
        draft: draft,
        audioDuration: const Duration(seconds: 30),
      );
      final row = result.lines[0];
      expect(row.mergeProposal, isNotNull);
      expect(result.lines[1].reasons, contains(ProofreadReason.timingConflict));
      expect(row.reasons, contains(ProofreadReason.timingConflict));
    });
  });

  group('assembler maps merges to atomic review items', () {
    test('attaches the merged line and suppresses the absorbed row item', () {
      const assembler = ProofreadReviewAssembler();
      const pipeline = AsrFirstPipeline();
      final draft = pair();
      final result = pipeline.build(draft: draft);
      final assembly = assembler.asrFirst(
        draft: draft,
        result: result,
        usedForcedAlignment: false,
        hasSecondaryTranscript: false,
      );

      expect(assembly.items, hasLength(1));
      final item = assembly.items.single;
      expect(item.proposalIndex, 0);
      expect(item.proposedLine.text, '城池的灯一盏盏亮起啦啦');
      expect(item.proposedLine.startTime, const Duration(milliseconds: 1000));
      expect(item.proposedLine.endTime, const Duration(milliseconds: 5000));
      expect(item.absorbedSourceIndices, [1]);
      expect(item.extraProposedLines, isEmpty);
      expect(item.verdict, LyricProofreadReviewVerdict.amber);
      expect(item.proofreadReasons, contains(ProofreadReason.fragmentMerge));
      expect(item.originalLine!.text, mainLine.text);
      expect(item.hasChange, isTrue);
    });
  });

  group('composer applies merge proposals atomically', () {
    const composer = ProofreadDocumentComposer();

    LyricProofreadReviewItem mergeItem({
      required int proposalIndex,
      required LyricDocument draft,
    }) {
      final proposal = analyzer.proposeMerges(draft: draft).values.single;
      return LyricProofreadReviewItem(
        proposalIndex: proposalIndex,
        sourceIndex: 0,
        proposedLine: proposal.merged,
        absorbedSourceIndices: [proposal.absorbedIndex],
        originalLine: draft.lines[0],
        verdict: LyricProofreadReviewVerdict.amber,
        proofreadReasons: {ProofreadReason.fragmentMerge},
      );
    }

    test('accepting the item lands one merged row in place of both', () {
      final before = LyricDocument(
        language: 'zh',
        lines: [
          mainLine,
          fragmentLine,
          line('后一行', 5600, 6500, id: 'next'),
        ],
      );
      final items = [mergeItem(proposalIndex: 0, draft: pair())];
      final composed = composer.compose(
        before: before,
        proposalDocument: before,
        items: items,
        droppedItems: const [],
        selection: LyricProofreadSelection(
          acceptedProposalIndices: {0},
          restoredDraftIndices: {},
        ),
        effectiveStrategy: LyricSourceStrategy.asrFirst,
      );

      expect(composed.lines.map((line) => line.text), ['城池的灯一盏盏亮起啦啦', '后一行']);
      expect(composed.lines[0].id, 'main');
      expect(composed.lines[0].startTime, const Duration(milliseconds: 1000));
      expect(composed.lines[0].endTime, const Duration(milliseconds: 5000));
    });

    test('rejecting the item restores both rows whole in order', () {
      final before = pair();
      final items = [mergeItem(proposalIndex: 0, draft: before)];
      final composed = composer.compose(
        before: before,
        proposalDocument: before,
        items: items,
        droppedItems: const [],
        selection: LyricProofreadSelection(
          acceptedProposalIndices: {},
          restoredDraftIndices: {},
        ),
        effectiveStrategy: LyricSourceStrategy.asrFirst,
      );

      expect(composed.lines.map((line) => line.id), ['main', 'frag']);
      expect(composed.lines.map((line) => line.text), ['城池的灯一盏盏亮起', '啦啦']);
      expect(composed.lines[0].endTime, const Duration(milliseconds: 4000));
      expect(composed.lines[1].startTime, const Duration(milliseconds: 4300));
    });

    test(
      'an accepted merge does not leak the absorbed row through restore',
      () {
        final before = pair();
        final items = [mergeItem(proposalIndex: 0, draft: before)];
        final composed = composer.compose(
          before: before,
          proposalDocument: before,
          items: items,
          droppedItems: const [],
          selection: LyricProofreadSelection(
            acceptedProposalIndices: {0},
            restoredDraftIndices: {1},
          ),
          effectiveStrategy: LyricSourceStrategy.asrFirst,
        );

        expect(composed.lines.map((line) => line.text), ['城池的灯一盏盏亮起啦啦']);
      },
    );
  });
}
