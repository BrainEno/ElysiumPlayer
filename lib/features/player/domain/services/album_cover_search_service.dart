import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Public online cover art sources supported by [AlbumCoverSearchService].
enum AlbumCoverSource {
  douban('豆瓣音乐'),
  itunes('iTunes'),
  musicBrainz('MusicBrainz');

  final String label;

  const AlbumCoverSource(this.label);
}

/// One candidate album cover returned by an online cover search source.
class AlbumCoverCandidate {
  final String id;
  final AlbumCoverSource source;
  final String title;
  final String artist;
  final String imageUrl;
  final String previewUrl;
  final int? width;
  final int? height;
  final Map<String, String> headers;

  const AlbumCoverCandidate({
    required this.id,
    required this.source,
    required this.title,
    required this.artist,
    required this.imageUrl,
    required this.previewUrl,
    this.width,
    this.height,
    this.headers = const {},
  });

  /// Human-readable resolution badge for the cover picker grid.
  String get resolutionLabel {
    if (width != null && height != null) {
      return '$width×$height';
    }
    return '高清';
  }
}

/// Combined multi-source search response with partial-failure visibility.
class AlbumCoverSearchResult {
  final List<AlbumCoverCandidate> candidates;
  final Map<AlbumCoverSource, String> failedSources;

  const AlbumCoverSearchResult({
    required this.candidates,
    this.failedSources = const {},
  });
}

/// Lightweight HTTP response returned by [AlbumCoverHttpGet].
class AlbumCoverHttpResponse {
  final int statusCode;
  final List<int> bodyBytes;
  final String? contentType;

  const AlbumCoverHttpResponse({
    required this.statusCode,
    required this.bodyBytes,
    this.contentType,
  });
}

typedef AlbumCoverHttpGet =
    Future<AlbumCoverHttpResponse> Function(
      Uri uri,
      Map<String, String> headers,
    );

/// Searches public album cover art sources (Douban Music, iTunes Search API,
/// and MusicBrainz Cover Art Archive) in parallel and downloads selected images.
class AlbumCoverSearchService {
  static const Map<String, String> doubanHeaders = {
    'Referer': 'https://music.douban.com/',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36',
  };

  static const Map<String, String> defaultHeaders = {
    'User-Agent':
        'ElysiumPlayer/1.0 (https://github.com/BrainEno/ElysiumPlayer)',
  };

  final AlbumCoverHttpGet _httpGet;
  final Duration timeout;

  AlbumCoverSearchService({
    AlbumCoverHttpGet? httpGet,
    this.timeout = const Duration(seconds: 8),
  }) : _httpGet = httpGet ?? _defaultHttpGet;

  static Future<AlbumCoverHttpResponse> _defaultHttpGet(
    Uri uri,
    Map<String, String> headers,
  ) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.getUrl(uri);
      headers.forEach(request.headers.set);
      final response = await request.close();
      final bytes = await response.fold<List<int>>(
        <int>[],
        (buffer, chunk) => buffer..addAll(chunk),
      );
      return AlbumCoverHttpResponse(
        statusCode: response.statusCode,
        bodyBytes: bytes,
        contentType: response.headers.contentType?.mimeType,
      );
    } finally {
      client.close(force: false);
    }
  }

  /// Builds an initial keyword from album/artist/title metadata.
  static String buildInitialQuery({
    String? album,
    String? artist,
    String? title,
  }) {
    final cleanAlbum = album?.trim() ?? '';
    final cleanArtist = artist?.trim() ?? '';
    final cleanTitle = title?.trim() ?? '';
    final primary = cleanAlbum.isNotEmpty ? cleanAlbum : cleanTitle;
    if (primary.isEmpty) return cleanArtist;
    if (cleanArtist.isEmpty ||
        primary.toLowerCase().contains(cleanArtist.toLowerCase())) {
      return primary;
    }
    return '$primary $cleanArtist';
  }

  /// Searches all requested [sources] in parallel. Individual source failures
  /// are recorded in [AlbumCoverSearchResult.failedSources] without discarding
  /// candidates returned by other sources.
  Future<AlbumCoverSearchResult> search(
    String query, {
    Set<AlbumCoverSource> sources = const {
      AlbumCoverSource.douban,
      AlbumCoverSource.itunes,
      AlbumCoverSource.musicBrainz,
    },
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || sources.isEmpty) {
      return const AlbumCoverSearchResult(candidates: []);
    }

    final futures = <AlbumCoverSource, Future<List<AlbumCoverCandidate>>>{
      for (final source in sources) source: _searchOne(source, trimmed),
    };

    final candidates = <AlbumCoverCandidate>[];
    final failed = <AlbumCoverSource, String>{};
    await Future.wait(
      futures.entries.map((entry) async {
        try {
          final items = await entry.value;
          candidates.addAll(items);
        } catch (error) {
          failed[entry.key] = '$error';
        }
      }),
    );

    // Keep source order deterministic: Douban -> iTunes -> MusicBrainz.
    candidates.sort((a, b) => a.source.index.compareTo(b.source.index));
    return AlbumCoverSearchResult(
      candidates: candidates,
      failedSources: failed,
    );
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
    final response = await _httpGet(uri, doubanHeaders).timeout(timeout);
    if (response.statusCode != 200) {
      throw HttpException('豆瓣音乐 HTTP ${response.statusCode}', uri: uri);
    }
    return parseDoubanResponse(utf8.decode(response.bodyBytes));
  }

  Future<List<AlbumCoverCandidate>> _searchItunes(String query) async {
    final uri = Uri.https('itunes.apple.com', '/search', {
      'term': query,
      'entity': 'album',
      'limit': '12',
    });
    final response = await _httpGet(uri, defaultHeaders).timeout(timeout);
    if (response.statusCode != 200) {
      throw HttpException('iTunes HTTP ${response.statusCode}', uri: uri);
    }
    return parseItunesResponse(utf8.decode(response.bodyBytes));
  }

  Future<List<AlbumCoverCandidate>> _searchMusicBrainz(String query) async {
    final uri = Uri.https('musicbrainz.org', '/ws/2/release/', {
      'query': query,
      'fmt': 'json',
      'limit': '8',
    });
    final response = await _httpGet(uri, defaultHeaders).timeout(timeout);
    if (response.statusCode != 200) {
      throw HttpException('MusicBrainz HTTP ${response.statusCode}', uri: uri);
    }
    return parseMusicBrainzResponse(utf8.decode(response.bodyBytes));
  }

  /// Parses Douban Music's `/j/subject_suggest` JSON array.
  static List<AlbumCoverCandidate> parseDoubanResponse(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! List) return const [];
    final results = <AlbumCoverCandidate>[];
    for (final raw in decoded) {
      if (raw is! Map) continue;
      final img = '${raw['img'] ?? ''}'.trim();
      final title = '${raw['title'] ?? ''}'.trim();
      if (img.isEmpty || title.isEmpty) continue;
      final id = '${raw['id'] ?? img}'.trim();
      final subTitle = '${raw['sub_title'] ?? raw['author'] ?? ''}'.trim();
      final fullUrl = upgradeDoubanImageUrl(img);
      results.add(
        AlbumCoverCandidate(
          id: 'douban:$id',
          source: AlbumCoverSource.douban,
          title: title,
          artist: subTitle,
          imageUrl: fullUrl,
          previewUrl: img,
          headers: doubanHeaders,
        ),
      );
    }
    return results;
  }

  /// Upgrades Douban thumbnail cover URLs (`s/public`, `spic`, `s_ratio_poster`)
  /// to higher-resolution variants when possible.
  static String upgradeDoubanImageUrl(String url) {
    return url
        .replaceAll('/view/subject/s/public/', '/view/subject/l/public/')
        .replaceAll('/view/subject/m/public/', '/view/subject/l/public/')
        .replaceAll('/spic/', '/lpic/')
        .replaceAll('/mpic/', '/lpic/');
  }

  /// Parses iTunes Search API album JSON response.
  static List<AlbumCoverCandidate> parseItunesResponse(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return const [];
    final items = decoded['results'];
    if (items is! List) return const [];
    final results = <AlbumCoverCandidate>[];
    for (final raw in items) {
      if (raw is! Map) continue;
      final art100 = '${raw['artworkUrl100'] ?? raw['artworkUrl60'] ?? ''}'
          .trim();
      final title = '${raw['collectionName'] ?? ''}'.trim();
      if (art100.isEmpty || title.isEmpty) continue;
      final id = '${raw['collectionId'] ?? art100}'.trim();
      final artist = '${raw['artistName'] ?? ''}'.trim();
      final fullUrl = art100.replaceAll(RegExp(r'\d+x\d+bb\.'), '1000x1000bb.');
      final previewUrl = art100.replaceAll(
        RegExp(r'\d+x\d+bb\.'),
        '400x400bb.',
      );
      results.add(
        AlbumCoverCandidate(
          id: 'itunes:$id',
          source: AlbumCoverSource.itunes,
          title: title,
          artist: artist,
          imageUrl: fullUrl,
          previewUrl: previewUrl,
          width: 1000,
          height: 1000,
          headers: defaultHeaders,
        ),
      );
    }
    return results;
  }

  /// Parses MusicBrainz `/ws/2/release/` JSON and maps releases to Cover Art Archive.
  static List<AlbumCoverCandidate> parseMusicBrainzResponse(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return const [];
    final releases = decoded['releases'];
    if (releases is! List) return const [];
    final results = <AlbumCoverCandidate>[];
    for (final raw in releases) {
      if (raw is! Map) continue;
      final id = '${raw['id'] ?? ''}'.trim();
      final title = '${raw['title'] ?? ''}'.trim();
      if (id.isEmpty || title.isEmpty) continue;
      final credits = raw['artist-credit'];
      final artistNames = <String>[];
      if (credits is List) {
        for (final credit in credits) {
          if (credit is Map && credit['name'] is String) {
            artistNames.add((credit['name'] as String).trim());
          }
        }
      }
      results.add(
        AlbumCoverCandidate(
          id: 'mb:$id',
          source: AlbumCoverSource.musicBrainz,
          title: title,
          artist: artistNames.join(' / '),
          imageUrl: 'https://coverartarchive.org/release/$id/front-500',
          previewUrl: 'https://coverartarchive.org/release/$id/front-250',
          width: 500,
          height: 500,
          headers: defaultHeaders,
        ),
      );
    }
    return results;
  }

  /// Downloads [candidate] image bytes with its source-specific headers
  /// (including Douban Referer) and writes them to a local file.
  Future<String> downloadCover(
    AlbumCoverCandidate candidate, {
    Directory? targetDirectory,
  }) async {
    final uri = Uri.parse(candidate.imageUrl);
    final response = await _httpGet(uri, candidate.headers).timeout(timeout);
    if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
      throw HttpException('封面下载失败（HTTP ${response.statusCode}）', uri: uri);
    }
    final contentType = response.contentType?.toLowerCase() ?? '';
    final ext = contentType.contains('png')
        ? '.png'
        : contentType.contains('webp')
        ? '.webp'
        : '.jpg';
    final dir = targetDirectory ?? Directory.systemTemp;
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final safeId = candidate.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final file = File(
      '${dir.path}${Platform.pathSeparator}cover_${safeId}_${DateTime.now().microsecondsSinceEpoch}$ext',
    );
    await file.writeAsBytes(response.bodyBytes, flush: true);
    return file.path;
  }
}
