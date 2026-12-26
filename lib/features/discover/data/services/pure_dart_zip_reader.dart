import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart';

/// Configurable safety bounds enforced before allocating memory or extracting
/// entries from a ZIP archive.
class ZipReadLimits {
  final int maxArchiveBytes;
  final int maxEntryUncompressedBytes;
  final int maxTotalUncompressedBytes;
  final int maxEntryCount;
  final double maxCompressionRatio;
  final int compressionRatioThresholdBytes;
  final int maxFileNameLength;
  final int maxDirectoryDepth;

  const ZipReadLimits({
    this.maxArchiveBytes = 512 * 1024 * 1024,
    this.maxEntryUncompressedBytes = 256 * 1024 * 1024,
    this.maxTotalUncompressedBytes = 1024 * 1024 * 1024,
    this.maxEntryCount = 500,
    this.maxCompressionRatio = 100.0,
    this.compressionRatioThresholdBytes = 64 * 1024,
    this.maxFileNameLength = 255,
    this.maxDirectoryDepth = 8,
  });
}

/// Exception thrown when a ZIP archive violates configured resource limits
/// (e.g., ZIP bomb, excessive entry count, filename length, or directory depth).
class ZipLimitException extends FormatException {
  const ZipLimitException(super.message);
}

/// Exception thrown when a ZIP archive uses encryption, which is not supported.
class ZipEncryptedException extends FormatException {
  const ZipEncryptedException(super.message);
}

/// Exception thrown when a ZIP extraction is cancelled cooperatively.
class ZipCancelledException implements Exception {
  final String message;

  const ZipCancelledException([this.message = 'ZIP 解压已取消']);

  @override
  String toString() => message;
}

/// Metadata parsed from a ZIP Central Directory entry without inflating its
/// payload into memory.
class ZipEntryMetadata {
  final String name;
  final Uint8List rawNameBytes;
  final bool isDirectory;
  final bool isSymlink;
  final int flags;
  final int compressionMethod;
  final int compressedSize;
  final int uncompressedSize;
  final int crc32;
  final int localHeaderOffset;
  final int versionMadeBy;
  final int externalFileAttributes;

  const ZipEntryMetadata({
    required this.name,
    required this.rawNameBytes,
    required this.isDirectory,
    required this.isSymlink,
    required this.flags,
    required this.compressionMethod,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.crc32,
    required this.localHeaderOffset,
    required this.versionMadeBy,
    required this.externalFileAttributes,
  });
}

/// Result of inspecting a ZIP archive's EOCD and Central Directory.
class ZipArchiveInspection {
  final int archiveSizeBytes;
  final int centralDirectoryOffset;
  final int centralDirectorySize;
  final int totalUncompressedBytes;
  final List<ZipEntryMetadata> entries;

  const ZipArchiveInspection({
    required this.archiveSizeBytes,
    required this.centralDirectoryOffset,
    required this.centralDirectorySize,
    required this.totalUncompressedBytes,
    required this.entries,
  });
}

/// A decoded entry from a standard ZIP archive (used by in-memory [PureDartZipReader.decodeBytes]).
class ZipArchiveEntry {
  final String name;
  final bool isDirectory;
  final bool isSymlink;
  final int compressedSize;
  final int uncompressedSize;
  final int crc32;
  final Uint8List bytes;

  const ZipArchiveEntry({
    required this.name,
    required this.isDirectory,
    this.isSymlink = false,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.crc32,
    required this.bytes,
  });
}

/// Incremental IEEE 802.3 CRC-32 calculator for streaming verification.
class IncrementalCrc32 {
  int _crc = 0xFFFFFFFF;

  void add(List<int> chunk) {
    var crc = _crc;
    final table = PureDartZipReader._crcTable;
    for (var i = 0; i < chunk.length; i++) {
      crc = table[(crc ^ chunk[i]) & 0xFF] ^ (crc >>> 8);
    }
    _crc = crc;
  }

  int get value => (_crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

/// Hardened zero-dependency pure-Dart ZIP archive reader.
///
/// Supports Store (method 0) and Deflate (method 8) via `dart:io`
/// `ZLibDecoder(raw: true)`, with:
/// - Pre-extraction ZIP bomb & resource limit enforcement
/// - Streaming / chunked file extraction (`inspectFile` + `extractEntryToFile`)
///   so neither the full archive nor all extracted tracks reside in RAM at once
/// - Strict EOCD, Central Directory, Local File Header, and CRC-32 validation
/// - Explicit rejection of encrypted, multi-disk, ZIP64, and unsupported-method
///   archives
/// - Unix symlink detection and strict Zip-Slip / UNC / Windows reserved name
///   path sanitization.
class PureDartZipReader {
  static const int _sigEocd = 0x06054b50;
  static const int _sigZip64Locator = 0x07064b50;
  static const int _sigCentralDir = 0x02014b50;
  static const int _sigLocalHeader = 0x04034b50;

  static const int _methodStore = 0;
  static const int _methodDeflate = 8;
  static const int _chunkSize = 64 * 1024;

  static const Set<String> _windowsReservedNames = <String>{
    'CON',
    'PRN',
    'AUX',
    'NUL',
    'COM1',
    'COM2',
    'COM3',
    'COM4',
    'COM5',
    'COM6',
    'COM7',
    'COM8',
    'COM9',
    'LPT1',
    'LPT2',
    'LPT3',
    'LPT4',
    'LPT5',
    'LPT6',
    'LPT7',
    'LPT8',
    'LPT9',
  };

  /// Inspects a ZIP file's EOCD and Central Directory directly from disk using
  /// bounded reads, enforcing all [limits] before any entry is decompressed.
  static Future<ZipArchiveInspection> inspectFile(
    RandomAccessFile raf, {
    ZipReadLimits limits = const ZipReadLimits(),
  }) async {
    final fileLength = await raf.length();
    if (fileLength < 22) {
      throw const FormatException('无效的 ZIP 压缩包：文件过小');
    }
    if (fileLength > limits.maxArchiveBytes) {
      throw ZipLimitException(
        'ZIP 文件大小超限（$fileLength 字节 > 上限 ${limits.maxArchiveBytes} 字节）',
      );
    }

    final tailLength = fileLength < 65557 ? fileLength : 65557;
    final tailStart = fileLength - tailLength;
    await raf.setPosition(tailStart);
    final tailBytes = await _readExact(raf, tailLength);
    final tailData = ByteData.sublistView(tailBytes);

    final eocdRel = _findValidatedEocd(tailBytes, tailData);
    if (eocdRel < 0) {
      throw const FormatException(
        '无效的 ZIP 压缩包：未找到有效的 End of Central Directory',
      );
    }
    final eocdAbs = tailStart + eocdRel;

    final eocdInfo = _parseAndValidateEocd(
      tailBytes: tailBytes,
      tailData: tailData,
      eocdRel: eocdRel,
      eocdAbs: eocdAbs,
      fileLength: fileLength,
      limits: limits,
    );

    await raf.setPosition(eocdInfo.cdOffset);
    final cdBytes = await _readExact(raf, eocdInfo.cdSize);
    final entries = _parseCentralDirectory(
      cdBytes: cdBytes,
      expectedEntries: eocdInfo.totalEntries,
      cdOffset: eocdInfo.cdOffset,
      limits: limits,
    );

    var totalUncompressed = 0;
    for (final entry in entries) {
      totalUncompressed += entry.uncompressedSize;
    }

    return ZipArchiveInspection(
      archiveSizeBytes: fileLength,
      centralDirectoryOffset: eocdInfo.cdOffset,
      centralDirectorySize: eocdInfo.cdSize,
      totalUncompressedBytes: totalUncompressed,
      entries: List<ZipEntryMetadata>.unmodifiable(entries),
    );
  }

  /// Streams a single ZIP entry from [raf] directly to [destination] in 64 KiB
  /// chunks while verifying Local File Header consistency, runtime size caps,
  /// cancellation, and IEEE 802.3 CRC-32.
  static Future<int> extractEntryToFile({
    required RandomAccessFile raf,
    required ZipEntryMetadata entry,
    required File destination,
    required int centralDirectoryOffset,
    ZipReadLimits limits = const ZipReadLimits(),
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) {
      throw const ZipCancelledException();
    }
    if (entry.isDirectory || entry.isSymlink) {
      throw FormatException('不能将目录或符号链接条目解压为普通文件：${entry.name}');
    }

    final payloadStart = await _validateLocalHeaderFromFile(
      raf: raf,
      entry: entry,
      centralDirectoryOffset: centralDirectoryOffset,
    );
    final payloadEnd = payloadStart + entry.compressedSize;
    if (payloadEnd > centralDirectoryOffset) {
      throw FormatException('ZIP 条目压缩数据越界：${entry.name}');
    }

    await destination.parent.create(recursive: true);
    final fileSink = destination.openWrite();
    final crc = IncrementalCrc32();
    var writtenBytes = 0;

    void handleDecompressedChunk(List<int> chunk) {
      if (isCancelled?.call() == true) {
        throw const ZipCancelledException();
      }
      if (chunk.isEmpty) return;
      writtenBytes += chunk.length;
      if (writtenBytes > limits.maxEntryUncompressedBytes) {
        throw ZipLimitException(
          'ZIP 条目实际解压大小超过安全上限（${entry.name} > ${limits.maxEntryUncompressedBytes} 字节）',
        );
      }
      if (writtenBytes > entry.uncompressedSize) {
        throw FormatException(
          'ZIP 条目实际解压大小超过头部声明（${entry.name}，声明 ${entry.uncompressedSize} 字节）',
        );
      }
      crc.add(chunk);
      fileSink.add(chunk);
    }

    try {
      await raf.setPosition(payloadStart);
      if (entry.compressionMethod == _methodStore) {
        var remaining = entry.compressedSize;
        while (remaining > 0) {
          if (isCancelled?.call() == true) {
            throw const ZipCancelledException();
          }
          final toRead = remaining < _chunkSize ? remaining : _chunkSize;
          final chunk = await _readExact(raf, toRead);
          handleDecompressedChunk(chunk);
          remaining -= toRead;
        }
      } else if (entry.compressionMethod == _methodDeflate) {
        final outputSink = _CallbackByteSink(handleDecompressedChunk);
        final inflateSink = ZLibDecoder(
          raw: true,
        ).startChunkedConversion(outputSink);
        var remaining = entry.compressedSize;
        while (remaining > 0) {
          if (isCancelled?.call() == true) {
            throw const ZipCancelledException();
          }
          final toRead = remaining < _chunkSize ? remaining : _chunkSize;
          final chunk = await _readExact(raf, toRead);
          inflateSink.add(chunk);
          remaining -= toRead;
        }
        inflateSink.close();
      } else {
        throw UnsupportedError(
          '不支持的 ZIP 压缩算法 (${entry.compressionMethod})：${entry.name}',
        );
      }

      await fileSink.flush();
      await fileSink.close();
    } catch (_) {
      try {
        await fileSink.close();
      } catch (_) {
        // Ignore close error on failed extraction.
      }
      try {
        if (await destination.exists()) {
          await destination.delete();
        }
      } catch (_) {
        // Best-effort cleanup of partial output.
      }
      rethrow;
    }

    if (writtenBytes != entry.uncompressedSize) {
      await _safeDelete(destination);
      throw FormatException(
        'ZIP 解压大小不匹配：${entry.name}（期望 ${entry.uncompressedSize}，实际 $writtenBytes）',
      );
    }
    final actualCrc = crc.value;
    if (actualCrc != entry.crc32) {
      await _safeDelete(destination);
      throw FormatException('ZIP CRC-32 校验失败：${entry.name}');
    }

    return writtenBytes;
  }

  /// Decodes a ZIP archive from an in-memory byte buffer while enforcing all
  /// structural integrity checks and [limits]. Prefer [inspectFile] +
  /// [extractEntryToFile] for large archives on disk.
  static List<ZipArchiveEntry> decodeBytes(
    Uint8List archiveBytes, {
    ZipReadLimits limits = const ZipReadLimits(),
  }) {
    if (archiveBytes.length < 22) {
      throw const FormatException('无效的 ZIP 压缩包：文件过小');
    }
    if (archiveBytes.length > limits.maxArchiveBytes) {
      throw ZipLimitException(
        'ZIP 文件大小超限（${archiveBytes.length} 字节 > 上限 ${limits.maxArchiveBytes} 字节）',
      );
    }

    final data = ByteData.sublistView(archiveBytes);
    final tailStart = (archiveBytes.length - 65557).clamp(
      0,
      archiveBytes.length,
    );
    final tailBytes = Uint8List.sublistView(archiveBytes, tailStart);
    final tailData = ByteData.sublistView(tailBytes);
    final eocdRel = _findValidatedEocd(tailBytes, tailData);
    if (eocdRel < 0) {
      throw const FormatException(
        '无效的 ZIP 压缩包：未找到有效的 End of Central Directory',
      );
    }
    final eocdAbs = tailStart + eocdRel;

    final eocdInfo = _parseAndValidateEocd(
      tailBytes: tailBytes,
      tailData: tailData,
      eocdRel: eocdRel,
      eocdAbs: eocdAbs,
      fileLength: archiveBytes.length,
      limits: limits,
    );

    final cdBytes = Uint8List.sublistView(
      archiveBytes,
      eocdInfo.cdOffset,
      eocdInfo.cdOffset + eocdInfo.cdSize,
    );
    final metas = _parseCentralDirectory(
      cdBytes: cdBytes,
      expectedEntries: eocdInfo.totalEntries,
      cdOffset: eocdInfo.cdOffset,
      limits: limits,
    );

    final entries = <ZipArchiveEntry>[];
    for (final meta in metas) {
      if (meta.isDirectory || meta.isSymlink) {
        entries.add(
          ZipArchiveEntry(
            name: meta.name,
            isDirectory: meta.isDirectory,
            isSymlink: meta.isSymlink,
            compressedSize: meta.compressedSize,
            uncompressedSize: meta.uncompressedSize,
            crc32: meta.crc32,
            bytes: Uint8List(0),
          ),
        );
        continue;
      }

      final payloadStart = _validateLocalHeaderFromBytes(
        archiveBytes: archiveBytes,
        data: data,
        entry: meta,
        centralDirectoryOffset: eocdInfo.cdOffset,
      );
      final payloadEnd = payloadStart + meta.compressedSize;
      if (payloadEnd > eocdInfo.cdOffset) {
        throw FormatException('ZIP 条目数据越界或截断：${meta.name}');
      }

      final rawPayload = Uint8List.sublistView(
        archiveBytes,
        payloadStart,
        payloadEnd,
      );
      final decodedBytes = _decodeBoundedPayload(
        rawPayload: rawPayload,
        entry: meta,
        limits: limits,
      );

      if (decodedBytes.length != meta.uncompressedSize) {
        throw FormatException(
          'ZIP 解压大小不匹配：${meta.name}（期望 ${meta.uncompressedSize}，实际 ${decodedBytes.length}）',
        );
      }
      final actualCrc = computeCrc32(decodedBytes);
      if (actualCrc != meta.crc32) {
        throw FormatException('ZIP CRC-32 校验失败：${meta.name}');
      }

      entries.add(
        ZipArchiveEntry(
          name: meta.name,
          isDirectory: false,
          isSymlink: false,
          compressedSize: meta.compressedSize,
          uncompressedSize: meta.uncompressedSize,
          crc32: meta.crc32,
          bytes: decodedBytes,
        ),
      );
    }

    return entries;
  }

  /// Validates that an entry path cannot escape the target extraction root,
  /// does not use UNC/drive/absolute paths, control characters, Windows
  /// reserved device names, or exceed length/depth limits.
  static bool isSafeRelativeEntryPath(
    String rawName, {
    int maxFileNameLength = 255,
    int maxDirectoryDepth = 8,
  }) {
    if (rawName.isEmpty) return false;
    if (rawName.contains('\x00') ||
        RegExp(r'[\x00-\x1F\x7F]').hasMatch(rawName)) {
      return false;
    }
    if (rawName.startsWith(r'\\') || rawName.startsWith('//')) {
      return false;
    }

    final normalized = rawName.replaceAll('\\', '/').trim();
    if (normalized.isEmpty ||
        normalized.length > maxFileNameLength ||
        normalized.startsWith('/') ||
        RegExp(r'^[a-zA-Z]:').hasMatch(normalized)) {
      return false;
    }

    final rawSegments = normalized.split('/');
    final nonEmptySegments = <String>[];
    for (var i = 0; i < rawSegments.length; i++) {
      final seg = rawSegments[i];
      if (seg.isEmpty) {
        // Only a single trailing slash (for directory entries) is permitted.
        if (i != rawSegments.length - 1) return false;
        continue;
      }
      if (seg == '.' || seg == '..') {
        return false;
      }
      if (seg.endsWith('.') || seg.endsWith(' ')) {
        return false;
      }
      final baseUpper = seg.split('.').first.toUpperCase();
      if (_windowsReservedNames.contains(baseUpper)) {
        return false;
      }
      nonEmptySegments.add(seg);
    }

    if (nonEmptySegments.isEmpty) {
      return false;
    }
    // Depth counts parent directory nesting levels (files at root have depth 0).
    final directoryDepth = normalized.endsWith('/')
        ? nonEmptySegments.length
        : nonEmptySegments.length - 1;
    if (directoryDepth > maxDirectoryDepth) {
      return false;
    }

    return true;
  }

  /// Standard IEEE 802.3 CRC-32 checksum used by ZIP archives.
  static int computeCrc32(List<int> bytes) {
    final crc = IncrementalCrc32()..add(bytes);
    return crc.value;
  }

  static final List<int> _crcTable = List<int>.generate(256, (i) {
    var c = i;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    return c;
  }, growable: false);

  static int _findValidatedEocd(Uint8List tailBytes, ByteData tailData) {
    for (var i = tailBytes.length - 22; i >= 0; i--) {
      if (tailData.getUint32(i, Endian.little) == _sigEocd) {
        final commentLen = tailData.getUint16(i + 20, Endian.little);
        if (i + 22 + commentLen == tailBytes.length) {
          return i;
        }
      }
    }
    return -1;
  }

  static _EocdInfo _parseAndValidateEocd({
    required Uint8List tailBytes,
    required ByteData tailData,
    required int eocdRel,
    required int eocdAbs,
    required int fileLength,
    required ZipReadLimits limits,
  }) {
    final diskNumber = tailData.getUint16(eocdRel + 4, Endian.little);
    final cdStartDisk = tailData.getUint16(eocdRel + 6, Endian.little);
    final entriesOnDisk = tailData.getUint16(eocdRel + 8, Endian.little);
    final totalEntries = tailData.getUint16(eocdRel + 10, Endian.little);
    final cdSize = tailData.getUint32(eocdRel + 12, Endian.little);
    final cdOffset = tailData.getUint32(eocdRel + 16, Endian.little);

    // Check for ZIP64 End of Central Directory Locator right before EOCD.
    final hasZip64Locator =
        eocdRel >= 20 &&
        tailData.getUint32(eocdRel - 20, Endian.little) == _sigZip64Locator;
    if (hasZip64Locator ||
        diskNumber == 0xFFFF ||
        cdStartDisk == 0xFFFF ||
        entriesOnDisk == 0xFFFF ||
        totalEntries == 0xFFFF ||
        cdSize == 0xFFFFFFFF ||
        cdOffset == 0xFFFFFFFF) {
      throw UnsupportedError('暂不支持 ZIP64 格式压缩包');
    }

    if (diskNumber != 0 || cdStartDisk != 0 || entriesOnDisk != totalEntries) {
      throw UnsupportedError('不支持分卷/多磁盘 ZIP 压缩包');
    }

    if (totalEntries > limits.maxEntryCount) {
      throw ZipLimitException(
        'ZIP 条目数量超限（$totalEntries 条 > 上限 ${limits.maxEntryCount} 条）',
      );
    }

    if (cdOffset + cdSize > eocdAbs || cdOffset + cdSize > fileLength) {
      throw const FormatException('ZIP Central Directory 越界损坏');
    }

    return _EocdInfo(
      totalEntries: totalEntries,
      cdSize: cdSize,
      cdOffset: cdOffset,
    );
  }

  static List<ZipEntryMetadata> _parseCentralDirectory({
    required Uint8List cdBytes,
    required int expectedEntries,
    required int cdOffset,
    required ZipReadLimits limits,
  }) {
    final cdData = ByteData.sublistView(cdBytes);
    final entries = <ZipEntryMetadata>[];
    var cursor = 0;
    var cumulativeUncompressed = 0;

    for (var i = 0; i < expectedEntries; i++) {
      if (cursor + 46 > cdBytes.length) {
        throw const FormatException('ZIP Central Directory 条目截断');
      }
      final sig = cdData.getUint32(cursor, Endian.little);
      if (sig != _sigCentralDir) {
        throw const FormatException('ZIP Central Directory 签名无效');
      }

      final versionMadeBy = cdData.getUint16(cursor + 4, Endian.little);
      final flags = cdData.getUint16(cursor + 8, Endian.little);
      final method = cdData.getUint16(cursor + 10, Endian.little);
      final expectedCrc = cdData.getUint32(cursor + 16, Endian.little);
      final compressedSize = cdData.getUint32(cursor + 20, Endian.little);
      final uncompressedSize = cdData.getUint32(cursor + 24, Endian.little);
      final nameLen = cdData.getUint16(cursor + 28, Endian.little);
      final extraLen = cdData.getUint16(cursor + 30, Endian.little);
      final commentLen = cdData.getUint16(cursor + 32, Endian.little);
      final diskStart = cdData.getUint16(cursor + 34, Endian.little);
      final externalAttr = cdData.getUint32(cursor + 38, Endian.little);
      final localHeaderOffset = cdData.getUint32(cursor + 42, Endian.little);

      final recordEnd = cursor + 46 + nameLen + extraLen + commentLen;
      if (recordEnd > cdBytes.length) {
        throw const FormatException('ZIP Central Directory 条目元数据越界');
      }

      final rawNameBytes = Uint8List.fromList(
        cdBytes.sublist(cursor + 46, cursor + 46 + nameLen),
      );
      final extraBytes = Uint8List.sublistView(
        cdBytes,
        cursor + 46 + nameLen,
        cursor + 46 + nameLen + extraLen,
      );
      cursor = recordEnd;

      final isUtf8 = (flags & 0x0800) != 0;
      final name = isUtf8
          ? utf8.decode(rawNameBytes, allowMalformed: false)
          : _decodeBestEffortName(rawNameBytes);

      if (diskStart != 0) {
        throw UnsupportedError('不支持分卷/多磁盘 ZIP 条目：$name');
      }
      if (compressedSize == 0xFFFFFFFF ||
          uncompressedSize == 0xFFFFFFFF ||
          localHeaderOffset == 0xFFFFFFFF ||
          _hasZip64ExtraField(extraBytes)) {
        throw UnsupportedError('暂不支持 ZIP64 格式条目：$name');
      }
      if ((flags & 0x0001) != 0 || (flags & 0x0040) != 0) {
        throw ZipEncryptedException('不支持加密的 ZIP 压缩包：$name');
      }

      if (name.length > limits.maxFileNameLength) {
        throw ZipLimitException(
          'ZIP 条目路径过长（${name.length} 字符 > 上限 ${limits.maxFileNameLength}）：$name',
        );
      }

      final normalizedForDepth = name.replaceAll('\\', '/').trim();
      final depthSegments = normalizedForDepth
          .split('/')
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      final dirDepth = normalizedForDepth.endsWith('/')
          ? depthSegments.length
          : (depthSegments.isEmpty ? 0 : depthSegments.length - 1);
      if (dirDepth > limits.maxDirectoryDepth) {
        throw ZipLimitException(
          'ZIP 目录深度超限（$dirDepth 层 > 上限 ${limits.maxDirectoryDepth} 层）：$name',
        );
      }

      final isUnix = (versionMadeBy >> 8) == 3;
      final unixMode = (externalAttr >> 16) & 0xF000;
      final isSymlink = isUnix && unixMode == 0xA000;
      final isDirectory = name.endsWith('/') || (isUnix && unixMode == 0x4000);

      if (!isDirectory && !isSymlink) {
        if (method != _methodStore && method != _methodDeflate) {
          throw UnsupportedError('不支持的 ZIP 压缩算法 ($method)：$name');
        }
        if (uncompressedSize > limits.maxEntryUncompressedBytes) {
          throw ZipLimitException(
            'ZIP 单文件解压大小超限（$name：$uncompressedSize 字节 > 上限 ${limits.maxEntryUncompressedBytes} 字节）',
          );
        }
        cumulativeUncompressed += uncompressedSize;
        if (cumulativeUncompressed > limits.maxTotalUncompressedBytes) {
          throw ZipLimitException(
            'ZIP 总解压大小超限（$cumulativeUncompressed 字节 > 上限 ${limits.maxTotalUncompressedBytes} 字节）',
          );
        }
        if (compressedSize == 0 && uncompressedSize > 0) {
          throw ZipLimitException('ZIP 条目压缩大小异常（可能为压缩炸弹）：$name');
        }
        if (uncompressedSize > limits.compressionRatioThresholdBytes &&
            compressedSize > 0) {
          final ratio = uncompressedSize / compressedSize;
          if (ratio > limits.maxCompressionRatio) {
            throw ZipLimitException(
              'ZIP 条目压缩比异常（$name：${ratio.toStringAsFixed(1)}x > 上限 ${limits.maxCompressionRatio.toStringAsFixed(1)}x）',
            );
          }
        }
        if (localHeaderOffset >= cdOffset) {
          throw FormatException('ZIP 本地文件头偏移越界：$name');
        }
      }

      entries.add(
        ZipEntryMetadata(
          name: name,
          rawNameBytes: rawNameBytes,
          isDirectory: isDirectory,
          isSymlink: isSymlink,
          flags: flags,
          compressionMethod: method,
          compressedSize: compressedSize,
          uncompressedSize: uncompressedSize,
          crc32: expectedCrc,
          localHeaderOffset: localHeaderOffset,
          versionMadeBy: versionMadeBy,
          externalFileAttributes: externalAttr,
        ),
      );
    }

    return entries;
  }

  static Future<int> _validateLocalHeaderFromFile({
    required RandomAccessFile raf,
    required ZipEntryMetadata entry,
    required int centralDirectoryOffset,
  }) async {
    if (entry.localHeaderOffset + 30 > centralDirectoryOffset) {
      throw FormatException('ZIP 本地文件头越界：${entry.name}');
    }
    await raf.setPosition(entry.localHeaderOffset);
    final headerBytes = await _readExact(raf, 30);
    final header = ByteData.sublistView(headerBytes);

    if (header.getUint32(0, Endian.little) != _sigLocalHeader) {
      throw FormatException('ZIP 本地文件头签名无效：${entry.name}');
    }
    final localFlags = header.getUint16(6, Endian.little);
    final localMethod = header.getUint16(8, Endian.little);
    final localCrc = header.getUint32(14, Endian.little);
    final localCompSize = header.getUint32(18, Endian.little);
    final localUncompSize = header.getUint32(22, Endian.little);
    final localNameLen = header.getUint16(26, Endian.little);
    final localExtraLen = header.getUint16(28, Endian.little);

    final nameStart = entry.localHeaderOffset + 30;
    if (nameStart + localNameLen + localExtraLen > centralDirectoryOffset) {
      throw FormatException('ZIP 本地文件头扩展字段越界：${entry.name}');
    }
    final localNameBytes = await _readExact(raf, localNameLen);

    _assertLocalMatchesCentral(
      entry: entry,
      localFlags: localFlags,
      localMethod: localMethod,
      localCrc: localCrc,
      localCompSize: localCompSize,
      localUncompSize: localUncompSize,
      localNameBytes: localNameBytes,
    );

    return nameStart + localNameLen + localExtraLen;
  }

  static int _validateLocalHeaderFromBytes({
    required Uint8List archiveBytes,
    required ByteData data,
    required ZipEntryMetadata entry,
    required int centralDirectoryOffset,
  }) {
    final offset = entry.localHeaderOffset;
    if (offset + 30 > centralDirectoryOffset) {
      throw FormatException('ZIP 本地文件头越界：${entry.name}');
    }
    if (data.getUint32(offset, Endian.little) != _sigLocalHeader) {
      throw FormatException('ZIP 本地文件头签名无效：${entry.name}');
    }

    final localFlags = data.getUint16(offset + 6, Endian.little);
    final localMethod = data.getUint16(offset + 8, Endian.little);
    final localCrc = data.getUint32(offset + 14, Endian.little);
    final localCompSize = data.getUint32(offset + 18, Endian.little);
    final localUncompSize = data.getUint32(offset + 22, Endian.little);
    final localNameLen = data.getUint16(offset + 26, Endian.little);
    final localExtraLen = data.getUint16(offset + 28, Endian.little);

    final nameStart = offset + 30;
    if (nameStart + localNameLen + localExtraLen > centralDirectoryOffset) {
      throw FormatException('ZIP 本地文件头扩展字段越界：${entry.name}');
    }
    final localNameBytes = Uint8List.sublistView(
      archiveBytes,
      nameStart,
      nameStart + localNameLen,
    );

    _assertLocalMatchesCentral(
      entry: entry,
      localFlags: localFlags,
      localMethod: localMethod,
      localCrc: localCrc,
      localCompSize: localCompSize,
      localUncompSize: localUncompSize,
      localNameBytes: localNameBytes,
    );

    return nameStart + localNameLen + localExtraLen;
  }

  static void _assertLocalMatchesCentral({
    required ZipEntryMetadata entry,
    required int localFlags,
    required int localMethod,
    required int localCrc,
    required int localCompSize,
    required int localUncompSize,
    required Uint8List localNameBytes,
  }) {
    if ((localFlags & 0x0001) != 0 || (localFlags & 0x0040) != 0) {
      throw ZipEncryptedException('不支持加密的 ZIP 条目：${entry.name}');
    }
    if (localMethod != entry.compressionMethod) {
      throw FormatException('ZIP 本地头与中央目录压缩方式不一致：${entry.name}');
    }
    if (!_bytesEqual(localNameBytes, entry.rawNameBytes)) {
      throw FormatException('ZIP 本地头与中央目录文件名不一致：${entry.name}');
    }
    final hasDataDescriptor = (localFlags & 0x0008) != 0;
    if (!hasDataDescriptor) {
      if (localCrc != entry.crc32 ||
          localCompSize != entry.compressedSize ||
          localUncompSize != entry.uncompressedSize) {
        throw FormatException('ZIP 本地头与中央目录校验字段不一致：${entry.name}');
      }
    }
  }

  static Uint8List _decodeBoundedPayload({
    required Uint8List rawPayload,
    required ZipEntryMetadata entry,
    required ZipReadLimits limits,
  }) {
    if (entry.compressionMethod == _methodStore) {
      if (rawPayload.length > limits.maxEntryUncompressedBytes) {
        throw ZipLimitException('ZIP 条目解压大小超过安全上限：${entry.name}');
      }
      return Uint8List.fromList(rawPayload);
    }
    if (entry.compressionMethod == _methodDeflate) {
      final builder = BytesBuilder(copy: false);
      var total = 0;
      final sink = _CallbackByteSink((chunk) {
        total += chunk.length;
        if (total > limits.maxEntryUncompressedBytes) {
          throw ZipLimitException('ZIP 条目实际解压大小超过安全上限：${entry.name}');
        }
        if (total > entry.uncompressedSize) {
          throw FormatException('ZIP 条目实际解压大小超过头部声明：${entry.name}');
        }
        builder.add(chunk);
      });
      final inflateSink = ZLibDecoder(raw: true).startChunkedConversion(sink);
      for (var i = 0; i < rawPayload.length; i += _chunkSize) {
        final end = (i + _chunkSize < rawPayload.length)
            ? i + _chunkSize
            : rawPayload.length;
        inflateSink.add(Uint8List.sublistView(rawPayload, i, end));
      }
      inflateSink.close();
      return builder.takeBytes();
    }
    throw UnsupportedError(
      '不支持的 ZIP 压缩算法 (${entry.compressionMethod})：${entry.name}',
    );
  }

  static bool _hasZip64ExtraField(Uint8List extra) {
    final data = ByteData.sublistView(extra);
    var offset = 0;
    while (offset + 4 <= extra.length) {
      final headerId = data.getUint16(offset, Endian.little);
      final size = data.getUint16(offset + 2, Endian.little);
      if (headerId == 0x0001) {
        return true;
      }
      offset += 4 + size;
    }
    return false;
  }

  static bool _bytesEqual(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static Future<Uint8List> _readExact(RandomAccessFile raf, int length) async {
    if (length == 0) return Uint8List(0);
    final bytes = await raf.read(length);
    if (bytes.length != length) {
      throw const FormatException('ZIP 文件数据意外截断');
    }
    return bytes;
  }

  static Future<void> _safeDelete(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Best-effort cleanup.
    }
  }

  static String _decodeBestEffortName(Uint8List nameBytes) {
    try {
      return utf8.decode(nameBytes, allowMalformed: false);
    } catch (_) {
      try {
        return gbk.decode(nameBytes);
      } catch (_) {
        try {
          return shiftJis.decode(nameBytes);
        } catch (_) {
          return latin1.decode(nameBytes);
        }
      }
    }
  }
}

class _EocdInfo {
  final int totalEntries;
  final int cdSize;
  final int cdOffset;

  const _EocdInfo({
    required this.totalEntries,
    required this.cdSize,
    required this.cdOffset,
  });
}

class _CallbackByteSink implements Sink<List<int>> {
  final void Function(List<int> chunk) _onData;

  _CallbackByteSink(this._onData);

  @override
  void add(List<int> data) => _onData(data);

  @override
  void close() {}
}
