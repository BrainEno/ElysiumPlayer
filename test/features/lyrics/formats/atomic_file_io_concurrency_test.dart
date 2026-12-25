import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/multiformat_lyric_file_io.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/lyric_format_codec.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

/// Slow injectable file ops that records concurrency overlap and allows
/// per-write failure injection.
class _ConcurrencyTrackingFileOps implements TransactionalFileSystemOps {
  final LocalAtomicFileSystemOps _delegate = const LocalAtomicFileSystemOps();
  final Duration writeDelay;
  final Set<String> failOnContentContaining;
  final Map<String, int> _inFlightByKey = <String, int>{};
  int maxConcurrentSameTarget = 0;
  final List<String> completedOrder = <String>[];

  _ConcurrencyTrackingFileOps({
    this.writeDelay = const Duration(milliseconds: 5),
    this.failOnContentContaining = const <String>{},
  });

  @override
  bool get isWindows => Platform.isWindows;

  @override
  Future<bool> exists(String path) => _delegate.exists(path);

  @override
  Future<void> createParentDirectory(String path) =>
      _delegate.createParentDirectory(path);

  @override
  Future<List<int>> readBytes(String path) => _delegate.readBytes(path);

  @override
  Future<String> readString(String path) => _delegate.readString(path);

  @override
  Future<List<String>> listSiblingPaths(String directoryPath) =>
      _delegate.listSiblingPaths(directoryPath);

  @override
  Future<void> writeStringFlush(String path, String content) async {
    if (path.endsWith('.tmp')) {
      final logicalTarget = path.split('.').first.toLowerCase();
      final count = (_inFlightByKey[logicalTarget] ?? 0) + 1;
      _inFlightByKey[logicalTarget] = count;
      if (count > maxConcurrentSameTarget) {
        maxConcurrentSameTarget = count;
      }
      try {
        if (writeDelay > Duration.zero) {
          await Future<void>.delayed(writeDelay);
        }
        for (final needle in failOnContentContaining) {
          if (content.contains(needle)) {
            throw FileSystemException('Injected concurrent failure: $needle');
          }
        }
        await _delegate.writeStringFlush(path, content);
      } finally {
        _inFlightByKey[logicalTarget] =
            (_inFlightByKey[logicalTarget] ?? 1) - 1;
      }
      return;
    }
    await _delegate.writeStringFlush(path, content);
  }

  @override
  Future<void> rename(String fromPath, String toPath) async {
    await _delegate.rename(fromPath, toPath);
    if (fromPath.endsWith('.tmp') && !toPath.endsWith('.bak')) {
      final text = await _delegate.readString(toPath);
      completedOrder.add(text);
    }
  }

  @override
  Future<void> delete(String path) => _delegate.delete(path);
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'elysium_concurrent_io_test_',
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('PathKeyedAsyncLock & MultiformatLyricFileIo concurrency (P0-1)', () {
    test(
      'serializes 25 concurrent writes to the same target in FIFO order across writeFile and writeRawAtomically',
      () async {
        final targetPath =
            '${tempDir.path}${Platform.pathSeparator}shared_song.lrc';
        await File(targetPath).writeAsString('[00:00.00]Initial');

        final lock = PathKeyedAsyncLock();
        final ops = _ConcurrencyTrackingFileOps(
          writeDelay: const Duration(milliseconds: 3),
        );
        final io = MultiformatLyricFileIo(
          fileOps: ops,
          pathLock: lock,
          windowsReplacer: const UnsupportedWindowsFileReplacer(),
        );

        const totalTasks = 25;
        final futures = <Future<void>>[];
        for (var i = 0; i < totalTasks; i++) {
          if (i.isEven) {
            futures.add(
              io.writeRawAtomically(
                path: targetPath,
                content: '[00:01.00]Payload-$i',
              ),
            );
          } else {
            futures.add(
              io.writeFile(
                path: targetPath,
                format: LyricFileFormat.lrc,
                document: LyricDocument(
                  language: 'en',
                  lines: [
                    LyricLine(
                      text: 'Payload-$i',
                      startTime: const Duration(seconds: 1),
                      endTime: const Duration(seconds: 2),
                    ),
                  ],
                ),
              ),
            );
          }
        }

        await Future.wait(futures);

        // Zero overlapping writes on the same target.
        expect(ops.maxConcurrentSameTarget, 1);
        // Deterministic FIFO execution order across all 25 tasks.
        expect(ops.completedOrder.length, totalTasks);
        for (var i = 0; i < totalTasks; i++) {
          expect(ops.completedOrder[i], contains('Payload-$i'));
        }
        // Final file is complete, intact, and matches the final submitted task.
        final finalContent = await File(targetPath).readAsString();
        expect(finalContent, '[00:01.00]Payload-${totalTasks - 1}');
        // Keyed lock map automatically evicts idle entries.
        expect(lock.activeKeyCount, 0);
      },
    );

    test(
      'preserves original file and releases lock when concurrent tasks fail',
      () async {
        final targetPath =
            '${tempDir.path}${Platform.pathSeparator}fail_concurrent.lrc';
        await File(targetPath).writeAsString('[00:00.00]Safe Original');

        final lock = PathKeyedAsyncLock();
        final ops = _ConcurrencyTrackingFileOps(
          writeDelay: const Duration(milliseconds: 2),
          failOnContentContaining: const <String>{'FAIL_ME'},
        );
        final io = MultiformatLyricFileIo(
          fileOps: ops,
          pathLock: lock,
          windowsReplacer: const UnsupportedWindowsFileReplacer(),
        );

        var failures = 0;
        final futures = <Future<void>>[];
        for (var i = 0; i < 20; i++) {
          final shouldFail = i % 3 == 0;
          final payload = shouldFail
              ? '[00:01.00]FAIL_ME-$i'
              : '[00:01.00]OK-$i';
          futures.add(
            io
                .writeRawAtomically(path: targetPath, content: payload)
                .catchError((Object err) {
                  expect(err, isA<AtomicFileTransactionException>());
                  failures++;
                }),
          );
        }

        await Future.wait(futures);

        expect(failures, greaterThan(0));
        expect(ops.maxConcurrentSameTarget, 1);
        // Last non-failing task was i=19 (19 % 3 != 0).
        expect(await File(targetPath).readAsString(), '[00:01.00]OK-19');
        expect(lock.activeKeyCount, 0);
      },
    );

    test(
      'allows parallel writes to distinct target files (not a global lock)',
      () async {
        final pathA = '${tempDir.path}${Platform.pathSeparator}parallel_a.lrc';
        final pathB = '${tempDir.path}${Platform.pathSeparator}parallel_b.lrc';
        final lock = PathKeyedAsyncLock();

        final aEntered = Completer<void>();
        final bEntered = Completer<void>();

        // If the lock were global, task A waiting for bEntered would deadlock.
        final futureA = lock.synchronized(pathA, () async {
          aEntered.complete();
          await bEntered.future.timeout(const Duration(seconds: 2));
          await File(pathA).writeAsString('[00:01.00]A');
        });
        final futureB = lock.synchronized(pathB, () async {
          await aEntered.future.timeout(const Duration(seconds: 2));
          bEntered.complete();
          await File(pathB).writeAsString('[00:01.00]B');
        });

        await Future.wait([futureA, futureB]);

        expect(await File(pathA).readAsString(), '[00:01.00]A');
        expect(await File(pathB).readAsString(), '[00:01.00]B');
        expect(lock.activeKeyCount, 0);
      },
    );

    test(
      'releases lock cleanly after injected exceptions and timeout-like failure',
      () async {
        final targetPath =
            '${tempDir.path}${Platform.pathSeparator}release_after_err.lrc';
        final lock = PathKeyedAsyncLock();

        await expectLater(
          lock.synchronized(targetPath, () async {
            throw StateError('Injected synchronous/async error');
          }),
          throwsA(isA<StateError>()),
        );
        expect(lock.activeKeyCount, 0);

        await expectLater(
          lock.synchronized(targetPath, () async {
            throw TimeoutException('Simulated cancellation/timeout');
          }),
          throwsA(isA<TimeoutException>()),
        );
        expect(lock.activeKeyCount, 0);

        final nextResult = await lock.synchronized(
          targetPath,
          () async => 'acquired',
        );
        expect(nextResult, 'acquired');
        expect(lock.activeKeyCount, 0);
      },
    );

    test(
      'normalizes Windows path separators, case, dot segments, and extended prefix to the same key',
      () {
        final winLock = PathKeyedAsyncLock(
          isWindowsOverride: () => true,
          currentDirectoryProvider: () => r'C:\Users\Doro\Lyrics',
          resolveExistingParentSymlinks: false,
        );

        final k1 = winLock.normalizeKey(r'C:\Users\Doro\Lyrics\Song.LRC');
        final k2 = winLock.normalizeKey('c:/users/doro/lyrics/song.lrc');
        final k3 = winLock.normalizeKey(
          r'C:\Users\Doro\Lyrics\sub\..\SONG.lrc',
        );
        final k4 = winLock.normalizeKey(r'\\?\C:\Users\Doro\Lyrics\song.lrc');
        final k5 = winLock.normalizeKey(r'.\song.lrc');
        final k6 = winLock.normalizeKey(r'C:\\Users\\Doro\\Lyrics\\song.lrc');

        expect(k2, k1);
        expect(k3, k1);
        expect(k4, k1);
        expect(k5, k1);
        expect(k6, k1);

        // Distinct file must normalize to a different key.
        final other = winLock.normalizeKey(r'C:\Users\Doro\Lyrics\other.lrc');
        expect(other, isNot(k1));
      },
    );
  });
}
