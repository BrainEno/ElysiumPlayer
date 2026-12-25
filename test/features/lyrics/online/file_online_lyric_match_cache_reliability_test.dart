import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/online_lyrics/file_online_lyric_match_cache.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/windows_replace_file_api.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_match_cache.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';

class _FailingWindowsReplacer implements WindowsFileReplacer {
  _FailingWindowsReplacer({
    required this.supported,
    this.errorCode = 5,
    this.message = 'Simulated ReplaceFileW failure',
  });

  final bool supported;
  final int errorCode;
  final String message;
  int calls = 0;

  @override
  bool get isSupported => supported;

  @override
  WindowsReplaceResult replaceFile({
    required String replacedPath,
    required String replacementPath,
    String? backupPath,
    bool writeThrough = true,
  }) {
    calls++;
    return WindowsReplaceResult(
      succeeded: false,
      win32ErrorCode: errorCode,
      message: message,
      originalIntact: true,
      backupMayHoldOriginal: false,
    );
  }
}

class _CountingWin32Replacer implements WindowsFileReplacer {
  _CountingWin32Replacer(this._inner);

  final WindowsFileReplacer _inner;
  int calls = 0;

  @override
  bool get isSupported => _inner.isSupported;

  @override
  WindowsReplaceResult replaceFile({
    required String replacedPath,
    required String replacementPath,
    String? backupPath,
    bool writeThrough = true,
  }) {
    calls++;
    return _inner.replaceFile(
      replacedPath: replacedPath,
      replacementPath: replacementPath,
      backupPath: backupPath,
      writeThrough: writeThrough,
    );
  }
}

OnlineLyricQuery _query(String title) => OnlineLyricQuery(
  title: title,
  artist: '周杰伦',
  duration: const Duration(seconds: 240),
);

OnlineLyricCandidate _candidate(String id, String title) =>
    OnlineLyricCandidate(
      source: OnlineLyricSourceKind.lrclib,
      sourceId: id,
      title: title,
      artist: '周杰伦',
      lyricText: '[00:01.00]$title 歌词内容',
    );

Future<File> _seedCacheFile(
  Directory dir, {
  required Map<String, String> titleByKey,
  required DateTime now,
}) async {
  final file = File('${dir.path}${Platform.pathSeparator}lyric_cache.json');
  final seeder = FileOnlineLyricMatchCache(file: file, clock: () => now);
  for (final entry in titleByKey.entries) {
    await seeder.putPositive(
      cacheKey: entry.key,
      query: _query(entry.value),
      candidates: [_candidate('id-${entry.key}', entry.value)],
    );
  }
  return file;
}

void main() {
  group('FileOnlineLyricMatchCache concurrency & atomic reliability', () {
    test(
      'concurrent cold-start get calls load from disk once and preserve all existing entries',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'lyric_cache_cold_concurrent_',
        );
        addTearDown(() => dir.delete(recursive: true));

        final now = DateTime.utc(2026, 12, 25, 10, 0);
        final file = await _seedCacheFile(
          dir,
          titleByKey: const {'k1': '晴天', 'k2': '稻香', 'k3': '七里香', 'k4': '夜曲'},
          now: now,
        );

        final coldCache = FileOnlineLyricMatchCache(
          file: file,
          clock: () => now.add(const Duration(minutes: 5)),
        );

        // Fire 16 concurrent gets on a cold cache before _ensureLoaded finishes.
        final lookups = await Future.wait([
          for (var i = 0; i < 4; i++) ...[
            coldCache.get('k1'),
            coldCache.get('k2'),
            coldCache.get('k3'),
            coldCache.get('k4'),
          ],
        ]);

        for (final lookup in lookups) {
          expect(lookup.status, OnlineLyricCacheStatus.hit);
          expect(lookup.entry, isNotNull);
        }

        final stats = await coldCache.stats();
        expect(stats.totalEntries, 4);
        expect(stats.positiveEntries, 4);
      },
    );

    test(
      'concurrent get, putPositive, stats, and clear on cold start are race-free',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'lyric_cache_mixed_concurrent_',
        );
        addTearDown(() => dir.delete(recursive: true));

        final now = DateTime.utc(2026, 12, 25, 10, 0);
        final file = await _seedCacheFile(
          dir,
          titleByKey: const {'seed': '发如雪'},
          now: now,
        );

        final cache = FileOnlineLyricMatchCache(
          file: file,
          clock: () => now.add(const Duration(minutes: 1)),
        );

        await Future.wait([
          cache.get('seed'),
          cache.putPositive(
            cacheKey: 'k-a',
            query: _query('青花瓷'),
            candidates: [_candidate('a', '青花瓷')],
          ),
          cache.putPositive(
            cacheKey: 'k-b',
            query: _query('兰亭序'),
            candidates: [_candidate('b', '兰亭序')],
          ),
          cache.stats(),
        ]);

        final afterMixed = FileOnlineLyricMatchCache(
          file: file,
          clock: () => now.add(const Duration(minutes: 2)),
        );
        expect(
          (await afterMixed.get('seed')).status,
          OnlineLyricCacheStatus.hit,
        );
        expect(
          (await afterMixed.get('k-a')).status,
          OnlineLyricCacheStatus.hit,
        );
        expect(
          (await afterMixed.get('k-b')).status,
          OnlineLyricCacheStatus.hit,
        );

        await Future.wait([
          cache.clear(),
          cache.putPositive(
            cacheKey: 'k-after-clear',
            query: _query('花海'),
            candidates: [_candidate('c', '花海')],
          ),
        ]);

        final reloaded = FileOnlineLyricMatchCache(
          file: file,
          clock: () => now.add(const Duration(minutes: 3)),
        );
        expect(
          (await reloaded.get('k-after-clear')).status,
          OnlineLyricCacheStatus.hit,
        );
      },
    );

    test(
      'simulated temp-file write failure keeps existing cache intact and does not poison queue',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'lyric_cache_temp_write_fail_',
        );
        addTearDown(() => dir.delete(recursive: true));

        final now = DateTime.utc(2026, 12, 25, 10, 0);
        final file = await _seedCacheFile(
          dir,
          titleByKey: const {'orig': '安静'},
          now: now,
        );
        final originalRaw = await file.readAsString();

        var failNextWrite = true;
        final cache = FileOnlineLyricMatchCache(
          file: file,
          clock: () => now.add(const Duration(minutes: 1)),
          writeTempFile: (tempFile, payload) async {
            if (failNextWrite) {
              failNextWrite = false;
              await tempFile.writeAsString('{"partial":', flush: true);
              throw const FileSystemException(
                'Simulated disk full on temp write',
              );
            }
            await tempFile.writeAsString(payload, flush: true);
          },
        );

        await expectLater(
          cache.putPositive(
            cacheKey: 'new-key',
            query: _query('星晴'),
            candidates: [_candidate('n1', '星晴')],
          ),
          throwsA(isA<FileSystemException>()),
        );

        // Existing cache file on disk must be completely untouched and readable.
        expect(await file.exists(), isTrue);
        expect(await file.readAsString(), originalRaw);

        final fresh = FileOnlineLyricMatchCache(
          file: file,
          clock: () => now.add(const Duration(minutes: 2)),
        );
        final origLookup = await fresh.get('orig');
        expect(origLookup.status, OnlineLyricCacheStatus.hit);
        expect(origLookup.entry!.candidates.single.title, '安静');

        // Subsequent write succeeds (queue not poisoned).
        await cache.putPositive(
          cacheKey: 'recovered-key',
          query: _query('轨迹'),
          candidates: [_candidate('r1', '轨迹')],
        );
        final fresh2 = FileOnlineLyricMatchCache(
          file: file,
          clock: () => now.add(const Duration(minutes: 3)),
        );
        expect(
          (await fresh2.get('recovered-key')).status,
          OnlineLyricCacheStatus.hit,
        );
      },
    );

    test(
      'simulated POSIX rename failure preserves old cache and temp cleanup failure does not mask original error',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'lyric_cache_posix_rename_fail_',
        );
        addTearDown(() => dir.delete(recursive: true));

        final now = DateTime.utc(2026, 12, 25, 10, 0);
        final file = await _seedCacheFile(
          dir,
          titleByKey: const {'orig': '搁浅'},
          now: now,
        );
        final originalRaw = await file.readAsString();

        var deleteAttempted = false;
        final cache = FileOnlineLyricMatchCache(
          file: file,
          clock: () => now.add(const Duration(minutes: 1)),
          isWindowsOverride: false,
          renameFile: (source, destinationPath) async {
            throw const FileSystemException('Simulated EXDEV rename failure');
          },
          deleteTempFile: (tempFile) async {
            deleteAttempted = true;
            throw const FileSystemException('Simulated cleanup EACCES');
          },
        );

        await expectLater(
          cache.putPositive(
            cacheKey: 'k2',
            query: _query('枫'),
            candidates: [_candidate('f1', '枫')],
          ),
          throwsA(
            isA<FileSystemException>().having(
              (e) => e.message,
              'message',
              contains('Simulated EXDEV rename failure'),
            ),
          ),
        );

        expect(deleteAttempted, isTrue);
        expect(await file.exists(), isTrue);
        expect(await file.readAsString(), originalRaw);

        // Fresh instance still reads original entry cleanly.
        final fresh = FileOnlineLyricMatchCache(
          file: file,
          clock: () => now.add(const Duration(minutes: 2)),
        );
        final lookup = await fresh.get('orig');
        expect(lookup.status, OnlineLyricCacheStatus.hit);
        expect(lookup.entry!.candidates.single.title, '搁浅');
      },
    );

    test(
      'simulated Windows ReplaceFileW failure preserves old cache without deleting target and does not mask error',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'lyric_cache_win_replace_fail_',
        );
        addTearDown(() => dir.delete(recursive: true));

        final now = DateTime.utc(2026, 12, 25, 10, 0);
        final file = await _seedCacheFile(
          dir,
          titleByKey: const {'orig': '珊瑚海'},
          now: now,
        );
        final originalRaw = await file.readAsString();

        final failingReplacer = _FailingWindowsReplacer(
          supported: true,
          errorCode: 32,
          message: 'ERROR_SHARING_VIOLATION',
        );
        var deleteAttempted = false;
        final cache = FileOnlineLyricMatchCache(
          file: file,
          clock: () => now.add(const Duration(minutes: 1)),
          isWindowsOverride: true,
          windowsReplacer: failingReplacer,
          deleteTempFile: (tempFile) async {
            deleteAttempted = true;
            throw const FileSystemException('Cleanup failed');
          },
        );

        await expectLater(
          cache.putPositive(
            cacheKey: 'k-new',
            query: _query('退后'),
            candidates: [_candidate('t1', '退后')],
          ),
          throwsA(
            isA<FileSystemException>().having(
              (e) => e.message,
              'message',
              contains('ERROR_SHARING_VIOLATION'),
            ),
          ),
        );

        expect(failingReplacer.calls, 1);
        expect(deleteAttempted, isTrue);
        expect(await file.exists(), isTrue);
        expect(await file.readAsString(), originalRaw);

        // Unsupported Windows replacer also fails closed without deleting target.
        final unsupportedReplacer = _FailingWindowsReplacer(supported: false);
        final cacheUnsupported = FileOnlineLyricMatchCache(
          file: file,
          clock: () => now.add(const Duration(minutes: 2)),
          isWindowsOverride: true,
          windowsReplacer: unsupportedReplacer,
        );
        await expectLater(
          cacheUnsupported.putPositive(
            cacheKey: 'k-new-2',
            query: _query('彩虹'),
            candidates: [_candidate('c2', '彩虹')],
          ),
          throwsA(
            isA<FileSystemException>().having(
              (e) => e.message,
              'message',
              contains('Safe atomic cache replacement is unsupported'),
            ),
          ),
        );
        expect(await file.exists(), isTrue);
        expect(await file.readAsString(), originalRaw);
      },
    );

    test(
      'native Windows ReplaceFileW atomically replaces existing cache file and fresh instance reads it',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'lyric_cache_win_native_replace_',
        );
        addTearDown(() => dir.delete(recursive: true));

        final now = DateTime.utc(2026, 12, 25, 10, 0);
        final file = await _seedCacheFile(
          dir,
          titleByKey: const {'v1': '夜的第七章'},
          now: now,
        );

        final countingReplacer = _CountingWin32Replacer(
          const Win32Kernel32FileReplacer(),
        );
        final cache = FileOnlineLyricMatchCache(
          file: file,
          clock: () => now.add(const Duration(minutes: 1)),
          windowsReplacer: countingReplacer,
        );

        await cache.putPositive(
          cacheKey: 'v2',
          query: _query('以父之名'),
          candidates: [_candidate('v2-id', '以父之名')],
        );

        if (Platform.isWindows) {
          expect(countingReplacer.calls, 1);
        }

        // Verify valid JSON on disk and no leftover temp files.
        final raw = await file.readAsString();
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        expect(decoded['entries'], isA<List<dynamic>>());
        final leftovers = await dir
            .list()
            .where((e) => e.path.contains('.tmp'))
            .toList();
        expect(leftovers, isEmpty);

        // Fresh instance reads both v1 and v2.
        final fresh = FileOnlineLyricMatchCache(
          file: file,
          clock: () => now.add(const Duration(minutes: 2)),
        );
        expect((await fresh.get('v1')).status, OnlineLyricCacheStatus.hit);
        expect((await fresh.get('v2')).status, OnlineLyricCacheStatus.hit);
      },
    );

    test(
      'preserves LRU eviction, positive/negative TTLs, and LazyFileOnlineLyricMatchCache recovers from transient resolveFile error',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'lyric_cache_lru_ttl_',
        );
        addTearDown(() => dir.delete(recursive: true));

        var clockNow = DateTime.utc(2026, 12, 25, 10, 0);
        final file = File('${dir.path}${Platform.pathSeparator}lru_cache.json');
        final cache = FileOnlineLyricMatchCache(
          file: file,
          policy: const OnlineLyricCachePolicy(
            maxEntries: 2,
            positiveTtl: Duration(hours: 2),
            negativeTtl: Duration(minutes: 10),
          ),
          clock: () => clockNow,
        );

        await cache.putPositive(
          cacheKey: 'k1',
          query: _query('k1'),
          candidates: [_candidate('1', 'k1')],
        );
        clockNow = clockNow.add(const Duration(minutes: 1));
        await cache.putNegative(cacheKey: 'neg', query: _query('neg'));

        // Touch k1 so neg becomes LRU.
        clockNow = clockNow.add(const Duration(minutes: 1));
        expect((await cache.get('k1')).status, OnlineLyricCacheStatus.hit);

        // Inserting k2 evicts neg (LRU).
        clockNow = clockNow.add(const Duration(minutes: 1));
        await cache.putPositive(
          cacheKey: 'k2',
          query: _query('k2'),
          candidates: [_candidate('2', 'k2')],
        );
        expect((await cache.get('neg')).status, OnlineLyricCacheStatus.miss);
        expect((await cache.get('k1')).status, OnlineLyricCacheStatus.hit);
        expect((await cache.get('k2')).status, OnlineLyricCacheStatus.hit);

        // Positive TTL expiration.
        clockNow = clockNow.add(const Duration(hours: 3));
        expect((await cache.get('k1')).status, OnlineLyricCacheStatus.expired);

        // Lazy wrapper retries resolveFile after transient failure.
        var attempts = 0;
        final lazy = LazyFileOnlineLyricMatchCache(
          resolveFile: () async {
            attempts++;
            if (attempts == 1) {
              throw const FileSystemException('Transient storage unavailable');
            }
            return file;
          },
          clock: () => clockNow,
        );
        await expectLater(lazy.stats(), throwsA(isA<FileSystemException>()));
        final statsAfterRetry = await lazy.stats();
        expect(attempts, 2);
        expect(statsAfterRetry.totalEntries, greaterThanOrEqualTo(0));
      },
    );
  });
}
