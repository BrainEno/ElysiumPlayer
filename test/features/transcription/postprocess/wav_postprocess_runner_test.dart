import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/wav_postprocess_runner.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/postprocess/transcription_postprocess_pipeline.dart';

Uint8List _synthesizeMono16BitWav({
  required int sampleRate,
  required int durationSeconds,
  required List<(double startSec, double endSec, double amplitude)> toneSpans,
}) {
  final numSamples = sampleRate * durationSeconds;
  final dataBytes = numSamples * 2;
  final byteData = ByteData(44 + dataBytes);

  void writeAscii(int offset, String s) {
    for (var i = 0; i < s.length; i++) {
      byteData.setUint8(offset + i, s.codeUnitAt(i));
    }
  }

  writeAscii(0, 'RIFF');
  byteData.setUint32(4, 36 + dataBytes, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  byteData.setUint32(16, 16, Endian.little);
  byteData.setUint16(20, 1, Endian.little);
  byteData.setUint16(22, 1, Endian.little);
  byteData.setUint32(24, sampleRate, Endian.little);
  byteData.setUint32(28, sampleRate * 2, Endian.little);
  byteData.setUint16(32, 2, Endian.little);
  byteData.setUint16(34, 16, Endian.little);
  writeAscii(36, 'data');
  byteData.setUint32(40, dataBytes, Endian.little);

  for (var i = 0; i < numSamples; i++) {
    final t = i / sampleRate;
    var amp = 0.0005;
    for (final span in toneSpans) {
      if (t >= span.$1 && t <= span.$2) {
        amp = span.$3;
        break;
      }
    }
    final sample = (math.sin(2 * math.pi * 440 * t) * amp * 32767)
        .round()
        .clamp(-32768, 32767);
    byteData.setInt16(44 + i * 2, sample, Endian.little);
  }
  return byteData.buffer.asUint8List();
}

void main() {
  group('WavPostprocessRunner', () {
    test(
      'reads real 16-bit PCM WAV and snaps + sanitizes lyric document end to end',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('wav_postproc_');
        addTearDown(() => tempDir.delete(recursive: true));

        final wavFile = File(
          '${tempDir.path}${Platform.pathSeparator}vocal.wav',
        );
        await wavFile.writeAsBytes(
          _synthesizeMono16BitWav(
            sampleRate: 16000,
            durationSeconds: 10,
            toneSpans: const [(2.4, 5.1, 0.35), (6.2, 8.6, 0.35)],
          ),
        );

        const rawDoc = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'First vocal phrase',
              startTime: Duration(milliseconds: 2000),
              endTime: Duration(milliseconds: 6400),
              confidence: 88,
            ),
            LyricLine(
              text: 'Second vocal phrase',
              startTime: Duration(milliseconds: 5900),
              endTime: Duration(milliseconds: 9000),
              confidence: 90,
            ),
          ],
        );

        const runner = WavPostprocessRunner();
        final result = await runner.run(
          document: rawDoc,
          vocalWavPath: wavFile.path,
          config: PostprocessPipelineConfig.fromPreset(
            PostprocessPreset.heavyRock,
          ),
        );

        expect(result.usedVocalWav, isTrue);
        expect(result.envelopeWarning, isNull);
        expect(result.report.timelineIsClean, isTrue);
        expect(result.report.overlapsEliminated, 1);
        expect(
          result.document.lines[0].startTime.inMilliseconds,
          greaterThan(2200),
        );
        expect(result.document.lines[1].endTime.inMilliseconds, lessThan(8850));
        expect(result.toJson()['usedVocalWav'], isTrue);
      },
    );

    test('degrades gracefully when WAV path is missing or invalid', () async {
      const doc = LyricDocument(
        language: 'en',
        lines: [
          LyricLine(
            text: 'Line A',
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 4),
          ),
          LyricLine(
            text: 'Line B',
            startTime: Duration(milliseconds: 3500),
            endTime: Duration(seconds: 6),
          ),
        ],
      );

      const runner = WavPostprocessRunner();
      final result = await runner.run(
        document: doc,
        vocalWavPath: 'Z:/nonexistent/path/vocal.wav',
      );

      expect(result.usedVocalWav, isFalse);
      expect(result.envelopeWarning, contains('does not exist'));
      expect(result.report.timelineIsClean, isTrue);
      expect(result.report.finalMetrics.overlapCount, 0);
    });
  });
}
