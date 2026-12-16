// T5 重新分行提案（asrFirst）测试：分析器启发、管线携带、装配映射、
// 合成原子应用/拒绝回退。
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/asr_first_pipeline.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/lyric_line_break_analyzer.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_document_composer.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_result.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_review_assembler.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_review_proposal.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_strategy_selector.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

import 'shared_proofread_pipeline_invariants.dart';

void main() {
  const analyzer = LyricLineBreakAnalyzer();

  LyricWordTiming word(String text, int start, int end) => LyricWordTiming(
    text: text,
    start: Duration(milliseconds: start),
    end: Duration(milliseconds: end),
  );

  LyricLine line(
    String text,
    int start,
    int end, {
    List<LyricWordTiming> words = const [],
    String? id,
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

  // 20 字行文本，词序逐词回配；唯一合格停顿在「今天天气真的|很好我们」
  // 之间（900ms → 1600ms，700ms）。
  final splitLine = line(
    '今天天气真的很好我们出去走走吧别待在家里',
    0,
    4000,
    words: [
      word('今天天气真的', 0, 900),
      word('很好我们', 1600, 2500),
      word('出去走走吧', 2550, 3100),
      word('别待在家里', 3650, 4000),
    ],
    id: 'origin',
    isChorus: true,
  );

  group('LyricLineBreakAnalyzer', () {
    test('splits at the qualifying internal pause with timed halves', () {
      final split = analyzer.proposeSplit(splitLine);
      expect(split, isNotNull);
      expect(split!.first.text, '今天天气真的');
      expect(split.second.text, '很好我们出去走走吧别待在家里');
      expect(split.first.startTime, Duration.zero);
      expect(split.first.endTime, const Duration(milliseconds: 900));
      expect(split.second.startTime, const Duration(milliseconds: 1600));
      expect(split.second.endTime, const Duration(milliseconds: 4000));
      // I1/I2 形状：前半 end ≤ 后半 start，两侧 ≥ 0.30s。
      expect(split.first.endTime <= split.second.startTime, isTrue);
      expect(
        split.first.endTime - split.first.startTime >=
            const Duration(milliseconds: 300),
        isTrue,
      );
      expect(
        split.second.endTime - split.second.startTime >=
            const Duration(milliseconds: 300),
        isTrue,
      );
      // 词级时序随行拆分，不带 id，不继承行身份。
      expect(split.first.words.map((word) => word.text), ['今天天气真的']);
      expect(split.second.words.map((word) => word.text), [
        '很好我们',
        '出去走走吧',
        '别待在家里',
      ]);
      expect(split.first.id, isNull);
      expect(split.second.id, isNull);
      expect(split.first.isChorus, isTrue);
      expect(split.second.isChorus, isTrue);
    });

    test('absorbs trailing separators into the first half', () {
      final withComma = line(
        '今天天气真的，很好我们出去走走吧别待在家里',
        0,
        4000,
        words: [
          word('今天天气真的', 0, 900),
          word('很好我们', 1600, 2500),
          word('出去走走吧', 2550, 3100),
          word('别待在家里', 3650, 4000),
        ],
      );
      final split = analyzer.proposeSplit(withComma);
      expect(split, isNotNull);
      expect(split!.first.text, '今天天气真的，');
      expect(split.second.text, '很好我们出去走走吧别待在家里');
    });

    test('prefers the qualifying pause nearest the text middle', () {
      final twoGaps = line(
        '今天天气真的很好我们出去走走吧别待在家里',
        0,
        4000,
        words: [
          word('今天天气真的', 0, 900),
          word('很好我们出去', 1600, 2500),
          word('走走吧别待在家里', 3300, 4000),
        ],
      );
      final split = analyzer.proposeSplit(twoGaps);
      expect(split, isNotNull);
      // 两处停顿（700ms 与 800ms）都合格，中点偏好落在更居中的第二处。
      expect(split!.first.text, '今天天气真的很好我们出去');
      expect(split.second.text, '走走吧别待在家里');
    });

    test('rejects when words cannot be matched back to the text', () {
      final unmatched = line(
        '今天天气真的很好我们出去走走吧别待在家里',
        0,
        4000,
        words: [
          word('寻词失败', 0, 900),
          word('很好我们', 1600, 2500),
          word('出去走走吧', 2550, 3100),
          word('别待在家里', 3650, 4000),
        ],
      );
      expect(analyzer.proposeSplit(unmatched), isNull);
    });

    test('rejects without words, with one word, or on short text', () {
      expect(analyzer.proposeSplit(line('短句', 0, 4000)), isNull);
      expect(
        analyzer.proposeSplit(
          line('今天天气真的', 0, 4000, words: [word('今天天气真的', 0, 4000)]),
        ),
        isNull,
      );
      expect(
        analyzer.proposeSplit(
          line(
            '短行文本',
            0,
            4000,
            words: [word('短行', 0, 900), word('文本', 1600, 4000)],
          ),
        ),
        isNull,
      );
    });

    test('rejects when every pause is below the gap threshold', () {
      final noGap = line(
        '今天天气真的很好我们出去走走吧别待在家里',
        0,
        4000,
        words: [
          word('今天天气真的', 0, 900),
          word('很好我们', 1200, 2100),
          word('出去走走吧', 2150, 2700),
          word('别待在家里', 2750, 4000),
        ],
      );
      expect(analyzer.proposeSplit(noGap), isNull);
    });

    test('rejects when either half would be shorter than the floors', () {
      final shortChars = line(
        '今天天气真的很好我们出去走走吧',
        0,
        4000,
        words: [
          word('今天天气真的很好我们出去走走', 0, 900),
          word('吧', 1600, 4000),
        ],
      );
      expect(analyzer.proposeSplit(shortChars), isNull);

      final shortDuration = line(
        '今天天气真的很好我们出去走走吧别待在家里',
        0,
        4000,
        words: [
          word('今天天气真的', 0, 200),
          word('很好我们出去走走吧别待在家里', 900, 4000),
        ],
      );
      expect(analyzer.proposeSplit(shortDuration), isNull);
    });
  });

  group('asrFirst pipeline carries split proposals as review data', () {
    const pipeline = AsrFirstPipeline();

    test('marks the row amber with the split proposal and reason', () {
      final draft = LyricDocument(
        language: 'zh',
        lines: [
          line('短句', 0, 1000, words: [word('短句', 0, 1000)]),
          splitLine,
        ],
      );
      final originalSnapshot = snapshotLyricDocument(draft);
      final result = pipeline.build(draft: draft);

      final row = result.lines[1];
      expect(row.splitProposal, isNotNull);
      expect(row.reasons, contains(ProofreadReason.lineBreakSplit));
      expect(row.verdict, ProofreadVerdict.amber);
      // 结构性提案不动 proposedDocument：仍逐字保留草稿行。
      expect(result.proposedDocument.lines[1].text, splitLine.text);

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

    test('never proposes splits on protected rows', () {
      final draft = LyricDocument(language: 'zh', lines: [splitLine]);
      final result = pipeline.build(draft: draft, protectedDraftIndices: {0});
      final row = result.lines[0];
      expect(row.splitProposal, isNull);
      expect(row.verdict, ProofreadVerdict.locked);
      expect(row.reasons, isNot(contains(ProofreadReason.lineBreakSplit)));
    });
  });

  group('assembler maps splits to atomic review items', () {
    test('attaches the second half as extra proposed lines', () {
      const assembler = ProofreadReviewAssembler();
      const pipeline = AsrFirstPipeline();
      final draft = LyricDocument(language: 'zh', lines: [splitLine]);
      final result = pipeline.build(draft: draft);
      final assembly = assembler.asrFirst(
        draft: draft,
        result: result,
        usedForcedAlignment: false,
        hasSecondaryTranscript: false,
      );

      final item = assembly.items.single;
      expect(item.extraProposedLines, hasLength(1));
      expect(item.proposedLine.text, '今天天气真的');
      expect(
        item.extraProposedLines.single.text,
        '很好我们出去走走吧别待在家里',
      );
      expect(item.verdict, LyricProofreadReviewVerdict.amber);
      expect(item.proofreadReasons, contains(ProofreadReason.lineBreakSplit));
      expect(item.originalLine!.text, splitLine.text);
      expect(item.hasChange, isTrue);
    });
  });

  group('composer applies split proposals atomically', () {
    const composer = ProofreadDocumentComposer();

    LyricProofreadReviewItem splitItem({
      required int proposalIndex,
      required int sourceIndex,
      required LyricLine original,
    }) {
      final split = analyzer.proposeSplit(original);
      return LyricProofreadReviewItem(
        proposalIndex: proposalIndex,
        sourceIndex: sourceIndex,
        proposedLine: split!.first,
        extraProposedLines: [split.second],
        originalLine: original,
        verdict: LyricProofreadReviewVerdict.amber,
        proofreadReasons: {ProofreadReason.lineBreakSplit},
      );
    }

    test('accepting the item inserts both halves in place', () {
      final before = LyricDocument(
        language: 'zh',
        lines: [
          splitLine,
          line('后一行', 4100, 5000, id: 'next'),
        ],
      );
      final items = [
        splitItem(proposalIndex: 0, sourceIndex: 0, original: before.lines[0]),
      ];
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

      expect(composed.lines.map((line) => line.text), [
        '今天天气真的',
        '很好我们出去走走吧别待在家里',
        '后一行',
      ]);
      expect(composed.lines[0].endTime, const Duration(milliseconds: 900));
      expect(composed.lines[1].startTime, const Duration(milliseconds: 1600));
    });

    test('rejecting the item restores the original line whole', () {
      final before = LyricDocument(language: 'zh', lines: [splitLine]);
      final items = [
        splitItem(proposalIndex: 0, sourceIndex: 0, original: splitLine),
      ];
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

      expect(composed.lines.map((line) => line.text), [splitLine.text]);
      expect(composed.lines.single.startTime, splitLine.startTime);
      expect(composed.lines.single.endTime, splitLine.endTime);
    });
  });
}
