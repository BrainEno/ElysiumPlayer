import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/pcm16_tone_builder.dart';
import 'package:lyric_forge_ktv/features/player/data/services/pcm16_wav_reader.dart';
import 'package:lyric_forge_ktv/features/player/data/services/pcm16_wav_writer.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('pcm16_wav_reader_test');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('与 Pcm16WavWriter 往返：样点逐点一致', () async {
    final samples = Int16List(960);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = (i * 37) % 32768 - 16384;
    }
    final path = '${tempDir.path}${Platform.pathSeparator}roundtrip.wav';
    await Pcm16ToneBuilder.writeWav(path, samples);

    final result = await Pcm16WavReader.read(path);
    expect(result.ok, isTrue, reason: result.failure);
    final data = result.data!;
    expect(data.channels, 1);
    expect(data.sampleRate, 48000);
    expect(data.samples, samples);
    expect(data.duration, const Duration(milliseconds: 20));
  });

  test('立体声写读保住声道布局', () async {
    final samples = Int16List(8);
    for (var frame = 0; frame < 4; frame++) {
      samples[frame * 2] = frame * 1000;
      samples[frame * 2 + 1] = -(frame * 1000);
    }
    final path = '${tempDir.path}${Platform.pathSeparator}stereo.wav';
    final writer = Pcm16WavWriter(sampleRate: 44100, channels: 2);
    await writer.open(path);
    final bytes = Uint8List(samples.length * 2);
    ByteData.view(bytes.buffer)
      ..setInt16(0, samples[0], Endian.little)
      ..setInt16(2, samples[1], Endian.little)
      ..setInt16(4, samples[2], Endian.little)
      ..setInt16(6, samples[3], Endian.little)
      ..setInt16(8, samples[4], Endian.little)
      ..setInt16(10, samples[5], Endian.little)
      ..setInt16(12, samples[6], Endian.little)
      ..setInt16(14, samples[7], Endian.little);
    writer.addPcm16(bytes);
    await writer.close();

    final result = await Pcm16WavReader.read(path);
    expect(result.ok, isTrue, reason: result.failure);
    expect(result.data!.channels, 2);
    expect(result.data!.sampleRate, 44100);
    expect(result.data!.samples, samples);
  });

  test('scanFile 流式与整体读取测量等价', () async {
    final samples = Int16List(20000);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = i.isEven ? 1234 : -1234;
    }
    final path = '${tempDir.path}${Platform.pathSeparator}stream.wav';
    await Pcm16ToneBuilder.writeWav(path, samples, channels: 1);

    final accumulatorBytes = BytesBuilder();
    late int scannedRate;
    late int scannedChannels;
    final scan = await Pcm16WavReader.scanFile(
      path,
      onHeader: (rate, channels) {
        scannedRate = rate;
        scannedChannels = channels;
      },
      onBytes: accumulatorBytes.add,
    );
    expect(scan.ok, isTrue, reason: scan.failure);
    expect(scannedRate, 48000);
    expect(scannedChannels, 1);
    final streamed = accumulatorBytes.takeBytes();
    expect(streamed.length, samples.length * 2);
    final view = ByteData.sublistView(streamed);
    for (var i = 0; i < samples.length; i++) {
      expect(view.getInt16(i * 2, Endian.little), samples[i]);
    }
  });

  test('假档（非 WAV 字节）是诚实失败', () async {
    final path = '${tempDir.path}${Platform.pathSeparator}junk.wav';
    File(path).writeAsBytesSync(const [9, 8, 7]);
    final result = await Pcm16WavReader.read(path);
    expect(result.ok, isFalse);
    expect(result.failure, isNotNull);
  });

  test('截断的 data 块取整帧，不半途宣称成功', () {
    // 手工拼一个 data 声明 10 字节但只有 5 字节在的文件。
    final bytes = BytesBuilder();
    bytes.add('RIFF'.codeUnits);
    bytes.add((4 + 24 + 5).toBytesLe32);
    bytes.add('WAVE'.codeUnits);
    bytes.add('fmt '.codeUnits);
    bytes.add(const [16, 0, 0, 0]); // fmt size
    bytes.add(const [1, 0]); // PCM
    bytes.add(const [1, 0]); // mono
    bytes.add(const [0x80, 0xBB, 0, 0]); // 48000
    bytes.add(const [0, 77, 0, 0]); // byte rate
    bytes.add(const [2, 0]); // block align
    bytes.add(const [16, 0]); // bits
    bytes.add('data'.codeUnits);
    bytes.add(const [10, 0, 0, 0]); // declared 10 bytes
    bytes.add(const [1, 2, 3, 4, 5]); // only 5 present
    final result = Pcm16WavReader.readBytes(bytes.takeBytes());
    expect(result.ok, isTrue, reason: result.failure);
    // 5 字节只够 2 个完整样点。
    expect(result.data!.samples.length, 2);
    expect(result.data!.samples[0], 0x0201);
    expect(result.data!.samples[1], 0x0403);
  });

  test('fmt 位深不对只承认 16 位 PCM', () {
    final bytes = BytesBuilder();
    bytes.add('RIFF'.codeUnits);
    bytes.add(const [40, 0, 0, 0]);
    bytes.add('WAVE'.codeUnits);
    bytes.add('fmt '.codeUnits);
    bytes.add(const [16, 0, 0, 0]);
    bytes.add(const [1, 0]);
    bytes.add(const [1, 0]);
    bytes.add(const [0x80, 0xBB, 0, 0]);
    bytes.add(const [0, 77, 0, 0]);
    bytes.add(const [2, 0]);
    bytes.add(const [8, 0]); // 8-bit
    bytes.add('data'.codeUnits);
    bytes.add(const [2, 0, 0, 0]);
    bytes.add(const [0, 0]);
    final result = Pcm16WavReader.readBytes(bytes.takeBytes());
    expect(result.ok, isFalse);
  });
}

extension on int {
  List<int> get toBytesLe32 => [
    this & 0xFF,
    (this >> 8) & 0xFF,
    (this >> 16) & 0xFF,
    (this >> 24) & 0xFF,
  ];
}
