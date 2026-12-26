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
/// Parses the public directory index (`index.html`) and artist pages for direct
/// public audio links (`.mp3`, `.ogg`, `.flac`, `.wav`) with full source-page
/// provenance and resumable HTTP Range downloads.
class UbuWebSoundMusicProvider implements MusicResourceProvider {
  static const String kProviderId = 'ubuweb_sound';
  static const String _userAgent =
      'ElysiumPlayer/1.0 (Local-First Music Collector Client)';

  static final RegExp _anchorRegex = RegExp(
    r'''<a\s+[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>''',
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

  final HttpClient _httpClient;
  late final HttpRangeDownloader _downloader;
  final Uri _baseUri;
  final Future<String> Function() _downloadRootResolver;
  final Duration requestTimeout;

  List<OpenAudioRelease>? _cachedDirectory;

  UbuWebSoundMusicProvider({
    HttpClient? httpClient,
    HttpRangeDownloader? downloader,
    Uri? baseUri,
    required Future<String> Function() downloadRootResolver,
    this.requestTimeout = const Duration(seconds: 20),
  }) : _httpClient = httpClient ?? HttpClient(),
       _baseUri = baseUri ?? Uri.https('ubu.com', '/sound/'),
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
  String get displayName => 'UbuWeb Sound';

  @override
  Set<MusicResourceKind> get supportedKinds => const <MusicResourceKind>{
    MusicResourceKind.audioFile,
    MusicResourceKind.album,
    MusicResourceKind.liveRecording,
    MusicResourceKind.demo,
  };

  @override
  Uri resolveDownloadUri(OpenAudioTrack track) => track.downloadUri;

  @override
  Future<MusicSearchPage> searchResources(
    MusicResourceSearchQuery query,
  ) async {
    final directory = await _loadDirectory();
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
    OpenAudioRelease release,
  ) async {
    final pageUri = release.sourceUrl;
    if (pageUri == null) {
      return const <OpenAudioTrack>[];
    }

    final html = await _getHtml(pageUri);
    return parseArtistPageTracks(
      html: html,
      pageUri: pageUri,
      release: release,
    );
  }

  /// Parses direct public audio links from an UbuWeb artist sound page.
  static List<OpenAudioTrack> parseArtistPageTracks({
    required String html,
    required Uri pageUri,
    required OpenAudioRelease release,
  }) {
    final tracks = <OpenAudioTrack>[];
    final seenUrls = <String>{};

    for (final match in _anchorRegex.allMatches(html)) {
      final rawHref = (match.group(1) ?? '').trim();
      if (rawHref.isEmpty || rawHref.startsWith('#')) {
        continue;
      }
      final resolved = pageUri.resolve(rawHref);
      final ext = _extensionOf(resolved.path);
      if (!_audioExtensions.contains(ext)) {
        continue;
      }
      if (!seenUrls.add(resolved.toString())) {
        continue;
      }

      final fileName = resolved.pathSegments.isNotEmpty
          ? Uri.decodeComponent(resolved.pathSegments.last)
          : 'track_${tracks.length + 1}.$ext';
      final label = _cleanHtmlText(match.group(2) ?? '');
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

    return tracks;
  }

  /// Parses the UbuWeb Sound directory `index.html` into release entries.
  static List<OpenAudioRelease> parseDirectoryHtml({
    required String html,
    required Uri baseUri,
  }) {
    final items = <OpenAudioRelease>[];
    final seenUrls = <String>{};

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
      final lowerHref = rawHref.toLowerCase();
      if (!lowerHref.endsWith('.html') && !lowerHref.endsWith('.htm')) {
        continue;
      }
      if (lowerHref.contains('index.html') ||
          lowerHref.startsWith('../') ||
          lowerHref.startsWith('/')) {
        continue;
      }

      final resolved = baseUri.resolve(rawHref);
      if (!seenUrls.add(resolved.toString())) {
        continue;
      }

      final slug = rawHref.replaceAll(
        RegExp(r'\.html?$', caseSensitive: false),
        '',
      );
      items.add(
        OpenAudioRelease(
          id: '$kProviderId:$slug',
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

  Future<List<OpenAudioRelease>> _loadDirectory() async {
    final cached = _cachedDirectory;
    if (cached != null) {
      return cached;
    }
    final indexUri = _baseUri.resolve('index.html');
    final html = await _getHtml(indexUri);
    final parsed = parseDirectoryHtml(html: html, baseUri: _baseUri);
    _cachedDirectory = parsed;
    return parsed;
  }

  Future<String> _getHtml(Uri uri) async {
    final request = await _httpClient.getUrl(uri).timeout(requestTimeout);
    request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
    request.headers.set(HttpHeaders.acceptHeader, 'text/html,*/*');
    final response = await request.close().timeout(requestTimeout);
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException(
        'UbuWeb returned HTTP ${response.statusCode}',
        uri: uri,
      );
    }
    final bytes = await response.fold<List<int>>(
      <int>[],
      (acc, chunk) => acc..addAll(chunk),
    );
    return utf8.decode(bytes, allowMalformed: true);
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

  static String _cleanHtmlText(String raw) {
    return raw
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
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
    _httpClient.close(force: true);
  }
}
