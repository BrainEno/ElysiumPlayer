import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/vocal_check_record.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_activity.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/postprocess/acoustic_confidence_recalibrator.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/postprocess/lyric_hallucination_and_bleed_guard.dart';

void main() {
  const reliableProfile = VocalActivityProfile(
    duration: Duration(seconds: 30),
    referenceDb: -12,
    floorDb: -58,
    thresholdDb: -40,
    regions: [
      LyricVocalCheckSpan(Duration(seconds: 2), Duration(seconds: 6)),
      LyricVocalCheckSpan(Duration(seconds: 15), Duration(seconds: 20)),
    ],
  );

  group('AcousticConfidenceRecalibrator', () {
    test(
      'penalizes unvoiced lines, boosts strongly voiced lines, and preserves unscored contract',
      () {
        const doc = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'Keep your eyes on the road',
              startTime: Duration(seconds: 2),
              endTime: Duration(seconds: 5),
              confidence: 86,
            ),
            LyricLine(
              text: 'Phantom guitar bleed lyric',
              startTime: Duration(seconds: 7),
              endTime: Duration(seconds: 11),
              confidence: 82,
            ),
            LyricLine(
              text: 'Unscored unvoiced line',
              startTime: Duration(seconds: 11),
              endTime: Duration(seconds: 14),
              confidence: unscoredConfidencePlaceholder,
              confidenceSource: LyricConfidenceSource.unscored,
            ),
          ],
        );

        const recalibrator = AcousticConfidenceRecalibrator();
        final result = recalibrator.recalibrate(
          document: doc,
          vocalProfile: reliableProfile,
        );

        expect(result.usedVocalProfile, isTrue);
        expect(result.unvoicedLineCount, 2);
        expect(result.highPriorityCount, 2);

        expect(result.document.lines[0].confidence, 90);
        expect(
          result.document.lines[0].confidenceSource,
          LyricConfidenceSource.heuristic,
        );
        expect(
          result.assessments[0].reviewPriority,
          ProofreadReviewPriority.none,
        );

        expect(result.document.lines[1].confidence, lessThan(55));
        expect(
          result.assessments[1].flags,
          contains(AcousticDiagnosticFlag.unvoicedSpan),
        );
        expect(
          result.assessments[1].reviewPriority,
          ProofreadReviewPriority.high,
        );

        expect(
          result.document.lines[2].confidenceSource,
          LyricConfidenceSource.unscored,
        );
        expect(
          result.document.lines[2].confidence,
          unscoredConfidencePlaceholder,
        );
        expect(
          result.assessments[2].reviewPriority,
          ProofreadReviewPriority.high,
        );
        expect(result.prioritizedReviewOrder, containsAll([1, 2]));
      },
    );

    test('flags abnormally fast CJK pacing and decoder repetition', () {
      const doc = LyricDocument(
        language: 'zh',
        lines: [
          LyricLine(
            text: '一二三四五六七八九十十一十二',
            startTime: Duration(seconds: 2),
            endTime: Duration(seconds: 3),
            confidence: 85,
          ),
          LyricLine(
            text: 'baby baby baby baby baby baby',
            startTime: Duration(seconds: 15),
            endTime: Duration(seconds: 18),
            confidence: 80,
          ),
        ],
      );

      final result = const AcousticConfidenceRecalibrator().recalibrate(
        document: doc,
        vocalProfile: reliableProfile,
      );

      expect(result.assessments[0].isCjkDominant, isTrue);
      expect(
        result.assessments[0].flags,
        contains(AcousticDiagnosticFlag.abnormallyFastRate),
      );
      expect(
        result.assessments[1].flags,
        contains(AcousticDiagnosticFlag.suspiciousRepetition),
      );
      expect(
        result.assessments[1].reviewPriority,
        ProofreadReviewPriority.high,
      );
    });
  });

  group('LyricHallucinationAndBleedGuard', () {
    test(
      'drops boilerplate, non-vocal annotations, echoes, and unvoiced ghosts while protecting high-confidence vocals',
      () {
        const doc = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: '[Music]',
              startTime: Duration(seconds: 0),
              endTime: Duration(seconds: 2),
            ),
            LyricLine(
              text: 'Well I woke up this morning',
              startTime: Duration(seconds: 2),
              endTime: Duration(seconds: 5),
              confidence: 92,
            ),
            LyricLine(
              text: 'Well I woke up this morning',
              startTime: Duration(milliseconds: 5100),
              endTime: Duration(milliseconds: 5700),
              confidence: 70,
            ),
            LyricLine(
              text: 'Thanks for watching please subscribe',
              startTime: Duration(seconds: 6),
              endTime: Duration(seconds: 8),
              confidence: 95,
            ),
            LyricLine(
              text: 'Unvoiced low confidence bleed',
              startTime: Duration(seconds: 9),
              endTime: Duration(seconds: 12),
              confidence: 65,
            ),
            LyricLine(
              text: 'Protected whispered vocal',
              startTime: Duration(seconds: 12),
              endTime: Duration(seconds: 14),
              confidence: 92,
            ),
          ],
        );

        const guard = LyricHallucinationAndBleedGuard();
        final result = guard.inspect(
          document: doc,
          vocalProfile: reliableProfile,
        );

        expect(result.flaggedCount, 4);
        expect(result.document.lines, hasLength(2));
        expect(result.document.lines[0].text, 'Well I woke up this morning');
        expect(result.document.lines[1].text, 'Protected whispered vocal');
        expect(
          result.countByReason(HallucinationFlagReason.nonVocalAnnotation),
          1,
        );
        expect(
          result.countByReason(HallucinationFlagReason.chunkBoundaryEcho),
          1,
        );
        expect(
          result.countByReason(HallucinationFlagReason.subtitleBoilerplate),
          1,
        );
        expect(
          result.countByReason(
            HallucinationFlagReason.unvoicedInstrumentalGhost,
          ),
          1,
        );
      },
    );

    test(
      'downgradeConfidence mode preserves lines with reduced confidence',
      () {
        const doc = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'Subtitles by Amara.org',
              startTime: Duration(seconds: 2),
              endTime: Duration(seconds: 4),
              confidence: 90,
            ),
          ],
        );

        const guard = LyricHallucinationAndBleedGuard(
          config: HallucinationGuardConfig(
            mode: HallucinationGuardMode.downgradeConfidence,
            downgradedConfidence: 18,
          ),
        );
        final result = guard.inspect(document: doc);

        expect(result.flaggedCount, 1);
        expect(result.document.lines, hasLength(1));
        expect(result.document.lines.single.confidence, 18);
        expect(
          result.document.lines.single.confidenceSource,
          LyricConfidenceSource.heuristic,
        );
      },
    );
  });
}
