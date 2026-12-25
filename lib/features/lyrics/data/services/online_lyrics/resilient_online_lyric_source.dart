import '../../../domain/online/local_track_fingerprint.dart';
import '../../../domain/online/online_lyric_candidate.dart';
import '../../../domain/online/online_lyric_match_cache.dart';
import '../../../domain/online/online_lyric_query.dart';
import '../../../domain/online/online_lyric_rate_limiter.dart';

/// Wraps an [OnlineLyricSource] with [OnlineLyricRateLimiter] protection
/// (concurrency gate, sliding-window rate limit, and circuit breaker).
class ResilientOnlineLyricSource implements OnlineLyricSource {
  final OnlineLyricSource inner;
  final OnlineLyricRateLimiter limiter;

  const ResilientOnlineLyricSource({
    required this.inner,
    required this.limiter,
  });

  @override
  OnlineLyricSourceKind get kind => inner.kind;

  @override
  Future<List<OnlineLyricCandidate>> search(OnlineLyricQuery query) {
    return limiter.run(kind, () => inner.search(query));
  }
}

/// Telemetry counters for [CachedOnlineLyricSearchService].
class OnlineLyricSearchCacheMetrics {
  int positiveHits = 0;
  int negativeHits = 0;
  int networkQueries = 0;
  int cacheWrites = 0;

  void reset() {
    positiveHits = 0;
    negativeHits = 0;
    networkQueries = 0;
    cacheWrites = 0;
  }
}

/// [OnlineLyricSearchService] decorator that checks [OnlineLyricMatchCache]
/// before fanning out to network sources and persists both positive hits and
/// clean negative misses.
///
/// Offline failures (`allSourcesFailed == true`) are NEVER written as negative
/// misses so the user can retry immediately once connectivity returns.
class CachedOnlineLyricSearchService extends OnlineLyricSearchService {
  final OnlineLyricMatchCache cache;
  final bool respectNegativeCache;
  final OnlineLyricSearchCacheMetrics metrics;

  CachedOnlineLyricSearchService({
    required super.sources,
    required this.cache,
    super.timeout,
    this.respectNegativeCache = true,
    OnlineLyricSearchCacheMetrics? metrics,
  }) : metrics = metrics ?? OnlineLyricSearchCacheMetrics();

  /// Convenience factory that wraps every source in [sources] with
  /// [ResilientOnlineLyricSource] sharing a single [limiter].
  factory CachedOnlineLyricSearchService.resilient({
    required List<OnlineLyricSource> sources,
    required OnlineLyricMatchCache cache,
    OnlineLyricRateLimiter? limiter,
    Duration timeout = const Duration(seconds: 12),
    bool respectNegativeCache = true,
    OnlineLyricSearchCacheMetrics? metrics,
  }) {
    final sharedLimiter = limiter ?? OnlineLyricRateLimiter();
    return CachedOnlineLyricSearchService(
      sources: [
        for (final source in sources)
          ResilientOnlineLyricSource(inner: source, limiter: sharedLimiter),
      ],
      cache: cache,
      timeout: timeout,
      respectNegativeCache: respectNegativeCache,
      metrics: metrics,
    );
  }

  @override
  Future<OnlineLyricSearchResult> search(
    OnlineLyricQuery query, {
    bool bypassCache = false,
  }) async {
    if (!query.isSearchable || sources.isEmpty) {
      return OnlineLyricSearchResult.empty;
    }

    final fingerprint = LocalTrackFingerprint.fromQuery(query);
    if (!bypassCache && fingerprint.isValid) {
      final lookup = await cache.get(fingerprint.cacheKey);
      if (lookup.isHit) {
        metrics.positiveHits++;
        return OnlineLyricSearchResult(candidates: lookup.entry!.candidates);
      }
      if (lookup.isNegativeHit && respectNegativeCache) {
        metrics.negativeHits++;
        return OnlineLyricSearchResult.empty;
      }
    }

    metrics.networkQueries++;
    final result = await super.search(query);
    if (fingerprint.isValid) {
      if (result.candidates.isNotEmpty) {
        await cache.putPositive(
          cacheKey: fingerprint.cacheKey,
          query: query,
          candidates: result.candidates,
        );
        metrics.cacheWrites++;
      } else if (!result.allSourcesFailed) {
        await cache.putNegative(cacheKey: fingerprint.cacheKey, query: query);
        metrics.cacheWrites++;
      }
    }
    return result;
  }
}
