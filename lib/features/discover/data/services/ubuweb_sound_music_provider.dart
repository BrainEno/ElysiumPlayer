import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../../core/network/http_range_downloader.dart';
import '../../domain/models/open_audio_models.dart';
import '../../domain/services/music_resource_provider.dart';
import '../../domain/services/open_audio_discovery_service.dart';

/// Public UbuWeb Sound (`ubu.com/sound/`) archive provider for avant-garde,
/// musique concrète, sound poetry, electroacoustic, and experimental recordings.
///
/// Hardened with:
/// - Strict URL protocol and trusted domain validation (`ubu.com`,
///   `ubumexico.centro.org.mx`, `media.sas.upenn.edu`, and configured test host).
/// - Manual redirect boundary with hop limit and per-hop host verification.
/// - Retry with exponential backoff on 429/5xx/timeouts and fail-fast on 403/404.
/// - Resilient HTML parsing supporting relative, root-relative, absolute links,
///   and `<audio>`/`<source>` tags, with diagnostic [FormatException] when HTML
///   structure yields no valid directory entries.
/// - Expiring TTL directory cache with explicit [invalidateCache].
/// - Cooperative cancellation via `dispose()` or [HttpRangeCancellationToken].
class UbuWebSoundMusicProvider implements MusicResourceProvider {
  static const String kProviderId = 'ubuweb_sound';
  static const String _userAgent =
      'ElysiumPlayer/1.0 (Local-First Music Collector Client)';

  static final RegExp _anchorRegex = RegExp(
    r'''<a\s+[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>''',
    caseSensitive: false,
    dotAll: true,
  );

  static final RegExp _mediaSrcRegex = RegExp(
    r'''<(?:audio|source)\s+[^>]*src\s*=\s*["']([^"']+)["'][^>]*>''',
    caseSensitive: false,
    dotAll: true,
  );

  static const Set<String> _audioExtensions = <String>{
    'mp3',
    'ogg',
    'flac',
    'wav',
    'm4a',
    'opus',
  };

  static const Set<String> _trustedHostSuffixes = <String>{
    'ubu.com',
    'ubuweb.com',
    'ubumexico.centro.org.mx',
    'upenn.edu',
  };

  final HttpClient _httpClient;
  late final HttpRangeDownloader _downloader;
  final Uri _baseUri;
  final Future<String> Function() _downloadRootResolver;
  final Duration requestTimeout;
  final int maxRetries;
  final Duration retryBaseDelay;
  final int maxRedirects;
  final Duration cacheTtl;
  final DateTime Function() _now;

  bool _disposed = false;
  List<OpenAudioRelease>? _cachedDirectory;
  DateTime? _cachedAt;

  UbuWebSoundMusicProvider({
    HttpClient? httpClient,
    HttpRangeDownloader? downloader,
    Uri? baseUri,
    required Future<String> Function() downloadRootResolver,
    this.requestTimeout = const Duration(seconds: 20),
    this.maxRetries = 2,
    this.retryBaseDelay = const Duration(milliseconds: 300),
    this.maxRedirects = 5,
    this.cacheTtl = const Duration(minutes: 30),
    DateTime Function()? now,
  }) : _httpClient = httpClient ?? HttpClient(),
       _baseUri = baseUri ?? Uri.https('ubu.com', '/sound/'),
       _downloadRootResolver = downloadRootResolver,
       _now = now ?? DateTime.now {
    _httpClient.connectionTimeout = const Duration(seconds: 15);
    _httpClient.userAgent = _userAgent;
    _downloader =
        downloader ??
        HttpRangeDownloader(
          httpClient: _httpClient,
          requestTimeout: requestTimeout,
        );
  }

  @override
  String get providerId => kProviderId;

  @override
  String get displayName => 'UbuWeb Sound';

  @override
  Set<MusicResourceKind> get supportedKinds => const <MusicResourceKind>{
    MusicResourceKind.audioFile,
    MusicResourceKind.album,
    MusicResourceKind.liveRecording,
    MusicResourceKind.demo,
  };

  /// Clears the cached UbuWeb directory so the next search re-fetches fresh HTML.
  void invalidateCache() {
    _cachedDirectory = null;
    _cachedAt = null;
  }

  /// Validates that [uri] uses `http`/`https` and resolves to a trusted UbuWeb
  /// archive host (or the configured custom `_baseUri` host).
  bool isTrustedUrl(Uri uri) => isTrustedUrlForBase(uri, _baseUri);

  static bool isTrustedUrlForBase(Uri uri, Uri baseUri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'https' && scheme != 'http') {
      return false;
    }
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return false;
    if (host == baseUri.host.toLowerCase()) {
      return true;
    }
    for (final suffix in _trustedHostSuffixes) {
      if (host == suffix || host.endsWith('.$suffix')) {
        return true;
      }
    }
    return false;
  }

  @override
  Uri resolveDownloadUri(OpenAudioTrack track) {
    if (!isTrustedUrl(track.downloadUri)) {
      throw HttpException(
        'UbuWeb 下载地址未通过可信域名校验：${track.downloadUri}',
        uri: track.downloadUri,
      );
    }
    return track.downloadUri;
  }

  @override
  Future<MusicSearchPage> searchResources(
    MusicResourceSearchQuery query, {
    HttpRangeCancellationToken? cancelToken,
  }) async {
    _checkNotCancelled(cancelToken);
    final directory = await _loadDirectory(cancelToken: cancelToken);
    final terms = <String>[
      query.keyword.trim(),
      (query.artist ?? '').trim(),
      (query.album ?? '').trim(),
      (query.track ?? '').trim(),
    ].where((t) => t.isNotEmpty).map((t) => t.toLowerCase()).toList();

    final filtered = terms.isEmpty
        ? directory
        : directory
              .where((item) {
                final haystack =
                    '${item.title} ${item.creator} ${item.description}'
                        .toLowerCase();
                return terms.every((term) => haystack.contains(term));
              })
              .toList(growable: false);

    final page = query.page < 1 ? 1 : query.page;
    final pageSize = query.pageSize.clamp(1, 50);
    final start = (page - 1) * pageSize;
    if (start >= filtered.length) {
      return MusicSearchPage(
        releases: const <OpenAudioRelease>[],
        page: page,
        hasMore: false,
      );
    }
    final end = (start + pageSize).clamp(0, filtered.length);
    return MusicSearchPage(
      releases: filtered.sublist(start, end),
      page: page,
      hasMore: end < filtered.length,
    );
  }

  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(
    OpenAudioRelease release, {
    HttpRangeCancellationToken? cancelToken,
  }) async {
    _checkNotCancelled(cancelToken);
    final pageUri = release.sourceUrl;
    if (pageUri == null) {
      return const <OpenAudioTrack>[];
    }
    if (!isTrustedUrl(pageUri)) {
      throw HttpException('UbuWeb 详情页地址未通过可信域名校验：$pageUri', uri: pageUri);
    }

    final html = await _getHtmlWithRetry(pageUri, cancelToken: cancelToken);
    final tracks = parseArtistPageTracks(
      html: html,
      pageUri: pageUri,
      release: release,
      baseUri: _baseUri,
    );
    if (tracks.isEmpty && html.trim().isNotEmpty) {
      throw FormatException(
        'UbuWeb 艺术家页面解析失败：未提取到可信音频链接（${release.title}，页面结构可能已变更）',
      );
    }
    return tracks;
  }

  /// Parses direct public audio links from an UbuWeb artist sound page,
  /// supporting both `<a href>` and HTML5 `<audio>`/`<source>` tags while
  /// filtering out untrusted or non-HTTP(S) URLs.
  static List<OpenAudioTrack> parseArtistPageTracks({
    required String html,
    required Uri pageUri,
    required OpenAudioRelease release,
    Uri? baseUri,
  }) {
    final effectiveBase = baseUri ?? pageUri;
    final tracks = <OpenAudioTrack>[];
    final seenUrls = <String>{};

    void tryAdd(String rawHref, String rawLabel) {
      final href = rawHref.trim();
      if (href.isEmpty ||
          href.startsWith('#') ||
          href.startsWith('javascript:') ||
          href.startsWith('mailto:') ||
          href.startsWith('data:')) {
        return;
      }
      final Uri resolved;
      try {
        resolved = pageUri.resolve(href);
      } catch (_) {
        return;
      }
      if (!isTrustedUrlForBase(resolved, effectiveBase)) {
        return;
      }
      final ext = _extensionOf(resolved.path);
      if (!_audioExtensions.contains(ext)) {
        return;
      }
      if (!seenUrls.add(resolved.toString())) {
        return;
      }

      final fileName = resolved.pathSegments.isNotEmpty
          ? Uri.decodeComponent(resolved.pathSegments.last)
          : 'track_${tracks.length + 1}.$ext';
      final label = _cleanHtmlText(rawLabel);
      final title = label.isNotEmpty
          ? label
          : _stripExtension(fileName).replaceAll('_', ' ').trim();

      tracks.add(
        OpenAudioTrack(
          releaseId: release.id,
          fileName: fileName,
          title: title.isEmpty ? fileName : title,
          artist: release.creator,
          album: release.title,
          format: ext,
          downloadUri: resolved,
          providerId: kProviderId,
          sourceUrl: pageUri,
        ),
      );
    }

    for (final match in _anchorRegex.allMatches(html)) {
      tryAdd(match.group(1) ?? '', match.group(2) ?? '');
    }
    for (final match in _mediaSrcRegex.allMatches(html)) {
      tryAdd(match.group(1) ?? '', '');
    }

    return tracks;
  }

  /// Parses the UbuWeb Sound directory `index.html` into release entries,
  /// tolerating relative (`artist.html`), root-relative (`/sound/artist.html`),
  /// and full trusted URLs while rejecting off-domain or non-sound links.
  static List<OpenAudioRelease> parseDirectoryHtml({
    required String html,
    required Uri baseUri,
  }) {
    final items = <OpenAudioRelease>[];
    final seenUrls = <String>{};
    final basePath = baseUri.path.endsWith('/')
        ? baseUri.path
        : '${baseUri.path}/';

    for (final match in _anchorRegex.allMatches(html)) {
      final rawHref = (match.group(1) ?? '').trim();
      final label = _cleanHtmlText(match.group(2) ?? '');
      if (rawHref.isEmpty ||
          label.length < 2 ||
          rawHref.startsWith('#') ||
          rawHref.startsWith('mailto:') ||
          rawHref.startsWith('javascript:')) {
        continue;
      }

      final Uri resolved;
      try {
        resolved = baseUri.resolve(rawHref);
      } catch (_) {
        continue;
      }

      if (!isTrustedUrlForBase(resolved, baseUri)) {
        continue;
      }

      final lowerPath = resolved.path.toLowerCase();
      if (!lowerPath.endsWith('.html') && !lowerPath.endsWith('.htm')) {
        continue;
      }
      if (lowerPath.endsWith('/index.html') ||
          lowerPath.endsWith('/index.htm')) {
        continue;
      }
      // Keep only entries under the sound directory prefix.
      if (!resolved.path.startsWith(basePath)) {
        continue;
      }

      if (!seenUrls.add(resolved.toString())) {
        continue;
      }

      final relSlug = resolved.path
          .substring(basePath.length)
          .replaceAll(RegExp(r'\.html?$', caseSensitive: false), '');
      if (relSlug.isEmpty) continue;

      items.add(
        OpenAudioRelease(
          id: '$kProviderId:$relSlug',
          title: label,
          creator: label,
          description: 'UbuWeb Sound 公开前卫声音与实验音乐归档',
          sourceName: 'UbuWeb Sound',
          providerId: kProviderId,
          kind: MusicResourceKind.album,
          sourceUrl: resolved,
        ),
      );
    }

    return items;
  }

  Future<List<OpenAudioRelease>> _loadDirectory({
    HttpRangeCancellationToken? cancelToken,
  }) async {
    final cached = _cachedDirectory;
    final cachedAt = _cachedAt;
    if (cached != null &&
        cachedAt != null &&
        _now().difference(cachedAt) < cacheTtl) {
      return cached;
    }

    final indexUri = _baseUri.resolve('index.html');
    final html = await _getHtmlWithRetry(indexUri, cancelToken: cancelToken);
    final parsed = parseDirectoryHtml(html: html, baseUri: _baseUri);
    if (parsed.isEmpty) {
      throw const FormatException(
        'UbuWeb Sound 目录页解析失败：未找到有效艺术家归档链接（页面结构可能已变更）',
      );
    }
    _cachedDirectory = parsed;
    _cachedAt = _now();
    return parsed;
  }

  Future<String> _getHtmlWithRetry(
    Uri uri, {
    HttpRangeCancellationToken? cancelToken,
  }) async {
    Object? lastError;
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      _checkNotCancelled(cancelToken);
      Duration? retryAfterDelay;
      try {
        final response = await _getFollowingTrustedRedirects(
          uri,
          cancelToken: cancelToken,
        );
        final status = response.statusCode;
        final bytes = await response
            .fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk))
            .timeout(requestTimeout);
        if (status == HttpStatus.ok) {
          return utf8.decode(bytes, allowMalformed: true);
        }
        if (status == HttpStatus.forbidden || status == HttpStatus.notFound) {
          throw HttpException('UbuWeb 拒绝或未找到页面（HTTP $status）', uri: uri);
        }
        final retryable =
            status == 429 ||
            status == 500 ||
            status == 502 ||
            status == 503 ||
            status == 504;
        if (!retryable || attempt == maxRetries) {
          throw HttpException('UbuWeb 返回异常状态码 HTTP $status', uri: uri);
        }
        if (status == 429) {
          retryAfterDelay = _parseRetryAfter(
            response.headers.value(HttpHeaders.retryAfterHeader),
          );
        }
      } on HttpRangeDownloadException {
        rethrow;
      } on HttpException catch (e) {
        if (e.message.contains('HTTP 403') ||
            e.message.contains('HTTP 404') ||
            e.message.contains('重定向') ||
            e.message.contains('可信域名')) {
          rethrow;
        }
        lastError = e;
        if (attempt == maxRetries) rethrow;
      } catch (e) {
        lastError = e;
        if (attempt == maxRetries) rethrow;
      }

      _checkNotCancelled(cancelToken);
      final backoff =
          retryAfterDelay ??
          Duration(
            milliseconds: retryBaseDelay.inMilliseconds * (1 << attempt),
          );
      await Future<void>.delayed(backoff);
    }
    throw lastError ?? StateError('UbuWeb 请求失败');
  }

  Future<HttpClientResponse> _getFollowingTrustedRedirects(
    Uri initialUri, {
    HttpRangeCancellationToken? cancelToken,
  }) async {
    var currentUri = initialUri;
    var hops = 0;

    while (true) {
      _checkNotCancelled(cancelToken);
      if (!isTrustedUrl(currentUri)) {
        throw HttpException(
          'UbuWeb 请求地址未通过可信域名校验：$currentUri',
          uri: currentUri,
        );
      }

      final request = await _httpClient
          .getUrl(currentUri)
          .timeout(requestTimeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      request.headers.set(HttpHeaders.acceptHeader, 'text/html,*/*');
      final response = await request.close().timeout(requestTimeout);

      final isRedirect =
          response.statusCode == HttpStatus.movedPermanently ||
          response.statusCode == HttpStatus.found ||
          response.statusCode == HttpStatus.seeOther ||
          response.statusCode == HttpStatus.temporaryRedirect ||
          response.statusCode == HttpStatus.permanentRedirect;

      if (!isRedirect) {
        return response;
      }

      final location = response.headers.value(HttpHeaders.locationHeader);
      await response.drain<void>();
      if (location == null || location.trim().isEmpty) {
        throw HttpException('UbuWeb 重定向缺少 Location 头', uri: currentUri);
      }
      hops++;
      if (hops > maxRedirects) {
        throw HttpException(
          'UbuWeb 重定向次数超过上限（$maxRedirects 次）',
          uri: currentUri,
        );
      }
      currentUri = currentUri.resolve(location.trim());
    }
  }

  @override
  Future<String> downloadTrack({
    required OpenAudioTrack track,
    OpenAudioDownloadProgress? onProgress,
    HttpRangeCancellationToken? cancelToken,
  }) async {
    _checkNotCancelled(cancelToken);
    final validatedUri = resolveDownloadUri(track);
    final root = await _downloadRootResolver();
    final safeFolder = _sanitizeSegment(track.releaseId);
    final safeName = _sanitizeSegment(track.fileName);
    final targetDir = Directory('$root/$kProviderId/$safeFolder');
    await targetDir.create(recursive: true);
    final destinationPath = '${targetDir.path}/$safeName';

    final result = await _downloader.download(
      uri: validatedUri,
      destinationPath: destinationPath,
      expectedBytes: track.sizeBytes,
      onProgress: onProgress == null
          ? null
          : (received, total) => onProgress(received, total),
      cancelToken: cancelToken,
      redirectValidator: isTrustedUrl,
      maxRedirects: maxRedirects,
    );
    return result.path;
  }

  void _checkNotCancelled(HttpRangeCancellationToken? cancelToken) {
    if (_disposed || cancelToken?.isCancelled == true) {
      throw const HttpRangeDownloadException('UbuWeb 请求已取消', isCancelled: true);
    }
  }

  static Duration? _parseRetryAfter(String? header) {
    if (header == null || header.trim().isEmpty) return null;
    final seconds = int.tryParse(header.trim());
    if (seconds != null && seconds >= 0) {
      return Duration(seconds: seconds.clamp(0, 5));
    }
    return null;
  }

  static String _cleanHtmlText(String raw) {
    return raw
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _extensionOf(String path) {
    final dot = path.lastIndexOf('.');
    if (dot < 0 || dot == path.length - 1) {
      return '';
    }
    return path.substring(dot + 1).toLowerCase();
  }

  static String _stripExtension(String name) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0) {
      return name;
    }
    return name.substring(0, dot);
  }

  static String _sanitizeSegment(String input) {
    final cleaned = input
        .replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_')
        .replaceAll(RegExp(r'\s+'), '_')
        .trim();
    return cleaned.isEmpty ? 'ubuweb_audio' : cleaned;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _httpClient.close(force: true);
  }
}
