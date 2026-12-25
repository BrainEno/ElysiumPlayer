import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../../../project/domain/models/lyric_document.dart';
import '../../domain/formats/karaoke_word_timing_polisher.dart';
import '../../domain/formats/lyric_format_codec.dart';
import 'atomic_file_transaction.dart';
import 'windows_replace_file_api.dart';

export 'atomic_file_transaction.dart';
export 'windows_replace_file_api.dart';

/// Stage identifier for injectable file operations and fault-injection tests.
enum AtomicReplaceStage {
  writeTemp,
  writeJournal,
  renameDirect,
  replaceNative,
  backupExisting,
  renameTempToTarget,
  restoreBackup,
  cleanupTemp,
  cleanupBackup,
  cleanupJournal,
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

/// Extended file-system adapter supporting byte reads and sibling listing for
/// SHA-256 verification and crash-recovery scanning.
abstract class TransactionalFileSystemOps extends AtomicFileSystemOps {
  Future<List<int>> readBytes(String path);

  Future<String> readString(String path);

  Future<List<String>> listSiblingPaths(String directoryPath);
}

/// Default `dart:io` implementation of [TransactionalFileSystemOps].
class LocalAtomicFileSystemOps implements TransactionalFileSystemOps {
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

  @override
  Future<List<int>> readBytes(String path) => File(path).readAsBytes();

  @override
  Future<String> readString(String path) => File(path).readAsString();

  @override
  Future<List<String>> listSiblingPaths(String directoryPath) async {
    final dir = Directory(directoryPath);
    if (!await dir.exists()) return const <String>[];
    final result = <String>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File) {
        result.add(entity.path);
      }
    }
    return result;
  }
}

/// Non-fatal cleanup warning emitted when post-commit sidecar deletion fails
/// after the target file has already been safely replaced.
typedef AtomicCleanupWarningHandler =
    void Function(AtomicReplaceStage stage, String path, Object error);

/// Data-layer file I/O adapter for reading, writing, recovering, and
/// batch-converting multi-format lyric files (`.lrc`, `.elrc`, `.ass`, `.srt`,
/// `.vtt`, `.ttml`).
///
/// ### Concurrency & Locking Scope
/// - All write entrypoints ([writeFile], [writeRawAtomically], [convertFile])
///   and [recoverFile] are serialized per canonical target path via an
///   **in-process** [PathKeyedAsyncLock] (FIFO per target; parallel across
///   distinct targets; normalized for Windows separators & case-insensitivity).
/// - This lock is **in-process only** (single Dart isolate). It does **NOT**
///   guarantee cross-process or cross-isolate mutual exclusion.
///
/// ### Durability & Failure Guarantees (Explicit Boundaries)
/// 1. **Runtime exception recovery**: Verified bit-for-bit via SHA-256. If
///    rollback fails or an external file appears at the target, the `.bak`
///    file and transaction journal are preserved and an
///    [AtomicFileTransactionException] with `manualInterventionRequired: true`
///    is thrown.
/// 2. **Process-crash recovery**: On Windows, replacing an existing file uses
///    native `kernel32.dll!ReplaceFileW` (single Win32 call preserving file
///    metadata/ACLs without a user-space missing-target gap) paired with a
///    flushed sibling transaction journal (`<target>.elysium_tx.json`). Even
///    when falling back to journaled backup-and-swap, the journal is flushed
///    prior to displacing the target so [recoverFile] / [recoverDirectory] can
///    safely and idempotently reconcile incomplete transactions on restart.
/// 3. **Sudden power-loss durability**: **NOT guaranteed.** `File.writeAsString`
///    with `flush: true` and `ReplaceFileW` do not issue a full OS volume /
///    parent-directory `fsync` barrier, so storage write-back caches can still
///    reorder or lose dirty pages during an abrupt power loss.
class MultiformatLyricFileIo {
  /// Default process-wide keyed lock shared by `const MultiformatLyricFileIo()`
  /// instances so independent callers in the same isolate serialize writes to
  /// the same target file.
  static final PathKeyedAsyncLock defaultPathLock = PathKeyedAsyncLock();

  final LyricFormatRegistry registry;
  final KaraokeWordTimingPolisher polisher;
  final AtomicFileSystemOps fileOps;
  final AtomicCleanupWarningHandler? onCleanupWarning;
  final PathKeyedAsyncLock? _pathLock;
  final WindowsFileReplacer? _windowsReplacer;
  final AtomicPathSafetyProbeFn? _pathSafetyProbe;

  static int _tempSequence = 0;
  static final math.Random _random = math.Random();

  const MultiformatLyricFileIo({
    this.registry = const LyricFormatRegistry(),
    this.polisher = const KaraokeWordTimingPolisher(),
    this.fileOps = const LocalAtomicFileSystemOps(),
    this.onCleanupWarning,
    PathKeyedAsyncLock? pathLock,
    WindowsFileReplacer? windowsReplacer,
    AtomicPathSafetyProbeFn? pathSafetyProbe,
  }) : _pathLock = pathLock,
       _windowsReplacer = windowsReplacer,
       _pathSafetyProbe = pathSafetyProbe;

  PathKeyedAsyncLock get pathLock => _pathLock ?? defaultPathLock;

  WindowsFileReplacer? get _effectiveWindowsReplacer {
    if (_windowsReplacer != null) {
      return _windowsReplacer.isSupported ? _windowsReplacer : null;
    }
    if (fileOps is LocalAtomicFileSystemOps && Platform.isWindows) {
      return const Win32Kernel32FileReplacer();
    }
    return null;
  }

  /// Returns the deterministic sibling journal path for [targetPath].
  static String journalPathFor(String targetPath) =>
      '$targetPath$atomicTransactionJournalSuffix';

  /// Reads and auto-parses a lyric file from [path].
  Future<LyricParseResult> readFile(
    String path, {
    String defaultLanguage = 'und',
  }) async {
    final raw = await _readString(path);
    return registry.parseAuto(
      raw,
      fileName: _basename(path),
      defaultLanguage: defaultLanguage,
    );
  }

  /// Safely and atomically serializes [document] in [format] to [path].
  ///
  /// Serialized per canonical [path] through [pathLock] via
  /// [writeRawAtomically].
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

  /// Low-level safe atomic text write serialized per canonical [path].
  Future<void> writeRawAtomically({
    required String path,
    required String content,
  }) {
    return pathLock.synchronized(
      path,
      () => _writeRawAtomicallyLocked(path: path, content: content),
      isWindows: fileOps.isWindows,
    );
  }

  Future<void> _writeRawAtomicallyLocked({
    required String path,
    required String content,
  }) async {
    await fileOps.createParentDirectory(path);

    // If a previous transaction left a pending journal, reconcile it first
    // so we never clobber an unrecovered original or delete a live backup.
    final journalPath = journalPathFor(path);
    if (await fileOps.exists(journalPath)) {
      final recovery = await _recoverFileLocked(path);
      if (recovery.manualInterventionRequired) {
        final err = StateError(
          'Pending incomplete transaction requires manual intervention before '
          'writing to $path: ${recovery.summary}',
        );
        throw AtomicFileTransactionException(
          state: AtomicFileTransactionState.manualInterventionRequired,
          targetPath: path,
          backupPath: recovery.backupPath,
          journalPath: journalPath,
          primaryError: err,
          primaryStackTrace: StackTrace.current,
          backupExists: recovery.backupExists,
          recoveryRequired: true,
          manualInterventionRequired: true,
          message: err.message,
        );
      }
    }

    final token = _uniqueToken();
    final tmpPath = '$path.$token.tmp';
    final backupPath = '$path.$token.bak';
    final newBytes = utf8.encode(content);
    final newSha = sha256Hex(newBytes);

    var targetReplaced = false;
    var journalWritten = false;
    var keepJournalForRecovery = false;

    try {
      // 1. Write & flush temp file first; original target is untouched.
      try {
        await fileOps.writeStringFlush(tmpPath, content);
      } catch (writeErr, writeStack) {
        throw AtomicFileTransactionException(
          state: AtomicFileTransactionState.tempWriteFailed,
          targetPath: path,
          tempPath: tmpPath,
          primaryError: writeErr,
          primaryStackTrace: writeStack,
          message: 'Failed to write and flush temporary lyric file: $writeErr',
        );
      }

      final targetExists = await fileOps.exists(path);

      // 2. Fast path for brand-new target (no existing file to protect).
      if (!targetExists) {
        try {
          await fileOps.rename(tmpPath, path);
          targetReplaced = true;
          return;
        } catch (renameErr, renameStack) {
          throw AtomicFileTransactionException(
            state: AtomicFileTransactionState.tempWriteFailed,
            targetPath: path,
            tempPath: tmpPath,
            primaryError: renameErr,
            primaryStackTrace: renameStack,
            message: 'Failed to move new lyric file into place: $renameErr',
          );
        }
      }

      // 3. Target exists: capture original digest before any destructive step.
      final List<int> originalBytes;
      try {
        originalBytes = await _readBytes(path);
      } catch (readErr, readStack) {
        throw AtomicFileTransactionException(
          state: AtomicFileTransactionState.backupMoveFailed,
          targetPath: path,
          tempPath: tmpPath,
          primaryError: readErr,
          primaryStackTrace: readStack,
          message:
              'Failed to read existing lyric file before replacement: $readErr',
        );
      }
      final originalSha = sha256Hex(originalBytes);

      // 4. POSIX direct atomic overwrite (rename(2) is atomic on same volume).
      if (!fileOps.isWindows) {
        try {
          await fileOps.rename(tmpPath, path);
          targetReplaced = true;
          return;
        } on FileSystemException {
          // Fall through to journaled backup-and-swap (e.g., EXDEV).
        }
      }

      // 5. Persist transaction journal BEFORE displacing the target so crashes
      //    or rollback failures leave an explicit, machine-readable recovery
      //    record pointing to backupPath & expected SHA-256 digests.
      final journal = AtomicTransactionJournal(
        transactionId: token,
        targetPath: path,
        tempPath: tmpPath,
        backupPath: backupPath,
        originalSha256: originalSha,
        originalSizeBytes: originalBytes.length,
        newSha256: newSha,
        newSizeBytes: newBytes.length,
        phase: AtomicTransactionPhase.prepared,
        createdAtUtc: DateTime.now().toUtc().toIso8601String(),
      );
      try {
        await _persistJournalSafely(journalPath, journal);
        journalWritten = true;
      } catch (journalErr, journalStack) {
        throw AtomicFileTransactionException(
          state: AtomicFileTransactionState.journalWriteFailed,
          targetPath: path,
          tempPath: tmpPath,
          journalPath: journalPath,
          primaryError: journalErr,
          primaryStackTrace: journalStack,
          message:
              'Failed to persist transaction journal prior to replacement '
              '(original file remains untouched): $journalErr',
        );
      }

      // 6. Windows native single-call replacement via kernel32!ReplaceFileW
      //    when supported (eliminates user-space target-missing window and
      //    preserves NTFS metadata/ACLs).
      final winReplacer = fileOps.isWindows ? _effectiveWindowsReplacer : null;
      if (winReplacer != null) {
        final nativeResult = winReplacer.replaceFile(
          replacedPath: path,
          replacementPath: tmpPath,
          backupPath: backupPath,
        );
        if (nativeResult.succeeded) {
          targetReplaced = true;
          final backupDeleted = await _bestEffortDeleteBackupAfterCommit(
            backupPath,
          );
          if (backupDeleted) {
            await _bestEffortDeleteJournal(journalPath);
            journalWritten = false;
          } else {
            keepJournalForRecovery = true;
            await _bestEffortUpdateJournalPhase(
              journalPath,
              journal.copyWith(phase: AtomicTransactionPhase.committed),
            );
          }
          return;
        }

        final primaryErr = FileSystemException(
          nativeResult.message,
          path,
          OSError(nativeResult.message, nativeResult.win32ErrorCode),
        );
        final primaryStack = StackTrace.current;

        if (nativeResult.originalIntact &&
            await _verifyFileMatchesSha(path, originalSha)) {
          await _bestEffortDeleteJournal(journalPath);
          journalWritten = false;
          throw AtomicFileTransactionException(
            state: AtomicFileTransactionState.backupMoveFailed,
            targetPath: path,
            tempPath: tmpPath,
            backupPath: backupPath,
            primaryError: primaryErr,
            primaryStackTrace: primaryStack,
            backupExists: await fileOps.exists(backupPath),
            message: nativeResult.message,
          );
        }

        // ReplaceFileW may have displaced the original into backupPath
        // (e.g., ERROR_UNABLE_TO_MOVE_REPLACEMENT_2 = 1176). Run verified
        // rollback protocol. Mark keepJournalForRecovery = true BEFORE calling
        // _rollbackOrThrow (which always throws, and deletes the journal itself
        // if and only if rollback succeeds bit-for-bit).
        keepJournalForRecovery = true;
        await _rollbackOrThrow(
          path: path,
          tmpPath: tmpPath,
          backupPath: backupPath,
          journalPath: journalPath,
          journal: journal,
          originalSha: originalSha,
          primaryError: primaryErr,
          primaryStack: primaryStack,
        );
      }

      // 7. Journaled backup-and-swap (fallback when native ReplaceFileW is
      //    unavailable, disabled in fault-injection tests, or POSIX EXDEV).
      try {
        await fileOps.rename(path, backupPath);
      } catch (backupErr, backupStack) {
        await _bestEffortDeleteJournal(journalPath);
        journalWritten = false;
        throw AtomicFileTransactionException(
          state: AtomicFileTransactionState.backupMoveFailed,
          targetPath: path,
          tempPath: tmpPath,
          backupPath: backupPath,
          primaryError: backupErr,
          primaryStackTrace: backupStack,
          backupExists: await fileOps.exists(backupPath),
          message:
              'Failed to move existing target to backup path (original file '
              'remains untouched): $backupErr',
        );
      }

      // Best-effort advance journal phase to backedUp via safe temp+replace
      // so an interrupted update never truncates the valid prepared journal.
      await _bestEffortUpdateJournalPhase(
        journalPath,
        journal.copyWith(phase: AtomicTransactionPhase.backedUp),
      );

      try {
        await fileOps.rename(tmpPath, path);
        targetReplaced = true;
      } catch (replaceError, replaceStack) {
        // Mark keepJournalForRecovery = true BEFORE _rollbackOrThrow (which
        // always throws, and deletes the journal itself only when rollback is
        // verified bit-for-bit).
        keepJournalForRecovery = true;
        await _rollbackOrThrow(
          path: path,
          tmpPath: tmpPath,
          backupPath: backupPath,
          journalPath: journalPath,
          journal: journal,
          originalSha: originalSha,
          primaryError: replaceError,
          primaryStack: replaceStack,
        );
      }

      // Target has been safely replaced; remove backup sidecar first, then
      // remove journal only when backup cleanup succeeded so failed backup
      // cleanup retains committed provenance for subsequent recovery.
      final backupDeleted = await _bestEffortDeleteBackupAfterCommit(
        backupPath,
      );
      if (backupDeleted) {
        await _bestEffortDeleteJournal(journalPath);
        journalWritten = false;
      } else {
        keepJournalForRecovery = true;
        await _bestEffortUpdateJournalPhase(
          journalPath,
          journal.copyWith(phase: AtomicTransactionPhase.committed),
        );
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
        if (journalWritten && !keepJournalForRecovery) {
          await _bestEffortDeleteJournal(journalPath);
        }
      }
    }
  }

  /// Attempts verified bit-for-bit rollback from [backupPath] to [path] and
  /// ALWAYS throws an [AtomicFileTransactionException] describing the exact
  /// post-failure state.
  ///
  /// Never deletes [backupPath] unless [path] is confirmed restored with
  /// matching [originalSha].
  Future<Never> _rollbackOrThrow({
    required String path,
    required String tmpPath,
    required String backupPath,
    required String journalPath,
    required AtomicTransactionJournal journal,
    required String originalSha,
    required Object primaryError,
    required StackTrace primaryStack,
  }) async {
    Object? rollbackError;
    StackTrace? rollbackStack;
    var verifiedRestored = false;

    try {
      final targetReappeared = await fileOps.exists(path);
      final backupPresent = await fileOps.exists(backupPath);

      if (targetReappeared) {
        // Another process created/wrote target during the swap window.
        // Check if target already holds the exact original bytes; otherwise
        // refuse to overwrite target AND preserve backupPath!
        if (await _verifyFileMatchesSha(path, originalSha)) {
          verifiedRestored = true;
        } else {
          throw FileSystemException(
            'External file appeared at target path during rollback; refusing '
            'to overwrite target and preserving backup at $backupPath.',
            path,
          );
        }
      } else if (!backupPresent) {
        throw FileSystemException(
          'Backup file missing during rollback: $backupPath',
          backupPath,
        );
      } else {
        // Verify backup is readable before renaming it back.
        final backupBytes = await _readBytes(backupPath);
        if (sha256Hex(backupBytes) != originalSha) {
          throw FileSystemException(
            'Backup file checksum mismatch during rollback; preserving backup '
            'for manual inspection.',
            backupPath,
          );
        }
        await fileOps.rename(backupPath, path);
        // Only declare rollback successful after verifying target content!
        verifiedRestored = await _verifyFileMatchesSha(path, originalSha);
        if (!verifiedRestored) {
          throw FileSystemException(
            'Post-rollback verification failed: target content does not match '
            'original SHA-256.',
            path,
          );
        }
      }
    } catch (err, st) {
      rollbackError = err;
      rollbackStack = st;
    }

    if (verifiedRestored) {
      await _bestEffortDeleteJournal(journalPath);
      throw AtomicFileTransactionException(
        state: AtomicFileTransactionState.replaceFailedRolledBack,
        targetPath: path,
        backupPath: backupPath,
        tempPath: tmpPath,
        journalPath: journalPath,
        primaryError: primaryError,
        primaryStackTrace: primaryStack,
        backupExists: await fileOps.exists(backupPath),
        recoveryRequired: false,
        manualInterventionRequired: false,
        message:
            'Target replacement failed; original file was verified and '
            'restored bit-for-bit: $primaryError',
      );
    }

    // Rollback FAILED: preserve backup AND safely persist rollbackFailed
    // journal via temp+replace so the previous valid journal is never
    // truncated if updating fails!
    await _bestEffortUpdateJournalPhase(
      journalPath,
      journal.copyWith(phase: AtomicTransactionPhase.rollbackFailed),
    );

    final backupStillExists = await fileOps.exists(backupPath);
    throw AtomicFileTransactionException(
      state: AtomicFileTransactionState.replaceFailedRollbackFailed,
      targetPath: path,
      backupPath: backupPath,
      tempPath: tmpPath,
      journalPath: journalPath,
      primaryError: primaryError,
      primaryStackTrace: primaryStack,
      rollbackError: rollbackError,
      rollbackStackTrace: rollbackStack,
      backupExists: backupStillExists,
      recoveryRequired: true,
      manualInterventionRequired: true,
      message:
          'Target replacement failed AND rollback failed. Original backup '
          'preserved at $backupPath (exists=$backupStillExists). '
          'Primary error: $primaryError; Rollback error: $rollbackError',
    );
  }

  /// Inspects [targetPath], its sibling transaction journal, and any backup
  /// files without mutating disk state.
  Future<AtomicRecoveryInspection> inspectRecoveryState(
    String targetPath,
  ) async {
    final journalPath = journalPathFor(targetPath);
    final hasJournal = await fileOps.exists(journalPath);
    AtomicTransactionJournal? journal;
    String? invalidJournalReason;

    if (hasJournal) {
      try {
        final raw = await _readString(journalPath);
        final parsed = AtomicTransactionJournal.parseStrict(raw);
        if (!parsed.isValid) {
          invalidJournalReason =
              parsed.errorReason ?? 'Transaction journal failed schema check.';
        } else {
          final bound = parsed.journal!.validateBindingForTarget(
            targetPath,
            pathLock: pathLock,
            isWindows: fileOps.isWindows,
            pathSafetyProbe: _pathSafetyProbe,
          );
          if (!bound.isValid) {
            invalidJournalReason =
                bound.errorReason ??
                'Transaction journal failed target-path binding validation.';
          } else {
            journal = bound.journal;
          }
        }
      } catch (err) {
        invalidJournalReason =
            'Unreadable transaction journal at $journalPath: $err';
      }
    }

    final orphanedBackups = await _findOrphanedBackups(
      targetPath,
      knownBackupPath: journal?.backupPath,
    );

    final targetExists = await fileOps.exists(targetPath);
    String? targetSha;
    if (targetExists) {
      try {
        targetSha = sha256Hex(await _readBytes(targetPath));
      } catch (_) {
        targetSha = null;
      }
    }

    if (invalidJournalReason != null) {
      return AtomicRecoveryInspection(
        targetPath: targetPath,
        journalPath: journalPath,
        hasPendingTransaction: true,
        journal: null,
        targetVersion: targetExists
            ? AtomicTargetContentVersion.externalOrUnknown
            : AtomicTargetContentVersion.missing,
        backupExists: orphanedBackups.isNotEmpty,
        backupPath: orphanedBackups.isNotEmpty ? orphanedBackups.first : null,
        recoveryRequired: true,
        manualInterventionRequired: true,
        authoritativeOriginalLocation: orphanedBackups.isNotEmpty
            ? orphanedBackups.first
            : (targetExists ? targetPath : null),
        orphanedBackupPaths: orphanedBackups,
        summary:
            'Invalid or untrusted transaction journal at $journalPath '
            '($invalidJournalReason); manual intervention required '
            '(journal, target, and sidecars preserved untouched).',
      );
    }

    if (journal == null) {
      final hasOrphans = orphanedBackups.isNotEmpty;
      return AtomicRecoveryInspection(
        targetPath: targetPath,
        journalPath: journalPath,
        hasPendingTransaction: false,
        journal: null,
        targetVersion: targetExists
            ? AtomicTargetContentVersion.original
            : AtomicTargetContentVersion.missing,
        backupExists: hasOrphans,
        backupPath: hasOrphans ? orphanedBackups.first : null,
        recoveryRequired: false,
        manualInterventionRequired: hasOrphans && !targetExists,
        authoritativeOriginalLocation: targetExists
            ? targetPath
            : (hasOrphans ? orphanedBackups.first : null),
        orphanedBackupPaths: orphanedBackups,
        summary: hasOrphans
            ? 'No pending journal; ambiguous orphaned backup(s) preserved '
                  'without auto-deletion.'
            : 'Healthy; no pending transaction.',
      );
    }

    final backupExists = await fileOps.exists(journal.backupPath);
    final AtomicTargetContentVersion targetVersion;
    if (!targetExists) {
      targetVersion = AtomicTargetContentVersion.missing;
    } else if (targetSha != null && targetSha == journal.newSha256) {
      targetVersion = AtomicTargetContentVersion.updated;
    } else if (targetSha != null && targetSha == journal.originalSha256) {
      targetVersion = AtomicTargetContentVersion.original;
    } else {
      targetVersion = AtomicTargetContentVersion.externalOrUnknown;
    }

    final String? originalLocation;
    if (targetVersion == AtomicTargetContentVersion.original) {
      originalLocation = targetPath;
    } else if (backupExists) {
      originalLocation = journal.backupPath;
    } else {
      originalLocation = null;
    }

    final manualRequired =
        (targetVersion == AtomicTargetContentVersion.externalOrUnknown &&
            backupExists) ||
        (targetVersion == AtomicTargetContentVersion.missing &&
            !backupExists) ||
        (targetVersion == AtomicTargetContentVersion.missing &&
            backupExists &&
            (journal.originalSha256 == null ||
                journal.originalSizeBytes == null));

    return AtomicRecoveryInspection(
      targetPath: targetPath,
      journalPath: journalPath,
      hasPendingTransaction: true,
      journal: journal,
      targetVersion: targetVersion,
      backupExists: backupExists,
      backupPath: journal.backupPath,
      recoveryRequired: true,
      manualInterventionRequired: manualRequired,
      authoritativeOriginalLocation: originalLocation,
      orphanedBackupPaths: orphanedBackups,
      summary:
          'Pending transaction ${journal.transactionId} (phase=${journal.phase.name}, '
          'targetVersion=${targetVersion.name}, backupExists=$backupExists).',
    );
  }

  /// Safely and idempotently reconciles any pending transaction for
  /// [targetPath]. Serialized via [pathLock].
  Future<AtomicRecoveryResult> recoverFile(String targetPath) {
    return pathLock.synchronized(
      targetPath,
      () => _recoverFileLocked(targetPath),
      isWindows: fileOps.isWindows,
    );
  }

  /// Scans [directoryPath] for pending `*.elysium_tx.json` journals (e.g., on
  /// application startup) and runs [recoverFile] for each target.
  Future<List<AtomicRecoveryResult>> recoverDirectory(
    String directoryPath,
  ) async {
    final siblings = await _listSiblingPaths(directoryPath);
    final results = <AtomicRecoveryResult>[];
    for (final filePath in siblings) {
      if (!filePath.endsWith(atomicTransactionJournalSuffix)) continue;
      final targetPath = filePath.substring(
        0,
        filePath.length - atomicTransactionJournalSuffix.length,
      );
      results.add(await recoverFile(targetPath));
    }
    return results;
  }

  Future<AtomicRecoveryResult> _recoverFileLocked(String targetPath) async {
    final inspection = await inspectRecoveryState(targetPath);
    if (!inspection.hasPendingTransaction) {
      return AtomicRecoveryResult(
        targetPath: targetPath,
        targetVersion: inspection.targetVersion,
        backupExists: inspection.backupExists,
        backupPath: inspection.backupPath,
        recoveryPerformed: false,
        autoRecovered: false,
        manualInterventionRequired: inspection.manualInterventionRequired,
        authoritativeOriginalLocation: inspection.authoritativeOriginalLocation,
        summary: inspection.summary,
      );
    }

    final journal = inspection.journal;
    if (journal == null) {
      return AtomicRecoveryResult(
        targetPath: targetPath,
        targetVersion: inspection.targetVersion,
        backupExists: inspection.backupExists,
        backupPath: inspection.backupPath,
        recoveryPerformed: false,
        autoRecovered: false,
        manualInterventionRequired: true,
        authoritativeOriginalLocation: inspection.authoritativeOriginalLocation,
        state: AtomicFileTransactionState.manualInterventionRequired,
        summary: inspection.summary,
      );
    }

    // Re-validate journal-to-target binding immediately before executing any
    // filesystem mutation (delete/rename) so untrusted paths can never be used.
    final bindingCheck = journal.validateBindingForTarget(
      targetPath,
      pathLock: pathLock,
      isWindows: fileOps.isWindows,
      pathSafetyProbe: _pathSafetyProbe,
    );
    if (!bindingCheck.isValid) {
      return AtomicRecoveryResult(
        targetPath: targetPath,
        targetVersion: inspection.targetVersion,
        backupExists: inspection.backupExists,
        backupPath: inspection.backupPath,
        recoveryPerformed: false,
        autoRecovered: false,
        manualInterventionRequired: true,
        authoritativeOriginalLocation: inspection.authoritativeOriginalLocation,
        state: AtomicFileTransactionState.manualInterventionRequired,
        summary:
            'Refusing automatic recovery due to journal binding violation '
            '(${bindingCheck.errorCode}: ${bindingCheck.errorReason}); '
            'no files were deleted or modified.',
      );
    }

    final journalPath = inspection.journalPath;
    final backupPath = journal.backupPath;
    final tmpPath = journal.tempPath;

    // Case 1: Target already holds the committed NEW version. Clean up stale
    // temp and redundant backup first; only delete journal once backup cleanup
    // succeeds so committed provenance is retained if backup is still locked.
    if (inspection.targetVersion == AtomicTargetContentVersion.updated) {
      await _bestEffortDeleteTemp(tmpPath);
      final backupDeleted = await _bestEffortDeleteBackupAfterCommit(
        backupPath,
      );
      if (backupDeleted) {
        await _bestEffortDeleteJournal(journalPath);
      }
      final backupStillExists = await fileOps.exists(backupPath);
      return AtomicRecoveryResult(
        targetPath: targetPath,
        targetVersion: AtomicTargetContentVersion.updated,
        backupExists: backupStillExists,
        backupPath: backupPath,
        recoveryPerformed: true,
        autoRecovered: !backupStillExists,
        manualInterventionRequired: false,
        authoritativeOriginalLocation: targetPath,
        state: backupStillExists
            ? AtomicFileTransactionState.backupCleanupFailed
            : null,
        summary: backupStillExists
            ? 'Transaction ${journal.transactionId} had already committed new '
                  'content, but backup cleanup failed; journal retained for '
                  'retry.'
            : 'Transaction ${journal.transactionId} had already committed new '
                  'content; cleaned up pending journal and sidecars.',
      );
    }

    // Case 2: Target already holds the ORIGINAL version (crash happened before
    // displacing target or after rollback completed).
    if (inspection.targetVersion == AtomicTargetContentVersion.original) {
      await _bestEffortDeleteTemp(tmpPath);
      if (await fileOps.exists(backupPath) &&
          journal.originalSha256 != null &&
          await _verifyFileMatchesSha(backupPath, journal.originalSha256!)) {
        await _bestEffortDeleteBackupAfterCommit(backupPath);
      }
      await _bestEffortDeleteJournal(journalPath);
      return AtomicRecoveryResult(
        targetPath: targetPath,
        targetVersion: AtomicTargetContentVersion.original,
        backupExists: await fileOps.exists(backupPath),
        backupPath: backupPath,
        recoveryPerformed: true,
        autoRecovered: true,
        manualInterventionRequired: false,
        authoritativeOriginalLocation: targetPath,
        summary:
            'Original content verified intact at target; cleaned up pending '
            'journal and stale temp.',
      );
    }

    // Case 3: Target exists with UNKNOWN / EXTERNAL content while backup exists.
    // NEVER overwrite target and NEVER delete backup!
    if (inspection.targetVersion ==
        AtomicTargetContentVersion.externalOrUnknown) {
      return AtomicRecoveryResult(
        targetPath: targetPath,
        targetVersion: AtomicTargetContentVersion.externalOrUnknown,
        backupExists: inspection.backupExists,
        backupPath: backupPath,
        recoveryPerformed: false,
        autoRecovered: false,
        manualInterventionRequired: true,
        authoritativeOriginalLocation: inspection.backupExists
            ? backupPath
            : null,
        state: AtomicFileTransactionState.manualInterventionRequired,
        summary:
            'Target contains unexpected/external content while backup exists '
            'at $backupPath; refusing to overwrite target or delete backup.',
      );
    }

    // Case 4: Target is MISSING — restore from backupPath if readable and valid.
    if (!inspection.backupExists) {
      return AtomicRecoveryResult(
        targetPath: targetPath,
        targetVersion: AtomicTargetContentVersion.missing,
        backupExists: false,
        backupPath: backupPath,
        recoveryPerformed: false,
        autoRecovered: false,
        manualInterventionRequired: true,
        authoritativeOriginalLocation: null,
        state: AtomicFileTransactionState.manualInterventionRequired,
        summary:
            'Target is missing and recorded backup $backupPath does not exist; '
            'manual intervention required.',
      );
    }

    // Never auto-restore an unverified backup when the journal has no recorded
    // original digest/size (e.g., new-file transaction or missing digest).
    final expectedOriginalSha = journal.originalSha256;
    final expectedOriginalSize = journal.originalSizeBytes;
    if (expectedOriginalSha == null || expectedOriginalSize == null) {
      return AtomicRecoveryResult(
        targetPath: targetPath,
        targetVersion: AtomicTargetContentVersion.missing,
        backupExists: true,
        backupPath: backupPath,
        recoveryPerformed: false,
        autoRecovered: false,
        manualInterventionRequired: true,
        authoritativeOriginalLocation: backupPath,
        state: AtomicFileTransactionState.manualInterventionRequired,
        summary:
            'Refusing to auto-restore backup at $backupPath because journal '
            'lacks originalSha256/originalSizeBytes for integrity '
            'verification; backup and journal preserved for manual '
            'intervention.',
      );
    }

    try {
      final backupBytes = await _readBytes(backupPath);
      if (backupBytes.length != expectedOriginalSize ||
          sha256Hex(backupBytes) != expectedOriginalSha) {
        return AtomicRecoveryResult(
          targetPath: targetPath,
          targetVersion: AtomicTargetContentVersion.missing,
          backupExists: true,
          backupPath: backupPath,
          recoveryPerformed: false,
          autoRecovered: false,
          manualInterventionRequired: true,
          authoritativeOriginalLocation: backupPath,
          state: AtomicFileTransactionState.manualInterventionRequired,
          summary:
              'Backup at $backupPath failed SHA-256/size verification; '
              'preserving backup and journal for manual intervention.',
        );
      }

      await fileOps.rename(backupPath, targetPath);
      final verified = await _verifyFileMatchesSha(
        targetPath,
        expectedOriginalSha,
      );
      if (!verified) {
        return AtomicRecoveryResult(
          targetPath: targetPath,
          targetVersion: AtomicTargetContentVersion.externalOrUnknown,
          backupExists: await fileOps.exists(backupPath),
          backupPath: backupPath,
          recoveryPerformed: true,
          autoRecovered: false,
          manualInterventionRequired: true,
          authoritativeOriginalLocation: backupPath,
          state: AtomicFileTransactionState.manualInterventionRequired,
          summary:
              'Post-recovery SHA-256 verification failed; manual intervention '
              'required.',
        );
      }

      await _bestEffortDeleteTemp(tmpPath);
      await _bestEffortDeleteJournal(journalPath);
      return AtomicRecoveryResult(
        targetPath: targetPath,
        targetVersion: AtomicTargetContentVersion.original,
        backupExists: false,
        backupPath: backupPath,
        recoveryPerformed: true,
        autoRecovered: true,
        manualInterventionRequired: false,
        authoritativeOriginalLocation: targetPath,
        state: AtomicFileTransactionState.replaceFailedRolledBack,
        summary:
            'Successfully restored and verified original file from $backupPath '
            'to $targetPath.',
      );
    } catch (err, st) {
      return AtomicRecoveryResult(
        targetPath: targetPath,
        targetVersion: AtomicTargetContentVersion.missing,
        backupExists: await fileOps.exists(backupPath),
        backupPath: backupPath,
        recoveryPerformed: true,
        autoRecovered: false,
        manualInterventionRequired: true,
        authoritativeOriginalLocation: backupPath,
        state: AtomicFileTransactionState.manualInterventionRequired,
        error: err,
        stackTrace: st,
        summary:
            'Automatic recovery from $backupPath failed ($err); backup and '
            'journal preserved for manual intervention.',
      );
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

  Future<List<int>> _readBytes(String path) {
    final ops = fileOps;
    if (ops is TransactionalFileSystemOps) {
      return ops.readBytes(path);
    }
    return File(path).readAsBytes();
  }

  Future<String> _readString(String path) {
    final ops = fileOps;
    if (ops is TransactionalFileSystemOps) {
      return ops.readString(path);
    }
    return File(path).readAsString();
  }

  Future<List<String>> _listSiblingPaths(String directoryPath) async {
    final ops = fileOps;
    if (ops is TransactionalFileSystemOps) {
      return ops.listSiblingPaths(directoryPath);
    }
    final dir = Directory(directoryPath);
    if (!await dir.exists()) return const <String>[];
    final result = <String>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File) result.add(entity.path);
    }
    return result;
  }

  Future<bool> _verifyFileMatchesSha(String path, String expectedSha) async {
    try {
      if (!await fileOps.exists(path)) return false;
      final bytes = await _readBytes(path);
      return sha256Hex(bytes) == expectedSha;
    } catch (_) {
      return false;
    }
  }

  Future<List<String>> _findOrphanedBackups(
    String targetPath, {
    String? knownBackupPath,
  }) async {
    try {
      final parentPath = File(targetPath).parent.path;
      final base = _basename(targetPath);
      final prefix = '$base.';
      final siblings = await _listSiblingPaths(parentPath);
      final knownKey = knownBackupPath == null
          ? null
          : pathLock.normalizeKey(
              knownBackupPath,
              isWindows: fileOps.isWindows,
            );
      final matches = <String>[];
      for (final sibling in siblings) {
        final name = _basename(sibling);
        final nameMatch = fileOps.isWindows
            ? name.toLowerCase().startsWith(prefix.toLowerCase()) &&
                  name.toLowerCase().endsWith('.bak')
            : name.startsWith(prefix) && name.endsWith('.bak');
        if (!nameMatch) continue;
        if (knownKey != null &&
            pathLock.normalizeKey(sibling, isWindows: fileOps.isWindows) ==
                knownKey) {
          continue;
        }
        matches.add(sibling);
      }
      return matches;
    } catch (_) {
      return const <String>[];
    }
  }

  /// Writes or updates [journalPath] using a same-directory temporary file and
  /// safe replacement so an interrupted update never truncates or corrupts the
  /// previously persisted valid journal.
  Future<void> _persistJournalSafely(
    String journalPath,
    AtomicTransactionJournal journal,
  ) async {
    final token = _uniqueToken();
    final tmpJournalPath =
        '$journalPath.$token$atomicTransactionJournalTempSuffix';
    final bakJournalPath =
        '$journalPath.$token$atomicTransactionJournalBackupSuffix';
    var replaced = false;

    try {
      await fileOps.writeStringFlush(tmpJournalPath, journal.toJsonString());

      final journalExists = await fileOps.exists(journalPath);
      if (!journalExists || !fileOps.isWindows) {
        await fileOps.rename(tmpJournalPath, journalPath);
        replaced = true;
        return;
      }

      final winReplacer = _effectiveWindowsReplacer;
      if (winReplacer != null) {
        final result = winReplacer.replaceFile(
          replacedPath: journalPath,
          replacementPath: tmpJournalPath,
          backupPath: null,
        );
        if (result.succeeded) {
          replaced = true;
          return;
        }
        throw FileSystemException(
          result.message,
          journalPath,
          OSError(result.message, result.win32ErrorCode),
        );
      }

      // Fallback safe swap when ReplaceFileW is unavailable (e.g., tests):
      // preserve previous valid journal if the rename into place fails.
      await fileOps.rename(journalPath, bakJournalPath);
      try {
        await fileOps.rename(tmpJournalPath, journalPath);
        replaced = true;
      } catch (_) {
        if (await fileOps.exists(bakJournalPath) &&
            !await fileOps.exists(journalPath)) {
          try {
            await fileOps.rename(bakJournalPath, journalPath);
          } catch (_) {
            // Preserve bakJournalPath if restore also fails.
          }
        }
        rethrow;
      }

      try {
        if (await fileOps.exists(bakJournalPath)) {
          await fileOps.delete(bakJournalPath);
        }
      } catch (cleanupErr) {
        onCleanupWarning?.call(
          AtomicReplaceStage.cleanupJournal,
          bakJournalPath,
          cleanupErr,
        );
      }
    } finally {
      if (!replaced) {
        try {
          if (await fileOps.exists(tmpJournalPath)) {
            await fileOps.delete(tmpJournalPath);
          }
        } catch (_) {
          // Best-effort cleanup of temp journal file.
        }
      }
    }
  }

  Future<void> _bestEffortUpdateJournalPhase(
    String journalPath,
    AtomicTransactionJournal updatedJournal,
  ) async {
    try {
      await _persistJournalSafely(journalPath, updatedJournal);
    } catch (phaseErr) {
      onCleanupWarning?.call(
        AtomicReplaceStage.writeJournal,
        journalPath,
        phaseErr,
      );
    }
  }

  Future<bool> _bestEffortDeleteBackupAfterCommit(String backupPath) async {
    try {
      if (await fileOps.exists(backupPath)) {
        await fileOps.delete(backupPath);
      }
      return true;
    } catch (cleanupError) {
      onCleanupWarning?.call(
        AtomicReplaceStage.cleanupBackup,
        backupPath,
        cleanupError,
      );
      return false;
    }
  }

  Future<void> _bestEffortDeleteJournal(String journalPath) async {
    try {
      if (await fileOps.exists(journalPath)) {
        await fileOps.delete(journalPath);
      }
    } catch (cleanupError) {
      onCleanupWarning?.call(
        AtomicReplaceStage.cleanupJournal,
        journalPath,
        cleanupError,
      );
    }
  }

  Future<void> _bestEffortDeleteTemp(String tmpPath) async {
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
