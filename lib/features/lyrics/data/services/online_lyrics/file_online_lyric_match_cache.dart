import 'dart:convert';
import 'dart:io';

import '../../../../../core/persistence/serial_write_queue.dart';
import '../../../domain/online/online_lyric_candidate.dart';
import '../../../domain/online/online_lyric_match_cache.dart';
import '../../../domain/online/online_lyric_query.dart';
import '../windows_replace_file_api.dart';

/// Writes [payload] to [tempFile] with flush (injectable for fault tests).
typedef CacheTempFileWriter =
    Future<void> Function(File tempFile, String payload);

/// Renames [source] onto [destinationPath] (injectable for fault tests).
typedef CacheFileRenamer =
    Future<void> Function(File source, String destinationPath);

/// Deletes a temporary file during cleanup (injectable for fault tests).
typedef CacheTempFileDeleter = Future<void> Function(File tempFile);

/// Atomic JSON file-backed [OnlineLyricMatchCache].
///
/// Design invariants:
/// - First-access disk loading is coordinated by a shared Future lock so
///   concurrent callers never observe an uninitialized or partially loaded map.
/// - Writes are serialized through [SerialWriteQueue] so a transient failure
///   never poisons subsequent writes.
/// - Replacing an existing cache file NEVER deletes the target before
///   replacement:
///   - POSIX uses atomic `rename(2)` directly over the target path.
///   - Windows uses Win32 `ReplaceFileW` via [WindowsFileReplacer].
///   - If the platform cannot perform safe replacement or replacement fails,
///     the previous cache file remains intact and a recoverable
///     [FileSystemException] is thrown.
/// - Corrupted, truncated, or schema-mismatched JSON self-heals cleanly to an
///   empty cache instead of throwing into user workflows.
/// - Enforces [OnlineLyricCachePolicy.maxEntries] via LRU eviction and honors
///   separate TTLs for positive hits vs. negative misses.
class FileOnlineLyricMatchCache implements OnlineLyricMatchCache {
  final File file;

  @override
  final OnlineLyricCachePolicy policy;

  final DateTime Function() _clock;
  final WindowsFileReplacer _windowsReplacer;
  final bool? _isWindowsOverride;
  final CacheTempFileWriter _writeTempFile;
  final CacheFileRenamer _renameFile;
  final CacheTempFileDeleter _deleteTempFile;

  final Map<String, OnlineLyricCacheEntry> _entries = {};
  final SerialWriteQueue _writeQueue = SerialWriteQueue();
  Future<void>? _loadFuture;
  int _tempCounter = 0;

  FileOnlineLyricMatchCache({
    required this.file,
    this.policy = const OnlineLyricCachePolicy(),
    DateTime Function()? clock,
    WindowsFileReplacer? windowsReplacer,
    bool? isWindowsOverride,
    CacheTempFileWriter? writeTempFile,
    CacheFileRenamer? renameFile,
    CacheTempFileDeleter? deleteTempFile,
  }) : _clock = clock ?? DateTime.now,
       _windowsReplacer = windowsReplacer ?? const Win32Kernel32FileReplacer(),
       _isWindowsOverride = isWindowsOverride,
       _writeTempFile = writeTempFile ?? _defaultWriteTempFile,
       _renameFile = renameFile ?? _defaultRenameFile,
       _deleteTempFile = deleteTempFile ?? _defaultDeleteTempFile;

  bool get _isWindows => _isWindowsOverride ?? Platform.isWindows;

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
    _loadFuture = null;
    _entries.clear();
  }

  Future<void> _ensureLoaded() {
    return _loadFuture ??= _loadFromDisk();
  }

  Future<void> _loadFromDisk() async {
    final loaded = <String, OnlineLyricCacheEntry>{};
    try {
      if (!await file.exists()) {
        _entries.clear();
        return;
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        _entries.clear();
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        _entries.clear();
        return;
      }
      final version = decoded['schemaVersion'];
      if (version != OnlineLyricCachePolicy.currentSchemaVersion) {
        _entries.clear();
        return;
      }
      final entriesRaw = decoded['entries'];
      if (entriesRaw is! List) {
        _entries.clear();
        return;
      }
      for (final item in entriesRaw) {
        final parsed = OnlineLyricCacheEntry.tryFromJson(item);
        if (parsed != null) {
          loaded[parsed.cacheKey] = parsed;
        }
      }
      _entries
        ..clear()
        ..addAll(loaded);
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
    return _writeQueue.run(() => _writeAtomically(payload));
  }

  Future<void> _writeAtomically(String payload) async {
    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    _tempCounter++;
    final tempFile = File(
      '${file.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.$_tempCounter.tmp',
    );
    var replaced = false;
    try {
      await _writeTempFile(tempFile, payload);
      final targetExists = await file.exists();
      if (!targetExists) {
        await _renameFile(tempFile, file.path);
        replaced = true;
        return;
      }

      if (_isWindows) {
        if (!_windowsReplacer.isSupported) {
          throw FileSystemException(
            'Safe atomic cache replacement is unsupported on this platform; '
            'existing cache preserved.',
            file.path,
          );
        }
        final result = _windowsReplacer.replaceFile(
          replacedPath: file.path,
          replacementPath: tempFile.path,
        );
        if (!result.succeeded) {
          throw FileSystemException(
            result.message,
            file.path,
            OSError(result.message, result.win32ErrorCode),
          );
        }
        replaced = true;
        return;
      }

      // POSIX rename(2) atomically replaces an existing destination without
      // deleting the previous file first.
      await _renameFile(tempFile, file.path);
      replaced = true;
    } finally {
      if (!replaced) {
        try {
          if (await tempFile.exists()) {
            await _deleteTempFile(tempFile);
          }
        } catch (_) {
          // Never mask the original write or replacement error with a temp
          // cleanup failure.
        }
      }
    }
  }

  static Future<void> _defaultWriteTempFile(File tempFile, String payload) =>
      tempFile.writeAsString(payload, flush: true);

  static Future<void> _defaultRenameFile(File source, String destinationPath) =>
      source.rename(destinationPath);

  static Future<void> _defaultDeleteTempFile(File tempFile) =>
      tempFile.delete();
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
    final existing = _delegateFuture;
    if (existing != null) return existing;
    final future = resolveFile().then(
      (file) =>
          FileOnlineLyricMatchCache(file: file, policy: policy, clock: _clock),
    );
    _delegateFuture = future;
    return future.catchError((Object error, StackTrace stackTrace) {
      if (identical(_delegateFuture, future)) {
        _delegateFuture = null;
      }
      Error.throwWithStackTrace(error, stackTrace);
    });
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
