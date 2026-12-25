import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/workbench/dual_asr_diff_workbench.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  group('DualAsrDiffWorkbench', () {
    test(
      'classifies identical, minor/major text diffs, timing drift, and single-engine rows',
      () {
        const whisper = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'Keep your eyes on the road',
              startTime: Duration(seconds: 10),
              endTime: Duration(seconds: 13),
            ),
            LyricLine(
              text: 'Your hands upon the wheel',
              startTime: Duration(seconds: 14),
              endTime: Duration(seconds: 17),
            ),
            LyricLine(
              text: 'Let it roll baby roll',
              startTime: Duration(seconds: 20),
              endTime: Duration(seconds: 23),
            ),
            LyricLine(
              text: 'Whisper hallucination extra line',
              startTime: Duration(seconds: 40),
              endTime: Duration(seconds: 43),
            ),
          ],
        );

        const qwen = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'Keep your eyes on the road',
              startTime: Duration(milliseconds: 10100),
              endTime: Duration(milliseconds: 13050),
            ),
            LyricLine(
              text: 'Your hands upon the wheel',
              startTime: Duration(milliseconds: 14600), // >350ms drift
              endTime: Duration(milliseconds: 17500),
            ),
            LyricLine(
              text: 'Let it roll maybe roll', // minor diff
              startTime: Duration(seconds: 20),
              endTime: Duration(seconds: 23),
            ),
            LyricLine(
              text: 'Qwen recovered chorus line',
              startTime: Duration(seconds: 55),
              endTime: Duration(seconds: 58),
            ),
          ],
        );

        const workbench = DualAsrDiffWorkbench();
        final report = workbench.compare(primary: whisper, secondary: qwen);

        expect(report.totalRows, 5);
        expect(report.identicalCount, 1);
        expect(report.timingDriftCount, 1);
        expect(report.minorDiffCount, 1);
        expect(report.primaryOnlyCount, 1);
        expect(report.secondaryOnlyCount, 1);
        expect(report.medianAbsStartDrift, isNotNull);

        // Adjudicate row 1 to secondary and apply.
        final adjudicated = report
            .withPick(1, DualAsrPick.secondary)
            .applyAdjudications(language: 'en');
        expect(adjudicated.lines, hasLength(5));
        expect(
          adjudicated.lines[1].startTime,
          const Duration(milliseconds: 14600),
        );

        // Verify zero overlaps in adjudicated document.
        for (var i = 1; i < adjudicated.lines.length; i++) {
          expect(
            adjudicated.lines[i].startTime >= adjudicated.lines[i - 1].endTime,
            isTrue,
          );
        }
      },
    );

    test('computes LCS token diffs accurately for CJK and English', () {
      final diff = DualAsrDiffWorkbench.diffTokenLists(
        DualAsrDiffWorkbench.tokenize('窗外的麻雀在电线杆上多嘴'),
        DualAsrDiffWorkbench.tokenize('窗外的麻雀在电线杆上斗嘴'),
      );
      expect(
        diff.where((t) => t.kind == WordDiffKind.removed).map((t) => t.text),
        ['多'],
      );
      expect(
        diff.where((t) => t.kind == WordDiffKind.added).map((t) => t.text),
        ['斗'],
      );
    });
  });
}
