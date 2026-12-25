import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/multiformat_lyric_file_io.dart';

class _ProtocolFaultOps implements TransactionalFileSystemOps {
  final LocalAtomicFileSystemOps _delegate = const LocalAtomicFileSystemOps();

  @override
  bool get isWindows => true;

  bool failWriteJournal;
  bool failTempToTargetRename;
  bool failRollbackRename;
  bool failBackupRead;
  String? externalTargetContentOnReplaceFail;
  bool corruptTargetAfterRollback;

  _ProtocolFaultOps({
    this.failWriteJournal = false,
    this.failTempToTargetRename = false,
    this.failRollbackRename = false,
    this.failBackupRead = false,
    this.externalTargetContentOnReplaceFail,
    this.corruptTargetAfterRollback = false,
  });

  @override
  Future<bool> exists(String path) => _delegate.exists(path);

  @override
  Future<void> createParentDirectory(String path) =>
      _delegate.createParentDirectory(path);

  @override
  Future<List<int>> readBytes(String path) async {
    if (path.endsWith('.bak') && failBackupRead) {
      throw FileSystemException('Injected locked/unreadable backup', path);
    }
    return _delegate.readBytes(path);
  }

  @override
  Future<String> readString(String path) => _delegate.readString(path);

  @override
  Future<List<String>> listSiblingPaths(String directoryPath) =>
      _delegate.listSiblingPaths(directoryPath);

  @override
  Future<void> writeStringFlush(String path, String content) async {
    if (path.contains(atomicTransactionJournalSuffix) && failWriteJournal) {
      throw FileSystemException('Injected journal write failure', path);
    }
    await _delegate.writeStringFlush(path, content);
  }

  @override
  Future<void> rename(String fromPath, String toPath) async {
    final isRestoreMove = fromPath.endsWith('.bak');
    final isTempToTarget =
        fromPath.endsWith('.tmp') && !toPath.endsWith('.bak');

    if (isTempToTarget && failTempToTargetRename) {
      if (externalTargetContentOnReplaceFail != null) {
        await _delegate.writeStringFlush(
          toPath,
          externalTargetContentOnReplaceFail!,
        );
      }
      throw FileSystemException('Injected swap failure', toPath);
    }
    if (isRestoreMove && failRollbackRename) {
      throw FileSystemException('Injected rollback rename failure', fromPath);
    }
    await _delegate.rename(fromPath, toPath);
    if (isRestoreMove && corruptTargetAfterRollback) {
      await _delegate.writeStringFlush(toPath, 'CORRUPTED_AFTER_ROLLBACK');
    }
  }

  @override
  Future<void> delete(String path) => _delegate.delete(path);
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'elysium_recovery_protocol_test_',
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('Rollback failure exception model & recovery protocol (P0-2)', () {
    test(
      'reports journalWriteFailed and keeps original intact when journal creation fails',
      () async {
        final target = '${tempDir.path}${Platform.pathSeparator}jfail.lrc';
        await File(target).writeAsString('[00:01.00]Original');

        final io = MultiformatLyricFileIo(
          fileOps: _ProtocolFaultOps(failWriteJournal: true),
          pathLock: PathKeyedAsyncLock(),
          windowsReplacer: const UnsupportedWindowsFileReplacer(),
        );

        AtomicFileTransactionException? caught;
        try {
          await io.writeRawAtomically(path: target, content: '[00:01.00]New');
        } on AtomicFileTransactionException catch (e) {
          caught = e;
        }

        expect(caught, isNotNull);
        expect(caught!.state, AtomicFileTransactionState.journalWriteFailed);
        expect(caught.recoveryRequired, isFalse);
        expect(await File(target).readAsString(), '[00:01.00]Original');
      },
    );

    test(
      'preserves backup, journal, both errors & stacks, and marks manualInterventionRequired when rollback fails',
      () async {
        final target = '${tempDir.path}${Platform.pathSeparator}rbfail.lrc';
        const original = '[00:01.00]Irreplaceable Original Lyric';
        await File(target).writeAsString(original);

        final ops = _ProtocolFaultOps(
          failTempToTargetRename: true,
          failRollbackRename: true,
        );
        final io = MultiformatLyricFileIo(
          fileOps: ops,
          pathLock: PathKeyedAsyncLock(),
          windowsReplacer: const UnsupportedWindowsFileReplacer(),
        );

        AtomicFileTransactionException? caught;
        try {
          await io.writeRawAtomically(path: target, content: '[00:01.00]New');
        } on AtomicFileTransactionException catch (e) {
          caught = e;
        }

        expect(caught, isNotNull);
        expect(
          caught!.state,
          AtomicFileTransactionState.replaceFailedRollbackFailed,
        );
        expect(caught.targetPath, target);
        expect(caught.backupPath, isNotNull);
        expect(caught.backupExists, isTrue);
        expect(caught.recoveryRequired, isTrue);
        expect(caught.manualInterventionRequired, isTrue);
        expect(caught.primaryError.toString(), contains('Injected swap'));
        expect(caught.primaryStackTrace.toString(), isNotEmpty);
        expect(
          caught.rollbackError.toString(),
          contains('Injected rollback rename'),
        );
        expect(caught.rollbackStackTrace.toString(), isNotEmpty);

        // Unique remaining copy in .bak MUST still exist and hold original data.
        expect(await File(caught.backupPath!).exists(), isTrue);
        expect(await File(caught.backupPath!).readAsString(), original);
        expect(await File(target).exists(), isFalse);
        expect(
          await File(MultiformatLyricFileIo.journalPathFor(target)).exists(),
          isTrue,
        );

        // Inspection accurately reports missing target + exact backup location.
        final inspection = await io.inspectRecoveryState(target);
        expect(inspection.hasPendingTransaction, isTrue);
        expect(inspection.targetVersion, AtomicTargetContentVersion.missing);
        expect(inspection.backupExists, isTrue);
        expect(inspection.authoritativeOriginalLocation, caught.backupPath);

        // Once the transient lock clears, callable recovery restores original
        // bit-for-bit and is idempotent on repeated calls!
        ops.failRollbackRename = false;
        final recovered = await io.recoverFile(target);
        expect(recovered.autoRecovered, isTrue);
        expect(recovered.manualInterventionRequired, isFalse);
        expect(recovered.targetVersion, AtomicTargetContentVersion.original);
        expect(await File(target).readAsString(), original);
        expect(await File(caught.backupPath!).exists(), isFalse);

        final secondRun = await io.recoverFile(target);
        expect(secondRun.recoveryPerformed, isFalse);
        expect(secondRun.targetVersion, AtomicTargetContentVersion.original);
        expect(await File(target).readAsString(), original);
      },
    );

    test(
      'refuses to overwrite target or delete backup when another process creates target during rollback',
      () async {
        final target = '${tempDir.path}${Platform.pathSeparator}ext_race.lrc';
        const original = '[00:01.00]Original Version';
        const externalContent = '[00:01.00]Created By External Editor';
        await File(target).writeAsString(original);

        final io = MultiformatLyricFileIo(
          fileOps: _ProtocolFaultOps(
            failTempToTargetRename: true,
            externalTargetContentOnReplaceFail: externalContent,
          ),
          pathLock: PathKeyedAsyncLock(),
          windowsReplacer: const UnsupportedWindowsFileReplacer(),
        );

        AtomicFileTransactionException? caught;
        try {
          await io.writeRawAtomically(path: target, content: '[00:01.00]New');
        } on AtomicFileTransactionException catch (e) {
          caught = e;
        }

        expect(caught, isNotNull);
        expect(
          caught!.state,
          AtomicFileTransactionState.replaceFailedRollbackFailed,
        );
        expect(caught.manualInterventionRequired, isTrue);
        expect(caught.backupExists, isTrue);

        // Both the external file AND our original backup must be preserved!
        expect(await File(target).readAsString(), externalContent);
        expect(await File(caught.backupPath!).readAsString(), original);

        // Calling recoverFile must NOT overwrite external target or delete .bak.
        final recovery = await io.recoverFile(target);
        expect(recovery.autoRecovered, isFalse);
        expect(recovery.manualInterventionRequired, isTrue);
        expect(
          recovery.targetVersion,
          AtomicTargetContentVersion.externalOrUnknown,
        );
        expect(recovery.authoritativeOriginalLocation, caught.backupPath);
        expect(await File(target).readAsString(), externalContent);
        expect(await File(caught.backupPath!).readAsString(), original);
      },
    );

    test(
      'fails rollback cleanly when backup is locked/unreadable without deleting backup',
      () async {
        final target = '${tempDir.path}${Platform.pathSeparator}locked_bak.lrc';
        const original = '[00:01.00]Locked Backup Original';
        await File(target).writeAsString(original);

        final io = MultiformatLyricFileIo(
          fileOps: _ProtocolFaultOps(
            failTempToTargetRename: true,
            failBackupRead: true,
          ),
          pathLock: PathKeyedAsyncLock(),
          windowsReplacer: const UnsupportedWindowsFileReplacer(),
        );

        AtomicFileTransactionException? caught;
        try {
          await io.writeRawAtomically(path: target, content: '[00:01.00]New');
        } on AtomicFileTransactionException catch (e) {
          caught = e;
        }

        expect(caught, isNotNull);
        expect(
          caught!.state,
          AtomicFileTransactionState.replaceFailedRollbackFailed,
        );
        expect(caught.manualInterventionRequired, isTrue);
        expect(caught.backupExists, isTrue);
        expect(await File(caught.backupPath!).readAsString(), original);
      },
    );

    test(
      'never reports rollback success if restored file fails SHA-256 verification',
      () async {
        final target = '${tempDir.path}${Platform.pathSeparator}corrupt_rb.lrc';
        await File(target).writeAsString('[00:01.00]Verified Original');

        final io = MultiformatLyricFileIo(
          fileOps: _ProtocolFaultOps(
            failTempToTargetRename: true,
            corruptTargetAfterRollback: true,
          ),
          pathLock: PathKeyedAsyncLock(),
          windowsReplacer: const UnsupportedWindowsFileReplacer(),
        );

        AtomicFileTransactionException? caught;
        try {
          await io.writeRawAtomically(path: target, content: '[00:01.00]New');
        } on AtomicFileTransactionException catch (e) {
          caught = e;
        }

        expect(caught, isNotNull);
        expect(
          caught!.state,
          AtomicFileTransactionState.replaceFailedRollbackFailed,
        );
        expect(caught.manualInterventionRequired, isTrue);
      },
    );

    test(
      'never auto-deletes ambiguous orphaned .bak files that lack a transaction journal',
      () async {
        final target = '${tempDir.path}${Platform.pathSeparator}orphan.lrc';
        final orphanBak = '$target.manual.bak';
        await File(target).writeAsString('[00:01.00]Current');
        await File(orphanBak).writeAsString('[00:01.00]Ambiguous Backup');

        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
        final inspection = await io.inspectRecoveryState(target);
        expect(inspection.hasPendingTransaction, isFalse);
        expect(inspection.backupExists, isTrue);
        expect(inspection.orphanedBackupPaths, contains(orphanBak));

        final res = await io.recoverFile(target);
        expect(res.recoveryPerformed, isFalse);
        expect(await File(orphanBak).exists(), isTrue);
      },
    );

    test(
      'recoverDirectory reconciles multiple simulated crash states (missing target & post-commit crash)',
      () async {
        final t1 = '${tempDir.path}${Platform.pathSeparator}crash_mid.lrc';
        final bak1 = '$t1.tx1.bak';
        final tmp1 = '$t1.tx1.tmp';
        const orig1 = '[00:01.00]Mid-Swap Original';
        await File(bak1).writeAsString(orig1);
        await File(tmp1).writeAsString('[00:01.00]Uncommitted New');
        final j1 = AtomicTransactionJournal(
          transactionId: 'tx1',
          targetPath: t1,
          tempPath: tmp1,
          backupPath: bak1,
          originalSha256: sha256Hex(orig1.codeUnits),
          originalSizeBytes: orig1.length,
          newSha256: sha256Hex('[00:01.00]Uncommitted New'.codeUnits),
          newSizeBytes: '[00:01.00]Uncommitted New'.length,
          phase: AtomicTransactionPhase.backedUp,
          createdAtUtc: DateTime.now().toUtc().toIso8601String(),
        );
        await File(
          MultiformatLyricFileIo.journalPathFor(t1),
        ).writeAsString(j1.toJsonString());

        final t2 = '${tempDir.path}${Platform.pathSeparator}crash_post.lrc';
        final bak2 = '$t2.tx2.bak';
        final tmp2 = '$t2.tx2.tmp';
        const orig2 = '[00:01.00]Old Version';
        const new2 = '[00:01.00]Already Committed New';
        await File(t2).writeAsString(new2);
        await File(bak2).writeAsString(orig2);
        final j2 = AtomicTransactionJournal(
          transactionId: 'tx2',
          targetPath: t2,
          tempPath: tmp2,
          backupPath: bak2,
          originalSha256: sha256Hex(orig2.codeUnits),
          originalSizeBytes: orig2.length,
          newSha256: sha256Hex(new2.codeUnits),
          newSizeBytes: new2.length,
          phase: AtomicTransactionPhase.replacing,
          createdAtUtc: DateTime.now().toUtc().toIso8601String(),
        );
        await File(
          MultiformatLyricFileIo.journalPathFor(t2),
        ).writeAsString(j2.toJsonString());

        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
        final results = await io.recoverDirectory(tempDir.path);

        expect(results.length, 2);
        expect(results.every((r) => r.autoRecovered), isTrue);
        expect(await File(t1).readAsString(), orig1);
        expect(await File(t2).readAsString(), new2);
        expect(await File(bak1).exists(), isFalse);
        expect(await File(bak2).exists(), isFalse);
        expect(await File(tmp1).exists(), isFalse);
      },
    );
  });
}
