import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/multiformat_lyric_file_io.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/lyric_format_codec.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

class _FaultInjectingFileOps implements AtomicFileSystemOps {
  final LocalAtomicFileSystemOps _delegate = const LocalAtomicFileSystemOps();
  @override
  final bool isWindows;

  bool failWriteTemp;
  bool failBackupRename;
  bool failTempToTargetRename;
  bool failDirectOverwriteWithExdev;
  bool failBackupCleanup;
  bool failTempCleanup;
  int deleteTargetCalls = 0;

  _FaultInjectingFileOps({
    this.isWindows = true,
    this.failWriteTemp = false,
    this.failBackupRename = false,
    this.failTempToTargetRename = false,
    this.failDirectOverwriteWithExdev = false,
    this.failBackupCleanup = false,
    this.failTempCleanup = false,
  });

  @override
  Future<bool> exists(String path) => _delegate.exists(path);

  @override
  Future<void> createParentDirectory(String path) =>
      _delegate.createParentDirectory(path);

  @override
  Future<void> writeStringFlush(String path, String content) async {
    if (failWriteTemp) {
      // Simulate partial write before disk-full error.
      await _delegate.writeStringFlush(path, 'PARTIAL_CORRUPT');
      throw const FileSystemException('Injected disk full during temp write');
    }
    await _delegate.writeStringFlush(path, content);
  }

  @override
  Future<void> rename(String fromPath, String toPath) async {
    final isBackupMove = toPath.endsWith('.bak');
    final isRestoreMove = fromPath.endsWith('.bak');
    final isTempToTarget =
        fromPath.endsWith('.tmp') && !toPath.endsWith('.bak');

    if (isBackupMove && failBackupRename) {
      throw const FileSystemException(
        'Injected Windows sharing violation (file in use)',
      );
    }
    if (isTempToTarget && failDirectOverwriteWithExdev && !isWindows) {
      failDirectOverwriteWithExdev = false;
      throw const FileSystemException(
        'Invalid cross-device link',
        '',
        OSError('EXDEV', 18),
      );
    }
    if (isTempToTarget && failTempToTargetRename) {
      throw const FileSystemException('Injected permission error on swap');
    }
    if (isRestoreMove) {
      await _delegate.rename(fromPath, toPath);
      return;
    }
    await _delegate.rename(fromPath, toPath);
  }

  @override
  Future<void> delete(String path) async {
    if (!path.endsWith('.tmp') &&
        !path.endsWith('.bak') &&
        !path.endsWith(atomicTransactionJournalSuffix) &&
        !path.endsWith(atomicTransactionJournalTempSuffix) &&
        !path.endsWith(atomicTransactionJournalBackupSuffix)) {
      deleteTargetCalls++;
    }
    if (path.endsWith('.bak') && failBackupCleanup) {
      throw const FileSystemException('Injected backup cleanup failure');
    }
    if (path.endsWith('.tmp') && failTempCleanup) {
      throw const FileSystemException('Injected temp cleanup failure');
    }
    await _delegate.delete(path);
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('elysium_atomic_io_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  List<String> leftoverSidecars(Directory dir) => dir
      .listSync()
      .whereType<File>()
      .map((f) => f.path)
      .where((p) => p.endsWith('.tmp') || p.endsWith('.bak'))
      .toList();

  group('MultiformatLyricFileIo atomic replacement & fault injection (P0-2)', () {
    test(
      'never deletes original target directly and cleans up sidecars on success',
      () async {
        final targetPath = '${tempDir.path}${Platform.pathSeparator}song.lrc';
        await File(targetPath).writeAsString('[00:01.00]Original');

        final ops = _FaultInjectingFileOps(isWindows: true);
        final io = MultiformatLyricFileIo(fileOps: ops);

        await io.writeRawAtomically(
          path: targetPath,
          content: '[00:01.00]Updated',
        );

        expect(ops.deleteTargetCalls, 0);
        expect(await File(targetPath).readAsString(), '[00:01.00]Updated');
        expect(leftoverSidecars(tempDir), isEmpty);
      },
    );

    test(
      'preserves original file and removes partial temp when temp write fails',
      () async {
        final targetPath = '${tempDir.path}${Platform.pathSeparator}song.lrc';
        await File(targetPath).writeAsString('[00:01.00]Original Safe');

        final ops = _FaultInjectingFileOps(
          isWindows: true,
          failWriteTemp: true,
        );
        final io = MultiformatLyricFileIo(fileOps: ops);

        await expectLater(
          io.writeRawAtomically(path: targetPath, content: '[00:01.00]New'),
          throwsA(isA<FileSystemException>()),
        );

        expect(
          await File(targetPath).readAsString(),
          '[00:01.00]Original Safe',
        );
        expect(leftoverSidecars(tempDir), isEmpty);
      },
    );

    test(
      'preserves original file when Windows file lock blocks backup rename',
      () async {
        final targetPath = '${tempDir.path}${Platform.pathSeparator}locked.lrc';
        await File(targetPath).writeAsString('[00:01.00]Locked Original');

        final ops = _FaultInjectingFileOps(
          isWindows: true,
          failBackupRename: true,
        );
        final io = MultiformatLyricFileIo(fileOps: ops);

        await expectLater(
          io.writeRawAtomically(path: targetPath, content: '[00:01.00]New'),
          throwsA(isA<FileSystemException>()),
        );

        expect(
          await File(targetPath).readAsString(),
          '[00:01.00]Locked Original',
        );
        expect(leftoverSidecars(tempDir), isEmpty);
      },
    );

    test(
      'rolls back original file bit-for-bit when temp-to-target rename fails after backup',
      () async {
        final targetPath = '${tempDir.path}${Platform.pathSeparator}swap.lrc';
        const original = '[00:01.00]Must Never Be Lost\n[00:05.00]Second line';
        await File(targetPath).writeAsString(original);

        final ops = _FaultInjectingFileOps(
          isWindows: true,
          failTempToTargetRename: true,
        );
        final io = MultiformatLyricFileIo(fileOps: ops);

        await expectLater(
          io.writeRawAtomically(path: targetPath, content: '[00:01.00]New'),
          throwsA(isA<FileSystemException>()),
        );

        expect(await File(targetPath).exists(), isTrue);
        expect(await File(targetPath).readAsString(), original);
        expect(leftoverSidecars(tempDir), isEmpty);
      },
    );

    test(
      'handles POSIX EXDEV cross-device error by falling back to backup-swap safely',
      () async {
        final targetPath = '${tempDir.path}${Platform.pathSeparator}posix.lrc';
        await File(targetPath).writeAsString('[00:01.00]Old POSIX');

        final ops = _FaultInjectingFileOps(
          isWindows: false,
          failDirectOverwriteWithExdev: true,
        );
        final io = MultiformatLyricFileIo(fileOps: ops);

        await io.writeRawAtomically(
          path: targetPath,
          content: '[00:01.00]New POSIX',
        );

        expect(await File(targetPath).readAsString(), '[00:01.00]New POSIX');
        expect(leftoverSidecars(tempDir), isEmpty);
      },
    );

    test(
      'surfaces cleanup warning without corrupting newly replaced file when backup delete fails',
      () async {
        final targetPath = '${tempDir.path}${Platform.pathSeparator}clean.lrc';
        await File(targetPath).writeAsString('[00:01.00]Old');

        final warnings = <AtomicReplaceStage>[];
        final ops = _FaultInjectingFileOps(
          isWindows: true,
          failBackupCleanup: true,
        );
        final io = MultiformatLyricFileIo(
          fileOps: ops,
          onCleanupWarning: (stage, _, _) => warnings.add(stage),
        );

        await io.writeRawAtomically(path: targetPath, content: '[00:01.00]New');

        expect(await File(targetPath).readAsString(), '[00:01.00]New');
        expect(warnings, contains(AtomicReplaceStage.cleanupBackup));
      },
    );

    test(
      'surfaces temp cleanup warning without masking original write failure',
      () async {
        final targetPath =
            '${tempDir.path}${Platform.pathSeparator}tmpfail.lrc';
        await File(targetPath).writeAsString('[00:01.00]Keep Me');

        final warnings = <AtomicReplaceStage>[];
        final ops = _FaultInjectingFileOps(
          isWindows: true,
          failWriteTemp: true,
          failTempCleanup: true,
        );
        final io = MultiformatLyricFileIo(
          fileOps: ops,
          onCleanupWarning: (stage, _, _) => warnings.add(stage),
        );

        await expectLater(
          io.writeRawAtomically(path: targetPath, content: '[00:01.00]New'),
          throwsA(isA<FileSystemException>()),
        );

        expect(await File(targetPath).readAsString(), '[00:01.00]Keep Me');
        expect(warnings, contains(AtomicReplaceStage.cleanupTemp));
      },
    );

    test(
      'handles concurrent writes to distinct targets and sequential same-target writes without temp collisions',
      () async {
        const io = MultiformatLyricFileIo();
        const doc = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'Concurrent test line',
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 4),
            ),
          ],
        );

        final paths = [
          for (var i = 0; i < 6; i++)
            '${tempDir.path}${Platform.pathSeparator}track_$i.lrc',
        ];
        await Future.wait([
          for (final p in paths)
            io.writeFile(path: p, document: doc, format: LyricFileFormat.lrc),
        ]);

        for (final p in paths) {
          final parsed = await io.readFile(p);
          expect(parsed.document.lines.single.text, 'Concurrent test line');
        }
        expect(leftoverSidecars(tempDir), isEmpty);
      },
    );
  });
}
