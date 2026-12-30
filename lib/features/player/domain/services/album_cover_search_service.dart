import 'dart:convert';

/// Public online cover art sources supported by [AlbumCoverSearchService].
enum AlbumCoverSource {
  douban('豆瓣音乐'),
  itunes('iTunes'),
  musicBrainz('MusicBrainz');

  final String label;

  const AlbumCoverSource(this.label);
}

/// Structured failure categories for online album cover search and download.
enum AlbumCoverErrorKind {
  network,
  timeout,
  httpStatus,
  responseTooLarge,
  invalidUrl,
  disallowedHost,
  disallowedRedirect,
  invalidImage,
  rateLimited,
  cancelled,
}

/// Domain exception raised when online cover search or download fails.
class AlbumCoverSearchException implements Exception {
  final AlbumCoverErrorKind kind;
  final String message;
  final int? statusCode;
  final Uri? uri;

  const AlbumCoverSearchException(
    this.kind,
    this.message, {
    this.statusCode,
    this.uri,
  });

  @override
  String toString() => message;
}

/// Validated raster image formats accepted for downloaded album covers.
enum ValidatedImageFormat {
  jpeg('.jpg'),
  png('.png'),
  webp('.webp'),
  gif('.gif');

  final String extension;

  const ValidatedImageFormat(this.extension);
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
  final String? year;
  final String? edition;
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
    this.year,
    this.edition,
    this.headers = const {},
  });

  /// Human-readable resolution badge for the cover picker grid.
  String get resolutionLabel {
    if (width != null && height != null) {
      return '$width×$height';
    }
    return '高清';
  }

  /// Secondary line distinguishing artists, release years, and editions.
  String get subtitleLabel {
    final parts = <String>[
      artist.trim().isEmpty ? '未知艺人' : artist.trim(),
      if (year != null && year!.trim().isNotEmpty) year!.trim(),
      if (edition != null && edition!.trim().isNotEmpty) edition!.trim(),
    ];
    return parts.join(' · ');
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

/// Domain contract for searching and downloading online album cover art.
///
/// Network I/O, rate limiting, caching, and temporary file storage live in the
/// Data layer implementation (`HttpAlbumCoverSearchService`).
abstract interface class AlbumCoverSearchService {
  /// Searches all requested [sources] and returns deduplicated, ranked results.
  Future<AlbumCoverSearchResult> search(
    String query, {
    Set<AlbumCoverSource> sources = const {
      AlbumCoverSource.douban,
      AlbumCoverSource.itunes,
      AlbumCoverSource.musicBrainz,
    },
    String? artistHint,
    String? albumHint,
  });

  /// Downloads and validates [candidate] into a local temporary image file and
  /// returns its file path.
  Future<String> downloadCover(
    AlbumCoverCandidate candidate, {
    String? targetDirectoryPath,
  });

  /// Best-effort deletes a temporary downloaded cover file created by
  /// [downloadCover]. Must never delete arbitrary user files outside the
  /// managed cover temp directory.
  Future<void> deleteTemporaryCover(String? filePath);

  /// Releases underlying resources (such as pooled HTTP clients).
  void dispose();
}

/// Pure-Dart parsing, query-building, deduplication, URL security policy, and
/// image signature validation for online album cover search.
final class AlbumCoverSearchPolicy {
  const AlbumCoverSearchPolicy._();

  /// Maximum bytes read for a JSON search response (1 MiB).
  static const int maxSearchResponseBytes = 1024 * 1024;

  /// Maximum bytes read for a downloaded cover image (8 MiB).
  static const int maxImageBytes = 8 * 1024 * 1024;

  /// Maximum HTTP redirects followed per request.
  static const int maxRedirects = 5;

  /// Maximum accepted decoded dimension reported in raster image headers.
  static const int maxImageDimension = 16384;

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

  static const Set<String> allowedSearchHosts = {
    'music.douban.com',
    'itunes.apple.com',
    'musicbrainz.org',
  };

  /// Returns whether [host] belongs to Douban and therefore requires Douban's
  /// anti-hotlink `Referer` header.
  static bool isDoubanHost(String host) {
    final normalized = host.trim().toLowerCase();
    return normalized == 'music.douban.com' ||
        normalized == 'doubanio.com' ||
        normalized.endsWith('.doubanio.com');
  }

  /// Returns whether [host] is on the image CDN allowlist.
  static bool isAllowedImageHost(String host) {
    final normalized = host.trim().toLowerCase();
    if (normalized.isEmpty) return false;
    return normalized == 'doubanio.com' ||
        normalized.endsWith('.doubanio.com') ||
        normalized == 'mzstatic.com' ||
        normalized.endsWith('.mzstatic.com') ||
        normalized == 'coverartarchive.org' ||
        normalized.endsWith('.coverartarchive.org') ||
        normalized == 'archive.org' ||
        normalized.endsWith('.archive.org');
  }

  /// Returns appropriately scoped request headers for [uri].
  ///
  /// Never leaks Douban `Referer` headers to non-Douban hosts.
  static Map<String, String> headersForUri(Uri uri) {
    if (isDoubanHost(uri.host)) {
      return doubanHeaders;
    }
    return defaultHeaders;
  }

  /// Validates that [uri] uses HTTPS on the standard port (443) and targets an
  /// explicitly allowlisted host.
  static Uri validateUri(
    Uri uri, {
    required bool isImageRequest,
    bool isRedirect = false,
  }) {
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.trim().toLowerCase();
    if (scheme != 'https' || host.isEmpty || uri.userInfo.isNotEmpty) {
      throw AlbumCoverSearchException(
        isRedirect
            ? AlbumCoverErrorKind.disallowedRedirect
            : AlbumCoverErrorKind.invalidUrl,
        isRedirect ? '重定向地址不安全（仅允许 HTTPS）' : '无效或不安全的封面地址（仅允许 HTTPS）',
        uri: uri,
      );
    }
    if (uri.hasPort && uri.port != 443) {
      throw AlbumCoverSearchException(
        isRedirect
            ? AlbumCoverErrorKind.disallowedRedirect
            : AlbumCoverErrorKind.invalidUrl,
        '不允许使用非标准端口访问封面资源',
        uri: uri,
      );
    }
    final hostAllowed = isImageRequest
        ? isAllowedImageHost(host)
        : allowedSearchHosts.contains(host);
    if (!hostAllowed) {
      throw AlbumCoverSearchException(
        isRedirect
            ? AlbumCoverErrorKind.disallowedRedirect
            : AlbumCoverErrorKind.disallowedHost,
        isRedirect ? '重定向目标域名不在白名单内：$host' : '封面域名不在白名单内：$host',
        uri: uri,
      );
    }
    return uri;
  }

  /// Parses [raw] and returns a validated HTTPS allowlisted image [Uri], or
  /// null if invalid or disallowed.
  static Uri? tryParseAllowedImageUri(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null) return null;
    try {
      return validateUri(parsed, isImageRequest: true);
    } on AlbumCoverSearchException {
      return null;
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

  /// Upgrades Douban thumbnail cover URLs (`s/public`, `m/public`, `spic`,
  /// `mpic`) to higher-resolution variants when possible.
  static String upgradeDoubanImageUrl(String url) {
    return url
        .replaceAll('/view/subject/s/public/', '/view/subject/l/public/')
        .replaceAll('/view/subject/m/public/', '/view/subject/l/public/')
        .replaceAll('/spic/', '/lpic/')
        .replaceAll('/mpic/', '/lpic/');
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
      final upgraded = upgradeDoubanImageUrl(img);
      final validFull = tryParseAllowedImageUri(upgraded);
      final validPreview = tryParseAllowedImageUri(img);
      final primaryUri = validFull ?? validPreview;
      if (primaryUri == null) continue;
      final previewUri = validPreview ?? primaryUri;
      final id = '${raw['id'] ?? primaryUri}'.trim();
      final subTitle = '${raw['sub_title'] ?? raw['author'] ?? ''}'.trim();
      final year = _extractYear('${raw['year'] ?? ''}');
      results.add(
        AlbumCoverCandidate(
          id: 'douban:$id',
          source: AlbumCoverSource.douban,
          title: title,
          artist: subTitle,
          imageUrl: primaryUri.toString(),
          previewUrl: previewUri.toString(),
          year: year,
          headers: headersForUri(primaryUri),
        ),
      );
    }
    return results;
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
      final fullUrl = art100.replaceAll(RegExp(r'\d+x\d+bb\.'), '1000x1000bb.');
      final previewUrl = art100.replaceAll(
        RegExp(r'\d+x\d+bb\.'),
        '400x400bb.',
      );
      final validFull = tryParseAllowedImageUri(fullUrl);
      final validPreview = tryParseAllowedImageUri(previewUrl);
      final primaryUri = validFull ?? validPreview;
      if (primaryUri == null) continue;
      final id = '${raw['collectionId'] ?? primaryUri}'.trim();
      final artist = '${raw['artistName'] ?? ''}'.trim();
      final year = _extractYear('${raw['releaseDate'] ?? ''}');
      final country = '${raw['country'] ?? ''}'.trim();
      results.add(
        AlbumCoverCandidate(
          id: 'itunes:$id',
          source: AlbumCoverSource.itunes,
          title: title,
          artist: artist,
          imageUrl: primaryUri.toString(),
          previewUrl: (validPreview ?? primaryUri).toString(),
          width: 1000,
          height: 1000,
          year: year,
          edition: country.isEmpty ? null : country,
          headers: headersForUri(primaryUri),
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
    final uuidPattern = RegExp(r'^[0-9a-fA-F-]+$');
    final results = <AlbumCoverCandidate>[];
    for (final raw in releases) {
      if (raw is! Map) continue;
      final id = '${raw['id'] ?? ''}'.trim();
      final title = '${raw['title'] ?? ''}'.trim();
      if (id.isEmpty || title.isEmpty || !uuidPattern.hasMatch(id)) continue;
      final credits = raw['artist-credit'];
      final artistNames = <String>[];
      if (credits is List) {
        for (final credit in credits) {
          if (credit is Map && credit['name'] is String) {
            final name = (credit['name'] as String).trim();
            if (name.isNotEmpty) artistNames.add(name);
          }
        }
      }
      final year = _extractYear('${raw['date'] ?? ''}');
      final disambiguation = '${raw['disambiguation'] ?? ''}'.trim();
      final country = '${raw['country'] ?? ''}'.trim();
      final editionParts = <String>[
        if (country.isNotEmpty) country,
        if (disambiguation.isNotEmpty) disambiguation,
      ];
      final fullUri = Uri.https(
        'coverartarchive.org',
        '/release/$id/front-500',
      );
      final previewUri = Uri.https(
        'coverartarchive.org',
        '/release/$id/front-250',
      );
      results.add(
        AlbumCoverCandidate(
          id: 'mb:$id',
          source: AlbumCoverSource.musicBrainz,
          title: title,
          artist: artistNames.join(' / '),
          imageUrl: fullUri.toString(),
          previewUrl: previewUri.toString(),
          width: 500,
          height: 500,
          year: year,
          edition: editionParts.isEmpty ? null : editionParts.join(' · '),
          headers: headersForUri(fullUri),
        ),
      );
    }
    return results;
  }

  /// Validates downloaded image bytes via Content-Type filtering, magic-byte
  /// signatures, and structural header/trailer checks.
  ///
  /// Throws [AlbumCoverSearchException] with [AlbumCoverErrorKind.invalidImage]
  /// if the payload is not a valid raster cover image.
  static ValidatedImageFormat detectValidatedImageFormat(
    List<int> bytes, {
    String? contentType,
  }) {
    if (bytes.length < 12) {
      throw const AlbumCoverSearchException(
        AlbumCoverErrorKind.invalidImage,
        '下载的封面数据为空或不完整',
      );
    }
    if (contentType != null && contentType.trim().isNotEmpty) {
      final mime = contentType.split(';').first.trim().toLowerCase();
      final allowedMime =
          (mime.startsWith('image/') && mime != 'image/svg+xml') ||
          mime == 'application/octet-stream';
      if (!allowedMime) {
        throw AlbumCoverSearchException(
          AlbumCoverErrorKind.invalidImage,
          '返回的内容不是有效图片格式（$mime）',
        );
      }
    }

    if (_isValidPng(bytes)) return ValidatedImageFormat.png;
    if (_isValidJpeg(bytes)) return ValidatedImageFormat.jpeg;
    if (_isValidWebp(bytes)) return ValidatedImageFormat.webp;
    if (_isValidGif(bytes)) return ValidatedImageFormat.gif;

    throw const AlbumCoverSearchException(
      AlbumCoverErrorKind.invalidImage,
      '图片内容损坏或不受支持（仅支持 JPG/PNG/WebP/GIF）',
    );
  }

  /// Deduplicates candidates and ranks them by relevance to [query],
  /// [albumHint], and [artistHint], keeping deterministic source order on ties.
  static List<AlbumCoverCandidate> deduplicateAndRankCandidates(
    List<AlbumCoverCandidate> candidates, {
    required String query,
    String? albumHint,
    String? artistHint,
  }) {
    final seenUrls = <String>{};
    final seenKeys = <String>{};
    final deduped = <AlbumCoverCandidate>[];

    for (final candidate in candidates) {
      final normalizedUrl = candidate.imageUrl.trim().toLowerCase();
      if (normalizedUrl.isEmpty || !seenUrls.add(normalizedUrl)) continue;
      final semanticKey = [
        candidate.source.name,
        _normalizeText(candidate.title),
        _normalizeText(candidate.artist),
        _normalizeText(candidate.year ?? ''),
        _normalizeText(candidate.edition ?? ''),
      ].join('|');
      if (!seenKeys.add(semanticKey)) continue;
      deduped.add(candidate);
    }

    final queryTokens = _tokenize(query);
    final albumNorm = _normalizeText(albumHint ?? '');
    final artistNorm = _normalizeText(artistHint ?? '');

    int scoreOf(AlbumCoverCandidate candidate) {
      var score = 0;
      final titleNorm = _normalizeText(candidate.title);
      final artistCandNorm = _normalizeText(candidate.artist);
      if (albumNorm.isNotEmpty) {
        if (titleNorm == albumNorm) {
          score += 50;
        } else if (titleNorm.contains(albumNorm) ||
            albumNorm.contains(titleNorm)) {
          score += 25;
        }
      }
      if (artistNorm.isNotEmpty) {
        if (artistCandNorm == artistNorm) {
          score += 40;
        } else if (artistCandNorm.contains(artistNorm) ||
            artistNorm.contains(artistCandNorm)) {
          score += 20;
        }
      }
      for (final token in queryTokens) {
        if (titleNorm.contains(token)) score += 10;
        if (artistCandNorm.contains(token)) score += 8;
      }
      if ((candidate.width ?? 0) >= 500) score += 2;
      return score;
    }

    final scored = [
      for (var i = 0; i < deduped.length; i++)
        (candidate: deduped[i], score: scoreOf(deduped[i]), index: i),
    ];
    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final bySource = a.candidate.source.index.compareTo(
        b.candidate.source.index,
      );
      if (bySource != 0) return bySource;
      return a.index.compareTo(b.index);
    });
    return [for (final entry in scored) entry.candidate];
  }

  static String? _extractYear(String raw) {
    final match = RegExp(r'\b(19|20)\d{2}\b').firstMatch(raw);
    return match?.group(0);
  }

  static String _normalizeText(String value) {
    return value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\-_·•/\\()（）\[\]【】]+'), ' ')
        .trim();
  }

  static List<String> _tokenize(String value) {
    final normalized = _normalizeText(value);
    if (normalized.isEmpty) return const [];
    return normalized
        .split(' ')
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
  }

  static bool _isValidPng(List<int> bytes) {
    // 8-byte signature + 25-byte IHDR + 12-byte IEND minimum = 45 bytes
    // (some minimal PNGs without IDAT are 45 bytes; check >= 33 for signature+IHDR).
    if (bytes.length < 33) return false;
    const sig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    for (var i = 0; i < sig.length; i++) {
      if (bytes[i] != sig[i]) return false;
    }
    // First chunk must be IHDR (length 13).
    final ihdrLen = _readUint32BE(bytes, 8);
    if (ihdrLen != 13) return false;
    if (bytes[12] != 0x49 ||
        bytes[13] != 0x48 ||
        bytes[14] != 0x44 ||
        bytes[15] != 0x52) {
      return false;
    }
    final width = _readUint32BE(bytes, 16);
    final height = _readUint32BE(bytes, 20);
    if (width <= 0 ||
        height <= 0 ||
        width > maxImageDimension ||
        height > maxImageDimension) {
      return false;
    }
    // Verify IEND chunk exists near the end of the file.
    return _containsSequence(bytes, const [
      0x49,
      0x45,
      0x4E,
      0x44,
    ], start: bytes.length > 64 ? bytes.length - 64 : 24);
  }

  static bool _isValidJpeg(List<int> bytes) {
    if (bytes.length < 20) return false;
    if (bytes[0] != 0xFF || bytes[1] != 0xD8 || bytes[2] != 0xFF) {
      return false;
    }
    // Marker byte after SOI must not be 0x00 or 0xFF.
    if (bytes[3] == 0x00 || bytes[3] == 0xFF) return false;
    // Verify EOI (FF D9) exists near the end (allowing trailing padding).
    final searchStart = bytes.length > 64 ? bytes.length - 64 : 4;
    return _containsSequence(bytes, const [0xFF, 0xD9], start: searchStart);
  }

  static bool _isValidWebp(List<int> bytes) {
    if (bytes.length < 20) return false;
    // "RIFF" .... "WEBP"
    if (bytes[0] != 0x52 ||
        bytes[1] != 0x49 ||
        bytes[2] != 0x46 ||
        bytes[3] != 0x46) {
      return false;
    }
    if (bytes[8] != 0x57 ||
        bytes[9] != 0x45 ||
        bytes[10] != 0x42 ||
        bytes[11] != 0x50) {
      return false;
    }
    // Chunk FourCC at 12..16 must be "VP8 ", "VP8L", or "VP8X".
    final isVp8 =
        bytes[12] == 0x56 &&
        bytes[13] == 0x50 &&
        bytes[14] == 0x38 &&
        (bytes[15] == 0x20 || bytes[15] == 0x4C || bytes[15] == 0x58);
    if (!isVp8) return false;
    final riffSize = _readUint32LE(bytes, 4);
    return riffSize >= 12 && riffSize <= bytes.length + 16;
  }

  static bool _isValidGif(List<int> bytes) {
    if (bytes.length < 14) return false;
    // "GIF87a" or "GIF89a"
    final isGif87 =
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38 &&
        (bytes[4] == 0x37 || bytes[4] == 0x39) &&
        bytes[5] == 0x61;
    if (!isGif87) return false;
    final width = bytes[6] | (bytes[7] << 8);
    final height = bytes[8] | (bytes[9] << 8);
    if (width <= 0 ||
        height <= 0 ||
        width > maxImageDimension ||
        height > maxImageDimension) {
      return false;
    }
    // Trim trailing zero padding and check GIF trailer 0x3B.
    var end = bytes.length - 1;
    while (end > 12 && bytes[end] == 0x00) {
      end--;
    }
    return bytes[end] == 0x3B;
  }

  static int _readUint32BE(List<int> bytes, int offset) {
    return (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
  }

  static int _readUint32LE(List<int> bytes, int offset) {
    return bytes[offset] |
        (bytes[offset + 1] << 8) |
        (bytes[offset + 2] << 16) |
        (bytes[offset + 3] << 24);
  }

  static bool _containsSequence(
    List<int> haystack,
    List<int> needle, {
    int start = 0,
  }) {
    final limit = haystack.length - needle.length;
    for (var i = start; i <= limit; i++) {
      var match = true;
      for (var j = 0; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) {
          match = false;
          break;
        }
      }
      if (match) return true;
    }
    return false;
  }
}
