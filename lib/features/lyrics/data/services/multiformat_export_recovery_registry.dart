import 'dart:convert';
import 'dart:io';

import '../../../../core/persistence/atomic_json_file.dart';
import '../../../../core/persistence/serial_write_queue.dart';
import 'atomic_file_transaction.dart';

/// Result of validating whether a candidate directory path is safe and trusted
/// for transaction recovery scanning.
class TrustedDirectoryCheck {
  final bool isValid;
  final String? normalizedKey;
  final String? reason;

  const TrustedDirectoryCheck.valid(this.normalizedKey)
    : isValid = true,
      reason = null;

  const TrustedDirectoryCheck.invalid(this.reason)
    : isValid = false,
      normalizedKey = null;
}

/// Persistent app-managed registry of desktop export directories that may
/// contain pending `*.elysium_tx.json` transaction journals.
///
/// Each desktop export registers its parent directory **before** initiating an
/// atomic write so that even if the process crashes on the very first export to
/// a custom folder outside the default library directory, startup recovery can
/// locate and reconcile the transaction without crawling the user's disk.
class MultiformatExportRecoveryRegistry {
  static const int currentSchemaVersion = 1;
  static const int defaultMaxEntries = 64;

  final Future<File> Function() resolveFile;
  final int maxEntries;
  final PathKeyedAsyncLock pathLock;
  final bool? isWindowsOverride;
  final AtomicPathSafetyProbeFn? pathSafetyProbe;

  final SerialWriteQueue _writeQueue = SerialWriteQueue();

  MultiformatExportRecoveryRegistry({
    required this.resolveFile,
    this.maxEntries = defaultMaxEntries,
    PathKeyedAsyncLock? pathLock,
    this.isWindowsOverride,
    this.pathSafetyProbe,
  }) : pathLock = pathLock ?? PathKeyedAsyncLock();

  bool get _isWindows => isWindowsOverride ?? Platform.isWindows;

  /// Validates that [rawPath] is an absolute, non-root, traversal-free,
  /// non-symlink existing directory (fail-closed on any unverifiable probe).
  static TrustedDirectoryCheck validateTrustedDirectoryPath(
    String rawPath, {
    required PathKeyedAsyncLock pathLock,
    required bool isWindows,
    AtomicPathSafetyProbeFn? pathSafetyProbe,
  }) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) {
      return const TrustedDirectoryCheck.invalid('Empty directory path.');
    }
    if (trimmed.contains('\u0000')) {
      return const TrustedDirectoryCheck.invalid(
        'Directory path contains NUL character.',
      );
    }
    if (AtomicTransactionJournal.hasParentTraversalSegment(trimmed)) {
      return const TrustedDirectoryCheck.invalid(
        'Directory path contains parent traversal ("..").',
      );
    }

    final slashNorm = trimmed.replaceAll('\\', '/');
    final isPosixAbs = slashNorm.startsWith('/') && !slashNorm.startsWith('//');
    final isUnc = slashNorm.startsWith('//');
    final isWinDrive =
        slashNorm.length >= 3 &&
        slashNorm[1] == ':' &&
        slashNorm[2] == '/' &&
        _isAsciiLetter(slashNorm.codeUnitAt(0));

    if (isWindows ? (!isWinDrive && !isUnc) : !isPosixAbs) {
      return const TrustedDirectoryCheck.invalid(
        'Directory path must be an absolute path.',
      );
    }

    if (_isFilesystemRoot(slashNorm, isWindows: isWindows)) {
      return const TrustedDirectoryCheck.invalid(
        'Refusing to scan a filesystem or volume root directory.',
      );
    }

    final probe =
        pathSafetyProbe ?? AtomicTransactionJournal.defaultPathSafetyProbe;
    final AtomicPathSafetyProbe status;
    try {
      status = probe(trimmed);
    } catch (_) {
      return const TrustedDirectoryCheck.invalid(
        'Directory path safety could not be verified (fail-closed).',
      );
    }

    switch (status) {
      case AtomicPathSafetyProbe.symbolicLink:
        return const TrustedDirectoryCheck.invalid(
          'Refusing to scan a symbolic link directory.',
        );
      case AtomicPathSafetyProbe.unverifiable:
        return const TrustedDirectoryCheck.invalid(
          'Directory path safety is unverifiable (fail-closed).',
        );
      case AtomicPathSafetyProbe.notFound:
        return const TrustedDirectoryCheck.invalid('Directory does not exist.');
      case AtomicPathSafetyProbe.safeEntity:
        break;
    }

    final key = pathLock.normalizeKey(trimmed, isWindows: isWindows);
    if (key.isEmpty) {
      return const TrustedDirectoryCheck.invalid(
        'Directory path failed canonical key normalization.',
      );
    }
    return TrustedDirectoryCheck.valid(key);
  }

  /// Registers [directoryPath] in the persistent registry before an export
  /// write begins. Returns `false` if the path failed trust validation.
  Future<bool> registerDirectory(String directoryPath) async {
    final check = validateTrustedDirectoryPath(
      directoryPath,
      pathLock: pathLock,
      isWindows: _isWindows,
      pathSafetyProbe: pathSafetyProbe,
    );
    if (!check.isValid) return false;

    await _writeQueue.run(() async {
      final file = await resolveFile();
      final entries = await _readEntriesUnlocked(file);
      entries.removeWhere(
        (e) =>
            pathLock.normalizeKey(e, isWindows: _isWindows) ==
            check.normalizedKey,
      );
      entries.add(directoryPath.trim());
      while (entries.length > maxEntries) {
        entries.removeAt(0);
      }
      await _writeEntriesUnlocked(file, entries);
    });
    return true;
  }

  /// Returns all persisted directory paths currently recorded in the registry.
  Future<List<String>> loadDirectories() async {
    await _writeQueue.idle;
    final file = await resolveFile();
    return _readEntriesUnlocked(file);
  }

  /// Removes directories whose normalized keys match [normalizedKeysToRemove].
  Future<void> pruneByNormalizedKeys(Set<String> normalizedKeysToRemove) async {
    if (normalizedKeysToRemove.isEmpty) return;
    await _writeQueue.run(() async {
      final file = await resolveFile();
      final entries = await _readEntriesUnlocked(file);
      final before = entries.length;
      entries.removeWhere(
        (e) => normalizedKeysToRemove.contains(
          pathLock.normalizeKey(e, isWindows: _isWindows),
        ),
      );
      if (entries.length != before) {
        await _writeEntriesUnlocked(file, entries);
      }
    });
  }

  static bool _validateSchema(Object? decoded) {
    if (decoded is! Map) return false;
    final dirs = decoded['directories'];
    return dirs is List && dirs.every((item) => item is String);
  }

  Future<List<String>> _readEntriesUnlocked(File file) async {
    final validator = AtomicJsonFile.versioned(
      currentVersion: currentSchemaVersion,
      validate: _validateSchema,
    );
    await AtomicJsonFile.recoverIfNeeded(file, validate: validator);
    if (!await file.exists()) return <String>[];
    try {
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return <String>[];
      final decoded = jsonDecode(raw);
      if (!validator(decoded)) return <String>[];
      final dirs = (decoded as Map)['directories'] as List;
      return [
        for (final item in dirs)
          if (item is String && item.trim().isNotEmpty) item.trim(),
      ];
    } catch (_) {
      return <String>[];
    }
  }

  Future<void> _writeEntriesUnlocked(File file, List<String> entries) async {
    final payload = AtomicJsonFile.stampSchemaVersion({
      'directories': entries,
    }, currentSchemaVersion);
    await AtomicJsonFile.write(
      file,
      jsonEncode(payload),
      validate: AtomicJsonFile.versioned(
        currentVersion: currentSchemaVersion,
        validate: _validateSchema,
      ),
    );
  }

  static bool _isAsciiLetter(int codeUnit) =>
      (codeUnit >= 65 && codeUnit <= 90) || (codeUnit >= 97 && codeUnit <= 122);

  static bool _isFilesystemRoot(String slashNorm, {required bool isWindows}) {
    var trimmed = slashNorm;
    while (trimmed.length > 1 && trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    if (trimmed == '/' || trimmed.isEmpty) return true;
    if (isWindows) {
      // Drive root like "C:" or "C:/"
      if (trimmed.length == 2 &&
          trimmed[1] == ':' &&
          _isAsciiLetter(trimmed.codeUnitAt(0))) {
        return true;
      }
      // UNC share root like "//server" or "//server/share"
      if (trimmed.startsWith('//')) {
        final parts = trimmed
            .substring(2)
            .split('/')
            .where((p) => p.isNotEmpty)
            .toList();
        if (parts.length <= 2) return true;
      }
    }
    return false;
  }
}
