import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/wav_waveform_extractor.dart';

/// Builds a synthetic 16-bit mono PCM WAV buffer with silence + active tone.
Uint8List _buildTestWav16({
  required int sampleRate,
  required List<double> samples,
}) {
  final dataBytes = samples.length * 2;
  final totalBytes = 44 + dataBytes;
  final buffer = ByteData(totalBytes);
  final raw = buffer.buffer.asUint8List();

  // RIFF header
  raw.setAll(0, 'RIFF'.codeUnits);
  buffer.setUint32(4, 36 + dataBytes, Endian.little);
  raw.setAll(8, 'WAVE'.codeUnits);

  // fmt chunk
  raw.setAll(12, 'fmt '.codeUnits);
  buffer.setUint32(16, 16, Endian.little);
  buffer.setUint16(20, 1, Endian.little); // PCM
  buffer.setUint16(22, 1, Endian.little); // mono
  buffer.setUint32(24, sampleRate, Endian.little);
  buffer.setUint32(28, sampleRate * 2, Endian.little);
  buffer.setUint16(32, 2, Endian.little);
  buffer.setUint16(34, 16, Endian.little);

  // data chunk
  raw.setAll(36, 'data'.codeUnits);
  buffer.setUint32(40, dataBytes, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    final s = (samples[i].clamp(-1.0, 1.0) * 32767).round();
    buffer.setInt16(44 + i * 2, s, Endian.little);
  }
  return raw;
}

void main() {
  group('WavWaveformExtractor', () {
    test(
      'extracts waveform buckets and detects vocal activity spans from 16-bit PCM WAV',
      () {
        const sampleRate = 16000;
        // 0.0–0.4s silence, 0.4–1.0s 440Hz sine (amp 0.6), 1.0–1.4s silence.
        final totalSamples = (sampleRate * 1.4).round();
        final samples = List<double>.filled(totalSamples, 0.0);
        final activeStart = (sampleRate * 0.4).round();
        final activeEnd = (sampleRate * 1.0).round();
        for (var i = activeStart; i < activeEnd; i++) {
          samples[i] = 0.6 * math.sin(2 * math.pi * 440 * i / sampleRate);
        }

        final wavBytes = _buildTestWav16(
          sampleRate: sampleRate,
          samples: samples,
        );
        const extractor = WavWaveformExtractor(
          bucketDuration: Duration(milliseconds: 20),
          vocalRmsThreshold: 0.05,
        );
        final envelope = extractor.extractFromBytes(wavBytes);

        expect(envelope.isEmpty, isFalse);
        expect(envelope.totalDuration.inMilliseconds, closeTo(1400, 5));
        expect(envelope.buckets.length, 70);
        expect(envelope.buckets.first.rms, closeTo(0.0, 1e-3));
        expect(envelope.buckets[30].rms, greaterThan(0.35));

        expect(envelope.vocalSpans, hasLength(1));
        expect(
          envelope.vocalSpans.single.start.inMilliseconds,
          closeTo(400, 25),
        );
        expect(
          envelope.vocalSpans.single.end.inMilliseconds,
          closeTo(1000, 25),
        );
      },
    );

    test('returns empty envelope for invalid/truncated WAV data', () {
      const extractor = WavWaveformExtractor();
      expect(extractor.extractFromBytes(Uint8List(12)).isEmpty, isTrue);
      expect(
        extractor
            .extractFromBytes(Uint8List.fromList('NOTAWAVFILE'.codeUnits))
            .isEmpty,
        isTrue,
      );
    });
  });
}
