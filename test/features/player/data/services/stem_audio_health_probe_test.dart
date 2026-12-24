import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/stem_audio_health_probe.dart';

Uint8List _pcm16Wav(Int16List samples, {int sampleRate = 44100, int ch = 2}) {
  final dataBytes = samples.length * 2;
  final header = ByteData(44 + dataBytes);
  // RIFF header
  header.setUint8(0, 0x52); // R
  header.setUint8(1, 0x49); // I
  header.setUint8(2, 0x46); // F
  header.setUint8(3, 0x46); // F
  header.setUint32(4, 36 + dataBytes, Endian.little);
  header.setUint8(8, 0x57); // W
  header.setUint8(9, 0x41); // A
  header.setUint8(10, 0x56); // V
  header.setUint8(11, 0x45); // E
  // fmt chunk
  header.setUint8(12, 0x66); // f
  header.setUint8(13, 0x6d); // m
  header.setUint8(14, 0x74); // t
  header.setUint8(15, 0x20); // space
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little); // PCM
  header.setUint16(22, ch, Endian.little);
  header.setUint32(24, sampleRate, Endian.little);
  header.setUint32(28, sampleRate * ch * 2, Endian.little);
  header.setUint16(32, ch * 2, Endian.little);
  header.setUint16(34, 16, Endian.little);
  // data chunk
  header.setUint8(36, 0x64); // d
  header.setUint8(37, 0x61); // a
  header.setUint8(38, 0x74); // t
  header.setUint8(39, 0x61); // a
  header.setUint32(40, dataBytes, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    header.setInt16(44 + i * 2, samples[i], Endian.little);
  }
  return header.buffer.asUint8List();
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('stem-health-probe-');
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  test('detects brick-wall clipped DirectML noise WAV', () async {
    final file = File('${root.path}/bad.wav');
    final samples = Int16List.fromList(List<int>.filled(8000, 32767));
    await file.writeAsBytes(_pcm16Wav(samples));
    expect(isCorruptedStemWavSync(file.path), isTrue);
  });

  test('detects digital silence WAV', () async {
    final file = File('${root.path}/silent.wav');
    final samples = Int16List(8000);
    await file.writeAsBytes(_pcm16Wav(samples));
    expect(isCorruptedStemWavSync(file.path), isTrue);
  });

  test('accepts healthy voice-like sine WAV', () async {
    final file = File('${root.path}/good.wav');
    final samples = Int16List(8000);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = (0.25 * 32767 * math.sin(2 * math.pi * 220 * i / 44100))
          .round();
    }
    await file.writeAsBytes(_pcm16Wav(samples));
    expect(isCorruptedStemWavSync(file.path), isFalse);
  });

  test('returns false for non-WAV files and missing files', () async {
    final file = File('${root.path}/not_a_wav.mp3');
    await file.writeAsBytes(List<int>.filled(100, 0xAB));
    expect(isCorruptedStemWavSync(file.path), isFalse);
    expect(isCorruptedStemWavSync('${root.path}/missing.wav'), isFalse);
  });
}
