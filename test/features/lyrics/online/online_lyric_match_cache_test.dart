import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_match_cache.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';

void main() {
  OnlineLyricCandidate candidate(String id) => OnlineLyricCandidate(
    source: OnlineLyricSourceKind.lrclib,
    sourceId: id,
    title: 'Song $id',
    artist: 'Artist $id',
    duration: const Duration(minutes: 3, seconds: 30),
    lyricText: '[00:10.00] Line $id',
  );

  group('InMemoryOnlineLyricMatchCache', () {
    test(
      'stores and retrieves positive hits with hit counter updates',
      () async {
        var now = DateTime.utc(2026, 12, 25, 10, 0, 0);
        final cache = InMemoryOnlineLyricMatchCache(clock: () => now);
        const query = OnlineLyricQuery(title: 'Song 1', artist: 'Artist 1');

        expect((await cache.get('k1')).status, OnlineLyricCacheStatus.miss);

        await cache.putPositive(
          cacheKey: 'k1',
          query: query,
          candidates: [candidate('1')],
        );

        now = now.add(const Duration(minutes: 5));
        final first = await cache.get('k1');
        expect(first.isHit, isTrue);
        expect(first.entry!.candidates.single.sourceId, '1');
        expect(first.entry!.hitCount, 1);

        final second = await cache.get('k1');
        expect(second.entry!.hitCount, 2);

        final stats = await cache.stats();
        expect(stats.positiveEntries, 1);
        expect(stats.negativeEntries, 0);
        expect(stats.totalHits, 2);
      },
    );

    test(
      'enforces separate TTLs for positive hits vs negative misses',
      () async {
        var now = DateTime.utc(2026, 12, 25, 10, 0, 0);
        final cache = InMemoryOnlineLyricMatchCache(
          policy: const OnlineLyricCachePolicy(
            positiveTtl: Duration(hours: 48),
            negativeTtl: Duration(hours: 2),
          ),
          clock: () => now,
        );
        const query = OnlineLyricQuery(title: 'Track', artist: 'Singer');

        await cache.putPositive(
          cacheKey: 'pos',
          query: query,
          candidates: [candidate('p')],
        );
        await cache.putNegative(cacheKey: 'neg', query: query);

        now = now.add(const Duration(hours: 1));
        expect((await cache.get('neg')).isNegativeHit, isTrue);
        expect((await cache.get('pos')).isHit, isTrue);

        now = now.add(const Duration(hours: 2));
        expect((await cache.get('neg')).status, OnlineLyricCacheStatus.expired);
        expect((await cache.get('pos')).isHit, isTrue);

        now = now.add(const Duration(hours: 46));
        expect((await cache.get('pos')).status, OnlineLyricCacheStatus.expired);
      },
    );

    test(
      'evicts least-recently-used entries when exceeding maxEntries',
      () async {
        var now = DateTime.utc(2026, 12, 25, 10, 0, 0);
        final cache = InMemoryOnlineLyricMatchCache(
          policy: const OnlineLyricCachePolicy(maxEntries: 2),
          clock: () => now,
        );
        const q = OnlineLyricQuery(title: 'T', artist: 'A');

        await cache.putPositive(
          cacheKey: 'k1',
          query: q,
          candidates: [candidate('1')],
        );
        now = now.add(const Duration(seconds: 10));
        await cache.putPositive(
          cacheKey: 'k2',
          query: q,
          candidates: [candidate('2')],
        );

        // Touch k1 so k2 becomes LRU.
        now = now.add(const Duration(seconds: 10));
        expect((await cache.get('k1')).isHit, isTrue);

        now = now.add(const Duration(seconds: 10));
        await cache.putPositive(
          cacheKey: 'k3',
          query: q,
          candidates: [candidate('3')],
        );

        expect((await cache.get('k1')).isHit, isTrue);
        expect((await cache.get('k2')).status, OnlineLyricCacheStatus.miss);
        expect((await cache.get('k3')).isHit, isTrue);
      },
    );

    test(
      'pruneExpired removes stale entries and JSON round-trip preserves fields',
      () async {
        var now = DateTime.utc(2026, 12, 25, 10, 0, 0);
        final cache = InMemoryOnlineLyricMatchCache(
          policy: const OnlineLyricCachePolicy(
            positiveTtl: Duration(hours: 1),
            negativeTtl: Duration(minutes: 15),
          ),
          clock: () => now,
        );
        const q = OnlineLyricQuery(
          title: 'Roadhouse Blues',
          artist: 'The Doors',
          duration: Duration(minutes: 4, seconds: 4),
        );
        await cache.putPositive(
          cacheKey: 'ok',
          query: q,
          candidates: [candidate('42')],
        );
        await cache.putNegative(cacheKey: 'miss', query: q);

        final hit = await cache.get('ok');
        final json = hit.entry!.toJson();
        final reparsed = OnlineLyricCacheEntry.tryFromJson(json);
        expect(reparsed, isNotNull);
        expect(reparsed!.cacheKey, 'ok');
        expect(reparsed.queryDuration, const Duration(minutes: 4, seconds: 4));
        expect(reparsed.candidates.single.sourceId, '42');
        expect(reparsed.hitCount, 1);

        now = now.add(const Duration(minutes: 20));
        final pruned = await cache.pruneExpired();
        expect(pruned, 1);
        expect((await cache.stats()).totalEntries, 1);

        await cache.invalidate('ok');
        expect((await cache.stats()).totalEntries, 0);
      },
    );
  });
}
