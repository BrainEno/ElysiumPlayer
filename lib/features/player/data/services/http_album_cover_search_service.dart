import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../domain/services/album_cover_search_service.dart';

/// Streaming HTTP response consumed by [HttpAlbumCoverSearchService].
class AlbumCoverRawHttpResponse {
  final int statusCode;
  final Map<String, String> headers;
  final Stream<List<int>> byteStream;
  final int? contentLength;
  final Future<void> Function()? abort;

  const AlbumCoverRawHttpResponse({
    required this.statusCode,
    required this.byteStream,
    this.headers = const {},
    this.contentLength,
    this.abort,
  });

  String? header(String name) {
    final target = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == target) return entry.value;
    }
    return null;
  }
}

/// Low-level single-hop HTTP GET transport (must NOT follow redirects).
typedef AlbumCoverHttpSender =
    Future<AlbumCoverRawHttpResponse> Function(
      Uri uri,
      Map<String, String> headers,
    );

/// Optional asynchronous image decode hook (for example using Flutter's codec)
/// invoked after pure-Dart magic-byte & structural validation passes.
typedef AlbumCoverImageDecoder = Future<void> Function(Uint8List bytes);

/// Production Data-layer implementation of [AlbumCoverSearchService].
///
/// Enforces:
/// - HTTPS-only standard-port (443) requests to allowlisted hosts
/// - Manual redirect validation against the host allowlist & header scoping
/// - Streaming byte caps for both JSON search and image download responses
/// - Strict connect & body timeouts with active request/socket/stream abort
/// - Safe [dispose] that cancels in-flight requests and unblocks queued waiters
/// - MusicBrainz 1 req/sec rate limiting (without blocking other sources)
/// - Bounded LRU + TTL search result cache (never caching failed responses)
/// - In-flight duplicate search coalescing and bounded request concurrency
/// - Image Content-Type + magic-byte + structural dimension validation
/// - Automatic fallback from high-resolution URL to preview URL on failure
/// - Symlink-safe, canonicalized temporary cover cleanup
class HttpAlbumCoverSearchService implements AlbumCoverSearchService {
  static const int minConcurrentRequests = 1;
  static const int maxConcurrentRequestsCap = 8;

  final AlbumCoverHttpSender? _customSender;
  final HttpClient Function() _clientFactory;
  final AlbumCoverImageDecoder? _imageDecoder;
  final Duration searchTimeout;
  final Duration downloadTimeout;
  final int maxSearchBytes;
  final int maxImageBytes;
  final int maxRedirects;
  final Duration musicBrainzMinInterval;
  final Duration cacheTtl;
  final int maxCacheEntries;
  final int maxConcurrentRequests;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _delay;
  final Directory? _defaultTempDirectory;

  HttpClient? _client;
  bool _disposed = false;
  int _tempFileSequence = 0;

  /// Bounded concurrency gate.
  int _activeRequests = 0;
  final Queue<Completer<void>> _requestWaiters = Queue<Completer<void>>();

  /// Active abort hooks for in-flight HTTP requests / streams so [dispose]
  /// terminates them immediately without waiting for OS socket timeouts.
  final Set<void Function()> _activeAborts = <void Function()>{};

  /// Serialized MusicBrainz rate-limit tail.
  Future<void> _musicBrainzQueue = Future<void>.value();
  DateTime? _lastMusicBrainzAt;

  /// Bounded LRU-style TTL cache for clean search results.
  final LinkedHashMap<String, _CachedSearchResult> _cache =
      LinkedHashMap<String, _CachedSearchResult>();

  /// Coalesces identical concurrent searches so rapid duplicates do not pile up.
  final Map<String, Future<AlbumCoverSearchResult>> _inFlightSearches =
      <String, Future<AlbumCoverSearchResult>>{};

  HttpAlbumCoverSearchService({
    AlbumCoverHttpSender? httpSender,
    HttpClient Function()? clientFactory,
    AlbumCoverImageDecoder? imageDecoder,
    this.searchTimeout = const Duration(seconds: 8),
    this.downloadTimeout = const Duration(seconds: 12),
    this.maxSearchBytes = AlbumCoverSearchPolicy.maxSearchResponseBytes,
    this.maxImageBytes = AlbumCoverSearchPolicy.maxImageBytes,
    int maxRedirects = AlbumCoverSearchPolicy.maxRedirects,
    this.musicBrainzMinInterval = const Duration(milliseconds: 1100),
    this.cacheTtl = const Duration(minutes: 5),
    int maxCacheEntries = 48,
    int maxConcurrentRequests = 3,
    DateTime Function()? clock,
    Future<void> Function(Duration)? delay,
    Directory? defaultTempDirectory,
  }) : _customSender = httpSender,
       _clientFactory = clientFactory ?? HttpClient.new,
       _imageDecoder = imageDecoder,
       maxRedirects = maxRedirects.clamp(0, 10),
       maxCacheEntries = maxCacheEntries.clamp(1, 256),
       maxConcurrentRequests = maxConcurrentRequests.clamp(
         minConcurrentRequests,
         maxConcurrentRequestsCap,
       ),
       _clock = clock ?? DateTime.now,
       _delay = delay ?? Future<void>.delayed,
       _defaultTempDirectory = defaultTempDirectory;

  void _ensureNotDisposed() {
    if (_disposed) {
      throw const AlbumCoverSearchException(
        AlbumCoverErrorKind.cancelled,
        '封面搜索服务已关闭',
      );
    }
  }

  HttpClient _ensureClient() {
    _ensureNotDisposed();
    return _client ??= (_clientFactory()..connectionTimeout = searchTimeout);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;

    const disposedError = AlbumCoverSearchException(
      AlbumCoverErrorKind.cancelled,
      '封面搜索服务已关闭',
    );
    while (_requestWaiters.isNotEmpty) {
      final waiter = _requestWaiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.completeError(disposedError);
      }
    }

    final aborts = _activeAborts.toList(growable: false);
    _activeAborts.clear();
    for (final abort in aborts) {
      try {
        abort();
      } catch (_) {
        // Ignore individual abort hook errors so dispose always tears down the remaining requests and client.
      }
    }

    _client?.close(force: true);
    _client = null;
    _cache.clear();
    _inFlightSearches.clear();
  }

  @override
  Future<AlbumCoverSearchResult> search(
    String query, {
    Set<AlbumCoverSource> sources = const {
      AlbumCoverSource.douban,
      AlbumCoverSource.itunes,
      AlbumCoverSource.musicBrainz,
    },
    String? artistHint,
    String? albumHint,
  }) async {
    _ensureNotDisposed();
    final trimmed = query.trim();
    if (trimmed.isEmpty || sources.isEmpty) {
      return const AlbumCoverSearchResult(candidates: []);
    }

    final cacheKey = _buildCacheKey(trimmed, sources, artistHint, albumHint);
    final cached = _readCache(cacheKey);
    if (cached != null) return cached;

    final existingInFlight = _inFlightSearches[cacheKey];
    if (existingInFlight != null) {
      return existingInFlight;
    }

    final future = _executeSearch(
      cacheKey: cacheKey,
      trimmed: trimmed,
      sources: sources,
      artistHint: artistHint,
      albumHint: albumHint,
    );
    _inFlightSearches[cacheKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightSearches[cacheKey], future)) {
        _inFlightSearches.remove(cacheKey);
      }
    }
  }

  Future<AlbumCoverSearchResult> _executeSearch({
    required String cacheKey,
    required String trimmed,
    required Set<AlbumCoverSource> sources,
    String? artistHint,
    String? albumHint,
  }) async {
    final futures = <AlbumCoverSource, Future<List<AlbumCoverCandidate>>>{
      for (final source in sources) source: _searchOne(source, trimmed),
    };

    final rawCandidates = <AlbumCoverCandidate>[];
    final failed = <AlbumCoverSource, String>{};
    await Future.wait(
      futures.entries.map((entry) async {
        try {
          final items = await entry.value;
          rawCandidates.addAll(items);
        } catch (error) {
          failed[entry.key] = '$error';
        }
      }),
    );

    _ensureNotDisposed();
    final ranked = AlbumCoverSearchPolicy.deduplicateAndRankCandidates(
      rawCandidates,
      query: trimmed,
      albumHint: albumHint,
      artistHint: artistHint,
    );
    final result = AlbumCoverSearchResult(
      candidates: ranked,
      failedSources: failed,
    );
    // Only cache clean responses (no failed sources) so transient single-source
    // or full outages never pollute the cache.
    if (failed.isEmpty && !_disposed) {
      _writeCache(cacheKey, result);
    }
    return result;
  }

  Future<List<AlbumCoverCandidate>> _searchOne(
    AlbumCoverSource source,
    String query,
  ) {
    return switch (source) {
      AlbumCoverSource.douban => _searchDouban(query),
      AlbumCoverSource.itunes => _searchItunes(query),
      AlbumCoverSource.musicBrainz => _searchMusicBrainz(query),
    };
  }

  Future<List<AlbumCoverCandidate>> _searchDouban(String query) async {
    final uri = Uri.https('music.douban.com', '/j/subject_suggest', {
      'q': query,
    });
    final response = await _fetchBytes(
      uri,
      isImageRequest: false,
      maxBytes: maxSearchBytes,
      timeout: searchTimeout,
    );
    return _parseResponseBody(
      response.bytes,
      uri: uri,
      parser: AlbumCoverSearchPolicy.parseDoubanResponse,
    );
  }

  Future<List<AlbumCoverCandidate>> _searchItunes(String query) async {
    final uri = Uri.https('itunes.apple.com', '/search', {
      'term': query,
      'entity': 'album',
      'limit': '12',
    });
    final response = await _fetchBytes(
      uri,
      isImageRequest: false,
      maxBytes: maxSearchBytes,
      timeout: searchTimeout,
    );
    return _parseResponseBody(
      response.bytes,
      uri: uri,
      parser: AlbumCoverSearchPolicy.parseItunesResponse,
    );
  }

  Future<List<AlbumCoverCandidate>> _searchMusicBrainz(String query) async {
    await _acquireMusicBrainzSlot();
    _ensureNotDisposed();
    final uri = Uri.https('musicbrainz.org', '/ws/2/release/', {
      'query': query,
      'fmt': 'json',
      'limit': '8',
    });
    final response = await _fetchBytes(
      uri,
      isImageRequest: false,
      maxBytes: maxSearchBytes,
      timeout: searchTimeout,
    );
    return _parseResponseBody(
      response.bytes,
      uri: uri,
      parser: AlbumCoverSearchPolicy.parseMusicBrainzResponse,
    );
  }

  List<AlbumCoverCandidate> _parseResponseBody(
    Uint8List bytes, {
    required Uri uri,
    required List<AlbumCoverCandidate> Function(String body) parser,
  }) {
    try {
      final text = utf8.decode(bytes);
      return parser(text);
    } on AlbumCoverSearchException {
      rethrow;
    } on FormatException catch (error) {
      throw AlbumCoverSearchException(
        AlbumCoverErrorKind.parseError,
        '返回数据格式异常：${error.message}',
        uri: uri,
      );
    } catch (error) {
      throw AlbumCoverSearchException(
        AlbumCoverErrorKind.parseError,
        '解析搜索结果失败：$error',
        uri: uri,
      );
    }
  }

  /// Enforces MusicBrainz's 1 request/second rate limit without blocking other
  /// search sources.
  Future<void> _acquireMusicBrainzSlot() {
    _ensureNotDisposed();
    final completer = Completer<void>();
    final previous = _musicBrainzQueue;
    _musicBrainzQueue = previous.then((_) async {
      try {
        _ensureNotDisposed();
        final last = _lastMusicBrainzAt;
        if (last != null) {
          final elapsed = _clock().difference(last);
          if (elapsed < musicBrainzMinInterval) {
            await _delay(musicBrainzMinInterval - elapsed);
          }
        }
        _ensureNotDisposed();
        _lastMusicBrainzAt = _clock();
        completer.complete();
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  @override
  Future<String> downloadCover(
    AlbumCoverCandidate candidate, {
    String? targetDirectoryPath,
  }) async {
    _ensureNotDisposed();
    final primaryUrl = candidate.imageUrl.trim();
    final previewUrl = candidate.previewUrl.trim();
    final urlsToTry = <String>[
      if (primaryUrl.isNotEmpty) primaryUrl,
      if (previewUrl.isNotEmpty && previewUrl != primaryUrl) previewUrl,
    ];
    if (urlsToTry.isEmpty) {
      throw const AlbumCoverSearchException(
        AlbumCoverErrorKind.invalidUrl,
        '封面地址为空',
      );
    }

    Object? lastError;
    for (final rawUrl in urlsToTry) {
      _ensureNotDisposed();
      try {
        return await _downloadSingleUrl(
          candidateId: candidate.id,
          rawUrl: rawUrl,
          targetDirectoryPath: targetDirectoryPath,
        );
      } on AlbumCoverSearchException catch (error) {
        if (error.kind == AlbumCoverErrorKind.cancelled) rethrow;
        lastError = error;
      } catch (error) {
        lastError = error;
      }
    }
    if (lastError is Exception) {
      throw lastError;
    }
    throw AlbumCoverSearchException(
      AlbumCoverErrorKind.network,
      '下载封面失败：$lastError',
    );
  }

  Future<String> _downloadSingleUrl({
    required String candidateId,
    required String rawUrl,
    String? targetDirectoryPath,
  }) async {
    _ensureNotDisposed();
    final parsed = Uri.tryParse(rawUrl);
    if (parsed == null) {
      throw AlbumCoverSearchException(
        AlbumCoverErrorKind.invalidUrl,
        '无效的封面地址：$rawUrl',
      );
    }
    final validatedUri = AlbumCoverSearchPolicy.validateUri(
      parsed,
      isImageRequest: true,
    );

    final fetched = await _fetchBytes(
      validatedUri,
      isImageRequest: true,
      maxBytes: maxImageBytes,
      timeout: downloadTimeout,
    );

    final format = AlbumCoverSearchPolicy.detectValidatedImageFormat(
      fetched.bytes,
      contentType: fetched.contentType,
    );
    if (_imageDecoder != null) {
      try {
        await _imageDecoder(fetched.bytes);
      } catch (_) {
        throw const AlbumCoverSearchException(
          AlbumCoverErrorKind.invalidImage,
          '图片解码校验失败',
        );
      }
    }

    _ensureNotDisposed();
    final dir = await _resolveTempDirectory(targetDirectoryPath);
    final safeId = candidateId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final stamp = _clock().microsecondsSinceEpoch;
    final seq = ++_tempFileSequence;
    final finalPath =
        '${dir.path}${Platform.pathSeparator}cover_${safeId}_${stamp}_$seq${format.extension}';
    final partPath = '$finalPath.part';
    final partFile = File(partPath);
    final finalFile = File(finalPath);

    try {
      await partFile.writeAsBytes(fetched.bytes, flush: true);
      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      await partFile.rename(finalPath);
      return finalPath;
    } catch (_) {
      await _safeDeleteFile(partFile);
      await _safeDeleteFile(finalFile);
      rethrow;
    }
  }

  @override
  Future<void> deleteTemporaryCover(String? filePath) async {
    final trimmed = filePath?.trim();
    if (trimmed == null || trimmed.isEmpty) return;
    try {
      final managedDir = await _resolveTempDirectory(null);
      if (!await managedDir.exists()) return;
      final canonicalDir = await managedDir.resolveSymbolicLinks();
      final dirPrefix = '${_normalizePathForPrefix(canonicalDir)}/';
      // Never follow a symlink out of the managed temporary directory.
      if (await FileSystemEntity.isLink(trimmed)) return;
      final file = File(trimmed);
      if (!await file.exists()) return;
      final canonicalFile = await file.resolveSymbolicLinks();
      final fileNorm = _normalizePathForPrefix(canonicalFile);
      if (!fileNorm.startsWith(dirPrefix)) return;
      await _safeDeleteFile(file);
    } catch (_) {
      // Best-effort cleanup only.
    }
  }

  Future<Directory> _resolveTempDirectory(String? overridePath) async {
    final dir = overridePath != null && overridePath.trim().isNotEmpty
        ? Directory(overridePath.trim())
        : (_defaultTempDirectory ??
              Directory(
                '${Directory.systemTemp.path}${Platform.pathSeparator}elysium_cover_cache',
              ));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<_FetchedBytes> _fetchBytes(
    Uri initialUri, {
    required bool isImageRequest,
    required int maxBytes,
    required Duration timeout,
  }) async {
    _ensureNotDisposed();
    final deadline = _clock().add(timeout);
    await _acquireConcurrencySlot(timeout, uri: initialUri);
    try {
      _ensureNotDisposed();
      return await _fetchBytesWithRedirects(
        initialUri,
        isImageRequest: isImageRequest,
        maxBytes: maxBytes,
        deadline: deadline,
      );
    } finally {
      _releaseConcurrencySlot();
    }
  }

  Future<_FetchedBytes> _fetchBytesWithRedirects(
    Uri initialUri, {
    required bool isImageRequest,
    required int maxBytes,
    required DateTime deadline,
  }) async {
    var currentUri = AlbumCoverSearchPolicy.validateUri(
      initialUri,
      isImageRequest: isImageRequest,
    );

    for (
      var redirectCount = 0;
      redirectCount <= maxRedirects;
      redirectCount++
    ) {
      _ensureNotDisposed();
      final remaining = deadline.difference(_clock());
      if (remaining <= Duration.zero) {
        throw AlbumCoverSearchException(
          AlbumCoverErrorKind.timeout,
          '请求超时',
          uri: currentUri,
        );
      }

      final headers = AlbumCoverSearchPolicy.headersForUri(currentUri);
      final response = await _sendHop(currentUri, headers, remaining);

      if (_disposed) {
        await _abortQuietly(response);
        _ensureNotDisposed();
      }

      if (_isRedirectStatus(response.statusCode)) {
        await _abortQuietly(response);
        if (redirectCount >= maxRedirects) {
          throw AlbumCoverSearchException(
            AlbumCoverErrorKind.disallowedRedirect,
            '重定向次数过多',
            statusCode: response.statusCode,
            uri: currentUri,
          );
        }
        final location = response.header('location')?.trim();
        if (location == null || location.isEmpty) {
          throw AlbumCoverSearchException(
            AlbumCoverErrorKind.disallowedRedirect,
            '重定向缺少目标地址',
            statusCode: response.statusCode,
            uri: currentUri,
          );
        }
        final nextUri = currentUri.resolve(location);
        currentUri = AlbumCoverSearchPolicy.validateUri(
          nextUri,
          isImageRequest: isImageRequest,
          isRedirect: true,
        );
        continue;
      }

      if (response.statusCode == 429) {
        await _abortQuietly(response);
        throw AlbumCoverSearchException(
          AlbumCoverErrorKind.rateLimited,
          '请求过于频繁（HTTP 429），请稍后再试',
          statusCode: response.statusCode,
          uri: currentUri,
        );
      }

      if (response.statusCode == 404) {
        await _abortQuietly(response);
        throw AlbumCoverSearchException(
          AlbumCoverErrorKind.notFound,
          isImageRequest ? '封面图片不存在（HTTP 404）' : '未找到资源（HTTP 404）',
          statusCode: response.statusCode,
          uri: currentUri,
        );
      }

      if (response.statusCode != 200) {
        await _abortQuietly(response);
        throw AlbumCoverSearchException(
          AlbumCoverErrorKind.httpStatus,
          'HTTP ${response.statusCode}',
          statusCode: response.statusCode,
          uri: currentUri,
        );
      }

      final declaredLength = response.contentLength;
      if (declaredLength != null && declaredLength > maxBytes) {
        await _abortQuietly(response);
        throw AlbumCoverSearchException(
          AlbumCoverErrorKind.responseTooLarge,
          '返回内容超过大小限制（最大 ${(maxBytes / (1024 * 1024)).toStringAsFixed(0)} MB）',
          uri: currentUri,
        );
      }

      final bodyRemaining = deadline.difference(_clock());
      if (bodyRemaining <= Duration.zero) {
        await _abortQuietly(response);
        throw AlbumCoverSearchException(
          AlbumCoverErrorKind.timeout,
          '读取响应超时',
          uri: currentUri,
        );
      }

      final bytes = await _readBoundedStream(
        response,
        maxBytes: maxBytes,
        timeout: bodyRemaining,
        uri: currentUri,
      );
      return _FetchedBytes(
        bytes: bytes,
        contentType: response.header('content-type'),
      );
    }

    throw AlbumCoverSearchException(
      AlbumCoverErrorKind.disallowedRedirect,
      '重定向次数过多',
      uri: currentUri,
    );
  }

  Future<AlbumCoverRawHttpResponse> _sendHop(
    Uri uri,
    Map<String, String> headers,
    Duration timeout,
  ) async {
    _ensureNotDisposed();
    final completer = Completer<AlbumCoverRawHttpResponse>();
    var aborted = false;
    HttpClientRequest? activeRequest;

    void cancelUnderlying() {
      if (aborted) return;
      aborted = true;
      try {
        activeRequest?.abort();
      } catch (_) {
        // HttpClientRequest.abort may throw if the request already closed; safe to ignore during cancellation.
      }
    }

    void failWith(AlbumCoverSearchException error) {
      if (completer.isCompleted) return;
      cancelUnderlying();
      completer.completeError(error);
    }

    final timer = Timer(timeout, () {
      failWith(
        AlbumCoverSearchException(
          AlbumCoverErrorKind.timeout,
          '网络连接超时',
          uri: uri,
        ),
      );
    });

    void disposeHook() {
      timer.cancel();
      failWith(
        const AlbumCoverSearchException(
          AlbumCoverErrorKind.cancelled,
          '封面搜索服务已关闭',
        ),
      );
    }

    _activeAborts.add(disposeHook);

    Future<AlbumCoverRawHttpResponse> invoke() {
      final custom = _customSender;
      if (custom != null) {
        return custom(uri, headers);
      }
      return _defaultSendHop(
        uri,
        headers,
        onRequestCreated: (req) {
          activeRequest = req;
          if (aborted || _disposed) {
            try {
              req.abort();
            } catch (_) {
              // Request may already be closed when aborting after timeout/dispose; safe to ignore.
            }
          }
        },
      );
    }

    unawaited(
      invoke().then(
        (response) {
          timer.cancel();
          _activeAborts.remove(disposeHook);
          if (completer.isCompleted || aborted || _disposed) {
            // Request timed out or service was disposed before response arrived:
            // actively abort the late response so its socket is never leaked.
            unawaited(_abortQuietly(response));
            if (!completer.isCompleted) {
              completer.completeError(
                const AlbumCoverSearchException(
                  AlbumCoverErrorKind.cancelled,
                  '封面搜索服务已关闭',
                ),
              );
            }
            return;
          }
          completer.complete(response);
        },
        onError: (Object error, StackTrace stackTrace) {
          timer.cancel();
          _activeAborts.remove(disposeHook);
          if (completer.isCompleted) return;
          if (error is AlbumCoverSearchException) {
            completer.completeError(error, stackTrace);
            return;
          }
          if (_disposed) {
            completer.completeError(
              const AlbumCoverSearchException(
                AlbumCoverErrorKind.cancelled,
                '封面搜索服务已关闭',
              ),
              stackTrace,
            );
            return;
          }
          completer.completeError(
            AlbumCoverSearchException(
              AlbumCoverErrorKind.network,
              '网络请求失败：$error',
              uri: uri,
            ),
            stackTrace,
          );
        },
      ),
    );

    return completer.future;
  }

  Future<AlbumCoverRawHttpResponse> _defaultSendHop(
    Uri uri,
    Map<String, String> headers, {
    required void Function(HttpClientRequest request) onRequestCreated,
  }) async {
    final client = _ensureClient();
    final request = await client.getUrl(uri);
    onRequestCreated(request);
    request.followRedirects = false;
    request.maxRedirects = 0;
    headers.forEach(request.headers.set);
    final response = await request.close();
    final responseHeaders = <String, String>{};
    response.headers.forEach((name, values) {
      if (values.isNotEmpty) {
        responseHeaders[name.toLowerCase()] = values.join(', ');
      }
    });
    final declaredLength = response.contentLength >= 0
        ? response.contentLength
        : null;
    return AlbumCoverRawHttpResponse(
      statusCode: response.statusCode,
      headers: responseHeaders,
      byteStream: response,
      contentLength: declaredLength,
      abort: () async {
        try {
          final socket = await response.detachSocket();
          socket.destroy();
        } catch (_) {
          // Response may already be closed or drained.
        }
      },
    );
  }

  Future<Uint8List> _readBoundedStream(
    AlbumCoverRawHttpResponse response, {
    required int maxBytes,
    required Duration timeout,
    required Uri uri,
  }) async {
    final builder = BytesBuilder(copy: false);
    final completer = Completer<Uint8List>();
    late final StreamSubscription<List<int>> subscription;
    Timer? timer;

    late final void Function() disposeHook;

    void cleanup() {
      timer?.cancel();
      _activeAborts.remove(disposeHook);
    }

    void fail(AlbumCoverSearchException error) {
      if (completer.isCompleted) return;
      cleanup();
      unawaited(subscription.cancel());
      unawaited(_abortQuietly(response));
      completer.completeError(error);
    }

    disposeHook = () {
      fail(
        const AlbumCoverSearchException(
          AlbumCoverErrorKind.cancelled,
          '封面搜索服务已关闭',
        ),
      );
    };
    _activeAborts.add(disposeHook);

    timer = Timer(timeout, () {
      fail(
        AlbumCoverSearchException(
          AlbumCoverErrorKind.timeout,
          '下载超时',
          uri: uri,
        ),
      );
    });

    subscription = response.byteStream.listen(
      (chunk) {
        if (completer.isCompleted) return;
        if (builder.length + chunk.length > maxBytes) {
          fail(
            AlbumCoverSearchException(
              AlbumCoverErrorKind.responseTooLarge,
              '返回内容超过大小限制',
              uri: uri,
            ),
          );
          return;
        }
        builder.add(chunk);
      },
      onError: (Object error, StackTrace stackTrace) {
        fail(
          AlbumCoverSearchException(
            AlbumCoverErrorKind.network,
            '读取数据流失败：$error',
            uri: uri,
          ),
        );
      },
      onDone: () {
        if (completer.isCompleted) return;
        cleanup();
        completer.complete(builder.takeBytes());
      },
      cancelOnError: true,
    );

    return completer.future;
  }

  Future<void> _acquireConcurrencySlot(
    Duration timeout, {
    required Uri uri,
  }) async {
    _ensureNotDisposed();
    if (_activeRequests < maxConcurrentRequests) {
      _activeRequests++;
      return;
    }
    final waiter = Completer<void>();
    _requestWaiters.addLast(waiter);
    final timer = Timer(timeout, () {
      if (!waiter.isCompleted) {
        _requestWaiters.remove(waiter);
        waiter.completeError(
          AlbumCoverSearchException(
            AlbumCoverErrorKind.timeout,
            '请求排队超时',
            uri: uri,
          ),
        );
      }
    });
    try {
      await waiter.future;
    } finally {
      timer.cancel();
    }
  }

  void _releaseConcurrencySlot() {
    while (_requestWaiters.isNotEmpty) {
      final next = _requestWaiters.removeFirst();
      if (!next.isCompleted) {
        if (_disposed) {
          next.completeError(
            const AlbumCoverSearchException(
              AlbumCoverErrorKind.cancelled,
              '封面搜索服务已关闭',
            ),
          );
          continue;
        }
        next.complete();
        return;
      }
    }
    if (_activeRequests > 0) {
      _activeRequests--;
    }
  }

  String _buildCacheKey(
    String query,
    Set<AlbumCoverSource> sources,
    String? artistHint,
    String? albumHint,
  ) {
    final sortedSources = sources.map((s) => s.name).toList()..sort();
    return [
      query.toLowerCase(),
      sortedSources.join(','),
      (artistHint ?? '').trim().toLowerCase(),
      (albumHint ?? '').trim().toLowerCase(),
    ].join('|');
  }

  AlbumCoverSearchResult? _readCache(String key) {
    final entry = _cache[key];
    if (entry == null) return null;
    if (_clock().difference(entry.createdAt) > cacheTtl) {
      _cache.remove(key);
      return null;
    }
    // Refresh LRU recency.
    _cache.remove(key);
    _cache[key] = entry;
    return entry.result;
  }

  void _writeCache(String key, AlbumCoverSearchResult result) {
    _cache.remove(key);
    _cache[key] = _CachedSearchResult(result: result, createdAt: _clock());
    while (_cache.length > maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  static bool _isRedirectStatus(int statusCode) {
    return statusCode == 301 ||
        statusCode == 302 ||
        statusCode == 303 ||
        statusCode == 307 ||
        statusCode == 308;
  }

  static Future<void> _abortQuietly(AlbumCoverRawHttpResponse response) async {
    try {
      await response.abort?.call();
    } catch (_) {
      // Ignore cleanup errors.
    }
  }

  static Future<void> _safeDeleteFile(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Best-effort cleanup.
    }
  }

  static String _normalizePathForPrefix(String path) {
    final normalized = Uri.file(
      File(path).absolute.path,
      windows: Platform.isWindows,
    ).toFilePath(windows: Platform.isWindows).replaceAll('\\', '/');
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }
}

class _FetchedBytes {
  final Uint8List bytes;
  final String? contentType;

  const _FetchedBytes({required this.bytes, this.contentType});
}

class _CachedSearchResult {
  final AlbumCoverSearchResult result;
  final DateTime createdAt;

  const _CachedSearchResult({required this.result, required this.createdAt});
}
