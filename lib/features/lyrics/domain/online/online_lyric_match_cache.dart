import 'online_lyric_candidate.dart';
import 'online_lyric_query.dart';

/// Cache retention and sizing policy for online lyric lookups.
class OnlineLyricCachePolicy {
  /// How long a positive hit (one or more candidates) remains fresh.
  final Duration positiveTtl;

  /// How long a negative miss (zero candidates when at least one source
  /// answered cleanly) suppresses redundant network queries.
  final Duration negativeTtl;

  /// Maximum entries retained before least-recently-used eviction triggers.
  final int maxEntries;

  /// Schema version stored in persistent cache payloads.
  static const int currentSchemaVersion = 1;

  const OnlineLyricCachePolicy({
    this.positiveTtl = const Duration(days: 30),
    this.negativeTtl = const Duration(hours: 12),
    this.maxEntries = 2000,
  });
}

/// Outcome of reading a cache key.
enum OnlineLyricCacheStatus {
  /// Fresh entry containing one or more lyric candidates.
  hit,

  /// Fresh negative-miss entry indicating sources recently had no match.
  negativeHit,

  /// No entry existed for the key.
  miss,

  /// Entry existed but exceeded its TTL and was ignored/purged.
  expired,
}

/// Result returned by [OnlineLyricMatchCache.get].
class OnlineLyricCacheLookup {
  final OnlineLyricCacheStatus status;
  final OnlineLyricCacheEntry? entry;

  const OnlineLyricCacheLookup({required this.status, this.entry});

  static const OnlineLyricCacheLookup miss = OnlineLyricCacheLookup(
    status: OnlineLyricCacheStatus.miss,
  );

  static const OnlineLyricCacheLookup expired = OnlineLyricCacheLookup(
    status: OnlineLyricCacheStatus.expired,
  );

  bool get isHit => status == OnlineLyricCacheStatus.hit && entry != null;
  bool get isNegativeHit =>
      status == OnlineLyricCacheStatus.negativeHit && entry != null;
  bool get isFresh => isHit || isNegativeHit;
}

/// One cached online-lyric lookup entry (positive or negative).
class OnlineLyricCacheEntry {
  final String cacheKey;
  final String queryTitle;
  final String queryArtist;
  final Duration? queryDuration;
  final List<OnlineLyricCandidate> candidates;
  final DateTime cachedAtUtc;
  final DateTime expiresAtUtc;
  final DateTime lastAccessedAtUtc;
  final int hitCount;
  final bool isNegativeMiss;

  const OnlineLyricCacheEntry({
    required this.cacheKey,
    required this.queryTitle,
    required this.queryArtist,
    required this.queryDuration,
    required this.candidates,
    required this.cachedAtUtc,
    required this.expiresAtUtc,
    required this.lastAccessedAtUtc,
    this.hitCount = 0,
    this.isNegativeMiss = false,
  });

  bool isExpiredAt(DateTime nowUtc) => !nowUtc.isBefore(expiresAtUtc);

  OnlineLyricCacheEntry touch(DateTime nowUtc) => OnlineLyricCacheEntry(
    cacheKey: cacheKey,
    queryTitle: queryTitle,
    queryArtist: queryArtist,
    queryDuration: queryDuration,
    candidates: candidates,
    cachedAtUtc: cachedAtUtc,
    expiresAtUtc: expiresAtUtc,
    lastAccessedAtUtc: nowUtc.toUtc(),
    hitCount: hitCount + 1,
    isNegativeMiss: isNegativeMiss,
  );

  Map<String, Object?> toJson() => {
    'cacheKey': cacheKey,
    'queryTitle': queryTitle,
    'queryArtist': queryArtist,
    if (queryDuration != null) 'queryDurationMs': queryDuration!.inMilliseconds,
    'cachedAtUtc': cachedAtUtc.toUtc().toIso8601String(),
    'expiresAtUtc': expiresAtUtc.toUtc().toIso8601String(),
    'lastAccessedAtUtc': lastAccessedAtUtc.toUtc().toIso8601String(),
    'hitCount': hitCount,
    'isNegativeMiss': isNegativeMiss,
    'candidates': [
      for (final c in candidates)
        {
          'source': c.source.name,
          'sourceId': c.sourceId,
          'title': c.title,
          'artist': c.artist,
          if (c.duration != null) 'durationMs': c.duration!.inMilliseconds,
          'lyricText': c.lyricText,
          if (c.translationLyricText != null &&
              c.translationLyricText!.trim().isNotEmpty)
            'translationLyricText': c.translationLyricText,
          if (c.romanizationLyricText != null &&
              c.romanizationLyricText!.trim().isNotEmpty)
            'romanizationLyricText': c.romanizationLyricText,
          if (c.ttmlLyricText != null && c.ttmlLyricText!.trim().isNotEmpty)
            'ttmlLyricText': c.ttmlLyricText,
        },
    ],
  };

  static OnlineLyricCacheEntry? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final cacheKey = raw['cacheKey'];
    final queryTitle = raw['queryTitle'];
    final queryArtist = raw['queryArtist'];
    final cachedAtRaw = raw['cachedAtUtc'];
    final expiresAtRaw = raw['expiresAtUtc'];
    final lastAccessedRaw = raw['lastAccessedAtUtc'];
    final isNegativeMiss = raw['isNegativeMiss'];
    final candidatesRaw = raw['candidates'];
    if (cacheKey is! String ||
        cacheKey.isEmpty ||
        queryTitle is! String ||
        queryArtist is! String ||
        cachedAtRaw is! String ||
        expiresAtRaw is! String ||
        isNegativeMiss is! bool ||
        candidatesRaw is! List) {
      return null;
    }
    final cachedAt = DateTime.tryParse(cachedAtRaw)?.toUtc();
    final expiresAt = DateTime.tryParse(expiresAtRaw)?.toUtc();
    if (cachedAt == null || expiresAt == null) return null;
    final lastAccessed = lastAccessedRaw is String
        ? (DateTime.tryParse(lastAccessedRaw)?.toUtc() ?? cachedAt)
        : cachedAt;
    final hitCountRaw = raw['hitCount'];
    final hitCount = hitCountRaw is int && hitCountRaw >= 0 ? hitCountRaw : 0;
    final durationRaw = raw['queryDurationMs'];
    final queryDuration = durationRaw is int && durationRaw > 0
        ? Duration(milliseconds: durationRaw)
        : null;

    final candidates = <OnlineLyricCandidate>[];
    for (final item in candidatesRaw) {
      if (item is! Map) continue;
      final sourceName = item['source'];
      final sourceId = item['sourceId'];
      final title = item['title'];
      final artist = item['artist'];
      final lyricText = item['lyricText'];
      if (sourceName is! String ||
          sourceId is! String ||
          title is! String ||
          artist is! String ||
          lyricText is! String) {
        continue;
      }
      final kind = OnlineLyricSourceKind.values.asNameMap()[sourceName];
      if (kind == null) continue;
      final durMs = item['durationMs'];
      final translationRaw = item['translationLyricText'];
      final romanizationRaw = item['romanizationLyricText'];
      final ttmlRaw = item['ttmlLyricText'];
      candidates.add(
        OnlineLyricCandidate(
          source: kind,
          sourceId: sourceId,
          title: title,
          artist: artist,
          duration: durMs is int && durMs > 0
              ? Duration(milliseconds: durMs)
              : null,
          lyricText: lyricText,
          translationLyricText:
              translationRaw is String && translationRaw.trim().isNotEmpty
              ? translationRaw
              : null,
          romanizationLyricText:
              romanizationRaw is String && romanizationRaw.trim().isNotEmpty
              ? romanizationRaw
              : null,
          ttmlLyricText: ttmlRaw is String && ttmlRaw.trim().isNotEmpty
              ? ttmlRaw
              : null,
        ),
      );
    }

    return OnlineLyricCacheEntry(
      cacheKey: cacheKey,
      queryTitle: queryTitle,
      queryArtist: queryArtist,
      queryDuration: queryDuration,
      candidates: List.unmodifiable(candidates),
      cachedAtUtc: cachedAt,
      expiresAtUtc: expiresAt,
      lastAccessedAtUtc: lastAccessed,
      hitCount: hitCount,
      isNegativeMiss: isNegativeMiss,
    );
  }
}

/// Diagnostic snapshot of the cache's contents.
class OnlineLyricCacheStats {
  final int totalEntries;
  final int positiveEntries;
  final int negativeEntries;
  final int expiredEntries;
  final int totalHits;

  const OnlineLyricCacheStats({
    required this.totalEntries,
    required this.positiveEntries,
    required this.negativeEntries,
    required this.expiredEntries,
    required this.totalHits,
  });
}

/// Domain contract for caching online lyric lookup results offline.
abstract interface class OnlineLyricMatchCache {
  OnlineLyricCachePolicy get policy;

  /// Reads an entry by [cacheKey]. Expired entries return
  /// [OnlineLyricCacheLookup.expired].
  Future<OnlineLyricCacheLookup> get(String cacheKey);

  /// Stores a positive hit for [cacheKey].
  Future<void> putPositive({
    required String cacheKey,
    required OnlineLyricQuery query,
    required List<OnlineLyricCandidate> candidates,
  });

  /// Stores a negative-miss marker for [cacheKey] so offline/batch runs do
  /// not immediately hammer sources for an unmatchable recording.
  Future<void> putNegative({
    required String cacheKey,
    required OnlineLyricQuery query,
  });

  /// Removes a single key (e.g. when the user explicitly forces a refresh).
  Future<void> invalidate(String cacheKey);

  /// Removes all expired entries and returns how many were pruned.
  Future<int> pruneExpired();

  /// Clears every entry from the cache.
  Future<void> clear();

  /// Returns current cache statistics.
  Future<OnlineLyricCacheStats> stats();
}

/// Pure-Dart in-memory [OnlineLyricMatchCache] with LRU eviction and TTL.
class InMemoryOnlineLyricMatchCache implements OnlineLyricMatchCache {
  @override
  final OnlineLyricCachePolicy policy;

  final DateTime Function() _clock;
  final Map<String, OnlineLyricCacheEntry> _entries = {};

  InMemoryOnlineLyricMatchCache({
    this.policy = const OnlineLyricCachePolicy(),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  @override
  Future<OnlineLyricCacheLookup> get(String cacheKey) async {
    final existing = _entries[cacheKey];
    if (existing == null) return OnlineLyricCacheLookup.miss;
    final now = _clock().toUtc();
    if (existing.isExpiredAt(now)) {
      _entries.remove(cacheKey);
      return OnlineLyricCacheLookup.expired;
    }
    final touched = existing.touch(now);
    _entries[cacheKey] = touched;
    return OnlineLyricCacheLookup(
      status: touched.isNegativeMiss
          ? OnlineLyricCacheStatus.negativeHit
          : OnlineLyricCacheStatus.hit,
      entry: touched,
    );
  }

  @override
  Future<void> putPositive({
    required String cacheKey,
    required OnlineLyricQuery query,
    required List<OnlineLyricCandidate> candidates,
  }) async {
    if (candidates.isEmpty) {
      await putNegative(cacheKey: cacheKey, query: query);
      return;
    }
    final now = _clock().toUtc();
    _entries[cacheKey] = OnlineLyricCacheEntry(
      cacheKey: cacheKey,
      queryTitle: query.title,
      queryArtist: query.artist,
      queryDuration: query.duration,
      candidates: List.unmodifiable(candidates),
      cachedAtUtc: now,
      expiresAtUtc: now.add(policy.positiveTtl),
      lastAccessedAtUtc: now,
      isNegativeMiss: false,
    );
    _evictIfNeeded(now);
  }

  @override
  Future<void> putNegative({
    required String cacheKey,
    required OnlineLyricQuery query,
  }) async {
    final now = _clock().toUtc();
    _entries[cacheKey] = OnlineLyricCacheEntry(
      cacheKey: cacheKey,
      queryTitle: query.title,
      queryArtist: query.artist,
      queryDuration: query.duration,
      candidates: const [],
      cachedAtUtc: now,
      expiresAtUtc: now.add(policy.negativeTtl),
      lastAccessedAtUtc: now,
      isNegativeMiss: true,
    );
    _evictIfNeeded(now);
  }

  @override
  Future<void> invalidate(String cacheKey) async {
    _entries.remove(cacheKey);
  }

  @override
  Future<int> pruneExpired() async {
    final now = _clock().toUtc();
    final expiredKeys = [
      for (final entry in _entries.entries)
        if (entry.value.isExpiredAt(now)) entry.key,
    ];
    for (final key in expiredKeys) {
      _entries.remove(key);
    }
    return expiredKeys.length;
  }

  @override
  Future<void> clear() async {
    _entries.clear();
  }

  @override
  Future<OnlineLyricCacheStats> stats() async {
    final now = _clock().toUtc();
    var positive = 0;
    var negative = 0;
    var expired = 0;
    var hits = 0;
    for (final entry in _entries.values) {
      hits += entry.hitCount;
      if (entry.isExpiredAt(now)) {
        expired++;
      } else if (entry.isNegativeMiss) {
        negative++;
      } else {
        positive++;
      }
    }
    return OnlineLyricCacheStats(
      totalEntries: _entries.length,
      positiveEntries: positive,
      negativeEntries: negative,
      expiredEntries: expired,
      totalHits: hits,
    );
  }

  void _evictIfNeeded(DateTime now) {
    if (_entries.length <= policy.maxEntries) return;
    final expiredKeys = [
      for (final entry in _entries.entries)
        if (entry.value.isExpiredAt(now)) entry.key,
    ];
    for (final key in expiredKeys) {
      _entries.remove(key);
    }
    if (_entries.length <= policy.maxEntries) return;
    final ordered = _entries.values.toList()
      ..sort((a, b) => a.lastAccessedAtUtc.compareTo(b.lastAccessedAtUtc));
    final toRemove = _entries.length - policy.maxEntries;
    for (var i = 0; i < toRemove && i < ordered.length; i++) {
      _entries.remove(ordered[i].cacheKey);
    }
  }
}
