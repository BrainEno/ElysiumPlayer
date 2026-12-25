import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// File-name suffix used for persistent sibling transaction journals.
const String atomicTransactionJournalSuffix = '.elysium_tx.json';

/// Computes lowercase SHA-256 hex digest for [bytes].
String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

/// Explicit transaction failure / recovery state model for atomic file writes.
enum AtomicFileTransactionState {
  /// Creating or flushing the sibling temporary file failed; target untouched.
  tempWriteFailed,

  /// Writing the persistent transaction journal failed before touching target;
  /// target remains untouched.
  journalWriteFailed,

  /// Moving the existing target file to its sibling backup failed; target
  /// remains untouched.
  backupMoveFailed,

  /// Replacing the target failed, and rollback was verified bit-for-bit
  /// against the original SHA-256 digest.
  replaceFailedRolledBack,

  /// Replacing the target failed AND rolling back the backup also failed (or
  /// could not be verified). The backup file is preserved and NEVER deleted.
  replaceFailedRollbackFailed,

  /// Target was replaced with the new content, but deleting the post-commit
  /// backup sidecar failed.
  backupCleanupFailed,

  /// An incomplete transaction or displaced original was detected and requires
  /// running recovery.
  recoveryRequired,

  /// Automatic recovery could not safely reconcile the target and backup
  /// (e.g., external modification, locked/unreadable backup, or ambiguous
  /// orphaned `.bak`). Human intervention is required; backup is preserved.
  manualInterventionRequired,
}

/// Identifies which content version currently resides at the target path.
enum AtomicTargetContentVersion {
  /// Target exists and matches the pre-transaction original SHA-256.
  original,

  /// Target exists and matches the new replacement SHA-256.
  updated,

  /// Target file does not currently exist on disk.
  missing,

  /// Target exists, but its content matches neither recorded digest (e.g.,
  /// created/modified concurrently by an external process or no journal exists).
  externalOrUnknown,
}

/// Structured exception thrown when an atomic file transaction fails.
///
/// Extends [FileSystemException] so existing callers catching
/// `FileSystemException` continue to work without breaking API compatibility,
/// while exposing full transaction state, backup location, primary error/stack,
/// rollback error/stack, and recovery requirements.
class AtomicFileTransactionException extends FileSystemException {
  final AtomicFileTransactionState state;
  final String targetPath;
  final String? backupPath;
  final String? tempPath;
  final String? journalPath;
  final Object primaryError;
  final StackTrace primaryStackTrace;
  final Object? rollbackError;
  final StackTrace? rollbackStackTrace;
  final bool backupExists;
  final bool recoveryRequired;
  final bool manualInterventionRequired;

  AtomicFileTransactionException({
    required this.state,
    required this.targetPath,
    required this.primaryError,
    required this.primaryStackTrace,
    required String message,
    this.backupPath,
    this.tempPath,
    this.journalPath,
    this.rollbackError,
    this.rollbackStackTrace,
    this.backupExists = false,
    this.recoveryRequired = false,
    this.manualInterventionRequired = false,
    OSError? osError,
  }) : super(
         message,
         targetPath,
         osError ??
             (primaryError is FileSystemException
                 ? primaryError.osError
                 : null),
       );

  @override
  String toString() {
    final buf = StringBuffer(
      'AtomicFileTransactionException(state: ${state.name}, '
      'target: $targetPath, message: $message',
    );
    if (backupPath != null) {
      buf.write(', backup: $backupPath (exists=$backupExists)');
    }
    if (journalPath != null) {
      buf.write(', journal: $journalPath');
    }
    buf.write(
      ', recoveryRequired: $recoveryRequired, '
      'manualInterventionRequired: $manualInterventionRequired',
    );
    buf.write(', primaryError: $primaryError');
    if (rollbackError != null) {
      buf.write(', rollbackError: $rollbackError');
    }
    buf.write(')');
    return buf.toString();
  }
}

/// Phase recorded inside a persistent sibling transaction journal.
enum AtomicTransactionPhase {
  prepared,
  backedUp,
  replacing,
  committed,
  rolledBack,
  rollbackFailed,
}

/// Persistent transaction record written before any operation that could
/// displace the target file.
class AtomicTransactionJournal {
  static const int currentVersion = 1;

  final int version;
  final String transactionId;
  final String targetPath;
  final String tempPath;
  final String backupPath;
  final String? originalSha256;
  final int? originalSizeBytes;
  final String newSha256;
  final int newSizeBytes;
  final AtomicTransactionPhase phase;
  final String createdAtUtc;

  const AtomicTransactionJournal({
    this.version = currentVersion,
    required this.transactionId,
    required this.targetPath,
    required this.tempPath,
    required this.backupPath,
    required this.originalSha256,
    required this.originalSizeBytes,
    required this.newSha256,
    required this.newSizeBytes,
    required this.phase,
    required this.createdAtUtc,
  });

  AtomicTransactionJournal copyWith({AtomicTransactionPhase? phase}) {
    return AtomicTransactionJournal(
      version: version,
      transactionId: transactionId,
      targetPath: targetPath,
      tempPath: tempPath,
      backupPath: backupPath,
      originalSha256: originalSha256,
      originalSizeBytes: originalSizeBytes,
      newSha256: newSha256,
      newSizeBytes: newSizeBytes,
      phase: phase ?? this.phase,
      createdAtUtc: createdAtUtc,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'version': version,
    'transactionId': transactionId,
    'targetPath': targetPath,
    'tempPath': tempPath,
    'backupPath': backupPath,
    'originalSha256': originalSha256,
    'originalSizeBytes': originalSizeBytes,
    'newSha256': newSha256,
    'newSizeBytes': newSizeBytes,
    'phase': phase.name,
    'createdAtUtc': createdAtUtc,
  };

  String toJsonString() => const JsonEncoder.withIndent('  ').convert(toJson());

  static AtomicTransactionJournal? tryParse(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final txId = decoded['transactionId'];
      final target = decoded['targetPath'];
      final temp = decoded['tempPath'];
      final backup = decoded['backupPath'];
      final newSha = decoded['newSha256'];
      final newSize = decoded['newSizeBytes'];
      final phaseName = decoded['phase'];
      final createdAt = decoded['createdAtUtc'];
      if (txId is! String ||
          target is! String ||
          temp is! String ||
          backup is! String ||
          newSha is! String ||
          newSize is! int ||
          phaseName is! String ||
          createdAt is! String) {
        return null;
      }
      final phase = AtomicTransactionPhase.values.firstWhere(
        (p) => p.name == phaseName,
        orElse: () => AtomicTransactionPhase.prepared,
      );
      return AtomicTransactionJournal(
        version: (decoded['version'] as int?) ?? currentVersion,
        transactionId: txId,
        targetPath: target,
        tempPath: temp,
        backupPath: backup,
        originalSha256: decoded['originalSha256'] as String?,
        originalSizeBytes: decoded['originalSizeBytes'] as int?,
        newSha256: newSha,
        newSizeBytes: newSize,
        phase: phase,
        createdAtUtc: createdAt,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Snapshot of a target file's transaction & backup health.
class AtomicRecoveryInspection {
  final String targetPath;
  final String journalPath;
  final bool hasPendingTransaction;
  final AtomicTransactionJournal? journal;
  final AtomicTargetContentVersion targetVersion;
  final bool backupExists;
  final String? backupPath;
  final bool recoveryRequired;
  final bool manualInterventionRequired;

  /// Exact path where the authoritative original data is known to reside, if
  /// identifiable (either [targetPath] or [backupPath]).
  final String? authoritativeOriginalLocation;
  final List<String> orphanedBackupPaths;
  final String summary;

  const AtomicRecoveryInspection({
    required this.targetPath,
    required this.journalPath,
    required this.hasPendingTransaction,
    required this.journal,
    required this.targetVersion,
    required this.backupExists,
    required this.backupPath,
    required this.recoveryRequired,
    required this.manualInterventionRequired,
    required this.authoritativeOriginalLocation,
    required this.orphanedBackupPaths,
    required this.summary,
  });
}

/// Result of executing [MultiformatLyricFileIo.recoverFile].
class AtomicRecoveryResult {
  final String targetPath;
  final AtomicTargetContentVersion targetVersion;
  final bool backupExists;
  final String? backupPath;
  final bool recoveryPerformed;
  final bool autoRecovered;
  final bool manualInterventionRequired;
  final String? authoritativeOriginalLocation;
  final AtomicFileTransactionState? state;
  final Object? error;
  final StackTrace? stackTrace;
  final String summary;

  const AtomicRecoveryResult({
    required this.targetPath,
    required this.targetVersion,
    required this.backupExists,
    required this.backupPath,
    required this.recoveryPerformed,
    required this.autoRecovered,
    required this.manualInterventionRequired,
    required this.authoritativeOriginalLocation,
    this.state,
    this.error,
    this.stackTrace,
    required this.summary,
  });
}

/// Process-local asynchronous keyed lock for serializing file transactions per
/// canonical target path.
///
/// **Scope & Limitations**:
/// - This is strictly an **in-process** lock (single Dart isolate).
/// - It does **NOT** provide cross-process or cross-isolate mutual exclusion.
///   Concurrent writes from separate OS processes or separate isolates are not
///   coordinated by this lock.
///
/// Guarantees:
/// - Tasks targeting the same canonical path execute strictly serially in FIFO
///   submission order.
/// - Tasks targeting distinct paths execute concurrently (no global lock).
/// - Lock ownership is always released in `finally` on normal return, sync
///   throw, async error, or timeout/cancellation-like failure.
/// - Idle key entries are automatically evicted when their queue drains so the
///   internal map does not grow unboundedly.
class PathKeyedAsyncLock {
  final bool Function()? _isWindowsOverride;
  final String Function()? _currentDirectoryProvider;
  final bool resolveExistingParentSymlinks;

  final Map<String, _KeyLockQueue> _queues = <String, _KeyLockQueue>{};

  PathKeyedAsyncLock({
    bool Function()? isWindowsOverride,
    String Function()? currentDirectoryProvider,
    this.resolveExistingParentSymlinks = true,
  }) : _isWindowsOverride = isWindowsOverride,
       _currentDirectoryProvider = currentDirectoryProvider;

  /// Number of path keys currently tracked (0 when all operations are idle).
  int get activeKeyCount => _queues.length;

  /// Normalizes [rawPath] into a canonical lock key.
  ///
  /// On Windows:
  /// - Strips leading extended-length prefix `\\?\` (and `\\?\UNC\`).
  /// - Converts `\` to `/`, resolves `.` and `..`, resolves relative paths
  ///   against the current working directory, trims trailing slashes (except
  ///   drive roots like `c:/`), and lowercases the entire key for Windows
  ///   case-insensitive path equivalence.
  /// - Best-effort resolves existing parent directory symlinks/junctions when
  ///   [resolveExistingParentSymlinks] is true.
  String normalizeKey(String rawPath, {bool? isWindows}) {
    final win = isWindows ?? _isWindowsOverride?.call() ?? Platform.isWindows;
    var path = rawPath.trim();
    if (path.isEmpty) return '';

    if (win) {
      if (path.startsWith(r'\\?\UNC\') || path.startsWith(r'\\?\unc\')) {
        path = r'\\' + path.substring(8);
      } else if (path.startsWith(r'\\?\')) {
        path = path.substring(4);
      }
    }

    // Best-effort symlink/junction resolution on existing file or parent dir.
    if (resolveExistingParentSymlinks && _isWindowsOverride == null) {
      path = _bestEffortResolveSymlinks(path);
    }

    var normalized = path.replaceAll('\\', '/');

    // Resolve relative paths against current working directory.
    final isAbsPosix = normalized.startsWith('/');
    final isUnc = normalized.startsWith('//');
    final isAbsWinDrive =
        normalized.length >= 2 &&
        normalized[1] == ':' &&
        _isAsciiLetter(normalized.codeUnitAt(0));

    if (!isAbsPosix && !isUnc && !isAbsWinDrive) {
      final cwd = (_currentDirectoryProvider?.call() ?? Directory.current.path)
          .replaceAll('\\', '/');
      if (cwd.isNotEmpty) {
        normalized = '$cwd/$normalized';
      }
    }

    // Separate root prefix from path segments so `..` never escapes root.
    var prefix = '';
    var rest = normalized;
    if (rest.startsWith('//')) {
      prefix = '//';
      rest = rest.substring(2);
    } else if (rest.length >= 2 &&
        rest[1] == ':' &&
        _isAsciiLetter(rest.codeUnitAt(0))) {
      prefix = '${rest.substring(0, 2)}/';
      rest = rest.substring(2);
      while (rest.startsWith('/')) {
        rest = rest.substring(1);
      }
    } else if (rest.startsWith('/')) {
      prefix = '/';
      rest = rest.substring(1);
    }

    final segments = <String>[];
    for (final segment in rest.split('/')) {
      if (segment.isEmpty || segment == '.') {
        continue;
      }
      if (segment == '..') {
        if (segments.isNotEmpty) {
          segments.removeLast();
        }
        continue;
      }
      segments.add(segment);
    }

    var result = '$prefix${segments.join('/')}';
    // Trim trailing slash except for root paths like `/` or `c:/`.
    if (result.length > prefix.length && result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }

    return win ? result.toLowerCase() : result;
  }

  /// Executes [action] exclusively for [path] within this process in FIFO order.
  Future<T> synchronized<T>(
    String path,
    Future<T> Function() action, {
    bool? isWindows,
  }) async {
    final key = normalizeKey(path, isWindows: isWindows);
    final queue = _queues.putIfAbsent(key, _KeyLockQueue.new);
    final previous = queue.tail;
    final gate = Completer<void>();
    queue.tail = gate.future;
    queue.pendingCount++;

    if (previous != null) {
      try {
        await previous;
      } catch (_) {
        // Prior waiter's error must never block subsequent waiters.
      }
    }

    try {
      return await action();
    } finally {
      queue.pendingCount--;
      if (!gate.isCompleted) {
        gate.complete();
      }
      if (queue.pendingCount == 0 && identical(queue.tail, gate.future)) {
        _queues.remove(key);
      }
    }
  }

  static bool _isAsciiLetter(int codeUnit) =>
      (codeUnit >= 65 && codeUnit <= 90) || (codeUnit >= 97 && codeUnit <= 122);

  static String _bestEffortResolveSymlinks(String rawPath) {
    try {
      final entity = File(rawPath);
      if (entity.existsSync()) {
        return entity.resolveSymbolicLinksSync();
      }
      final parent = entity.parent;
      if (parent.existsSync()) {
        final resolvedParent = parent.resolveSymbolicLinksSync();
        final sep = rawPath.contains('\\') && !rawPath.contains('/')
            ? '\\'
            : Platform.pathSeparator;
        final norm = rawPath.replaceAll('\\', '/');
        final idx = norm.lastIndexOf('/');
        final base = idx >= 0 ? norm.substring(idx + 1) : norm;
        if (base.isNotEmpty && base != '.' && base != '..') {
          return '$resolvedParent$sep$base';
        }
      }
    } catch (_) {
      // Fall back to lexical normalization if symlink resolution fails.
    }
    return rawPath;
  }
}

class _KeyLockQueue {
  Future<void>? tail;
  int pendingCount = 0;
}
