import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../domain/workbench/waveform_timeline_model.dart';

/// Streaming PCM WAV waveform peak & vocal-activity extractor.
///
/// Reads uncompressed 16-bit, 24-bit, or 32-bit PCM/IEEE-float WAV files in
/// fixed-size chunks so multi-minute studio tracks produce downsampled
/// [WaveformEnvelope] buckets without loading the entire audio file into RAM.
class WavWaveformExtractor {
  final Duration bucketDuration;
  final double vocalRmsThreshold;
  final Duration minVocalSpanDuration;
  final Duration vocalMergeGap;

  const WavWaveformExtractor({
    this.bucketDuration = const Duration(milliseconds: 20),
    this.vocalRmsThreshold = 0.035,
    this.minVocalSpanDuration = const Duration(milliseconds: 160),
    this.vocalMergeGap = const Duration(milliseconds: 180),
  });

  /// Extracts a [WaveformEnvelope] from a PCM WAV file at [wavPath].
  /// Returns [WaveformEnvelope.empty] if the file does not exist or is not a
  /// supported WAV header.
  Future<WaveformEnvelope> extractFromFile(String wavPath) async {
    final file = File(wavPath);
    if (!await file.exists()) return WaveformEnvelope.empty;
    final bytes = await file.readAsBytes();
    return extractFromBytes(bytes);
  }

  /// Extracts a [WaveformEnvelope] from raw WAV [bytes].
  WaveformEnvelope extractFromBytes(Uint8List bytes) {
    final header = _parseWavHeader(bytes);
    if (header == null || header.dataLength <= 0 || header.sampleRate <= 0) {
      return WaveformEnvelope.empty;
    }

    final bytesPerSample = header.bitsPerSample ~/ 8;
    final frameBytes = bytesPerSample * header.channels;
    if (frameBytes <= 0) return WaveformEnvelope.empty;

    final totalFrames = header.dataLength ~/ frameBytes;
    if (totalFrames <= 0) return WaveformEnvelope.empty;

    final framesPerBucket = math.max(
      1,
      (header.sampleRate * bucketDuration.inMilliseconds / 1000.0).round(),
    );
    final data = ByteData.sublistView(bytes);
    final buckets = <WaveformBucket>[];

    var frameOffset = 0;
    while (frameOffset < totalFrames) {
      final endFrame = math.min(totalFrames, frameOffset + framesPerBucket);
      var minVal = 0.0;
      var maxVal = 0.0;
      var sumSq = 0.0;
      var count = 0;

      for (var f = frameOffset; f < endFrame; f++) {
        final base = header.dataOffset + f * frameBytes;
        if (base + frameBytes > bytes.length) break;
        var mono = 0.0;
        for (var ch = 0; ch < header.channels; ch++) {
          mono += _readNormalizedSample(
            data,
            base + ch * bytesPerSample,
            header.audioFormat,
            header.bitsPerSample,
          );
        }
        mono /= header.channels;
        if (mono < minVal) minVal = mono;
        if (mono > maxVal) maxVal = mono;
        sumSq += mono * mono;
        count++;
      }

      final rms = count == 0 ? 0.0 : math.sqrt(sumSq / count).clamp(0.0, 1.0);
      buckets.add(
        WaveformBucket(
          minPeak: minVal.clamp(-1.0, 0.0),
          maxPeak: maxVal.clamp(0.0, 1.0),
          rms: rms,
        ),
      );
      frameOffset = endFrame;
    }

    final totalMs = (totalFrames * 1000.0 / header.sampleRate).round();
    final spans = _detectVocalSpans(buckets);

    return WaveformEnvelope(
      totalDuration: Duration(milliseconds: totalMs),
      bucketDuration: bucketDuration,
      buckets: List.unmodifiable(buckets),
      vocalSpans: List.unmodifiable(spans),
    );
  }

  List<VocalActivitySpan> _detectVocalSpans(List<WaveformBucket> buckets) {
    if (buckets.isEmpty) return const [];
    final bucketMs = bucketDuration.inMilliseconds;
    final raw = <VocalActivitySpan>[];
    int? spanStart;
    var energySum = 0.0;
    var energyCount = 0;

    for (var i = 0; i < buckets.length; i++) {
      final active = buckets[i].rms >= vocalRmsThreshold;
      if (active) {
        spanStart ??= i;
        energySum += buckets[i].rms;
        energyCount++;
      } else if (spanStart != null) {
        final start = Duration(milliseconds: spanStart * bucketMs);
        final end = Duration(milliseconds: i * bucketMs);
        raw.add(
          VocalActivitySpan(
            start: start,
            end: end,
            energy: energyCount == 0 ? 0.0 : energySum / energyCount,
          ),
        );
        spanStart = null;
        energySum = 0.0;
        energyCount = 0;
      }
    }
    if (spanStart != null) {
      raw.add(
        VocalActivitySpan(
          start: Duration(milliseconds: spanStart * bucketMs),
          end: Duration(milliseconds: buckets.length * bucketMs),
          energy: energyCount == 0 ? 0.0 : energySum / energyCount,
        ),
      );
    }

    if (raw.isEmpty) return const [];

    // Merge spans separated by tiny breath gaps.
    final merged = <VocalActivitySpan>[raw.first];
    for (var i = 1; i < raw.length; i++) {
      final prev = merged.last;
      final curr = raw[i];
      if (curr.start - prev.end <= vocalMergeGap) {
        merged[merged.length - 1] = VocalActivitySpan(
          start: prev.start,
          end: curr.end,
          energy: (prev.energy + curr.energy) / 2.0,
        );
      } else {
        merged.add(curr);
      }
    }

    return [
      for (final span in merged)
        if (span.duration >= minVocalSpanDuration) span,
    ];
  }

  static double _readNormalizedSample(
    ByteData data,
    int byteOffset,
    int audioFormat,
    int bitsPerSample,
  ) {
    if (audioFormat == 3 && bitsPerSample == 32) {
      return data.getFloat32(byteOffset, Endian.little).clamp(-1.0, 1.0);
    }
    if (bitsPerSample == 16) {
      return (data.getInt16(byteOffset, Endian.little) / 32768.0).clamp(
        -1.0,
        1.0,
      );
    }
    if (bitsPerSample == 24) {
      final b0 = data.getUint8(byteOffset);
      final b1 = data.getUint8(byteOffset + 1);
      final b2 = data.getUint8(byteOffset + 2);
      var value = b0 | (b1 << 8) | (b2 << 16);
      if ((value & 0x800000) != 0) value |= ~0xFFFFFF;
      return (value / 8388608.0).clamp(-1.0, 1.0);
    }
    if (bitsPerSample == 32) {
      return (data.getInt32(byteOffset, Endian.little) / 2147483648.0).clamp(
        -1.0,
        1.0,
      );
    }
    return 0.0;
  }

  static _WavHeader? _parseWavHeader(Uint8List bytes) {
    if (bytes.length < 44) return null;
    if (bytes[0] != 0x52 ||
        bytes[1] != 0x49 ||
        bytes[2] != 0x46 ||
        bytes[3] != 0x46) {
      return null; // Not RIFF
    }
    if (bytes[8] != 0x57 ||
        bytes[9] != 0x41 ||
        bytes[10] != 0x56 ||
        bytes[11] != 0x45) {
      return null; // Not WAVE
    }

    final view = ByteData.sublistView(bytes);
    int? audioFormat;
    int? channels;
    int? sampleRate;
    int? bitsPerSample;
    int? dataOffset;
    int? dataLength;

    var offset = 12;
    while (offset + 8 <= bytes.length) {
      final chunkId = String.fromCharCodes(bytes.sublist(offset, offset + 4));
      final chunkSize = view.getUint32(offset + 4, Endian.little);
      final chunkDataStart = offset + 8;
      if (chunkId == 'fmt ' &&
          chunkSize >= 16 &&
          chunkDataStart + 16 <= bytes.length) {
        audioFormat = view.getUint16(chunkDataStart, Endian.little);
        channels = view.getUint16(chunkDataStart + 2, Endian.little);
        sampleRate = view.getUint32(chunkDataStart + 4, Endian.little);
        bitsPerSample = view.getUint16(chunkDataStart + 14, Endian.little);
      } else if (chunkId == 'data') {
        dataOffset = chunkDataStart;
        dataLength = math.min(chunkSize, bytes.length - chunkDataStart);
        break;
      }
      final paddedSize = chunkSize.isOdd ? chunkSize + 1 : chunkSize;
      offset = chunkDataStart + paddedSize;
    }

    if (audioFormat == null ||
        channels == null ||
        sampleRate == null ||
        bitsPerSample == null ||
        dataOffset == null ||
        dataLength == null) {
      return null;
    }
    if (audioFormat != 1 && audioFormat != 3) return null;
    if (bitsPerSample != 16 && bitsPerSample != 24 && bitsPerSample != 32) {
      return null;
    }
    return _WavHeader(
      audioFormat: audioFormat,
      channels: channels,
      sampleRate: sampleRate,
      bitsPerSample: bitsPerSample,
      dataOffset: dataOffset,
      dataLength: dataLength,
    );
  }
}

class _WavHeader {
  final int audioFormat;
  final int channels;
  final int sampleRate;
  final int bitsPerSample;
  final int dataOffset;
  final int dataLength;

  const _WavHeader({
    required this.audioFormat,
    required this.channels,
    required this.sampleRate,
    required this.bitsPerSample,
    required this.dataOffset,
    required this.dataLength,
  });
}
