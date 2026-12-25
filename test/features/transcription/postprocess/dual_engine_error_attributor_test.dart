import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/vocal_check_record.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_activity.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/postprocess/dual_engine_error_attributor.dart';

void main() {
  group('DualEngineErrorAttributor', () {
    const profile = VocalActivityProfile(
      duration: Duration(seconds: 40),
      referenceDb: -12,
      floorDb: -60,
      thresholdDb: -40,
      regions: [
        LyricVocalCheckSpan(Duration(seconds: 2), Duration(seconds: 5)),
        LyricVocalCheckSpan(Duration(seconds: 6), Duration(seconds: 9)),
        LyricVocalCheckSpan(Duration(seconds: 12), Duration(seconds: 15)),
        LyricVocalCheckSpan(Duration(seconds: 18), Duration(seconds: 21)),
      ],
    );

    test(
      'attributes vocal separation loss, ASR omission, substitution, timeline drift, and bleed hallucinations accurately',
      () {
        const reference = LyricDocument(
          language: 'en',
          lines: [
            // 0: Clean match
            LyricLine(
              text: 'Keep your eyes on the road',
              startTime: Duration(seconds: 2),
              endTime: Duration(seconds: 5),
            ),
            // 1: Mix got it, separated vocal lost it -> vocalSeparationLoss
            LyricLine(
              text: 'Your hands upon the wheel',
              startTime: Duration(seconds: 6),
              endTime: Duration(seconds: 9),
            ),
            // 2: Voiced stem present, omitted by both -> asrOmission
            LyricLine(
              text: 'Going to the roadhouse',
              startTime: Duration(seconds: 12),
              endTime: Duration(seconds: 15),
            ),
            // 3: Accurate text, drifted by 900ms -> timelineDrift
            LyricLine(
              text: 'Gonna have a real good time',
              startTime: Duration(seconds: 18),
              endTime: Duration(seconds: 21),
            ),
          ],
        );

        const mixBaseline = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'Keep your eyes on the road',
              startTime: Duration(seconds: 2),
              endTime: Duration(seconds: 5),
            ),
            LyricLine(
              text: 'Your hands upon the wheel',
              startTime: Duration(seconds: 6),
              endTime: Duration(seconds: 9),
            ),
            LyricLine(
              text: 'Gonna have a real good time',
              startTime: Duration(seconds: 18),
              endTime: Duration(seconds: 21),
            ),
          ],
        );

        const hypothesis = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'Keep your eyes on the road',
              startTime: Duration(milliseconds: 2100),
              endTime: Duration(milliseconds: 5100),
            ),
            LyricLine(
              text: 'oh yeah',
              startTime: Duration(seconds: 6),
              endTime: Duration(seconds: 9),
            ),
            LyricLine(
              text: 'Gonna have a real good time',
              startTime: Duration(milliseconds: 18900),
              endTime: Duration(milliseconds: 21900),
            ),
            // Extra hallucination in unvoiced solo [28s, 32s]
            LyricLine(
              text: 'Thanks for watching',
              startTime: Duration(seconds: 28),
              endTime: Duration(seconds: 32),
            ),
          ],
        );

        const attributor = DualEngineErrorAttributor();
        final report = attributor.attribute(
          trackLabel: 'Roadhouse Blues',
          reference: reference,
          hypothesis: hypothesis,
          mixBaseline: mixBaseline,
          vocalProfile: profile,
        );

        expect(
          report.lineRecords[0].category,
          ErrorAttributionCategory.cleanMatch,
        );
        expect(
          report.lineRecords[1].category,
          ErrorAttributionCategory.vocalSeparationLoss,
        );
        expect(
          report.lineRecords[2].category,
          ErrorAttributionCategory.asrOmission,
        );
        expect(
          report.lineRecords[3].category,
          ErrorAttributionCategory.timelineDrift,
        );
        expect(report.unmatchedHypotheses, hasLength(1));
        expect(
          report.unmatchedHypotheses.single.category,
          ErrorAttributionCategory.instrumentalBleedHallucination,
        );

        final markdown = report.toMarkdown();
        expect(markdown, contains('Roadhouse Blues'));
        expect(markdown, contains('vocalSeparationLoss'));
        expect(report.toJson()['referenceLineCount'], 4);
      },
    );
  });
}
