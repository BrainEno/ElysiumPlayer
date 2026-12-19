import 'dart:io';
import 'dart:typed_data';

/// Decoded PCM16 payload of one WAV file.
class WavPcm16Data {
  final int sampleRate;
  final int channels;
  final Int16List samples;

  const WavPcm16Data({
    required this.sampleRate,
    required this.channels,
    required this.samples,
  });

  Duration get duration {
    final framesPerSecond = sampleRate * channels;
    if (framesPerSecond <= 0) return Duration.zero;
    return Duration(
      microseconds:
          (samples.length * Duration.microsecondsPerSecond ~/ framesPerSecond),
    );
  }
}

/// Outcome of trying to read a WAV: either samples or an honest reason
/// why there are none. Never a silent empty success.
class WavReadResult {
  final WavPcm16Data? data;
  final String? failure;

  const WavReadResult.ok(this.data) : failure = null;
  const WavReadResult.failed(String this.failure) : data = null;

  bool get ok => data != null;
}

/// Minimal RIFF/WAVE reader for 16-bit PCM (round 70).
///
/// FFmpeg's `pcm_s16le` output can carry `LIST`/`fact` chunks before
/// `data`, so this walks the chunk tree instead of assuming the 44-byte
/// canonical header that [Pcm16WavWriter] writes. Anything it cannot
/// prove is PCM16 comes back as a failure string — the export verifier
/// turns that into 「峰值未测量」, never into "no clipping".
class Pcm16WavReader {
  static const int _formatPcm = 1;

  static Future<WavReadResult> read(String path) async {
    final file = File(path);
    Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } on Object catch (error) {
      return WavReadResult.failed('读取失败：$error');
    }
    return readBytes(bytes);
  }

  /// Parses an in-memory RIFF/WAVE image. Exposed for tests and the
  /// peak-eval tool; the format rules are identical to [read].
  static WavReadResult readBytes(Uint8List bytes) {
    if (bytes.length < 44) return const WavReadResult.failed('文件太短，不是 WAV');
    final header = ByteData.sublistView(bytes);
    if (_ascii(bytes, 0, 4) != 'RIFF' || _ascii(bytes, 8, 4) != 'WAVE') {
      return const WavReadResult.failed('不是 RIFF/WAVE 文件');
    }

    var format = -1;
    var channels = 0;
    var sampleRate = 0;
    var bitsPerSample = 0;
    Int16List? samples;

    // Walk the chunk tree: every chunk is id(4) + size(u32) + payload,
    // padded to an even offset.
    var offset = 12;
    while (offset + 8 <= bytes.length) {
      final id = _ascii(bytes, offset, 4);
      final size = header.getUint32(offset + 4, Endian.little);
      final body = offset + 8;
      final bodyEnd = body + size;
      if (bodyEnd > bytes.length) {
        // A truncated final data chunk is recoverable: take whole frames.
        if (id == 'data' && format == _formatPcm) {
          samples = _decodePcm16(bytes, body, bytes.length, channels);
          if (samples != null) break;
        }
        return const WavReadResult.failed('块长度超出文件范围');
      }
      switch (id) {
        case 'fmt ':
          if (size < 16) return const WavReadResult.failed('fmt 块太短');
          format = header.getUint16(body, Endian.little);
          channels = header.getUint16(body + 2, Endian.little);
          sampleRate = header.getUint32(body + 4, Endian.little);
          bitsPerSample = header.getUint16(body + 14, Endian.little);
        case 'data':
          if (format == _formatPcm) {
            samples = _decodePcm16(bytes, body, bodyEnd, channels);
          }
      }
      offset = bodyEnd + (size.isOdd ? 1 : 0);
    }

    if (format != _formatPcm) {
      return const WavReadResult.failed('只支持 16 位 PCM WAV');
    }
    if (channels <= 0 || sampleRate <= 0 || bitsPerSample != 16) {
      return const WavReadResult.failed('格式参数不合法');
    }
    if (samples == null) {
      return const WavReadResult.failed('没有 data 块');
    }
    return WavReadResult.ok(
      WavPcm16Data(
        sampleRate: sampleRate,
        channels: channels,
        samples: samples,
      ),
    );
  }

  static Int16List? _decodePcm16(
    Uint8List bytes,
    int start,
    int end,
    int channels,
  ) {
    if (channels <= 0) return null;
    final available = end - start;
    final wholeFrames = (available ~/ 2 ~/ channels) * channels;
    if (wholeFrames <= 0) return Int16List(0);
    final view = ByteData.sublistView(bytes, start, start + wholeFrames * 2);
    final samples = Int16List(wholeFrames);
    for (var i = 0; i < wholeFrames; i++) {
      samples[i] = view.getInt16(i * 2, Endian.little);
    }
    return samples;
  }

  /// Streams the data payload of a WAV in blocks through [onBytes] —
  /// the long-take path for the export verifier. [onHeader] fires once
  /// before any block so the consumer can size its accumulator. Uses the
  /// in-memory parse when the chunk tree is not within the first 256 KiB
  /// (then the file is small anyway) so the format rules stay in one
  /// place — that fallback path delivers everything through [onBytes]
  /// too.
  static Future<WavReadResult> scanFile(
    String path, {
    required void Function(int sampleRate, int channels) onHeader,
    required void Function(Uint8List bytes) onBytes,
  }) async {
    final file = File(path);
    RandomAccessFile? handle;
    try {
      handle = await file.open();
      final prefixLength = (await handle.length()).clamp(0, 262144).toInt();
      final prefix = await handle.read(prefixLength);
      final header = ByteData.sublistView(prefix);
      if (prefix.length < 12 ||
          _ascii(prefix, 0, 4) != 'RIFF' ||
          _ascii(prefix, 8, 4) != 'WAVE') {
        return const WavReadResult.failed('不是 RIFF/WAVE 文件');
      }
      var format = -1;
      var channels = 0;
      var sampleRate = 0;
      var bitsPerSample = 0;
      int? dataStart;
      int? declaredDataBytes;
      var offset = 12;
      while (offset + 8 <= prefix.length) {
        final id = _ascii(prefix, offset, 4);
        final size = header.getUint32(offset + 4, Endian.little);
        final body = offset + 8;
        if (id == 'fmt ' && size >= 16 && body + 16 <= prefix.length) {
          format = header.getUint16(body, Endian.little);
          channels = header.getUint16(body + 2, Endian.little);
          sampleRate = header.getUint32(body + 4, Endian.little);
          bitsPerSample = header.getUint16(body + 14, Endian.little);
        } else if (id == 'data') {
          dataStart = body;
          declaredDataBytes = size;
          break;
        }
        if (body + size > prefix.length) break;
        offset = body + size + (size.isOdd ? 1 : 0);
      }
      if (format != _formatPcm ||
          bitsPerSample != 16 ||
          channels <= 0 ||
          sampleRate <= 0 ||
          dataStart == null) {
        // Rare layout: fall back to the strict in-memory parser and
        // replay whatever it decodes through the same stream.
        await handle.close();
        handle = null;
        final full = await file.readAsBytes();
        final parsed = readBytes(full);
        if (!parsed.ok) return parsed;
        final data = parsed.data!;
        onHeader(data.sampleRate, data.channels);
        final bytes = Uint8List(data.samples.length * 2);
        final view = ByteData.view(bytes.buffer);
        for (var i = 0; i < data.samples.length; i++) {
          view.setInt16(i * 2, data.samples[i], Endian.little);
        }
        onBytes(bytes);
        return parsed;
      }
      onHeader(sampleRate, channels);
      final fileLength = await handle.length();
      final available = fileLength - dataStart;
      final wanted = declaredDataBytes! > 0 && declaredDataBytes < available
          ? declaredDataBytes
          : available;
      await handle.setPosition(dataStart);
      var remaining = wanted;
      while (remaining > 0) {
        final block = await handle.read(
          remaining > 1 << 18 ? 1 << 18 : remaining,
        );
        if (block.isEmpty) break;
        remaining -= block.length;
        onBytes(Uint8List.sublistView(block));
      }
      return WavReadResult.ok(
        WavPcm16Data(
          sampleRate: sampleRate,
          channels: channels,
          samples: Int16List(0),
        ),
      );
    } on Object catch (error) {
      return WavReadResult.failed('读取失败：$error');
    } finally {
      await handle?.close();
    }
  }

  static String _ascii(Uint8List bytes, int start, int length) =>
      String.fromCharCodes(bytes.sublist(start, start + length));
}
