import 'dart:io';
import 'dart:math' as math;

import '../../../project/domain/models/lyric_document.dart';
import '../../domain/formats/karaoke_word_timing_polisher.dart';
import '../../domain/formats/lyric_format_codec.dart';

/// Stage identifier for injectable file operations and fault-injection tests.
enum AtomicReplaceStage {
  writeTemp,
  renameDirect,
  backupExisting,
  renameTempToTarget,
  restoreBackup,
  cleanupTemp,
  cleanupBackup,
}

/// Low-level file-system adapter used by [MultiformatLyricFileIo] so atomic
/// replacement logic can be fault-injected deterministically across platforms.
abstract class AtomicFileSystemOps {
  bool get isWindows;

  Future<bool> exists(String path);

  Future<void> createParentDirectory(String path);

  Future<void> writeStringFlush(String path, String content);

  Future<void> rename(String fromPath, String toPath);

  Future<void> delete(String path);
}

/// Default `dart:io` implementation of [AtomicFileSystemOps].
class LocalAtomicFileSystemOps implements AtomicFileSystemOps {
  const LocalAtomicFileSystemOps();

  @override
  bool get isWindows => Platform.isWindows;

  @override
  Future<bool> exists(String path) => File(path).exists();

  @override
  Future<void> createParentDirectory(String path) =>
      File(path).parent.create(recursive: true);

  @override
  Future<void> writeStringFlush(String path, String content) =>
      File(path).writeAsString(content, flush: true);

  @override
  Future<void> rename(String fromPath, String toPath) async {
    await File(fromPath).rename(toPath);
  }

  @override
  Future<void> delete(String path) async {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  }
}

/// Non-fatal cleanup warning emitted when post-commit sidecar deletion fails
/// after the target file has already been safely replaced.
typedef AtomicCleanupWarningHandler =
    void Function(AtomicReplaceStage stage, String path, Object error);

/// Data-layer file I/O adapter for reading, writing, and batch-converting
/// multi-format lyric files (`.lrc`, `.elrc`, `.ass`, `.srt`, `.vtt`, `.ttml`).
///
/// Guarantees that replacing an existing lyric file never deletes the original
/// before a verified replacement is in place:
/// - On POSIX, writes & flushes a unique sibling temporary file and performs an
///   atomic `rename(2)` directly over the target.
/// - On Windows (or when direct overwrite rename is rejected on an existing
///   target), renames the existing target to a unique sibling backup first,
///   then renames the flushed temp file into place, and automatically rolls
///   back the backup if the second rename fails.
class MultiformatLyricFileIo {
  final LyricFormatRegistry registry;
  final KaraokeWordTimingPolisher polisher;
  final AtomicFileSystemOps fileOps;
  final AtomicCleanupWarningHandler? onCleanupWarning;

  static int _tempSequence = 0;
  static final math.Random _random = math.Random();

  const MultiformatLyricFileIo({
    this.registry = const LyricFormatRegistry(),
    this.polisher = const KaraokeWordTimingPolisher(),
    this.fileOps = const LocalAtomicFileSystemOps(),
    this.onCleanupWarning,
  });

  /// Reads and auto-parses a lyric file from [path].
  Future<LyricParseResult> readFile(
    String path, {
    String defaultLanguage = 'und',
  }) async {
    final file = File(path);
    final raw = await file.readAsString();
    return registry.parseAuto(
      raw,
      fileName: _basename(path),
      defaultLanguage: defaultLanguage,
    );
  }

  /// Safely and atomically serializes [document] in [format] to [path].
  ///
  /// The original file at [path] is never deleted prior to replacement:
  /// - Temp and backup files are created in the same parent directory with
  ///   PID + microsecond + monotonic counter + random nonce suffixes to avoid
  ///   concurrent collisions and cross-filesystem moves.
  /// - Any failure during temp write, backup move, or target replacement
  ///   preserves (or restores) the original file at [path] and cleans up the
  ///   temporary file.
  Future<void> writeFile({
    required String path,
    required LyricDocument document,
    required LyricFileFormat format,
    LyricSerializeOptions options = const LyricSerializeOptions(),
    bool polishKaraokeWords = false,
  }) async {
    final effectiveDoc = polishKaraokeWords
        ? polisher.polish(document).document
        : document;
    final content = registry
        .codecFor(format)
        .serialize(effectiveDoc, options: options);

    await writeRawAtomically(path: path, content: content);
  }

  /// Low-level safe atomic text write used by [writeFile] and directly
  /// testable under fault injection.
  Future<void> writeRawAtomically({
    required String path,
    required String content,
  }) async {
    await fileOps.createParentDirectory(path);

    final token = _uniqueToken();
    final tmpPath = '$path.$token.tmp';
    final backupPath = '$path.$token.bak';
    var backupCreated = false;
    var targetReplaced = false;

    try {
      await fileOps.writeStringFlush(tmpPath, content);

      final targetExists = await fileOps.exists(path);
      if (!targetExists || !fileOps.isWindows) {
        try {
          await fileOps.rename(tmpPath, path);
          targetReplaced = true;
          return;
        } on FileSystemException {
          if (!targetExists) rethrow;
          // Fall through to safe backup-and-swap when direct overwrite rename
          // fails on an existing file (e.g., Windows sharing/replace policy).
        }
      }

      // Safe backup-and-swap: move original to unique backup BEFORE moving tmp
      // into place so the original is never deleted prior to swap completion.
      await fileOps.rename(path, backupPath);
      backupCreated = true;

      try {
        await fileOps.rename(tmpPath, path);
        targetReplaced = true;
      } catch (replaceError, replaceStack) {
        // Roll back the original file immediately so data is never lost.
        try {
          if (await fileOps.exists(backupPath) && !await fileOps.exists(path)) {
            await fileOps.rename(backupPath, path);
            backupCreated = false;
          }
        } catch (rollbackError) {
          onCleanupWarning?.call(
            AtomicReplaceStage.restoreBackup,
            backupPath,
            rollbackError,
          );
        }
        Error.throwWithStackTrace(replaceError, replaceStack);
      }

      // Target has been safely replaced; remove the backup sidecar.
      if (backupCreated) {
        try {
          await fileOps.delete(backupPath);
          backupCreated = false;
        } catch (cleanupError) {
          onCleanupWarning?.call(
            AtomicReplaceStage.cleanupBackup,
            backupPath,
            cleanupError,
          );
        }
      }
    } finally {
      if (!targetReplaced) {
        try {
          if (await fileOps.exists(tmpPath)) {
            await fileOps.delete(tmpPath);
          }
        } catch (cleanupError) {
          onCleanupWarning?.call(
            AtomicReplaceStage.cleanupTemp,
            tmpPath,
            cleanupError,
          );
        }
      }
    }
  }

  /// Converts a lyric file at [sourcePath] into [targetFormat] and writes it
  /// safely to [destinationPath].
  Future<LyricParseResult> convertFile({
    required String sourcePath,
    required String destinationPath,
    required LyricFileFormat targetFormat,
    LyricSerializeOptions options = const LyricSerializeOptions(),
    bool polishKaraokeWords = false,
  }) async {
    final parsed = await readFile(sourcePath);
    await writeFile(
      path: destinationPath,
      document: parsed.document,
      format: targetFormat,
      options: LyricSerializeOptions(
        metadata: options.metadata ?? parsed.metadata,
        includeWordTimings: options.includeWordTimings,
        applyGlobalOffset: options.applyGlobalOffset,
        lineSeparator: options.lineSeparator,
        defaultTailDuration: options.defaultTailDuration,
      ),
      polishKaraokeWords: polishKaraokeWords,
    );
    return parsed;
  }

  static String _uniqueToken() {
    _tempSequence = (_tempSequence + 1) & 0x7fffffff;
    final us = DateTime.now().microsecondsSinceEpoch;
    final rand = _random.nextInt(0x100000).toRadixString(16).padLeft(5, '0');
    return '$pid.$us.$_tempSequence.$rand';
  }

  static String _basename(String path) {
    final norm = path.replaceAll('\\', '/');
    final idx = norm.lastIndexOf('/');
    return idx >= 0 ? norm.substring(idx + 1) : norm;
  }
}
