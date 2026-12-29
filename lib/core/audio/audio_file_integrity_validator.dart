import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Result of verifying a downloaded or imported local audio file before
/// allowing it to be marked completed or registered in the media library.
class AudioFileVerificationResult {
  final bool isValid;
  final String path;
  final int fileSizeBytes;
  final String? detectedFormat;
  final String? failureReason;

  const AudioFileVerificationResult({
    required this.isValid,
    required this.path,
    required this.fileSizeBytes,
    this.detectedFormat,
    this.failureReason,
  });

  const AudioFileVerificationResult.valid({
    required this.path,
    required this.fileSizeBytes,
    required this.detectedFormat,
  }) : isValid = true,
       failureReason = null;

  const AudioFileVerificationResult.invalid({
    required this.path,
    required this.fileSizeBytes,
    required this.failureReason,
    this.detectedFormat,
  }) : isValid = false;
}

/// Cross-platform pure-Dart audio file integrity validator (Android, iOS,
/// Windows, macOS).
///
/// Prevents "fake download success" where an HTTP 403/404 HTML page, JSON API
/// error payload, 0-byte stub, or truncated non-audio blob is saved with an
/// `.mp3` / `.flac` extension and blindly registered into the local library.
class AudioFileIntegrityValidator {
  /// Minimum plausible audio file size in bytes (even a minimal header-only
  /// fixture or tiny sample exceeds 64 bytes; real tracks are far larger).
  final int minAudioBytes;

  const AudioFileIntegrityValidator({this.minAudioBytes = 64});

  /// Verifies that [filePath] exists, meets [minAudioBytes], is not an
  /// HTML/XML/JSON error payload, and starts with a recognized audio container
  /// signature (FLAC, MP3 ID3/frame sync, WAV RIFF, OGG/Opus, M4A/MP4 ftyp,
  /// AIFF/AIFC, WavPack, APE, or ASF/WMA).
  Future<AudioFileVerificationResult> verify(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      return AudioFileVerificationResult.invalid(
        path: filePath,
        fileSizeBytes: 0,
        failureReason: '音频文件不存在',
      );
    }

    final size = await file.length();
    if (size < minAudioBytes) {
      return AudioFileVerificationResult.invalid(
        path: filePath,
        fileSizeBytes: size,
        failureReason: '音频文件过小或为空（$size 字节），可能已损坏或下载不完整',
      );
    }

    RandomAccessFile? raf;
    try {
      raf = await file.open(mode: FileMode.read);
      final headerLen = size < 512 ? size : 512;
      final header = await raf.read(headerLen);
      if (header.length < 4) {
        return AudioFileVerificationResult.invalid(
          path: filePath,
          fileSizeBytes: size,
          failureReason: '无法读取音频文件头',
        );
      }

      if (_looksLikeErrorTextPayload(header)) {
        return AudioFileVerificationResult.invalid(
          path: filePath,
          fileSizeBytes: size,
          failureReason: '下载内容为网页或接口错误响应（HTML/JSON/XML），并非有效音频文件',
        );
      }

      final detected = detectFormatFromHeader(header);
      if (detected == null) {
        return AudioFileVerificationResult.invalid(
          path: filePath,
          fileSizeBytes: size,
          failureReason: '未识别到有效音频容器头（支持 FLAC/MP3/WAV/OGG/M4A/AIFF 等）',
        );
      }

      return AudioFileVerificationResult.valid(
        path: filePath,
        fileSizeBytes: size,
        detectedFormat: detected,
      );
    } catch (error) {
      return AudioFileVerificationResult.invalid(
        path: filePath,
        fileSizeBytes: size,
        failureReason: '读取或校验音频文件失败：$error',
      );
    } finally {
      await raf?.close();
    }
  }

  /// Detects a known audio format from the leading bytes of a file.
  static String? detectFormatFromHeader(Uint8List bytes) {
    if (bytes.length < 4) return null;

    // FLAC: "fLaC"
    if (bytes[0] == 0x66 &&
        bytes[1] == 0x4C &&
        bytes[2] == 0x61 &&
        bytes[3] == 0x43) {
      return 'flac';
    }

    // MP3 with ID3v2 tag: "ID3"
    if (bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33) {
      return 'mp3';
    }

    // Raw MPEG audio frame sync: 11 set bits (0xFF followed by 0xE0..0xFF)
    // and valid MPEG version != 01 and layer != 00.
    if (bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0) {
      final versionBits = (bytes[1] >> 3) & 0x03;
      final layerBits = (bytes[1] >> 1) & 0x03;
      if (versionBits != 0x01 && layerBits != 0x00) {
        return 'mp3';
      }
    }

    // OGG / Vorbis / Opus: "OggS"
    if (bytes[0] == 0x4F &&
        bytes[1] == 0x67 &&
        bytes[2] == 0x67 &&
        bytes[3] == 0x53) {
      return 'ogg';
    }

    // WAV: "RIFF" .... "WAVE"
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x41 &&
        bytes[10] == 0x56 &&
        bytes[11] == 0x45) {
      return 'wav';
    }

    // AIFF / AIFC: "FORM" .... "AIFF" or "AIFC"
    if (bytes.length >= 12 &&
        bytes[0] == 0x46 &&
        bytes[1] == 0x4F &&
        bytes[2] == 0x52 &&
        bytes[3] == 0x4D &&
        bytes[8] == 0x41 &&
        bytes[9] == 0x49 &&
        bytes[10] == 0x46 &&
        (bytes[11] == 0x46 || bytes[11] == 0x43)) {
      return 'aiff';
    }

    // ISO Base Media / M4A / AAC / ALAC: bytes[4..7] == "ftyp"
    if (bytes.length >= 8 &&
        bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70) {
      return 'm4a';
    }

    // WavPack: "wvpk"
    if (bytes[0] == 0x77 &&
        bytes[1] == 0x76 &&
        bytes[2] == 0x70 &&
        bytes[3] == 0x6B) {
      return 'wv';
    }

    // Monkey's Audio (APE): "MAC "
    if (bytes[0] == 0x4D &&
        bytes[1] == 0x41 &&
        bytes[2] == 0x43 &&
        bytes[3] == 0x20) {
      return 'ape';
    }

    // ASF / WMA GUID prefix: 30 26 B2 75
    if (bytes[0] == 0x30 &&
        bytes[1] == 0x26 &&
        bytes[2] == 0xB2 &&
        bytes[3] == 0x75) {
      return 'wma';
    }

    // ADTS AAC frame sync: 0xFFF0..0xFFF9 (layer bits == 00)
    if (bytes[0] == 0xFF &&
        (bytes[1] & 0xF6) == 0xF0 &&
        ((bytes[1] >> 1) & 0x03) == 0x00) {
      return 'aac';
    }

    return null;
  }

  static bool _looksLikeErrorTextPayload(Uint8List bytes) {
    final prefixLen = bytes.length < 128 ? bytes.length : 128;
    final prefix = utf8
        .decode(bytes.sublist(0, prefixLen), allowMalformed: true)
        .trimLeft()
        .toLowerCase();
    return prefix.startsWith('<!doctype') ||
        prefix.startsWith('<html') ||
        prefix.startsWith('<head') ||
        prefix.startsWith('<?xml') ||
        prefix.startsWith('{"error') ||
        prefix.startsWith('{"code"') ||
        prefix.startsWith('{"message"') ||
        prefix.startsWith('403 forbidden') ||
        prefix.startsWith('404 not found');
  }
}
