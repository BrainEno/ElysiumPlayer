import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../../core/network/http_range_downloader.dart';
import '../../domain/models/open_audio_models.dart';
import '../../domain/services/music_resource_provider.dart';
import '../../domain/services/open_audio_discovery_service.dart';

/// Official Wikimedia Commons public MediaWiki API audio provider.
///
/// Discovers openly licensed audio recordings (OGG, FLAC, WAV, MP3, Opus)
/// including historical recordings, field recordings, electroacoustic/avant-garde
/// works, and spoken/sound-art archives, with full source-page provenance and
/// resumable HTTP Range downloads.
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

  final HttpClient _httpClient;
  late final HttpRangeDownloader _downloader;
  final Uri _apiUri;
  final Future<String> Function() _downloadRootResolver;
  final Duration requestTimeout;
  final int maxRetries;

  WikimediaCommonsMusicProvider({
    HttpClient? httpClient,
    HttpRangeDownloader? downloader,
    Uri? apiUri,
    required Future<String> Function() downloadRootResolver,
    this.requestTimeout = const Duration(seconds: 20),
    this.maxRetries = 2,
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

  @override
  Uri resolveDownloadUri(OpenAudioTrack track) => track.downloadUri;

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
    MusicResourceSearchQuery query,
  ) async {
    final page = query.page < 1 ? 1 : query.page;
    final pageSize = query.pageSize.clamp(1, 50);
    final offset = (page - 1) * pageSize;

    final uri = _apiUri.replace(
      queryParameters: <String, String>{
        'action': 'query',
        'format': 'json',
        'generator': 'search',
        'gsrnamespace': '6',
        'gsrsearch': buildSearchTerm(query),
        'gsrlimit': '$pageSize',
        'gsroffset': '$offset',
        'prop': 'imageinfo',
        'iiprop': 'url|size|mime|extmetadata',
      },
    );

    final body = await _getWithRetry(uri);
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, Object?>) {
      return MusicSearchPage(
        releases: const <OpenAudioRelease>[],
        page: page,
        hasMore: false,
      );
    }

    final queryObj = decoded['query'];
    final pagesObj = queryObj is Map<String, Object?>
        ? queryObj['pages']
        : null;
    final continueObj = decoded['continue'];
    final hasMore =
        continueObj is Map<String, Object?> &&
        continueObj.containsKey('gsroffset');

    if (pagesObj is! Map<String, Object?>) {
      return MusicSearchPage(
        releases: const <OpenAudioRelease>[],
        page: page,
        hasMore: false,
      );
    }

    final releases = <OpenAudioRelease>[];
    final seen = <String>{};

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
      if (uriParsed == null) {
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
      if (!seen.add(id)) {
        continue;
      }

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
          sourceUrl: Uri.tryParse(
            descriptionUrl.isEmpty ? urlRaw : descriptionUrl,
          ),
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

    return MusicSearchPage(releases: releases, page: page, hasMore: hasMore);
  }

  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(
    OpenAudioRelease release,
  ) async {
    final downloadUrl = (release.extraMetadata['downloadUrl'] as String? ?? '')
        .trim();
    final downloadUri = Uri.tryParse(downloadUrl);
    if (downloadUri == null) {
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
  }) async {
    final root = await _downloadRootResolver();
    final safeFolder = _sanitizeSegment(track.releaseId);
    final safeName = _sanitizeSegment(track.fileName);
    final targetDir = Directory('$root/$kProviderId/$safeFolder');
    await targetDir.create(recursive: true);
    final destinationPath = '${targetDir.path}/$safeName';

    final result = await _downloader.download(
      uri: resolveDownloadUri(track),
      destinationPath: destinationPath,
      expectedBytes: track.sizeBytes,
      onProgress: onProgress == null
          ? null
          : (received, total) => onProgress(received, total),
    );
    return result.path;
  }

  Future<String> _getWithRetry(Uri uri) async {
    Object? lastError;
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        final request = await _httpClient.getUrl(uri).timeout(requestTimeout);
        request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
        request.headers.set(HttpHeaders.acceptHeader, 'application/json');
        final response = await request.close().timeout(requestTimeout);
        final text = await response
            .transform(utf8.decoder)
            .join()
            .timeout(requestTimeout);
        if (response.statusCode == HttpStatus.ok) {
          return text;
        }
        final retryable =
            response.statusCode == 429 ||
            response.statusCode == 502 ||
            response.statusCode == 503 ||
            response.statusCode == 504;
        if (!retryable || attempt == maxRetries) {
          throw HttpException(
            'Wikimedia Commons returned HTTP ${response.statusCode}',
            uri: uri,
          );
        }
      } catch (e) {
        lastError = e;
        if (attempt == maxRetries) {
          rethrow;
        }
      }
      await Future<void>.delayed(Duration(milliseconds: 300 * (attempt + 1)));
    }
    throw lastError ?? StateError('Wikimedia Commons request failed');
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
    _httpClient.close(force: true);
  }
}
