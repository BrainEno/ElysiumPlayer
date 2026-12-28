import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/reference_lyric_input.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/reference_lyric_line.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_alignment_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/reference_alignment_review.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  testWidgets(
    'ReferenceAlignmentReviewSheet renders anchor coverage and gap badges',
    (tester) async {
      const document = LyricDocument(
        language: 'zh',
        lines: [
          LyricLine(
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 4),
            text: '夜空中最亮的星',
          ),
          LyricLine(
            startTime: Duration(seconds: 5),
            endTime: Duration(seconds: 8),
            text: '能否听清',
          ),
          LyricLine(
            startTime: Duration(seconds: 9),
            endTime: Duration(seconds: 12),
            text: '那仰望的人心底的孤独和叹息',
          ),
          LyricLine(
            startTime: Duration(seconds: 13),
            endTime: Duration(seconds: 15),
            text: '多余的副歌识别',
          ),
        ],
      );

      const alignment = LyricAlignmentResult(
        entries: [
          LyricAlignmentEntry(
            referenceIndex: 0,
            referenceText: '夜空中最亮的星',
            asrLineIndex: 0,
            similarity: 1.0,
            ambiguous: false,
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 4),
            referenceHasTimestamp: false,
            status: ReferenceLineAlignmentStatus.identical,
          ),
          LyricAlignmentEntry(
            referenceIndex: 1,
            referenceText: '能否听清啊',
            asrLineIndex: 1,
            similarity: 0.72,
            ambiguous: false,
            startTime: Duration(seconds: 5),
            endTime: Duration(seconds: 8),
            referenceHasTimestamp: false,
            status: ReferenceLineAlignmentStatus.lowConfidence,
          ),
          LyricAlignmentEntry(
            referenceIndex: 2,
            referenceText: '那仰望的人',
            asrLineIndex: 2,
            similarity: 0.6,
            ambiguous: false,
            startTime: Duration(seconds: 9),
            endTime: Duration(seconds: 12),
            referenceHasTimestamp: false,
            status: ReferenceLineAlignmentStatus.replace,
            structuralMismatch: true,
          ),
          LyricAlignmentEntry(
            referenceIndex: 3,
            referenceText: '每当我找不到存在的意义',
            asrLineIndex: null,
            similarity: 0.0,
            ambiguous: false,
            startTime: null,
            endTime: null,
            referenceHasTimestamp: false,
            status: ReferenceLineAlignmentStatus.missing,
          ),
        ],
        asrLines: [
          AsrLineAlignment(
            asrLineIndex: 0,
            status: AsrLineAlignmentStatus.matched,
            referenceIndex: 0,
            similarity: 1.0,
            ambiguous: false,
          ),
          AsrLineAlignment(
            asrLineIndex: 1,
            status: AsrLineAlignmentStatus.matched,
            referenceIndex: 1,
            similarity: 0.72,
            ambiguous: false,
          ),
          AsrLineAlignment(
            asrLineIndex: 2,
            status: AsrLineAlignmentStatus.matched,
            referenceIndex: 2,
            similarity: 0.6,
            ambiguous: false,
          ),
          AsrLineAlignment(
            asrLineIndex: 3,
            status: AsrLineAlignmentStatus.unmatched,
            referenceIndex: null,
            similarity: 0.0,
            ambiguous: false,
          ),
        ],
      );

      const input = ReferenceLyricInput(
        timed: false,
        format: 'txt',
        lines: [
          ReferenceLyricLine(text: '夜空中最亮的星'),
          ReferenceLyricLine(text: '能否听清啊'),
          ReferenceLyricLine(text: '那仰望的人'),
          ReferenceLyricLine(text: '每当我找不到存在的意义'),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReferenceAlignmentReviewSheet(
              document: document,
              alignment: alignment,
              input: input,
              manuallyEditedLineIndices: const {},
              timingUnavailableReason: null,
              minimumSimilarity: 0.8,
              timedLineCount: 0,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('reference-review:anchor-gap-summary')),
        findsOneWidget,
      );
      expect(find.textContaining('锚点段 1 组 · 覆盖率 25%'), findsOneWidget);
      expect(find.text('近音/同音 1'), findsOneWidget);
      expect(find.text('结构差异 1'), findsOneWidget);
      expect(find.text('参考漏行 1'), findsOneWidget);
      expect(find.text('ASR 多余 1'), findsOneWidget);
      expect(find.text('近音/同音差异'), findsOneWidget);
      expect(find.text('结构差异段'), findsOneWidget);
    },
  );
}
