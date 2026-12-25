import 'dart:convert';
import 'dart:io';

import '../../../domain/online/online_lyric_candidate.dart';
import '../../../domain/online/online_lyric_match_cache.dart';
import '../../../domain/online/online_lyric_query.dart';

/// Atomic JSON file-backed [OnlineLyricMatchCache].
///
/// Design invariants:
/// - Writes go through a sibling `.tmp` file followed by atomic rename so a
///   crash or mobile OS termination never leaves a half-written cache file.
/// - Corrupted, truncated, or schema-mismatched JSON self-heals cleanly to an
///   empty cache instead of throwing into user workflows.
/// - Enforces [OnlineLyricCachePolicy.maxEntries] via LRU eviction and
///   honors separate TTLs for positive hits vs. negative misses.
class FileOnlineLyricMatchCache implements OnlineLyricMatchCache {
  final File file;

  @override
  final OnlineLyricCachePolicy policy;

  final DateTime Function() _clock;

  bool _loaded = false;
  final Map<String, OnlineLyricCacheEntry> _entries = {};
  Future<void> _pendingWrite = Future<void>.value();

  FileOnlineLyricMatchCache({
    required this.file,
    this.policy = const OnlineLyricCachePolicy(),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  @override
  Future<OnlineLyricCacheLookup> get(String cacheKey) async {
    await _ensureLoaded();
    final existing = _entries[cacheKey];
    if (existing == null) return OnlineLyricCacheLookup.miss;
    final now = _clock().toUtc();
    if (existing.isExpiredAt(now)) {
      _entries.remove(cacheKey);
      await _persist();
      return OnlineLyricCacheLookup.expired;
    }
    final touched = existing.touch(now);
    _entries[cacheKey] = touched;
    await _persist();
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
    await _ensureLoaded();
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
    await _persist();
  }

  @override
  Future<void> putNegative({
    required String cacheKey,
    required OnlineLyricQuery query,
  }) async {
    await _ensureLoaded();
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
    await _persist();
  }

  @override
  Future<void> invalidate(String cacheKey) async {
    await _ensureLoaded();
    if (_entries.remove(cacheKey) != null) {
      await _persist();
    }
  }

  @override
  Future<int> pruneExpired() async {
    await _ensureLoaded();
    final now = _clock().toUtc();
    final expiredKeys = [
      for (final entry in _entries.entries)
        if (entry.value.isExpiredAt(now)) entry.key,
    ];
    if (expiredKeys.isEmpty) return 0;
    for (final key in expiredKeys) {
      _entries.remove(key);
    }
    await _persist();
    return expiredKeys.length;
  }

  @override
  Future<void> clear() async {
    await _ensureLoaded();
    _entries.clear();
    await _persist();
  }

  @override
  Future<OnlineLyricCacheStats> stats() async {
    await _ensureLoaded();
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

  /// Forces a reload from disk on the next read (useful for tests verifying
  /// persistence across restarts).
  void resetInMemoryState() {
    _loaded = false;
    _entries.clear();
  }

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    if (!await file.exists()) return;
    try {
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final version = decoded['schemaVersion'];
      if (version != OnlineLyricCachePolicy.currentSchemaVersion) {
        return;
      }
      final entriesRaw = decoded['entries'];
      if (entriesRaw is! List) return;
      for (final item in entriesRaw) {
        final parsed = OnlineLyricCacheEntry.tryFromJson(item);
        if (parsed != null) {
          _entries[parsed.cacheKey] = parsed;
        }
      }
    } on Object {
      // Self-heal corrupted cache files without crashing caller flows.
      _entries.clear();
    }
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

  Future<void> _persist() {
    final payload = jsonEncode({
      'schemaVersion': OnlineLyricCachePolicy.currentSchemaVersion,
      'updatedAtUtc': _clock().toUtc().toIso8601String(),
      'entries': [for (final entry in _entries.values) entry.toJson()],
    });
    _pendingWrite = _pendingWrite.then((_) => _writeAtomically(payload));
    return _pendingWrite;
  }

  Future<void> _writeAtomically(String payload) async {
    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final tempFile = File('${file.path}.tmp');
    await tempFile.writeAsString(payload, flush: true);
    if (await file.exists()) {
      try {
        await tempFile.rename(file.path);
        return;
      } on FileSystemException {
        await file.delete();
        await tempFile.rename(file.path);
        return;
      }
    }
    await tempFile.rename(file.path);
  }
}

/// Lazily resolves its backing [File] on first access so synchronous DI
/// bootstrap (such as `AppServices.initialize`) can construct a persistent
/// [FileOnlineLyricMatchCache] without blocking on `path_provider`.
class LazyFileOnlineLyricMatchCache implements OnlineLyricMatchCache {
  final Future<File> Function() resolveFile;

  @override
  final OnlineLyricCachePolicy policy;

  final DateTime Function()? _clock;

  Future<FileOnlineLyricMatchCache>? _delegateFuture;

  LazyFileOnlineLyricMatchCache({
    required this.resolveFile,
    this.policy = const OnlineLyricCachePolicy(),
    DateTime Function()? clock,
  }) : _clock = clock;

  Future<FileOnlineLyricMatchCache> _delegate() {
    return _delegateFuture ??= resolveFile().then(
      (file) =>
          FileOnlineLyricMatchCache(file: file, policy: policy, clock: _clock),
    );
  }

  @override
  Future<OnlineLyricCacheLookup> get(String cacheKey) async =>
      (await _delegate()).get(cacheKey);

  @override
  Future<void> putPositive({
    required String cacheKey,
    required OnlineLyricQuery query,
    required List<OnlineLyricCandidate> candidates,
  }) async => (await _delegate()).putPositive(
    cacheKey: cacheKey,
    query: query,
    candidates: candidates,
  );

  @override
  Future<void> putNegative({
    required String cacheKey,
    required OnlineLyricQuery query,
  }) async => (await _delegate()).putNegative(cacheKey: cacheKey, query: query);

  @override
  Future<void> invalidate(String cacheKey) async =>
      (await _delegate()).invalidate(cacheKey);

  @override
  Future<int> pruneExpired() async => (await _delegate()).pruneExpired();

  @override
  Future<void> clear() async => (await _delegate()).clear();

  @override
  Future<OnlineLyricCacheStats> stats() async => (await _delegate()).stats();
}
