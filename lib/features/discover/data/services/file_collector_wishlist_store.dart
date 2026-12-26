import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:charset/charset.dart';

import '../../domain/models/collector_wishlist_models.dart';
import '../../domain/services/collector_wishlist_parser.dart';
import '../../domain/services/collector_wishlist_store.dart';

/// Hardened file-backed JSON implementation of [CollectorWishlistStore].
///
/// Guarantees:
/// - Per-path async mutex serializing all reads and writes so concurrent
///   imports/removals never clobber each other.
/// - Atomic replacement without a delete-before-rename data-loss window
///   (direct atomic rename on POSIX; backup-and-restore swap on Windows).
/// - Automatic recovery from `.bak` if a previous Windows swap was interrupted.
/// - Diagnostic [CollectorWishlistStorageException] on corrupted JSON or I/O
///   errors instead of silently returning empty lists.
/// - BOM-aware UTF-8 / UTF-16 / GBK / Shift-JIS / garbled text decoding.
class FileCollectorWishlistStore implements CollectorWishlistStore {
  static final Map<String, Future<void>> _pathLocks = <String, Future<void>>{};
  static int _tmpSeq = 0;

  final Future<String> Function() _filePathResolver;

  FileCollectorWishlistStore({
    required Future<String> Function() filePathResolver,
  }) : _filePathResolver = filePathResolver;

  @override
  Future<List<CollectorWishlistItem>> loadItems() async {
    final path = await _filePathResolver();
    return _synchronized(path, () => _readUnlocked(path));
  }

  @override
  Future<CollectorWishlistParseResult> importText(
    String rawText, {
    String? sourceName,
  }) async {
    final parsed = CollectorWishlistParser.parseAuto(
      rawText,
      fileName: sourceName,
    );
    if (parsed.items.isEmpty) {
      return parsed;
    }
    final path = await _filePathResolver();
    await _synchronized(path, () async {
      final existing = await _readUnlocked(path);
      final byId = <String, CollectorWishlistItem>{
        for (final item in existing) item.id: item,
      };
      for (final item in parsed.items) {
        byId.putIfAbsent(item.id, () => item);
      }
      await _writeAtomicUnlocked(path, byId.values.toList(growable: false));
    });
    return parsed;
  }

  @override
  Future<CollectorWishlistParseResult> importFile(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw FileSystemException('清单文件不存在', filePath);
    }
    final bytes = await file.readAsBytes();
    final content = decodeTextBytes(bytes);
    final normalized = filePath.replaceAll('\\', '/');
    final fileName = normalized.split('/').last;
    return importText(content, sourceName: fileName);
  }

  @override
  Future<void> removeItem(String id) async {
    final path = await _filePathResolver();
    await _synchronized(path, () async {
      final current = await _readUnlocked(path);
      final next = current
          .where((item) => item.id != id)
          .toList(growable: false);
      await _writeAtomicUnlocked(path, next);
    });
  }

  @override
  Future<void> clear() async {
    final path = await _filePathResolver();
    await _synchronized(path, () async {
      await _writeAtomicUnlocked(path, const <CollectorWishlistItem>[]);
    });
  }

  Future<T> _synchronized<T>(String path, Future<T> Function() action) async {
    final key = _lockKey(path);
    final previous = _pathLocks[key] ?? Future<void>.value();
    final completer = Completer<void>();
    final nextTail = previous.whenComplete(() => completer.future);
    _pathLocks[key] = nextTail;

    await previous;
    try {
      return await action();
    } finally {
      completer.complete();
      if (identical(_pathLocks[key], nextTail)) {
        _pathLocks.remove(key);
      }
    }
  }

  Future<List<CollectorWishlistItem>> _readUnlocked(String path) async {
    final file = File(path);
    final backup = File('$path.bak');

    // Recover automatically if a previous Windows swap crashed after moving
    // the primary file to `.bak`.
    if (!await file.exists() && await backup.exists()) {
      try {
        await backup.rename(path);
      } catch (error) {
        throw CollectorWishlistStorageException(
          '恢复收藏清单备份文件失败：$error',
          path: path,
          cause: error,
        );
      }
    }

    if (!await file.exists()) {
      return const <CollectorWishlistItem>[];
    }

    final String raw;
    try {
      raw = await file.readAsString();
    } catch (error) {
      throw CollectorWishlistStorageException(
        '读取收藏清单文件失败（$path）：$error',
        path: path,
        cause: error,
      );
    }

    if (raw.trim().isEmpty) {
      throw CollectorWishlistStorageException(
        '收藏清单文件为空或已损坏（$path）',
        path: path,
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (error) {
      throw CollectorWishlistStorageException(
        '收藏清单 JSON 格式损坏（$path）：${error.message}',
        path: path,
        cause: error,
      );
    }

    if (decoded is! List) {
      throw CollectorWishlistStorageException(
        '收藏清单 JSON 顶层结构无效（期望数组，实际为 ${decoded.runtimeType}）：$path',
        path: path,
      );
    }

    final items = <CollectorWishlistItem>[];
    for (var i = 0; i < decoded.length; i++) {
      final entry = decoded[i];
      if (entry is! Map<String, Object?>) {
        throw CollectorWishlistStorageException(
          '收藏清单第 ${i + 1} 项数据结构无效（期望对象）：$path',
          path: path,
        );
      }
      final item = CollectorWishlistItem.fromJson(entry);
      if (item.id.isNotEmpty && item.title.isNotEmpty) {
        items.add(item);
      }
    }
    return items;
  }

  Future<void> _writeAtomicUnlocked(
    String path,
    List<CollectorWishlistItem> items,
  ) async {
    final file = File(path);
    await file.parent.create(recursive: true);

    _tmpSeq++;
    final tmp = File(
      '$path.tmp.${pid}_${DateTime.now().microsecondsSinceEpoch}_$_tmpSeq',
    );
    final backup = File('$path.bak');
    final encoded = jsonEncode(
      items.map((item) => item.toJson()).toList(growable: false),
    );

    try {
      await tmp.writeAsString(encoded, flush: true);

      if (!Platform.isWindows) {
        // On POSIX (macOS / iOS / Linux / Android), rename() atomically
        // replaces the destination inode without deleting the original first.
        await tmp.rename(path);
        return;
      }

      // On Windows, File.rename() cannot overwrite an existing destination
      // reliably; move the existing file to `.bak` first and restore on error.
      var movedOriginalToBackup = false;
      try {
        if (await file.exists()) {
          if (await backup.exists()) {
            await backup.delete();
          }
          await file.rename(backup.path);
          movedOriginalToBackup = true;
        }
        await tmp.rename(path);
        if (movedOriginalToBackup && await backup.exists()) {
          try {
            await backup.delete();
          } catch (_) {
            // Best-effort cleanup of obsolete backup after committed write.
          }
        }
      } catch (error) {
        if (movedOriginalToBackup &&
            !await file.exists() &&
            await backup.exists()) {
          try {
            await backup.rename(path);
          } catch (_) {
            // Backup remains on disk for recovery on next load.
          }
        }
        rethrow;
      }
    } catch (error) {
      try {
        if (await tmp.exists()) {
          await tmp.delete();
        }
      } catch (_) {
        // Ignore best-effort temp cleanup errors.
      }
      throw CollectorWishlistStorageException(
        '保存收藏清单失败（$path）：$error',
        path: path,
        cause: error,
      );
    }
  }

  /// Decodes raw wishlist bytes with explicit BOM handling and scored
  /// UTF-8 / GBK / Shift-JIS detection.
  static String decodeTextBytes(List<int> bytes) {
    if (bytes.isEmpty) return '';

    // UTF-8 BOM
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return utf8.decode(bytes.sublist(3), allowMalformed: true);
    }

    // UTF-16 LE BOM
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return _decodeUtf16(bytes.sublist(2), littleEndian: true);
    }

    // UTF-16 BE BOM
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return _decodeUtf16(bytes.sublist(2), littleEndian: false);
    }

    // Strict UTF-8 first (covers pure ASCII and valid UTF-8).
    try {
      return utf8.decode(bytes, allowMalformed: false);
    } catch (_) {
      // Fall through to CJK legacy encoding scoring.
    }

    String? gbkText;
    try {
      gbkText = gbk.decode(bytes);
    } catch (_) {
      gbkText = null;
    }

    String? sjisText;
    try {
      sjisText = shiftJis.decode(bytes);
    } catch (_) {
      sjisText = null;
    }

    if (gbkText != null && sjisText != null) {
      final sjisScore = _scoreDecodedText(sjisText, preferJapaneseKana: true);
      final gbkScore = _scoreDecodedText(gbkText, preferJapaneseKana: false);
      if (sjisScore > gbkScore) {
        return sjisText;
      }
      return gbkText;
    }
    if (gbkText != null) return gbkText;
    if (sjisText != null) return sjisText;

    return utf8.decode(bytes, allowMalformed: true);
  }

  static String _decodeUtf16(List<int> bytes, {required bool littleEndian}) {
    final codeUnits = <int>[];
    for (var i = 0; i + 1 < bytes.length; i += 2) {
      final unit = littleEndian
          ? (bytes[i] | (bytes[i + 1] << 8))
          : ((bytes[i] << 8) | bytes[i + 1]);
      codeUnits.add(unit);
    }
    return String.fromCharCodes(codeUnits);
  }

  static int _scoreDecodedText(
    String text, {
    required bool preferJapaneseKana,
  }) {
    var score = 0;
    var kanaCount = 0;
    var cjkCount = 0;
    var badCount = 0;

    for (final r in text.runes) {
      if (r == 0xFFFD || (r < 0x20 && r != 0x09 && r != 0x0A && r != 0x0D)) {
        badCount++;
        score -= 20;
      } else if ((r >= 0x3040 && r <= 0x309F) || (r >= 0x30A0 && r <= 0x30FF)) {
        // Hiragana & Katakana strongly indicate Shift-JIS when present.
        kanaCount++;
        score += preferJapaneseKana ? 12 : 4;
      } else if (r >= 0x4E00 && r <= 0x9FFF) {
        cjkCount++;
        score += 3;
      } else if (r >= 0x20 && r <= 0x7E) {
        score += 1;
      } else if (r >= 0xFF61 && r <= 0xFF9F) {
        // Halfwidth Katakana often appears as Shift-JIS mojibake when decoded
        // wrongly, or valid compact Japanese; mild penalty unless kana exists.
        score -= 2;
      } else if (r >= 0xE000 && r <= 0xF8FF) {
        // Private Use Area characters are classic wrong-encoding artifacts.
        badCount++;
        score -= 15;
      }
    }

    if (preferJapaneseKana && kanaCount > 0 && badCount == 0) {
      score += kanaCount * 6;
    }
    if (!preferJapaneseKana &&
        cjkCount > 0 &&
        kanaCount == 0 &&
        badCount == 0) {
      score += cjkCount * 2;
    }
    return score;
  }

  static String _lockKey(String path) =>
      File(path).absolute.path.replaceAll('\\', '/').toLowerCase();
}
