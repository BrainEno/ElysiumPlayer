import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/reference_lyric_input.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/reference_lyric_line.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_alignment_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/reference_alignment_review.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  testWidgets(
    'ReferenceAlignmentReviewSheet filters by gap kind and needs-review while preserving selections',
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
            text: '能否听清呢',
          ),
          LyricLine(
            startTime: Duration(seconds: 9),
            endTime: Duration(seconds: 12),
            text: '那仰望的人心底的孤独和叹息',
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
            similarity: 0.88,
            ambiguous: false,
            startTime: Duration(seconds: 5),
            endTime: Duration(seconds: 8),
            referenceHasTimestamp: false,
            status: ReferenceLineAlignmentStatus.replace,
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
            similarity: 0.88,
            ambiguous: false,
          ),
          AsrLineAlignment(
            asrLineIndex: 2,
            status: AsrLineAlignmentStatus.matched,
            referenceIndex: 2,
            similarity: 0.6,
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
        const MaterialApp(
          home: Scaffold(
            body: ReferenceAlignmentReviewSheet(
              document: document,
              alignment: alignment,
              input: input,
              manuallyEditedLineIndices: {},
              timingUnavailableReason: null,
              minimumSimilarity: 0.8,
              timedLineCount: 0,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Default view shows safe, uncertain, and missing sections.
      expect(find.textContaining('可安全批量采纳（1）'), findsOneWidget);
      expect(find.textContaining('需逐行确认：低置信 / 歧义 / 结构差异（1）'), findsOneWidget);
      expect(find.textContaining('补全漏行：参考有、草稿无（1）'), findsOneWidget);
      // Safe entry (referenceIndex 1) is pre-selected -> footer reports "已选 1 行".
      expect(find.textContaining('已选 1 行'), findsOneWidget);

      // Filter: 仅看需复核 -> hides safe entry, keeps uncertain entry.
      await tester.tap(
        find.byKey(const ValueKey('reference-review:filter:needs-review')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('可安全批量采纳'), findsNothing);
      expect(find.textContaining('需逐行确认：低置信 / 歧义 / 结构差异（1）'), findsOneWidget);
      // Selection count in footer is preserved across filter changes.
      expect(find.textContaining('已选 1 行'), findsOneWidget);

      // Filter: 参考漏行 -> shows only missing section.
      await tester.tap(
        find.byKey(const ValueKey('reference-review:filter:missing-in-asr')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('可安全批量采纳'), findsNothing);
      expect(find.textContaining('需逐行确认'), findsNothing);
      expect(find.textContaining('补全漏行：参考有、草稿无（1）'), findsOneWidget);
      expect(find.textContaining('已选 1 行'), findsOneWidget);

      // Filter: 结构差异 -> shows only structural mismatch entry.
      await tester.tap(
        find.byKey(
          const ValueKey('reference-review:filter:structural-mismatch'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('可安全批量采纳'), findsNothing);
      expect(find.textContaining('需逐行确认：低置信 / 歧义 / 结构差异（1）'), findsOneWidget);
      expect(find.textContaining('补全漏行'), findsNothing);

      // Tap active filter again -> toggles back to 全部.
      await tester.tap(
        find.byKey(
          const ValueKey('reference-review:filter:structural-mismatch'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('可安全批量采纳（1）'), findsOneWidget);
      expect(find.textContaining('需逐行确认：低置信 / 歧义 / 结构差异（1）'), findsOneWidget);
      expect(find.textContaining('补全漏行：参考有、草稿无（1）'), findsOneWidget);
    },
  );
}
