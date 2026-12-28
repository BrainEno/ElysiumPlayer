import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/lyric_anchor_gap_analyzer.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_alignment_service.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  test(
    'partitions alignment into anchor runs and classified honest/sound-alike gaps',
    () {
      final draft = LyricDocument(
        language: 'zh',
        lines: const [
          LyricLine(
            startTime: Duration(seconds: 10),
            endTime: Duration(seconds: 14),
            text: '故事的小黄花',
          ),
          LyricLine(
            startTime: Duration(seconds: 15),
            endTime: Duration(seconds: 19),
            text: '从出生那年就飘着',
          ),
          LyricLine(
            startTime: Duration(seconds: 20),
            endTime: Duration(seconds: 24),
            text: '童年的当秋千',
          ),
          LyricLine(
            startTime: Duration(seconds: 30),
            endTime: Duration(seconds: 33),
            text: '啊哈哈幻觉行',
          ),
        ],
      );

      final alignment = LyricAlignmentResult(
        entries: const [
          LyricAlignmentEntry(
            referenceIndex: 0,
            referenceText: '[前奏]',
            asrLineIndex: null,
            similarity: 0,
            startTime: null,
            endTime: null,
            referenceHasTimestamp: false,
            ambiguous: false,
            status: ReferenceLineAlignmentStatus.missing,
          ),
          LyricAlignmentEntry(
            referenceIndex: 1,
            referenceText: '故事的小黄花',
            asrLineIndex: 0,
            similarity: 1.0,
            startTime: Duration(seconds: 10),
            endTime: Duration(seconds: 14),
            referenceHasTimestamp: false,
            ambiguous: false,
            status: ReferenceLineAlignmentStatus.identical,
          ),
          LyricAlignmentEntry(
            referenceIndex: 2,
            referenceText: '从出生那年就飘着',
            asrLineIndex: 1,
            similarity: 1.0,
            startTime: Duration(seconds: 15),
            endTime: Duration(seconds: 19),
            referenceHasTimestamp: false,
            ambiguous: false,
            status: ReferenceLineAlignmentStatus.identical,
          ),
          LyricAlignmentEntry(
            referenceIndex: 3,
            referenceText: '童年的荡秋千',
            asrLineIndex: 2,
            similarity: 0.72,
            startTime: Duration(seconds: 20),
            endTime: Duration(seconds: 24),
            referenceHasTimestamp: false,
            ambiguous: false,
            status: ReferenceLineAlignmentStatus.lowConfidence,
          ),
          LyricAlignmentEntry(
            referenceIndex: 4,
            referenceText: '随记忆一直晃到现在',
            asrLineIndex: null,
            similarity: 0.0,
            startTime: null,
            endTime: null,
            referenceHasTimestamp: false,
            ambiguous: false,
            status: ReferenceLineAlignmentStatus.missing,
          ),
        ],
        asrLines: const [
          AsrLineAlignment(
            asrLineIndex: 0,
            referenceIndex: 1,
            similarity: 1.0,
            ambiguous: false,
            status: AsrLineAlignmentStatus.matched,
          ),
          AsrLineAlignment(
            asrLineIndex: 1,
            referenceIndex: 2,
            similarity: 1.0,
            ambiguous: false,
            status: AsrLineAlignmentStatus.matched,
          ),
          AsrLineAlignment(
            asrLineIndex: 2,
            referenceIndex: 3,
            similarity: 0.72,
            ambiguous: false,
            status: AsrLineAlignmentStatus.lowConfidence,
          ),
          AsrLineAlignment(
            asrLineIndex: 3,
            referenceIndex: null,
            similarity: 0.0,
            ambiguous: false,
            status: AsrLineAlignmentStatus.unmatched,
          ),
        ],
      );

      final report = const LyricAnchorGapAnalyzer().analyze(
        draft: draft,
        alignment: alignment,
      );

      expect(report.skippedAnnotationCount, 1);
      expect(report.anchorRuns.length, 1);
      expect(report.anchoredLineCount, 2);
      expect(report.anchorRuns.first.asrLineIndices, [0, 1]);
      expect(report.gaps.length, 3);
      expect(report.honestGapCount, 2);

      expect(report.gaps[0].kind, LyricGapKind.soundAlike);
      expect(report.gaps[0].honestGap, isFalse);
      expect(report.gaps[1].kind, LyricGapKind.missingInAsr);
      expect(report.gaps[1].honestGap, isTrue);
      expect(report.gaps[2].kind, LyricGapKind.extraInAsr);
      expect(report.gaps[2].honestGap, isTrue);

      final json = report.toSummaryJson();
      expect(json['anchorRunCount'], 1);
      expect(json['anchoredLineCount'], 2);
      expect(json['gapCount'], 3);
      expect(json['honestGapCount'], 2);
      expect(json['skippedAnnotationCount'], 1);
    },
  );
}
