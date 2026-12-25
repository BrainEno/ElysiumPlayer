import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_activity.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/postprocess/transcription_postprocess_pipeline.dart';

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
  group('TranscriptionPostprocessPipeline', () {
    test(
      'heavyRock preset quarantines hallucinations, snaps boundaries, eliminates overlaps, and recalibrates confidence',
      () {
        final envelope = _buildEnvelope(
          totalSeconds: 16,
          voicedSpans: const [(2.4, 5.2, 0.28), (6.2, 9.0, 0.30)],
        );

        const rawDoc = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: '[Guitar Solo]',
              startTime: Duration(milliseconds: 0),
              endTime: Duration(milliseconds: 1800),
              confidence: 80,
            ),
            LyricLine(
              text: 'Keep your eyes on the road',
              startTime: Duration(milliseconds: 2000),
              endTime: Duration(milliseconds: 6600),
              confidence: 88,
            ),
            LyricLine(
              text: 'Your hands upon the wheel',
              startTime: Duration(milliseconds: 5900),
              endTime: Duration(milliseconds: 9500),
              confidence: 90,
            ),
            LyricLine(
              text: 'Phantom guitar solo ghost',
              startTime: Duration(milliseconds: 11000),
              endTime: Duration(milliseconds: 14000),
              confidence: 62,
            ),
          ],
        );

        final pipeline = TranscriptionPostprocessPipeline.preset(
          PostprocessPreset.heavyRock,
        );
        final output = pipeline.process(
          document: rawDoc,
          vocalEnvelope: envelope,
        );

        expect(output.report.initialMetrics.overlapCount, 1);
        expect(output.report.finalMetrics.overlapCount, 0);
        expect(output.report.timelineIsClean, isTrue);
        expect(output.report.overlapsEliminated, 1);
        expect(output.report.linesQuarantined, 2);
        expect(output.document.lines, hasLength(2));
        expect(output.document.lines[0].text, 'Keep your eyes on the road');
        expect(output.document.lines[1].text, 'Your hands upon the wheel');
        expect(
          output.document.lines[0].startTime.inMilliseconds,
          greaterThan(2200),
        );
        expect(output.document.lines[1].endTime.inMilliseconds, lessThan(9300));

        final json = output.report.toJson();
        expect(json['timelineIsClean'], isTrue);
        expect(json['linesQuarantined'], 2);
        expect(json['boundarySnap'], isNotNull);
        expect(json['sanitization'], isNotNull);
        expect(json['confidenceRecalibration'], isNotNull);
      },
    );

    test(
      'all presets construct cleanly and handle documents without vocal envelope',
      () {
        const doc = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'Line one',
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 4),
            ),
            LyricLine(
              text: 'Line two',
              startTime: Duration(milliseconds: 3500),
              endTime: Duration(seconds: 6),
            ),
          ],
        );

        for (final preset in PostprocessPreset.values) {
          final out = TranscriptionPostprocessPipeline.preset(
            preset,
          ).process(document: doc);
          expect(out.report.timelineIsClean, isTrue);
          expect(out.report.finalMetrics.overlapCount, 0);
          expect(out.report.boundarySnap, isNull);
        }
      },
    );
  });
}
