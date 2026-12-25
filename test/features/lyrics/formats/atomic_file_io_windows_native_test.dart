import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/multiformat_lyric_file_io.dart';

class _MockWindowsReplacer implements WindowsFileReplacer {
  final WindowsReplaceResult Function({
    required String replacedPath,
    required String replacementPath,
    String? backupPath,
  })
  handler;

  _MockWindowsReplacer(this.handler);

  @override
  bool get isSupported => true;

  @override
  WindowsReplaceResult replaceFile({
    required String replacedPath,
    required String replacementPath,
    String? backupPath,
    bool writeThrough = false,
  }) {
    return handler(
      replacedPath: replacedPath,
      replacementPath: replacementPath,
      backupPath: backupPath,
    );
  }
}

class _WinSimulatedOps extends LocalAtomicFileSystemOps {
  @override
  bool get isWindows => true;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'elysium_win_replace_test_',
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('WindowsFileReplacer contract & Win32 error handling (all platforms)', () {
    test(
      'ERROR_UNABLE_TO_MOVE_REPLACEMENT (1175) keeps original intact and cleans up temp/journal',
      () async {
        final target = '${tempDir.path}${Platform.pathSeparator}err1175.lrc';
        const original = '[00:01.00]Original 1175';
        await File(target).writeAsString(original);

        final replacer = _MockWindowsReplacer(
          ({
            required String replacedPath,
            required String replacementPath,
            String? backupPath,
          }) => WindowsReplaceResult.fromWin32Error(
            Win32ReplaceErrorCodes.unableToMoveReplacement,
          ),
        );

        final io = MultiformatLyricFileIo(
          fileOps: _WinSimulatedOps(),
          pathLock: PathKeyedAsyncLock(),
          windowsReplacer: replacer,
        );

        AtomicFileTransactionException? caught;
        try {
          await io.writeRawAtomically(path: target, content: '[00:01.00]New');
        } on AtomicFileTransactionException catch (e) {
          caught = e;
        }

        expect(caught, isNotNull);
        expect(caught!.state, AtomicFileTransactionState.backupMoveFailed);
        expect(caught.osError?.errorCode, 1175);
        expect(await File(target).readAsString(), original);
        expect(
          await File(MultiformatLyricFileIo.journalPathFor(target)).exists(),
          isFalse,
        );
      },
    );

    test(
      'ERROR_UNABLE_TO_MOVE_REPLACEMENT_2 (1176) runs verified rollback from backup',
      () async {
        final target = '${tempDir.path}${Platform.pathSeparator}err1176.lrc';
        const original = '[00:01.00]Original 1176 Displaced';
        await File(target).writeAsString(original);

        final replacer = _MockWindowsReplacer(({
          required String replacedPath,
          required String replacementPath,
          String? backupPath,
        }) {
          // Simulate Windows having moved target -> backup before failing.
          File(replacedPath).renameSync(backupPath!);
          return WindowsReplaceResult.fromWin32Error(
            Win32ReplaceErrorCodes.unableToMoveReplacement2,
          );
        });

        final io = MultiformatLyricFileIo(
          fileOps: _WinSimulatedOps(),
          pathLock: PathKeyedAsyncLock(),
          windowsReplacer: replacer,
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
          AtomicFileTransactionState.replaceFailedRolledBack,
        );
        expect(caught.osError?.errorCode, 1176);
        expect(caught.recoveryRequired, isFalse);
        expect(await File(target).readAsString(), original);
      },
    );
  });

  group('Real Windows kernel32!ReplaceFileW & NTFS recovery tests', () {
    test(
      'Win32Kernel32FileReplacer replaces Unicode file and writes original to backup',
      () async {
        final target = '${tempDir.path}\\测试歌曲_中文.lrc';
        final replacement = '${tempDir.path}\\测试歌曲_中文.new.tmp';
        final backup = '${tempDir.path}\\测试歌曲_中文.old.bak';

        await File(target).writeAsString('[00:01.00]旧版中文歌词');
        await File(replacement).writeAsString('[00:01.00]新版中文歌词');

        const replacer = Win32Kernel32FileReplacer();
        expect(replacer.isSupported, isTrue);

        final result = replacer.replaceFile(
          replacedPath: target,
          replacementPath: replacement,
          backupPath: backup,
        );

        expect(result.succeeded, isTrue, reason: result.message);
        expect(result.win32ErrorCode, 0);
        expect(await File(target).readAsString(), '[00:01.00]新版中文歌词');
        expect(await File(backup).readAsString(), '[00:01.00]旧版中文歌词');
        expect(await File(replacement).exists(), isFalse);
      },
      skip: !Platform.isWindows,
    );

    test(
      'MultiformatLyricFileIo on real Windows handles 20 concurrent mixed-case/mixed-separator writes via ReplaceFileW',
      () async {
        final lowerPath = '${tempDir.path}\\MixedCase_Song.lrc';
        await File(lowerPath).writeAsString('[00:00.00]Start');

        final lock = PathKeyedAsyncLock();
        final io = MultiformatLyricFileIo(pathLock: lock);

        final variants = <String>[
          lowerPath,
          '${tempDir.path}\\mixedcase_song.lrc',
          '${tempDir.path.replaceAll('\\', '/')}/MIXEDCASE_SONG.LRC',
          '${tempDir.path}\\.\\MixedCase_Song.lrc',
        ];

        final futures = <Future<void>>[];
        for (var i = 0; i < 20; i++) {
          final pathVariant = variants[i % variants.length];
          futures.add(
            io.writeRawAtomically(
              path: pathVariant,
              content: '[00:01.00]WinNativeWrite-$i',
            ),
          );
        }

        await Future.wait(futures);

        expect(
          await File(lowerPath).readAsString(),
          '[00:01.00]WinNativeWrite-19',
        );
        expect(lock.activeKeyCount, 0);

        final leftovers = tempDir
            .listSync()
            .whereType<File>()
            .where(
              (f) =>
                  f.path.endsWith('.tmp') ||
                  f.path.endsWith('.bak') ||
                  f.path.endsWith(atomicTransactionJournalSuffix),
            )
            .toList();
        expect(leftovers, isEmpty);
      },
      skip: !Platform.isWindows,
    );

    test(
      'real Windows file sharing lock preserves original file and cleans up sidecars',
      () async {
        final target = '${tempDir.path}\\locked_by_reader.lrc';
        const original = '[00:01.00]Held By Another Handle';
        await File(target).writeAsString(original);

        // Open an exclusive write handle on Windows to trigger a genuine Win32
        // sharing violation when ReplaceFileW tries to replace the file.
        final handle = await File(target).open(mode: FileMode.writeOnlyAppend);
        try {
          final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
          AtomicFileTransactionException? caught;
          try {
            await io.writeRawAtomically(
              path: target,
              content: '[00:01.00]Should Not Overwrite',
            );
          } on AtomicFileTransactionException catch (e) {
            caught = e;
          }

          expect(caught, isNotNull);
          expect(caught!.state, AtomicFileTransactionState.backupMoveFailed);
          expect(
            caught.osError?.errorCode,
            anyOf(
              Win32ReplaceErrorCodes.sharingViolation,
              Win32ReplaceErrorCodes.accessDenied,
              Win32ReplaceErrorCodes.unableToMoveReplacement,
            ),
          );
        } finally {
          await handle.close();
        }

        expect(await File(target).readAsString(), original);
        expect(
          await File(MultiformatLyricFileIo.journalPathFor(target)).exists(),
          isFalse,
        );
      },
      skip: !Platform.isWindows,
    );

    test(
      'real Windows NTFS crash recovery restores displaced original and is idempotent',
      () async {
        final target = '${tempDir.path}\\crash_recover_win.lrc';
        final bak = '$target.simcrash.bak';
        final tmp = '$target.simcrash.tmp';
        const original = '[00:01.00]Windows Crash Recovery Original 中文';
        await File(bak).writeAsString(original);
        await File(tmp).writeAsString('[00:01.00]Unfinished Temp');

        final origBytes = await File(bak).readAsBytes();
        final tmpBytes = await File(tmp).readAsBytes();
        final journal = AtomicTransactionJournal(
          transactionId: 'simcrash',
          targetPath: target,
          tempPath: tmp,
          backupPath: bak,
          originalSha256: sha256Hex(origBytes),
          originalSizeBytes: origBytes.length,
          newSha256: sha256Hex(tmpBytes),
          newSizeBytes: tmpBytes.length,
          phase: AtomicTransactionPhase.backedUp,
          createdAtUtc: DateTime.now().toUtc().toIso8601String(),
        );
        await File(
          MultiformatLyricFileIo.journalPathFor(target),
        ).writeAsString(journal.toJsonString(), flush: true);

        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
        final results = await io.recoverDirectory(tempDir.path);
        expect(results, hasLength(1));
        expect(results.first.autoRecovered, isTrue);
        expect(
          results.first.targetVersion,
          AtomicTargetContentVersion.original,
        );
        expect(await File(target).readAsString(), original);
        expect(await File(bak).exists(), isFalse);
        expect(await File(tmp).exists(), isFalse);

        // Idempotent second run
        final second = await io.recoverFile(target);
        expect(second.recoveryPerformed, isFalse);
        expect(await File(target).readAsString(), original);
      },
      skip: !Platform.isWindows,
    );

    test(
      'real Windows post-recovery idempotency holds across repeated recoverFile and recoverDirectory calls with path variants',
      () async {
        final target = '${tempDir.path}\\Idempotent_Win_Track.lrc';
        final bak = '$target.winidem.bak';
        final tmp = '$target.winidem.tmp';
        const original = '[00:01.00]Original Windows Idempotent Track';
        await File(bak).writeAsString(original);
        await File(tmp).writeAsString('[00:01.00]Interrupted Write');

        final origBytes = await File(bak).readAsBytes();
        final tmpBytes = await File(tmp).readAsBytes();
        final journal = AtomicTransactionJournal(
          transactionId: 'winidem',
          targetPath: target,
          tempPath: tmp,
          backupPath: bak,
          originalSha256: sha256Hex(origBytes),
          originalSizeBytes: origBytes.length,
          newSha256: sha256Hex(tmpBytes),
          newSizeBytes: tmpBytes.length,
          phase: AtomicTransactionPhase.backedUp,
          createdAtUtc: DateTime.now().toUtc().toIso8601String(),
        );
        await File(
          MultiformatLyricFileIo.journalPathFor(target),
        ).writeAsString(journal.toJsonString(), flush: true);

        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());

        // First recovery using mixed-case + forward-slash Windows path variant.
        final variantPath =
            '${tempDir.path.replaceAll('\\', '/')}/idempotent_win_track.LRC';
        final first = await io.recoverFile(variantPath);
        expect(first.recoveryPerformed, isTrue);
        expect(first.autoRecovered, isTrue);
        expect(first.manualInterventionRequired, isFalse);
        expect(await File(target).readAsString(), original);
        expect(await File(bak).exists(), isFalse);
        expect(await File(tmp).exists(), isFalse);

        // Repeated recoverFile and recoverDirectory calls must be no-op idempotent.
        for (var i = 0; i < 3; i++) {
          final repeat = await io.recoverFile(target);
          expect(repeat.recoveryPerformed, isFalse);
          expect(repeat.manualInterventionRequired, isFalse);
          expect(repeat.targetVersion, AtomicTargetContentVersion.original);
          expect(await File(target).readAsString(), original);
        }
        final dirScan = await io.recoverDirectory(tempDir.path);
        expect(dirScan, isEmpty);
      },
      skip: !Platform.isWindows,
    );
  });
}
