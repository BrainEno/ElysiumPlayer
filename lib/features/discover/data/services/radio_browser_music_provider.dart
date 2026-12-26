import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../domain/models/open_audio_models.dart';
import '../../domain/services/music_resource_provider.dart';
import '../../domain/services/open_audio_discovery_service.dart';

/// Community-maintained public Radio Browser (`radio-browser.info`) provider
/// for independent, experimental, free-jazz, college, and underground internet
/// radio stations.
///
/// Stations are live audio streams (`MusicResourceKind.radioRecording`) that
/// can be previewed/played directly in ElysiumPlayer; offline file downloads
/// are explicitly reported as unsupported for unbounded live streams.
class RadioBrowserMusicProvider implements MusicResourceProvider {
  static const String kProviderId = 'radio_browser';
  static const String _userAgent =
      'ElysiumPlayer/1.0 (Local-First Music Collector Client)';

  final HttpClient _httpClient;
  final Uri _baseUri;
  final Duration requestTimeout;

  RadioBrowserMusicProvider({
    HttpClient? httpClient,
    Uri? baseUri,
    this.requestTimeout = const Duration(seconds: 15),
  }) : _httpClient = httpClient ?? HttpClient(),
       _baseUri = baseUri ?? Uri.https('de1.api.radio-browser.info') {
    _httpClient.connectionTimeout = const Duration(seconds: 12);
  }

  @override
  String get providerId => kProviderId;

  @override
  String get displayName => 'Radio Browser 电台';

  @override
  Set<MusicResourceKind> get supportedKinds => const <MusicResourceKind>{
    MusicResourceKind.radioRecording,
  };

  @override
  Uri resolveDownloadUri(OpenAudioTrack track) => track.downloadUri;

  static String _tagForPreset(OpenAudioPreset preset) {
    switch (preset) {
      case OpenAudioPreset.experimentalNoise:
        return 'experimental';
      case OpenAudioPreset.freeJazz:
        return 'jazz';
      case OpenAudioPreset.netlabels:
        return 'indie';
      case OpenAudioPreset.tapeAvantGarde:
        return 'avant-garde';
      case OpenAudioPreset.krautNoWave:
        return 'post-punk';
      case OpenAudioPreset.liveArchive:
        return 'live';
      case OpenAudioPreset.radioBroadcasts:
        return 'underground';
      case OpenAudioPreset.all:
        return '';
    }
  }

  @override
  Future<MusicSearchPage> searchResources(
    MusicResourceSearchQuery query,
  ) async {
    if (query.kind != null && !supportedKinds.contains(query.kind)) {
      return MusicSearchPage(
        releases: const <OpenAudioRelease>[],
        page: query.page,
        hasMore: false,
      );
    }

    final offset = (query.page - 1) * query.pageSize;
    final params = <String, String>{
      'hidebroken': 'true',
      'order': 'clickcount',
      'reverse': 'true',
      'offset': '$offset',
      'limit': '${query.pageSize}',
    };

    final keyword = <String>[
      query.keyword.trim(),
      if (query.artist?.trim().isNotEmpty == true) query.artist!.trim(),
      if (query.album?.trim().isNotEmpty == true) query.album!.trim(),
      if (query.track?.trim().isNotEmpty == true) query.track!.trim(),
    ].where((s) => s.isNotEmpty).join(' ');

    if (keyword.isNotEmpty) {
      params['name'] = keyword;
    }
    final tag = _tagForPreset(query.preset);
    if (tag.isNotEmpty && keyword.isEmpty) {
      params['tag'] = tag;
    }

    final uri = _baseUri.replace(
      path: '/json/stations/search',
      queryParameters: params,
    );

    final request = await _httpClient.getUrl(uri).timeout(requestTimeout);
    request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close().timeout(requestTimeout);
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw HttpException(
        'Radio Browser 请求失败，HTTP ${response.statusCode}',
        uri: uri,
      );
    }

    final body = await utf8.decoder
        .bind(response)
        .join()
        .timeout(requestTimeout);
    final decoded = jsonDecode(body);
    if (decoded is! List) {
      return MusicSearchPage(
        releases: const <OpenAudioRelease>[],
        page: query.page,
        hasMore: false,
      );
    }

    final seen = <String>{};
    final releases = <OpenAudioRelease>[];
    for (final raw in decoded) {
      if (raw is! Map) continue;
      final stationUuid = (raw['stationuuid'] as String?)?.trim() ?? '';
      final name = (raw['name'] as String?)?.trim() ?? '';
      final streamRaw =
          (raw['url_resolved'] as String?)?.trim().isNotEmpty == true
          ? (raw['url_resolved'] as String).trim()
          : ((raw['url'] as String?)?.trim() ?? '');
      final streamUri = Uri.tryParse(streamRaw);
      if (stationUuid.isEmpty ||
          name.isEmpty ||
          streamUri == null ||
          !streamUri.hasScheme) {
        continue;
      }
      if (!seen.add(stationUuid)) continue;

      final codec = ((raw['codec'] as String?) ?? 'mp3').trim().toLowerCase();
      final bitrate = raw['bitrate'] is num
          ? (raw['bitrate'] as num).toInt()
          : 0;
      final country = (raw['country'] as String?)?.trim();
      final tags = (raw['tags'] as String?)?.trim();
      final homepage = Uri.tryParse((raw['homepage'] as String?)?.trim() ?? '');
      final favicon = Uri.tryParse((raw['favicon'] as String?)?.trim() ?? '');
      final clicks = raw['clickcount'] is num
          ? (raw['clickcount'] as num).toInt()
          : 0;

      releases.add(
        OpenAudioRelease(
          id: stationUuid,
          title: name,
          creator: country?.isNotEmpty == true ? country : '独立网络电台',
          description: tags,
          downloads: clicks,
          artworkUri: favicon != null && favicon.hasScheme ? favicon : null,
          sourceName: displayName,
          providerId: providerId,
          kind: MusicResourceKind.radioRecording,
          sourceUrl: homepage != null && homepage.hasScheme
              ? homepage
              : streamUri,
          extraMetadata: <String, Object?>{
            'streamUri': streamUri.toString(),
            'codec': codec.isEmpty ? 'mp3' : codec,
            if (bitrate > 0) 'bitrate': bitrate,
            if (tags?.isNotEmpty == true) 'tags': tags,
          },
        ),
      );
    }

    return MusicSearchPage(
      releases: List<OpenAudioRelease>.unmodifiable(releases),
      page: query.page,
      hasMore: decoded.length >= query.pageSize,
    );
  }

  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(
    OpenAudioRelease release,
  ) async {
    final streamRaw = release.extraMetadata['streamUri'] as String?;
    final streamUri = streamRaw != null ? Uri.tryParse(streamRaw) : null;
    if (streamUri == null || !streamUri.hasScheme) {
      return const <OpenAudioTrack>[];
    }
    final codec =
        (release.extraMetadata['codec'] as String?)?.toLowerCase() ?? 'mp3';
    return <OpenAudioTrack>[
      OpenAudioTrack(
        releaseId: release.id,
        fileName: '${release.id}.$codec',
        title: release.title,
        artist: release.creator,
        album: displayName,
        format: codec,
        downloadUri: streamUri,
        providerId: providerId,
        kind: MusicResourceKind.radioRecording,
        sourceUrl: release.sourceUrl ?? streamUri,
        extraMetadata: <String, Object?>{
          ...release.extraMetadata,
          'isLiveStream': true,
        },
      ),
    ];
  }

  @override
  Future<String> downloadTrack({
    required OpenAudioTrack track,
    OpenAudioDownloadProgress? onProgress,
  }) async {
    throw UnsupportedError('实时电台流不支持直接离线下载，请使用试听播放');
  }

  @override
  Future<void> dispose() async {
    _httpClient.close(force: true);
  }
}
