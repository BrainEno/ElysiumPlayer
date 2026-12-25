import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_activity.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/postprocess/vocal_envelope_boundary_snapper.dart';

VocalEnergyEnvelope _buildEnvelope({
  required int totalSeconds,
  required List<(double startSec, double endSec, double rms)> voicedSpans,
  double floorRms = 0.002,
  int frameMs = 20,
}) {
  final frameCount = (totalSeconds * 1000) ~/ frameMs;
  final rms = List<double>.filled(frameCount, floorRms);
  for (final span in voicedSpans) {
    final from = ((span.$1 * 1000) ~/ frameMs).clamp(0, frameCount);
    final to = ((span.$2 * 1000) ~/ frameMs).clamp(0, frameCount);
    for (var i = from; i < to; i++) {
      rms[i] = span.$3;
    }
  }
  return VocalEnergyEnvelope(
    frameLength: Duration(milliseconds: frameMs),
    frameRms: rms,
  );
}

void main() {
  group('VocalEnvelopeBoundarySnapper', () {
    test('trims leading and trailing silence and remaps word timings', () {
      // Singing occurs cleanly at [2.4s, 5.2s]. ASR line spans [2.0s, 5.7s].
      final envelope = _buildEnvelope(
        totalSeconds: 10,
        voicedSpans: const [(2.4, 5.2, 0.25)],
      );
      const doc = LyricDocument(
        language: 'en',
        lines: [
          LyricLine(
            text: 'Keep your eyes on the road',
            startTime: Duration(milliseconds: 2000),
            endTime: Duration(milliseconds: 5700),
            words: [
              LyricWordTiming(
                text: 'Keep',
                start: Duration(milliseconds: 2000),
                end: Duration(milliseconds: 2800),
              ),
              LyricWordTiming(
                text: 'road',
                start: Duration(milliseconds: 4900),
                end: Duration(milliseconds: 5700),
              ),
            ],
          ),
        ],
      );

      const snapper = VocalEnvelopeBoundarySnapper();
      final result = snapper.snapDocument(document: doc, envelope: envelope);

      expect(result.skippedBecauseUnreliableProfile, isFalse);
      expect(result.modifiedLineCount, 1);
      final snapped = result.document.lines.single;
      final rec = result.records.single;

      expect(rec.startAction, BoundarySnapAction.trimmedLeadingSilence);
      expect(rec.endAction, BoundarySnapAction.trimmedTrailingSilence);
      expect(snapped.startTime.inMilliseconds, greaterThan(2200));
      expect(snapped.startTime.inMilliseconds, lessThanOrEqualTo(2420));
      expect(snapped.endTime.inMilliseconds, lessThan(5450));
      expect(snapped.endTime.inMilliseconds, greaterThanOrEqualTo(5180));
      expect(rec.voicedRatioAfter, greaterThan(rec.voicedRatioBefore));
      expect(rec.wordsRemapped, isTrue);
      expect(
        snapped.words.first.start,
        greaterThanOrEqualTo(snapped.startTime),
      );
      expect(snapped.words.last.end, lessThanOrEqualTo(snapped.endTime));
    });

    test(
      'pulls start earlier to onset and extends end to sustained vocal decay',
      () {
        final envelope = _buildEnvelope(
          totalSeconds: 10,
          voicedSpans: const [(2.8, 6.3, 0.28)],
        );
        const doc = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'Let it roll baby roll',
              startTime: Duration(milliseconds: 3050),
              endTime: Duration(milliseconds: 6000),
            ),
          ],
        );

        const snapper = VocalEnvelopeBoundarySnapper();
        final result = snapper.snapDocument(document: doc, envelope: envelope);
        final rec = result.records.single;
        final snapped = result.document.lines.single;

        expect(rec.startAction, BoundarySnapAction.pulledEarlierToOnset);
        expect(rec.endAction, BoundarySnapAction.extendedToVocalDecay);
        expect(snapped.startTime.inMilliseconds, lessThan(2950));
        expect(snapped.endTime.inMilliseconds, greaterThan(6150));
      },
    );

    test('never overlaps adjacent lines during pull/extend snapping', () {
      final envelope = _buildEnvelope(
        totalSeconds: 10,
        voicedSpans: const [(1.0, 8.0, 0.25)],
      );
      const doc = LyricDocument(
        language: 'en',
        lines: [
          LyricLine(
            text: 'Line one',
            startTime: Duration(milliseconds: 2000),
            endTime: Duration(milliseconds: 4000),
          ),
          LyricLine(
            text: 'Line two',
            startTime: Duration(milliseconds: 4040),
            endTime: Duration(milliseconds: 6000),
          ),
        ],
      );

      const snapper = VocalEnvelopeBoundarySnapper();
      final result = snapper.snapDocument(document: doc, envelope: envelope);
      final l0 = result.document.lines[0];
      final l1 = result.document.lines[1];

      expect(
        l1.startTime - l0.endTime,
        greaterThanOrEqualTo(snapper.config.minInterLineGap),
      );
    });

    test('skips cleanly when vocal profile is unreliable (low contrast)', () {
      final envelope = _buildEnvelope(
        totalSeconds: 10,
        voicedSpans: const [(0.0, 10.0, 0.3)],
        floorRms: 0.28,
      );
      const doc = LyricDocument(
        language: 'en',
        lines: [
          LyricLine(
            text: 'Unchanged line',
            startTime: Duration(seconds: 2),
            endTime: Duration(seconds: 5),
          ),
        ],
      );

      const snapper = VocalEnvelopeBoundarySnapper();
      final result = snapper.snapDocument(document: doc, envelope: envelope);

      expect(result.skippedBecauseUnreliableProfile, isTrue);
      expect(
        result.unreliabilityReason,
        VocalActivityUnreliability.lowContrast,
      );
      expect(
        result.document.lines.single.startTime,
        const Duration(seconds: 2),
      );
      expect(result.document.lines.single.endTime, const Duration(seconds: 5));
    });

    test('summaryJson reports complete diagnostic fields', () {
      final envelope = _buildEnvelope(
        totalSeconds: 8,
        voicedSpans: const [(1.5, 4.0, 0.25)],
      );
      const doc = LyricDocument(
        language: 'en',
        lines: [
          LyricLine(
            text: 'Test summary',
            startTime: Duration(milliseconds: 1100),
            endTime: Duration(milliseconds: 4400),
          ),
        ],
      );
      final result = const VocalEnvelopeBoundarySnapper().snapDocument(
        document: doc,
        envelope: envelope,
      );
      final summary = result.summaryJson();
      expect(summary['totalLines'], 1);
      expect(summary['modifiedLines'], 1);
      expect(summary['skippedBecauseUnreliableProfile'], isFalse);
      expect(result.records.single.toJson()['lineIndex'], 0);
    });
  });
}
