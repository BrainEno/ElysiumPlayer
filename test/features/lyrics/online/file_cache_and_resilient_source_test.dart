import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/online_lyrics/file_online_lyric_match_cache.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/online_lyrics/resilient_online_lyric_source.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_match_cache.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_rate_limiter.dart';

class _StubSource implements OnlineLyricSource {
  @override
  final OnlineLyricSourceKind kind;
  final Future<List<OnlineLyricCandidate>> Function(OnlineLyricQuery) fn;
  int calls = 0;

  _StubSource(this.kind, this.fn);

  @override
  Future<List<OnlineLyricCandidate>> search(OnlineLyricQuery query) {
    calls++;
    return fn(query);
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('elysium_lyric_cache_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('FileOnlineLyricMatchCache', () {
    test(
      'persists positive and negative entries across restarts atomically',
      () async {
        var now = DateTime.utc(2026, 12, 25, 14, 0, 0);
        final file = File('${tempDir.path}${Platform.pathSeparator}cache.json');
        final cache = FileOnlineLyricMatchCache(file: file, clock: () => now);

        const query = OnlineLyricQuery(
          title: 'Roadhouse Blues',
          artist: 'The Doors',
          duration: Duration(minutes: 4, seconds: 4),
        );
        await cache.putPositive(
          cacheKey: 'k-pos',
          query: query,
          candidates: const [
            OnlineLyricCandidate(
              source: OnlineLyricSourceKind.lrclib,
              sourceId: 'c1',
              title: 'Roadhouse Blues',
              artist: 'The Doors',
              duration: Duration(minutes: 4, seconds: 4),
              lyricText: '[00:10.00] Keep your eyes on the road',
            ),
          ],
        );
        await cache.putNegative(cacheKey: 'k-neg', query: query);

        expect(await file.exists(), isTrue);

        // Simulate cold restart with a fresh cache instance.
        final reloaded = FileOnlineLyricMatchCache(
          file: file,
          clock: () => now,
        );
        final pos = await reloaded.get('k-pos');
        expect(pos.isHit, isTrue);
        expect(pos.entry!.candidates.single.sourceId, 'c1');

        final neg = await reloaded.get('k-neg');
        expect(neg.isNegativeHit, isTrue);
      },
    );

    test('self-heals corrupted JSON without throwing', () async {
      final file = File('${tempDir.path}${Platform.pathSeparator}corrupt.json');
      await file.writeAsString('{not valid json!!!');

      final cache = FileOnlineLyricMatchCache(file: file);
      expect((await cache.get('anything')).status, OnlineLyricCacheStatus.miss);

      await cache.putNegative(
        cacheKey: 'clean',
        query: const OnlineLyricQuery(title: 'Test'),
      );
      final lookup = await cache.get('clean');
      expect(lookup.isNegativeHit, isTrue);
    });
  });

  group('CachedOnlineLyricSearchService + ResilientOnlineLyricSource', () {
    test(
      'serves hits from cache and does not cache offline all-source failures',
      () async {
        var failAll = true;
        final source = _StubSource(OnlineLyricSourceKind.lrclib, (q) async {
          if (failAll) throw Exception('network offline');
          if (q.title == 'Found Song') {
            return const [
              OnlineLyricCandidate(
                source: OnlineLyricSourceKind.lrclib,
                sourceId: 'f1',
                title: 'Found Song',
                artist: 'Band',
                lyricText: '[00:05.00] Hello world',
              ),
            ];
          }
          return const [];
        });

        final cache = InMemoryOnlineLyricMatchCache();
        final limiter = OnlineLyricRateLimiter(
          defaultConfig: const OnlineLyricRateLimitConfig(
            failureThreshold: 5,
            maxRequestsPerWindow: 20,
          ),
          delay: (_) async {},
        );
        final service = CachedOnlineLyricSearchService.resilient(
          sources: [source],
          cache: cache,
          limiter: limiter,
        );

        const query = OnlineLyricQuery(title: 'Found Song', artist: 'Band');

        // Offline failure must NOT be stored as negative cache.
        final offlineRes = await service.search(query);
        expect(offlineRes.allSourcesFailed, isTrue);
        expect(service.metrics.cacheWrites, 0);

        // Network recovers -> hits source once, caches positive result.
        failAll = false;
        final liveRes = await service.search(query);
        expect(liveRes.candidates, hasLength(1));
        expect(source.calls, 2);
        expect(service.metrics.cacheWrites, 1);

        // Subsequent query served purely from cache.
        final cachedRes = await service.search(query);
        expect(cachedRes.candidates.single.sourceId, 'f1');
        expect(source.calls, 2);
        expect(service.metrics.positiveHits, 1);

        // Clean empty result IS cached as negative miss.
        const missingQuery = OnlineLyricQuery(
          title: 'Ghost Track',
          artist: 'X',
        );
        final miss1 = await service.search(missingQuery);
        expect(miss1.candidates, isEmpty);
        expect(source.calls, 3);

        final miss2 = await service.search(missingQuery);
        expect(miss2.candidates, isEmpty);
        expect(source.calls, 3);
        expect(service.metrics.negativeHits, 1);
      },
    );
  });
}
