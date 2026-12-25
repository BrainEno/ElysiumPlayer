import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// File-name suffix used for persistent sibling transaction journals.
const String atomicTransactionJournalSuffix = '.elysium_tx.json';

/// Suffix used for temporary journal files written before replacing an
/// existing transaction journal safely.
const String atomicTransactionJournalTempSuffix = '.jtmp';

/// Suffix used for temporary journal backups during fallback journal updates.
const String atomicTransactionJournalBackupSuffix = '.jbak';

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

/// Result of inspecting a filesystem path without following symbolic links.
enum AtomicPathSafetyProbe {
  /// Confirmed regular file or directory (not a symbolic link).
  safeEntity,

  /// Confirmed path does not currently exist on disk.
  notFound,

  /// Confirmed symbolic link (`FileSystemEntityType.link`).
  symbolicLink,

  /// Could not verify path safety (e.g., permission error, I/O exception, or
  /// unexpected entity type). Callers must fail closed.
  unverifiable,
}

/// Callback that inspects [path] without following symbolic links.
typedef AtomicPathSafetyProbeFn = AtomicPathSafetyProbe Function(String path);

/// Result of strict schema and target-binding validation for an
/// [AtomicTransactionJournal].
class AtomicJournalValidationResult {
  final AtomicTransactionJournal? journal;
  final String? errorCode;
  final String? errorReason;

  const AtomicJournalValidationResult.valid(
    AtomicTransactionJournal this.journal,
  ) : errorCode = null,
      errorReason = null;

  const AtomicJournalValidationResult.invalid({
    required String this.errorCode,
    required String this.errorReason,
  }) : journal = null;

  bool get isValid => journal != null && errorCode == null;
}

/// Persistent transaction record written before any operation that could
/// displace the target file.
class AtomicTransactionJournal {
  static const int currentVersion = 1;
  static const Set<int> supportedVersions = <int>{currentVersion};

  /// SHA-256 hex digest of an empty byte sequence (`[]`).
  static const String emptyBytesSha256 =
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

  static final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');
  static final RegExp _transactionIdPattern = RegExp(
    r'^[A-Za-z0-9._-]{1,128}$',
  );

  static bool isValidSha256(String value) => _sha256Pattern.hasMatch(value);

  static bool isValidTransactionId(String value) =>
      _transactionIdPattern.hasMatch(value) && !value.contains('..');

  static bool hasParentTraversalSegment(String rawPath) {
    final normalized = rawPath.replaceAll('\\', '/');
    return normalized.split('/').any((segment) => segment == '..');
  }

  static bool isDigestSizeConsistent(String sha, int sizeBytes) {
    if (sizeBytes < 0 || !isValidSha256(sha)) return false;
    final isEmptyDigest = sha == emptyBytesSha256;
    return (sizeBytes == 0) == isEmptyDigest;
  }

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

  /// Strictly parses and validates schema version, field types, transaction ID,
  /// SHA-256 digests, non-negative sizes, and known phase enum values.
  ///
  /// Never silently downgrades an unknown version or unknown phase.
  static AtomicJournalValidationResult parseStrict(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (err) {
      return AtomicJournalValidationResult.invalid(
        errorCode: 'corruptJson',
        errorReason: 'Transaction journal is not valid JSON: $err',
      );
    }

    if (decoded is! Map<String, dynamic>) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'corruptJson',
        errorReason: 'Transaction journal root must be a JSON object.',
      );
    }

    final version = decoded['version'];
    if (version is! int || !supportedVersions.contains(version)) {
      return AtomicJournalValidationResult.invalid(
        errorCode: 'unsupportedVersion',
        errorReason:
            'Unsupported transaction journal version: $version '
            '(supported: ${supportedVersions.join(', ')}).',
      );
    }

    final txId = decoded['transactionId'];
    if (txId is! String || !isValidTransactionId(txId)) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'invalidTransactionId',
        errorReason:
            'Transaction journal has missing or invalid transactionId.',
      );
    }

    final target = decoded['targetPath'];
    final temp = decoded['tempPath'];
    final backup = decoded['backupPath'];
    if (target is! String ||
        target.trim().isEmpty ||
        target.contains('\u0000') ||
        temp is! String ||
        temp.trim().isEmpty ||
        temp.contains('\u0000') ||
        backup is! String ||
        backup.trim().isEmpty ||
        backup.contains('\u0000')) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'invalidPathField',
        errorReason:
            'Transaction journal targetPath, tempPath, and backupPath must be '
            'non-empty strings without NUL characters.',
      );
    }

    final newSha = decoded['newSha256'];
    if (newSha is! String || !isValidSha256(newSha)) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'invalidSha256',
        errorReason:
            'Transaction journal newSha256 must be a 64-character lowercase '
            'hex SHA-256 digest.',
      );
    }

    final newSize = decoded['newSizeBytes'];
    if (newSize is! int || newSize < 0) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'invalidSize',
        errorReason:
            'Transaction journal newSizeBytes must be a non-negative integer.',
      );
    }
    if (!isDigestSizeConsistent(newSha, newSize)) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'inconsistentNewMetadata',
        errorReason:
            'Transaction journal newSha256 and newSizeBytes are inconsistent '
            '(empty digest requires size 0 and vice versa).',
      );
    }

    final originalShaRaw = decoded['originalSha256'];
    if (originalShaRaw != null &&
        (originalShaRaw is! String || !isValidSha256(originalShaRaw))) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'invalidSha256',
        errorReason:
            'Transaction journal originalSha256 must be null or a '
            '64-character lowercase hex SHA-256 digest.',
      );
    }

    final originalSizeRaw = decoded['originalSizeBytes'];
    if (originalSizeRaw != null &&
        (originalSizeRaw is! int || originalSizeRaw < 0)) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'invalidSize',
        errorReason:
            'Transaction journal originalSizeBytes must be null or a '
            'non-negative integer.',
      );
    }

    if ((originalShaRaw == null) != (originalSizeRaw == null)) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'inconsistentOriginalMetadata',
        errorReason:
            'Transaction journal originalSha256 and originalSizeBytes must '
            'either both be null (new-file transaction) or both be valid.',
      );
    }
    if (originalShaRaw != null &&
        originalSizeRaw != null &&
        !isDigestSizeConsistent(originalShaRaw, originalSizeRaw)) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'inconsistentOriginalMetadata',
        errorReason:
            'Transaction journal originalSha256 and originalSizeBytes are '
            'inconsistent (empty digest requires size 0 and vice versa).',
      );
    }

    final phaseName = decoded['phase'];
    if (phaseName is! String) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'unknownPhase',
        errorReason: 'Transaction journal phase must be a string.',
      );
    }
    AtomicTransactionPhase? phase;
    for (final candidate in AtomicTransactionPhase.values) {
      if (candidate.name == phaseName) {
        phase = candidate;
        break;
      }
    }
    if (phase == null) {
      return AtomicJournalValidationResult.invalid(
        errorCode: 'unknownPhase',
        errorReason:
            'Unsupported transaction journal phase "$phaseName"; refusing to '
            'downgrade or auto-recover.',
      );
    }

    final createdAt = decoded['createdAtUtc'];
    if (createdAt is! String ||
        createdAt.trim().isEmpty ||
        DateTime.tryParse(createdAt) == null) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'invalidTimestamp',
        errorReason:
            'Transaction journal createdAtUtc must be a valid ISO-8601 '
            'timestamp.',
      );
    }

    return AtomicJournalValidationResult.valid(
      AtomicTransactionJournal(
        version: version,
        transactionId: txId,
        targetPath: target,
        tempPath: temp,
        backupPath: backup,
        originalSha256: originalShaRaw,
        originalSizeBytes: originalSizeRaw,
        newSha256: newSha,
        newSizeBytes: newSize,
        phase: phase,
        createdAtUtc: createdAt,
      ),
    );
  }

  /// Parses [raw] strictly, returning `null` if any schema, version, phase,
  /// digest, size, or required field check fails.
  static AtomicTransactionJournal? tryParse(String raw) =>
      parseStrict(raw).journal;

  /// Validates that this journal is strictly bound to [expectedTargetPath] and
  /// that [tempPath] / [backupPath] are legitimate same-directory sidecars for
  /// this exact target and [transactionId] (no directory escape, `..` traversal,
  /// arbitrary file targeting, symlink redirection, or unverifiable filesystem
  /// state).
  ///
  /// Uses fail-closed path safety semantics: if inspecting [tempPath],
  /// [backupPath], or their parent directories cannot confirm whether an entity
  /// is a regular file/directory or `notFound`, validation fails and automatic
  /// recovery is refused.
  AtomicJournalValidationResult validateBindingForTarget(
    String expectedTargetPath, {
    required PathKeyedAsyncLock pathLock,
    required bool isWindows,
    AtomicPathSafetyProbeFn? pathSafetyProbe,
  }) {
    if (!supportedVersions.contains(version)) {
      return AtomicJournalValidationResult.invalid(
        errorCode: 'unsupportedVersion',
        errorReason: 'Unsupported transaction journal version: $version.',
      );
    }

    if (!isValidTransactionId(transactionId)) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'invalidTransactionId',
        errorReason: 'Transaction journal contains invalid transactionId.',
      );
    }

    if (!isDigestSizeConsistent(newSha256, newSizeBytes)) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'inconsistentNewMetadata',
        errorReason:
            'Transaction journal newSha256 and newSizeBytes are invalid or '
            'inconsistent.',
      );
    }

    if ((originalSha256 == null) != (originalSizeBytes == null)) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'inconsistentOriginalMetadata',
        errorReason:
            'Transaction journal originalSha256 and originalSizeBytes must '
            'either both be null or both be valid.',
      );
    }
    if (originalSha256 != null &&
        originalSizeBytes != null &&
        !isDigestSizeConsistent(originalSha256!, originalSizeBytes!)) {
      return const AtomicJournalValidationResult.invalid(
        errorCode: 'inconsistentOriginalMetadata',
        errorReason:
            'Transaction journal originalSha256 and originalSizeBytes are '
            'invalid or inconsistent.',
      );
    }

    if (hasParentTraversalSegment(tempPath)) {
      return AtomicJournalValidationResult.invalid(
        errorCode: 'sidecarPathTraversal',
        errorReason:
            'Transaction journal tempPath contains parent traversal (".."): '
            '$tempPath',
      );
    }

    if (hasParentTraversalSegment(backupPath)) {
      return AtomicJournalValidationResult.invalid(
        errorCode: 'sidecarPathTraversal',
        errorReason:
            'Transaction journal backupPath contains parent traversal (".."): '
            '$backupPath',
      );
    }

    final expectedTargetKey = pathLock.normalizeKey(
      expectedTargetPath,
      isWindows: isWindows,
    );
    final journalTargetKey = pathLock.normalizeKey(
      targetPath,
      isWindows: isWindows,
    );
    if (expectedTargetKey.isEmpty || journalTargetKey != expectedTargetKey) {
      return AtomicJournalValidationResult.invalid(
        errorCode: 'targetPathMismatch',
        errorReason:
            'Transaction journal targetPath "$targetPath" does not match '
            'requested target "$expectedTargetPath".',
      );
    }

    final probe = pathSafetyProbe ?? defaultPathSafetyProbe;
    AtomicPathSafetyProbe safeProbe(String p) {
      try {
        return probe(p);
      } catch (_) {
        return AtomicPathSafetyProbe.unverifiable;
      }
    }

    // Verify parent directories fail-closed so permission/IO errors or
    // unexpected symlinked parents are never silently treated as safe.
    final expectedParent = File(expectedTargetPath).parent.path;
    final expectedParentStatus = safeProbe(expectedParent);
    if (expectedParentStatus == AtomicPathSafetyProbe.unverifiable) {
      return AtomicJournalValidationResult.invalid(
        errorCode: 'pathSafetyUnverifiable',
        errorReason:
            'Unable to verify parent directory safety for "$expectedParent"; '
            'refusing automatic recovery (fail-closed).',
      );
    }

    for (final entry in <(String, String)>[
      ('tempPath', tempPath),
      ('backupPath', backupPath),
    ]) {
      final label = entry.$1;
      final candidatePath = entry.$2;
      final parentPath = File(candidatePath).parent.path;
      final parentStatus = safeProbe(parentPath);
      if (parentStatus == AtomicPathSafetyProbe.unverifiable) {
        return AtomicJournalValidationResult.invalid(
          errorCode: 'pathSafetyUnverifiable',
          errorReason:
              'Unable to verify parent directory safety for $label '
              '("$parentPath"); refusing automatic recovery (fail-closed).',
        );
      }
      if (parentStatus == AtomicPathSafetyProbe.symbolicLink &&
          expectedParentStatus != AtomicPathSafetyProbe.symbolicLink) {
        return AtomicJournalValidationResult.invalid(
          errorCode: 'symlinkEscape',
          errorReason:
              'Parent directory of $label ("$parentPath") is a symbolic link; '
              'refusing automatic recovery.',
        );
      }

      final entityStatus = safeProbe(candidatePath);
      if (entityStatus == AtomicPathSafetyProbe.symbolicLink) {
        return AtomicJournalValidationResult.invalid(
          errorCode: 'symlinkEscape',
          errorReason:
              'Transaction journal $label "$candidatePath" is a symbolic link; '
              'refusing automatic recovery.',
        );
      }
      if (entityStatus == AtomicPathSafetyProbe.unverifiable) {
        return AtomicJournalValidationResult.invalid(
          errorCode: 'pathSafetyUnverifiable',
          errorReason:
              'Unable to verify whether $label "$candidatePath" is a symbolic '
              'link; refusing automatic recovery (fail-closed).',
        );
      }
    }

    final txSegment = isWindows ? transactionId.toLowerCase() : transactionId;
    final expectedTempKey = '$expectedTargetKey.$txSegment.tmp';
    final expectedBackupKey = '$expectedTargetKey.$txSegment.bak';

    final actualTempKey = pathLock.normalizeKey(tempPath, isWindows: isWindows);
    if (actualTempKey != expectedTempKey) {
      return AtomicJournalValidationResult.invalid(
        errorCode: 'sidecarPathViolation',
        errorReason:
            'Transaction journal tempPath "$tempPath" does not match expected '
            'same-directory sidecar for target "$expectedTargetPath" and '
            'transaction "$transactionId".',
      );
    }

    final actualBackupKey = pathLock.normalizeKey(
      backupPath,
      isWindows: isWindows,
    );
    if (actualBackupKey != expectedBackupKey) {
      return AtomicJournalValidationResult.invalid(
        errorCode: 'sidecarPathViolation',
        errorReason:
            'Transaction journal backupPath "$backupPath" does not match '
            'expected same-directory sidecar for target "$expectedTargetPath" '
            'and transaction "$transactionId".',
      );
    }

    return AtomicJournalValidationResult.valid(this);
  }

  /// Fail-closed filesystem entity probe distinguishing regular files/dirs,
  /// `notFound`, symbolic links, and unverifiable error states.
  static AtomicPathSafetyProbe defaultPathSafetyProbe(String path) {
    if (path.trim().isEmpty || path.contains('\u0000')) {
      return AtomicPathSafetyProbe.unverifiable;
    }
    try {
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      switch (type) {
        case FileSystemEntityType.file:
        case FileSystemEntityType.directory:
          return AtomicPathSafetyProbe.safeEntity;
        case FileSystemEntityType.notFound:
          return AtomicPathSafetyProbe.notFound;
        case FileSystemEntityType.link:
          return AtomicPathSafetyProbe.symbolicLink;
        default:
          return AtomicPathSafetyProbe.unverifiable;
      }
    } catch (_) {
      return AtomicPathSafetyProbe.unverifiable;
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
