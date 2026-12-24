import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// Thresholds matching `VocalStemAuditor` so playback refuses the same
/// brick-wall clipped DirectML garbage or digital silence that ASR rejects.
const double _maxSustainedRms = 0.85;
const double _saturatedPeakFloor = 0.98;
const double _minCrestFactor = 1.25;
const double _absoluteSilentRms = 0.0001;
const int _maxSampledFrames = 44100;

/// Fast synchronous check on a local stem WAV file.
///
/// Reads only the RIFF/fmt/data header and up to 44,100 frames (1 s at 44.1 kHz)
/// of 16-bit PCM or 32-bit IEEE float data. Returns `false` for non-WAV files
/// or unrecognized formats so valid audio is never wrongly bypassed.
bool isCorruptedStemWavSync(String path) {
  RandomAccessFile? raf;
  try {
    final file = File(path);
    if (!file.existsSync()) return false;
    final length = file.lengthSync();
    if (length < 44) return false;
    raf = file.openSync(mode: FileMode.read);
    final header = raf.readSync(math.min(length, 4096));
    if (header.length < 44) return false;
    if (String.fromCharCodes(header.sublist(0, 4)) != 'RIFF' ||
        String.fromCharCodes(header.sublist(8, 12)) != 'WAVE') {
      return false;
    }

    int? audioFormat;
    int? channels;
    int? bitsPerSample;
    int? dataOffset;
    int? dataSize;
    final view = ByteData.sublistView(header);
    var offset = 12;
    while (offset + 8 <= header.length) {
      final chunkId = String.fromCharCodes(header.sublist(offset, offset + 4));
      final chunkSize = view.getUint32(offset + 4, Endian.little);
      final payloadStart = offset + 8;
      if (chunkId == 'fmt ' &&
          chunkSize >= 16 &&
          payloadStart + 16 <= header.length) {
        audioFormat = view.getUint16(payloadStart, Endian.little);
        channels = view.getUint16(payloadStart + 2, Endian.little);
        bitsPerSample = view.getUint16(payloadStart + 14, Endian.little);
      } else if (chunkId == 'data') {
        dataOffset = payloadStart;
        dataSize = chunkSize;
        break;
      }
      offset = payloadStart + chunkSize + (chunkSize.isOdd ? 1 : 0);
    }

    if (audioFormat == null ||
        channels == null ||
        bitsPerSample == null ||
        dataOffset == null ||
        dataSize == null ||
        channels <= 0) {
      return false;
    }
    final isPcm16 = audioFormat == 1 && bitsPerSample == 16;
    final isFloat32 = audioFormat == 3 && bitsPerSample == 32;
    if (!isPcm16 && !isFloat32) return false;

    final bytesPerSample = bitsPerSample ~/ 8;
    final frameBytes = channels * bytesPerSample;
    if (frameBytes <= 0) return false;
    final availableBytes = math.min(dataSize, math.max(0, length - dataOffset));
    final sampleBytes = math.min(
      availableBytes,
      _maxSampledFrames * frameBytes,
    );
    final totalFrames = sampleBytes ~/ frameBytes;
    if (totalFrames <= 0) return true;

    raf.setPositionSync(dataOffset);
    final pcm = raf.readSync(totalFrames * frameBytes);
    final pcmView = ByteData.sublistView(pcm);
    final totalSamples = pcm.length ~/ bytesPerSample;
    if (totalSamples <= 0) return false;

    var sumSquares = 0.0;
    var peak = 0.0;
    for (var i = 0; i < totalSamples; i++) {
      final double sample;
      if (isPcm16) {
        sample = pcmView.getInt16(i * 2, Endian.little) / 32768.0;
      } else {
        final v = pcmView.getFloat32(i * 4, Endian.little);
        sample = v.isFinite ? v : 1.0;
      }
      final abs = sample.abs();
      if (abs > peak) peak = abs;
      sumSquares += sample * sample;
    }
    final rms = math.sqrt(sumSquares / totalSamples);
    if (rms < _absoluteSilentRms) return true;
    if (rms >= _maxSustainedRms) return true;
    if (peak >= _saturatedPeakFloor && (peak / rms) < _minCrestFactor) {
      return true;
    }
    return false;
  } on FileSystemException {
    return false;
  } finally {
    raf?.closeSync();
  }
}
