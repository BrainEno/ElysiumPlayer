import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../../../core/network/http_range_downloader.dart';
import '../../domain/models/open_audio_models.dart';
import '../../domain/services/music_resource_provider.dart';
import '../../domain/services/open_audio_discovery_service.dart';

/// Queries and downloads audio releases from Internet Archive (`archive.org`)
/// official public JSON endpoints, implementing both [MusicResourceProvider]
/// and [OpenAudioDiscoveryService].
class InternetArchiveAudioService
    implements OpenAudioDiscoveryService, MusicResourceProvider {
  static const String kProviderId = 'internet_archive';
  static const String _userAgent =
      'ElysiumPlayer/1.0 (Local-First Music Collector Client)';
  static const Set<String> _supportedAudioExtensions = <String>{
    'mp3',
    'flac',
    'ogg',
    'opus',
    'wav',
    'm4a',
    'aac',
    'aiff',
    'aif',
    'alac',
    'wma',
    'wv',
    'ape',
  };

  final HttpClient _httpClient;
  final Directory? downloadRoot;
  final Uri _baseUri;
  final Duration requestTimeout;
  final int maxRetries;
  final Duration retryBaseDelay;

  InternetArchiveAudioService({
    HttpClient? httpClient,
    this.downloadRoot,
    Uri? baseUri,
    this.requestTimeout = const Duration(seconds: 20),
    this.maxRetries = 2,
    this.retryBaseDelay = const Duration(milliseconds: 350),
  }) : _httpClient = httpClient ?? HttpClient(),
       _baseUri = baseUri ?? Uri.https('archive.org') {
    _httpClient.connectionTimeout = const Duration(seconds: 15);
  }

  @override
  String get providerId => kProviderId;

  @override
  String get displayName => 'Internet Archive';

  @override
  List<MusicResourceProvider> get downloadableProviders =>
      <MusicResourceProvider>[this];

  @override
  Set<MusicResourceKind> get supportedKinds => const <MusicResourceKind>{
    MusicResourceKind.album,
    MusicResourceKind.track,
    MusicResourceKind.compilation,
    MusicResourceKind.liveRecording,
    MusicResourceKind.demo,
    MusicResourceKind.radioRecording,
    MusicResourceKind.podcast,
  };

  @override
  List<MusicProviderSummary> get availableProviders => <MusicProviderSummary>[
    MusicProviderSummary(
      providerId: providerId,
      displayName: displayName,
      supportedKinds: supportedKinds,
    ),
  ];

  @override
  Uri resolveDownloadUri(OpenAudioTrack track) => track.downloadUri;

  Uri _endpoint(String path, [Map<String, dynamic>? queryParameters]) {
    return _baseUri.replace(path: path, queryParameters: queryParameters);
  }

  static String _sanitizeTerm(String raw) =>
      raw.trim().replaceAll('"', '').replaceAll(RegExp(r'\s+'), ' ');

  static String buildSearchQuery({
    required String query,
    required OpenAudioPreset preset,
  }) {
    return buildAdvancedSearchQuery(
      MusicResourceSearchQuery(keyword: query, preset: preset),
    );
  }

  static String buildAdvancedSearchQuery(MusicResourceSearchQuery query) {
    final parts = <String>['mediatype:audio'];
    if (query.preset.queryExpression.isNotEmpty) {
      parts.add(query.preset.queryExpression);
    }

    final kindExpr = _kindQueryExpression(query.kind);
    if (kindExpr != null) {
      parts.add(kindExpr);
    }

    final keyword = _sanitizeTerm(query.keyword);
    if (keyword.isNotEmpty) {
      parts.add(
        '(title:("$keyword") OR creator:("$keyword") OR subject:("$keyword") OR description:("$keyword"))',
      );
    }

    final artist = _sanitizeTerm(query.artist ?? '');
    if (artist.isNotEmpty) {
      parts.add('creator:("$artist")');
    }

    final album = _sanitizeTerm(query.album ?? '');
    if (album.isNotEmpty) {
      parts.add('title:("$album")');
    }

    final track = _sanitizeTerm(query.track ?? '');
    if (track.isNotEmpty) {
      parts.add('(title:("$track") OR description:("$track"))');
    }

    return parts.join(' AND ');
  }

  static String? _kindQueryExpression(MusicResourceKind? kind) {
    switch (kind) {
      case MusicResourceKind.liveRecording:
        return '(collection:etree OR subject:"live" OR subject:"concert")';
      case MusicResourceKind.radioRecording:
        return '(collection:radio OR subject:"radio" OR subject:"broadcast")';
      case MusicResourceKind.podcast:
        return '(collection:podcasts OR subject:"podcast")';
      case MusicResourceKind.demo:
        return '(subject:"demo" OR title:"demo")';
      case MusicResourceKind.compilation:
        return '(subject:"compilation" OR title:"compilation")';
      default:
        return null;
    }
  }

  @override
  Future<List<OpenAudioRelease>> search({
    String query = '',
    OpenAudioPreset preset = OpenAudioPreset.experimentalNoise,
    int page = 1,
    int pageSize = 24,
  }) async {
    final result = await searchResources(
      MusicResourceSearchQuery(
        keyword: query,
        preset: preset,
        page: page,
        pageSize: pageSize,
      ),
    );
    return result.releases;
  }

  @override
  Future<MusicSearchPage> searchResources(
    MusicResourceSearchQuery query,
  ) async {
    final q = buildAdvancedSearchQuery(query);
    final uri = _endpoint('/advancedsearch.php', <String, dynamic>{
      'q': q,
      'fl[]': const <String>[
        'identifier',
        'title',
        'creator',
        'year',
        'description',
        'downloads',
        'licenseurl',
        'collection',
        'subject',
      ],
      'sort[]': 'downloads desc',
      'rows': '${query.pageSize}',
      'page': '${query.page}',
      'output': 'json',
    });

    final decoded = await _getJsonWithRetry(uri);
    final response = decoded['response'];
    if (response is! Map) {
      return MusicSearchPage(
        releases: const <OpenAudioRelease>[],
        page: query.page,
        hasMore: false,
      );
    }
    final docs = response['docs'];
    if (docs is! List) {
      return MusicSearchPage(
        releases: const <OpenAudioRelease>[],
        page: query.page,
        hasMore: false,
      );
    }

    final numFound = _parseInt(response['numFound']);
    final seenIds = <String>{};
    final releases = <OpenAudioRelease>[];
    for (final raw in docs) {
      if (raw is! Map) continue;
      final id = _firstString(raw['identifier']);
      if (id == null || id.isEmpty || !seenIds.add(id.toLowerCase())) continue;
      final title = _firstString(raw['title']) ?? id;
      final collections = _stringList(raw['collection']);
      final subjects = _stringList(raw['subject']);
      final inferredKind = _inferKind(
        requested: query.kind,
        collections: collections,
        subjects: subjects,
        title: title,
      );
      releases.add(
        OpenAudioRelease(
          id: id,
          title: title,
          creator: _firstString(raw['creator']),
          year: _firstString(raw['year']),
          description: _firstString(raw['description']),
          downloads: _parseInt(raw['downloads']) ?? 0,
          licenseUrl: _firstString(raw['licenseurl']),
          artworkUri: _endpoint('/services/img/$id'),
          sourceName: displayName,
          providerId: providerId,
          kind: inferredKind,
          sourceUrl: _endpoint('/details/$id'),
          extraMetadata: <String, Object?>{
            if (collections.isNotEmpty) 'collections': collections,
            if (subjects.isNotEmpty) 'subjects': subjects,
          },
        ),
      );
    }

    final hasMore = numFound != null
        ? (query.page * query.pageSize) < numFound
        : docs.length >= query.pageSize;

    return MusicSearchPage(
      releases: List<OpenAudioRelease>.unmodifiable(releases),
      page: query.page,
      hasMore: hasMore,
    );
  }

  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(
    OpenAudioRelease release,
  ) async {
    final uri = _endpoint('/metadata/${release.id}');
    final decoded = await _getJsonWithRetry(uri);
    final files = decoded['files'];
    if (files is! List) return const <OpenAudioTrack>[];

    final tracks = <OpenAudioTrack>[];
    for (final raw in files) {
      if (raw is! Map) continue;
      final name = _firstString(raw['name']);
      if (name == null || name.isEmpty) continue;
      final ext = _extensionOf(name);
      if (ext == null || !_supportedAudioExtensions.contains(ext)) continue;

      final title = _firstString(raw['title']) ?? _baseName(name);
      final artist = _firstString(raw['artist']) ?? release.creator;
      final album = _firstString(raw['album']) ?? release.title;
      final sizeBytes = _parseInt(raw['size']);
      final duration = _parseDuration(raw['length']);
      final encodedSegments = name
          .split('/')
          .where((segment) => segment.isNotEmpty)
          .toList(growable: false);
      final downloadUri = _endpoint(
        '/download/${release.id}/${encodedSegments.map(Uri.encodeComponent).join('/')}',
      );

      tracks.add(
        OpenAudioTrack(
          releaseId: release.id,
          fileName: name,
          title: title,
          artist: artist,
          album: album,
          format: ext,
          sizeBytes: sizeBytes,
          duration: duration,
          downloadUri: downloadUri,
          providerId: providerId,
          kind: release.kind == MusicResourceKind.liveRecording
              ? MusicResourceKind.liveRecording
              : MusicResourceKind.track,
          sourceUrl: release.sourceUrl ?? _endpoint('/details/${release.id}'),
          extraMetadata: <String, Object?>{
            if (_firstString(raw['format']) != null)
              'iaFormat': _firstString(raw['format']),
            if (_firstString(raw['md5']) != null)
              'md5': _firstString(raw['md5']),
          },
        ),
      );
    }

    tracks.sort((a, b) => a.fileName.compareTo(b.fileName));
    return List<OpenAudioTrack>.unmodifiable(tracks);
  }

  @override
  Future<String> downloadTrack({
    required OpenAudioTrack track,
    OpenAudioDownloadProgress? onProgress,
  }) async {
    final root = await _resolveDownloadRoot();
    final releaseDir = Directory(
      '${root.path}${Platform.pathSeparator}${_safeSegment(track.releaseId)}',
    );
    await releaseDir.create(recursive: true);

    final leafName = track.fileName.split('/').last;
    final safeFileName = _safeFileName(leafName, fallbackFormat: track.format);
    final destinationPath =
        '${releaseDir.path}${Platform.pathSeparator}$safeFileName';

    final downloader = HttpRangeDownloader(
      httpClient: _httpClient,
      requestTimeout: requestTimeout,
    );
    try {
      final result = await downloader.download(
        uri: resolveDownloadUri(track),
        destinationPath: destinationPath,
        headers: const <String, String>{
          HttpHeaders.userAgentHeader: _userAgent,
        },
        expectedBytes: track.sizeBytes,
        onProgress: onProgress,
      );
      return result.path;
    } on HttpRangeDownloadException catch (error) {
      throw HttpException(error.message, uri: error.uri ?? track.downloadUri);
    }
  }

  @override
  Future<void> dispose() async {
    _httpClient.close(force: true);
  }

  Future<Map<String, dynamic>> _getJsonWithRetry(Uri uri) async {
    Object? lastError;
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        return await _getJson(uri);
      } on HttpException catch (error) {
        lastError = error;
        final retryable =
            error.message.contains('HTTP 429') ||
            error.message.contains('HTTP 502') ||
            error.message.contains('HTTP 503') ||
            error.message.contains('HTTP 504');
        if (!retryable || attempt == maxRetries) rethrow;
      } on SocketException catch (error) {
        lastError = error;
        if (attempt == maxRetries) rethrow;
      } on TimeoutException catch (error) {
        lastError = error;
        if (attempt == maxRetries) rethrow;
      }
      await Future<void>.delayed(retryBaseDelay * (attempt + 1));
    }
    throw lastError ?? HttpException('请求失败', uri: uri);
  }

  Future<Map<String, dynamic>> _getJson(Uri uri) async {
    final request = await _httpClient.getUrl(uri).timeout(requestTimeout);
    request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close().timeout(requestTimeout);
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw HttpException('请求失败，HTTP ${response.statusCode}', uri: uri);
    }
    final body = await utf8.decoder
        .bind(response)
        .join()
        .timeout(requestTimeout);
    final decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('开放音频接口返回格式异常');
    }
    return Map<String, dynamic>.from(decoded);
  }

  Future<Directory> _resolveDownloadRoot() async {
    if (downloadRoot != null) {
      await downloadRoot!.create(recursive: true);
      return downloadRoot!;
    }
    final support = await getApplicationSupportDirectory();
    final dir = Directory(
      '${support.path}${Platform.pathSeparator}LyricForge${Platform.pathSeparator}OpenAudioDownloads',
    );
    await dir.create(recursive: true);
    return dir;
  }

  static MusicResourceKind _inferKind({
    required MusicResourceKind? requested,
    required List<String> collections,
    required List<String> subjects,
    required String title,
  }) {
    if (requested != null) return requested;
    final lowerCollections = collections.map((e) => e.toLowerCase()).toSet();
    final lowerSubjects = subjects.map((e) => e.toLowerCase()).join(' ');
    final lowerTitle = title.toLowerCase();
    if (lowerCollections.contains('etree') || lowerSubjects.contains('live')) {
      return MusicResourceKind.liveRecording;
    }
    if (lowerCollections.contains('podcasts') ||
        lowerSubjects.contains('podcast')) {
      return MusicResourceKind.podcast;
    }
    if (lowerCollections.contains('radio') ||
        lowerSubjects.contains('radio') ||
        lowerSubjects.contains('broadcast')) {
      return MusicResourceKind.radioRecording;
    }
    if (lowerTitle.contains('demo') || lowerSubjects.contains('demo')) {
      return MusicResourceKind.demo;
    }
    if (lowerTitle.contains('compilation') ||
        lowerSubjects.contains('compilation')) {
      return MusicResourceKind.compilation;
    }
    return MusicResourceKind.album;
  }

  static List<String> _stringList(Object? value) {
    if (value is String && value.trim().isNotEmpty) {
      return <String>[value.trim()];
    }
    if (value is List) {
      return value
          .whereType<String>()
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
    }
    return const <String>[];
  }

  static String? _firstString(Object? value) {
    if (value is String) {
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }
    if (value is num) return value.toString();
    if (value is List && value.isNotEmpty) {
      return _firstString(value.first);
    }
    return null;
  }

  static int? _parseInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  static Duration? _parseDuration(Object? value) {
    final text = _firstString(value);
    if (text == null) return null;
    final asDouble = double.tryParse(text);
    if (asDouble != null && asDouble > 0) {
      return Duration(milliseconds: (asDouble * 1000).round());
    }
    final parts = text.split(':').map(int.tryParse).toList(growable: false);
    if (parts.any((p) => p == null)) return null;
    if (parts.length == 2) {
      return Duration(minutes: parts[0]!, seconds: parts[1]!);
    }
    if (parts.length == 3) {
      return Duration(hours: parts[0]!, minutes: parts[1]!, seconds: parts[2]!);
    }
    return null;
  }

  static String? _extensionOf(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot <= 0 || dot == fileName.length - 1) return null;
    return fileName.substring(dot + 1).toLowerCase();
  }

  static String _baseName(String fileName) {
    final leaf = fileName.split('/').last;
    final dot = leaf.lastIndexOf('.');
    return dot > 0 ? leaf.substring(0, dot) : leaf;
  }

  static String _safeSegment(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return cleaned.isEmpty ? 'release' : cleaned;
  }

  static String _safeFileName(String raw, {required String fallbackFormat}) {
    final cleaned = raw
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .trim();
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
      return 'track.$fallbackFormat';
    }
    return cleaned;
  }
}
