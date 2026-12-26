import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../../core/network/http_range_downloader.dart';
import '../../domain/models/open_audio_models.dart';
import '../../domain/services/music_resource_provider.dart';
import '../../domain/services/open_audio_discovery_service.dart';

/// Official Wikimedia Commons public MediaWiki API audio provider.
///
/// Hardened with:
/// - Strict URL scheme and trusted Wikimedia host validation before returning
///   or downloading any resource.
/// - Manual redirect handling with hop caps and per-hop domain verification.
/// - Exponential backoff with `Retry-After` handling for 429/5xx/timeouts and
///   fail-fast diagnostics for 403/404.
/// - Cross-page pagination deduplication and strict `hasMore` termination.
/// - Cooperative cancellation via `dispose()` or [HttpRangeCancellationToken].
class WikimediaCommonsMusicProvider implements MusicResourceProvider {
  static const String kProviderId = 'wikimedia_commons';
  static const String _userAgent =
      'ElysiumPlayer/1.0 (Local-First Music Collector Client)';

  static const Set<String> _supportedAudioExtensions = <String>{
    'ogg',
    'oga',
    'flac',
    'wav',
    'mp3',
    'opus',
    'm4a',
  };

  static const Set<String> _trustedHostSuffixes = <String>{
    'wikimedia.org',
    'wikipedia.org',
  };

  final HttpClient _httpClient;
  late final HttpRangeDownloader _downloader;
  final Uri _apiUri;
  final Future<String> Function() _downloadRootResolver;
  final Duration requestTimeout;
  final int maxRetries;
  final Duration retryBaseDelay;
  final int maxRedirects;

  bool _disposed = false;
  final Map<String, Set<String>> _seenIdsByQuery = <String, Set<String>>{};

  WikimediaCommonsMusicProvider({
    HttpClient? httpClient,
    HttpRangeDownloader? downloader,
    Uri? apiUri,
    required Future<String> Function() downloadRootResolver,
    this.requestTimeout = const Duration(seconds: 20),
    this.maxRetries = 2,
    this.retryBaseDelay = const Duration(milliseconds: 300),
    this.maxRedirects = 5,
  }) : _httpClient = httpClient ?? HttpClient(),
       _apiUri = apiUri ?? Uri.https('commons.wikimedia.org', '/w/api.php'),
       _downloadRootResolver = downloadRootResolver {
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
  String get displayName => 'Wikimedia Commons';

  @override
  Set<MusicResourceKind> get supportedKinds => const <MusicResourceKind>{
    MusicResourceKind.audioFile,
    MusicResourceKind.track,
    MusicResourceKind.liveRecording,
    MusicResourceKind.radioRecording,
  };

  /// Validates that [uri] uses an allowed HTTP(S) protocol and resolves to a
  /// trusted Wikimedia host (or the configured custom `_apiUri` host).
  bool isTrustedUrl(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return false;

    final isCustomApiHost = host == _apiUri.host.toLowerCase();
    if (isCustomApiHost) {
      return scheme == 'https' || scheme == 'http';
    }
    if (scheme != 'https') {
      return false;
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
        'Wikimedia Commons 下载地址未通过可信域名校验：${track.downloadUri}',
        uri: track.downloadUri,
      );
    }
    return track.downloadUri;
  }

  static String buildSearchTerm(MusicResourceSearchQuery query) {
    final parts = <String>[];
    if (query.keyword.trim().isNotEmpty) {
      parts.add(query.keyword.trim());
    }
    final artist = (query.artist ?? '').trim();
    if (artist.isNotEmpty) {
      parts.add(artist);
    }
    final album = (query.album ?? '').trim();
    if (album.isNotEmpty) {
      parts.add(album);
    }
    final track = (query.track ?? '').trim();
    if (track.isNotEmpty) {
      parts.add(track);
    }
    if (parts.isEmpty) {
      parts.add(_presetTerm(query.preset));
    }
    parts.add('filetype:audio');
    return parts.join(' ');
  }

  static String _presetTerm(OpenAudioPreset preset) {
    switch (preset) {
      case OpenAudioPreset.experimentalNoise:
        return 'experimental electronic noise';
      case OpenAudioPreset.freeJazz:
        return 'jazz improvisation saxophone';
      case OpenAudioPreset.netlabels:
        return 'electronic ambient synthesizer';
      case OpenAudioPreset.tapeAvantGarde:
        return 'avant-garde electroacoustic tape';
      case OpenAudioPreset.krautNoWave:
        return 'post-punk synthesizer analog';
      case OpenAudioPreset.liveArchive:
        return 'live concert recording';
      case OpenAudioPreset.radioBroadcasts:
        return 'radio broadcast archive';
      case OpenAudioPreset.all:
        return 'music recording';
    }
  }

  @override
  Future<MusicSearchPage> searchResources(
    MusicResourceSearchQuery query, {
    HttpRangeCancellationToken? cancelToken,
  }) async {
    _checkNotCancelled(cancelToken);
    final page = query.page < 1 ? 1 : query.page;
    final pageSize = query.pageSize.clamp(1, 50);
    final offset = (page - 1) * pageSize;
    final searchTerm = buildSearchTerm(query);

    final uri = _apiUri.replace(
      queryParameters: <String, String>{
        'action': 'query',
        'format': 'json',
        'generator': 'search',
        'gsrnamespace': '6',
        'gsrsearch': searchTerm,
        'gsrlimit': '$pageSize',
        'gsroffset': '$offset',
        'prop': 'imageinfo',
        'iiprop': 'url|size|mime|extmetadata',
      },
    );

    final body = await _getWithRetry(uri, cancelToken: cancelToken);
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException catch (e) {
      throw FormatException('Wikimedia Commons API 返回了无效 JSON：${e.message}');
    }
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('Wikimedia Commons API 响应格式异常（非 JSON 对象）');
    }

    final queryObj = decoded['query'];
    final pagesObj = queryObj is Map<String, Object?>
        ? queryObj['pages']
        : null;
    final continueObj = decoded['continue'];
    final nextOffsetRaw = continueObj is Map<String, Object?>
        ? continueObj['gsroffset']
        : null;
    final nextOffset = nextOffsetRaw is int
        ? nextOffsetRaw
        : int.tryParse(nextOffsetRaw?.toString() ?? '');

    if (pagesObj is! Map<String, Object?> || pagesObj.isEmpty) {
      return MusicSearchPage(
        releases: const <OpenAudioRelease>[],
        page: page,
        hasMore: false,
      );
    }

    final queryKey = '$searchTerm::$pageSize';
    if (page == 1) {
      _seenIdsByQuery[queryKey] = <String>{};
    }
    final seenAcrossPages = _seenIdsByQuery.putIfAbsent(
      queryKey,
      () => <String>{},
    );
    final seenInPage = <String>{};
    final releases = <OpenAudioRelease>[];

    for (final entry in pagesObj.values) {
      if (entry is! Map<String, Object?>) {
        continue;
      }
      final rawTitle = (entry['title'] as String? ?? '').trim();
      final imageInfoList = entry['imageinfo'];
      if (imageInfoList is! List || imageInfoList.isEmpty) {
        continue;
      }
      final info = imageInfoList.first;
      if (info is! Map<String, Object?>) {
        continue;
      }
      final urlRaw = (info['url'] as String? ?? '').trim();
      final mime = (info['mime'] as String? ?? '').toLowerCase();
      final uriParsed = Uri.tryParse(urlRaw);
      if (uriParsed == null || !isTrustedUrl(uriParsed)) {
        continue;
      }

      final fileName = rawTitle.startsWith('File:')
          ? rawTitle.substring(5).trim()
          : (uriParsed.pathSegments.isNotEmpty
                ? Uri.decodeComponent(uriParsed.pathSegments.last)
                : rawTitle);
      final ext = _extensionOf(fileName);
      if (!mime.startsWith('audio/') &&
          !_supportedAudioExtensions.contains(ext)) {
        continue;
      }

      final extMeta = info['extmetadata'] is Map<String, Object?>
          ? info['extmetadata'] as Map<String, Object?>
          : const <String, Object?>{};
      final artist = _stripHtml(_metaValue(extMeta, 'Artist'));
      final description = _stripHtml(_metaValue(extMeta, 'ImageDescription'));
      final dateStr = _stripHtml(_metaValue(extMeta, 'DateTimeOriginal'));
      final yearMatch = RegExp(r'\b(19|20)\d{2}\b').firstMatch(dateStr);
      final descriptionUrl = (info['descriptionurl'] as String? ?? '').trim();
      final sizeBytes = (info['size'] as num?)?.toInt();

      final cleanTitle = _stripExtension(fileName).replaceAll('_', ' ').trim();
      final pageId = entry['pageid']?.toString() ?? fileName;
      final id = '$kProviderId:$pageId';
      if (!seenInPage.add(id) || !seenAcrossPages.add(id)) {
        continue;
      }

      final parsedDescUrl = Uri.tryParse(descriptionUrl);
      final safeSourceUrl =
          (parsedDescUrl != null && isTrustedUrl(parsedDescUrl))
          ? parsedDescUrl
          : uriParsed;

      releases.add(
        OpenAudioRelease(
          id: id,
          title: cleanTitle.isEmpty ? fileName : cleanTitle,
          creator: artist.isEmpty ? 'Wikimedia Commons' : artist,
          description: description,
          year: yearMatch?.group(0) ?? '',
          downloads: 0,
          sourceName: displayName,
          providerId: kProviderId,
          kind: MusicResourceKind.audioFile,
          sourceUrl: safeSourceUrl,
          extraMetadata: <String, Object?>{
            'downloadUrl': urlRaw,
            'fileName': fileName,
            'format': ext.isEmpty ? 'ogg' : ext,
            'sizeBytes': ?sizeBytes,
            'mime': mime,
          },
        ),
      );
    }

    final hasMore =
        nextOffset != null && nextOffset > offset && releases.isNotEmpty;

    return MusicSearchPage(releases: releases, page: page, hasMore: hasMore);
  }

  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(
    OpenAudioRelease release,
  ) async {
    final downloadUrl = (release.extraMetadata['downloadUrl'] as String? ?? '')
        .trim();
    final downloadUri = Uri.tryParse(downloadUrl);
    if (downloadUri == null || !isTrustedUrl(downloadUri)) {
      return const <OpenAudioTrack>[];
    }
    final fileName =
        (release.extraMetadata['fileName'] as String? ?? '${release.title}.ogg')
            .trim();
    final format = (release.extraMetadata['format'] as String? ?? 'ogg')
        .toLowerCase();
    final sizeBytes = (release.extraMetadata['sizeBytes'] as num?)?.toInt();

    return <OpenAudioTrack>[
      OpenAudioTrack(
        releaseId: release.id,
        fileName: fileName,
        title: release.title,
        artist: release.creator,
        album: 'Wikimedia Commons',
        format: format,
        sizeBytes: sizeBytes,
        downloadUri: downloadUri,
        providerId: kProviderId,
        sourceUrl: release.sourceUrl,
      ),
    ];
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

  Future<String> _getWithRetry(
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
        final text = await response
            .transform(utf8.decoder)
            .join()
            .timeout(requestTimeout);
        if (status == HttpStatus.ok) {
          return text;
        }
        // Fail fast on client errors (403, 404, etc. except 429).
        if (status == HttpStatus.forbidden || status == HttpStatus.notFound) {
          throw HttpException(
            'Wikimedia Commons 拒绝或未找到资源（HTTP $status）',
            uri: uri,
          );
        }
        final retryable =
            status == 429 ||
            status == 500 ||
            status == 502 ||
            status == 503 ||
            status == 504;
        if (!retryable || attempt == maxRetries) {
          throw HttpException(
            'Wikimedia Commons 返回异常状态码 HTTP $status',
            uri: uri,
          );
        }
        if (status == 429) {
          retryAfterDelay = _parseRetryAfter(
            response.headers.value(HttpHeaders.retryAfterHeader),
          );
        }
      } on HttpRangeDownloadException {
        rethrow;
      } on HttpException catch (e) {
        // Non-retryable client or redirect errors should fail immediately.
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
        if (attempt == maxRetries) {
          rethrow;
        }
      }

      _checkNotCancelled(cancelToken);
      final backoff =
          retryAfterDelay ??
          Duration(
            milliseconds: retryBaseDelay.inMilliseconds * (1 << attempt),
          );
      await Future<void>.delayed(backoff);
    }
    throw lastError ?? StateError('Wikimedia Commons 请求失败');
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
          'Wikimedia Commons 请求地址未通过可信域名校验：$currentUri',
          uri: currentUri,
        );
      }

      final request = await _httpClient
          .getUrl(currentUri)
          .timeout(requestTimeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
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
        throw HttpException(
          'Wikimedia Commons 重定向缺少 Location 头',
          uri: currentUri,
        );
      }
      hops++;
      if (hops > maxRedirects) {
        throw HttpException(
          'Wikimedia Commons 重定向次数超过上限（$maxRedirects 次）',
          uri: currentUri,
        );
      }
      currentUri = currentUri.resolve(location.trim());
    }
  }

  void _checkNotCancelled(HttpRangeCancellationToken? cancelToken) {
    if (_disposed || cancelToken?.isCancelled == true) {
      throw const HttpRangeDownloadException(
        'Wikimedia Commons 请求已取消',
        isCancelled: true,
      );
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

  static String _metaValue(Map<String, Object?> meta, String key) {
    final entry = meta[key];
    if (entry is Map<String, Object?>) {
      return (entry['value'] as String? ?? '').trim();
    }
    return '';
  }

  static String _stripHtml(String input) {
    return input
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _extensionOf(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) {
      return '';
    }
    return name.substring(dot + 1).toLowerCase();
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
    return cleaned.isEmpty ? 'audio_item' : cleaned;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _httpClient.close(force: true);
  }
}
