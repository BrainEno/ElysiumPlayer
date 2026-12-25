import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_activity.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/postprocess/timeline_overlap_and_gap_resolver.dart';

void main() {
  group('TimelineOverlapAndGapResolver', () {
    test(
      'eliminates all line overlaps, inversions, negative starts, and out-of-bounds words',
      () {
        const dirty = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: '   ',
              startTime: Duration(milliseconds: 100),
              endTime: Duration(milliseconds: 500),
            ),
            LyricLine(
              text: 'Second out of order',
              startTime: Duration(milliseconds: 4200),
              endTime: Duration(milliseconds: 7000),
              confidence: 90,
            ),
            LyricLine(
              text: 'First with negative start and overlapping end',
              startTime: Duration(milliseconds: -200),
              endTime: Duration(milliseconds: 4800),
              confidence: 70,
              words: [
                LyricWordTiming(
                  text: 'First',
                  start: Duration(milliseconds: -100),
                  end: Duration(milliseconds: 2000),
                ),
                LyricWordTiming(
                  text: 'end',
                  start: Duration(milliseconds: 1800),
                  end: Duration(milliseconds: 5500),
                ),
              ],
            ),
            LyricLine(
              text: 'Inverted duration line',
              startTime: Duration(milliseconds: 8000),
              endTime: Duration(milliseconds: 7500),
            ),
          ],
        );

        const resolver = TimelineOverlapAndGapResolver(
          config: TimelineSanitizationConfig(
            minInterLineGap: Duration(milliseconds: 20),
            overlapStrategy: OverlapSplitStrategy.confidenceWeighted,
          ),
        );
        final result = resolver.sanitize(dirty);

        expect(result.before.isClean, isFalse);
        expect(result.before.negativeStartCount, 1);
        expect(result.before.invertedLineCount, 1);
        expect(result.before.unsortedPairCount, 1);

        expect(result.after.isClean, isTrue);
        expect(result.after.overlapCount, 0);
        expect(result.after.invertedLineCount, 0);
        expect(result.after.negativeStartCount, 0);
        expect(result.after.outOfBoundsWordCount, 0);
        expect(result.after.overlappingWordPairCount, 0);
        expect(result.droppedBlankLineCount, 1);
        expect(result.repairedInvertedLineCount, 1);
        expect(result.resolvedOverlaps, hasLength(1));
        expect(result.document.lines, hasLength(3));
      },
    );

    test(
      'splits overlaps at quietest vocal energy frame when envelope is provided',
      () {
        final rms = List<double>.filled(500, 0.25);
        rms[190] = 0.005;
        final envelope = VocalEnergyEnvelope(
          frameLength: const Duration(milliseconds: 20),
          frameRms: rms,
        );

        const doc = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'Line A',
              startTime: Duration(milliseconds: 1000),
              endTime: Duration(milliseconds: 4200),
            ),
            LyricLine(
              text: 'Line B',
              startTime: Duration(milliseconds: 3400),
              endTime: Duration(milliseconds: 6000),
            ),
          ],
        );

        const resolver = TimelineOverlapAndGapResolver(
          config: TimelineSanitizationConfig(
            minInterLineGap: Duration(milliseconds: 20),
            overlapStrategy: OverlapSplitStrategy.energyMinimum,
          ),
        );
        final result = resolver.sanitize(doc, envelope: envelope);

        expect(result.after.overlapCount, 0);
        expect(result.resolvedOverlaps, hasLength(1));
        final rec = result.resolvedOverlaps.single;
        expect(rec.strategyUsed, OverlapSplitStrategy.energyMinimum);
        expect(rec.splitPoint.inMilliseconds, closeTo(3800, 25));
        expect(
          result.document.lines[0].endTime.inMilliseconds,
          closeTo(3790, 25),
        );
        expect(
          result.document.lines[1].startTime.inMilliseconds,
          closeTo(3810, 25),
        );
      },
    );

    test('bridges micro-gaps when bridgeMicroGapThreshold is configured', () {
      const doc = LyricDocument(
        language: 'en',
        lines: [
          LyricLine(
            text: 'Line A',
            startTime: Duration(milliseconds: 1000),
            endTime: Duration(milliseconds: 3000),
          ),
          LyricLine(
            text: 'Line B',
            startTime: Duration(milliseconds: 3045),
            endTime: Duration(milliseconds: 5000),
          ),
        ],
      );

      const resolver = TimelineOverlapAndGapResolver(
        config: TimelineSanitizationConfig(
          minInterLineGap: Duration(milliseconds: 15),
          bridgeMicroGapThreshold: Duration(milliseconds: 60),
        ),
      );
      final result = resolver.sanitize(doc);

      expect(result.bridgedMicroGapCount, 1);
      expect(
        result.document.lines[1].startTime - result.document.lines[0].endTime,
        const Duration(milliseconds: 15),
      );
      expect(result.after.isClean, isTrue);
    });
  });
}
