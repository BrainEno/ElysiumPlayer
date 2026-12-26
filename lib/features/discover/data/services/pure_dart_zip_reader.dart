import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// A decoded entry from a standard ZIP archive.
class ZipArchiveEntry {
  final String name;
  final bool isDirectory;
  final int compressedSize;
  final int uncompressedSize;
  final int crc32;
  final Uint8List bytes;

  const ZipArchiveEntry({
    required this.name,
    required this.isDirectory,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.crc32,
    required this.bytes,
  });
}

/// Zero-dependency pure-Dart ZIP archive reader (supports Store method 0 and
/// Deflate method 8 via `dart:io` `ZLibDecoder(raw: true)`), with CRC-32
/// verification and strict Zip-Slip path sanitization.
class PureDartZipReader {
  static const int _sigEocd = 0x06054b50;
  static const int _sigCentralDir = 0x02014b50;
  static const int _sigLocalHeader = 0x04034b50;

  static const int _methodStore = 0;
  static const int _methodDeflate = 8;

  static List<ZipArchiveEntry> decodeBytes(Uint8List archiveBytes) {
    if (archiveBytes.length < 22) {
      throw const FormatException('无效的 ZIP 压缩包：文件过小');
    }
    final data = ByteData.sublistView(archiveBytes);
    final eocdOffset = _findEocd(archiveBytes, data);
    if (eocdOffset < 0) {
      throw const FormatException('无效的 ZIP 压缩包：未找到 End of Central Directory');
    }

    final totalEntries = data.getUint16(eocdOffset + 10, Endian.little);
    final cdSize = data.getUint32(eocdOffset + 12, Endian.little);
    final cdOffset = data.getUint32(eocdOffset + 16, Endian.little);
    if (cdOffset + cdSize > archiveBytes.length) {
      throw const FormatException('ZIP Central Directory 越界损坏');
    }

    final entries = <ZipArchiveEntry>[];
    var cursor = cdOffset;
    final decoder = ZLibDecoder(raw: true);

    for (var i = 0; i < totalEntries; i++) {
      if (cursor + 46 > archiveBytes.length) {
        throw const FormatException('ZIP Central Directory 条目截断');
      }
      final sig = data.getUint32(cursor, Endian.little);
      if (sig != _sigCentralDir) {
        throw const FormatException('ZIP Central Directory 签名无效');
      }

      final flags = data.getUint16(cursor + 8, Endian.little);
      final method = data.getUint16(cursor + 10, Endian.little);
      final expectedCrc = data.getUint32(cursor + 16, Endian.little);
      final compressedSize = data.getUint32(cursor + 20, Endian.little);
      final uncompressedSize = data.getUint32(cursor + 24, Endian.little);
      final nameLen = data.getUint16(cursor + 28, Endian.little);
      final extraLen = data.getUint16(cursor + 30, Endian.little);
      final commentLen = data.getUint16(cursor + 32, Endian.little);
      final localHeaderOffset = data.getUint32(cursor + 42, Endian.little);

      final nameBytes = archiveBytes.sublist(
        cursor + 46,
        cursor + 46 + nameLen,
      );
      final isUtf8 = (flags & 0x0800) != 0;
      final name = isUtf8
          ? utf8.decode(nameBytes, allowMalformed: true)
          : _decodeBestEffortName(nameBytes);

      cursor += 46 + nameLen + extraLen + commentLen;

      final isDirectory = name.endsWith('/');
      if (isDirectory) {
        entries.add(
          ZipArchiveEntry(
            name: name,
            isDirectory: true,
            compressedSize: 0,
            uncompressedSize: 0,
            crc32: 0,
            bytes: Uint8List(0),
          ),
        );
        continue;
      }

      if (localHeaderOffset + 30 > archiveBytes.length) {
        throw FormatException('ZIP 本地文件头越界：$name');
      }
      if (data.getUint32(localHeaderOffset, Endian.little) != _sigLocalHeader) {
        throw FormatException('ZIP 本地文件头签名无效：$name');
      }

      final localNameLen = data.getUint16(
        localHeaderOffset + 26,
        Endian.little,
      );
      final localExtraLen = data.getUint16(
        localHeaderOffset + 28,
        Endian.little,
      );
      final payloadStart =
          localHeaderOffset + 30 + localNameLen + localExtraLen;
      final payloadEnd = payloadStart + compressedSize;
      if (payloadEnd > archiveBytes.length) {
        throw FormatException('ZIP 条目数据截断：$name');
      }

      final rawPayload = archiveBytes.sublist(payloadStart, payloadEnd);
      late final Uint8List decodedBytes;
      if (method == _methodStore) {
        decodedBytes = rawPayload;
      } else if (method == _methodDeflate) {
        decodedBytes = Uint8List.fromList(decoder.convert(rawPayload));
      } else {
        throw UnsupportedError('不支持的 ZIP 压缩算法 ($method)：$name');
      }

      if (decodedBytes.length != uncompressedSize) {
        throw FormatException(
          'ZIP 解压大小不匹配：$name（期望 $uncompressedSize，实际 ${decodedBytes.length}）',
        );
      }
      final actualCrc = computeCrc32(decodedBytes);
      if (actualCrc != expectedCrc) {
        throw FormatException('ZIP CRC-32 校验失败：$name');
      }

      entries.add(
        ZipArchiveEntry(
          name: name,
          isDirectory: false,
          compressedSize: compressedSize,
          uncompressedSize: uncompressedSize,
          crc32: expectedCrc,
          bytes: decodedBytes,
        ),
      );
    }

    return entries;
  }

  /// Validates that an entry path cannot escape the target extraction root.
  static bool isSafeRelativeEntryPath(String rawName) {
    final normalized = rawName.replaceAll('\\', '/').trim();
    if (normalized.isEmpty ||
        normalized.startsWith('/') ||
        RegExp(r'^[a-zA-Z]:').hasMatch(normalized)) {
      return false;
    }
    final segments = normalized.split('/');
    for (final seg in segments) {
      if (seg == '..') {
        return false;
      }
    }
    return true;
  }

  /// Standard IEEE 802.3 CRC-32 checksum used by ZIP archives.
  static int computeCrc32(List<int> bytes) {
    var crc = 0xFFFFFFFF;
    for (final b in bytes) {
      crc = _crcTable[(crc ^ b) & 0xFF] ^ (crc >>> 8);
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  static final List<int> _crcTable = List<int>.generate(256, (i) {
    var c = i;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    return c;
  }, growable: false);

  static int _findEocd(Uint8List bytes, ByteData data) {
    final minOffset = (bytes.length - 65557).clamp(0, bytes.length - 22);
    for (var i = bytes.length - 22; i >= minOffset; i--) {
      if (data.getUint32(i, Endian.little) == _sigEocd) {
        return i;
      }
    }
    return -1;
  }

  static String _decodeBestEffortName(Uint8List nameBytes) {
    try {
      return utf8.decode(nameBytes);
    } catch (_) {
      return latin1.decode(nameBytes);
    }
  }
}
