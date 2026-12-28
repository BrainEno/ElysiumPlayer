import 'dart:convert';

import 'collector_wishlist_parser.dart';
import 'niche_music_query_expander.dart';

enum ImportedPlaylistFormat { musicFreeJson, m3u, csv, plainText }

class PlaylistTrackSpec {
  final String title;
  final String? artist;
  final String? album;
  final String? year;
  final String? edition;
  final Duration? duration;
  final String? sourceHint;

  const PlaylistTrackSpec({
    required this.title,
    this.artist,
    this.album,
    this.year,
    this.edition,
    this.duration,
    this.sourceHint,
  });

  String get displayLabel {
    final a = artist?.trim();
    if (a != null && a.isNotEmpty) {
      return '$a - $title';
    }
    return title;
  }

  String get dedupKey =>
      '${NicheMusicQueryExpander.normalizeToken(artist ?? '')}|'
      '${NicheMusicQueryExpander.normalizeToken(title)}|'
      '${NicheMusicQueryExpander.normalizeToken(edition ?? '')}';
}

class ImportedPlaylist {
  final String name;
  final ImportedPlaylistFormat format;
  final List<PlaylistTrackSpec> tracks;
  final int skippedCount;
  final int duplicateCount;

  ImportedPlaylist({
    required this.name,
    required this.format,
    required List<PlaylistTrackSpec> tracks,
    this.skippedCount = 0,
    this.duplicateCount = 0,
  }) : tracks = List<PlaylistTrackSpec>.unmodifiable(tracks);
}

/// Unified playlist importer supporting MusicFree JSON sheets (`musicList` /
/// `tracks` / `items`), M3U/M3U8, CSV (Douban/Notion/Spotify), and numbered
/// plain-text tracklists with trailing `(year / edition / label)` annotations.
class PlaylistImportParser {
  static final RegExp _leadingIndexPattern = RegExp(
    r'^\s*(?:\d{1,3}[\.\)、\-\s]+|[-*•]\s+)',
  );
  static final RegExp _yearPattern = RegExp(r'\b(19[5-9]\d|20[0-2]\d)\b');
  static final RegExp _editionPattern = RegExp(
    r'\b(live|demo|remaster(?:ed)?|reissue|bootleg|acoustic|remix|dub|tape|radio|session)\b|现场|ライブ|演示|重制',
    caseSensitive: false,
  );

  static ImportedPlaylist parseAuto(
    String rawContent, {
    String? fileName,
    String? playlistName,
  }) {
    final cleaned = rawContent.replaceFirst('\uFEFF', '').trim();
    final defaultName = playlistName?.trim().isNotEmpty == true
        ? playlistName!.trim()
        : _nameFromFile(fileName) ?? '导入歌单';
    if (cleaned.isEmpty) {
      return ImportedPlaylist(
        name: defaultName,
        format: ImportedPlaylistFormat.plainText,
        tracks: const <PlaylistTrackSpec>[],
      );
    }

    final lowerName = (fileName ?? '').toLowerCase();
    if (lowerName.endsWith('.json') ||
        cleaned.startsWith('{') ||
        cleaned.startsWith('[')) {
      final parsedJson = _tryParseJson(cleaned, defaultName);
      if (parsedJson != null) return parsedJson;
    }

    if (lowerName.endsWith('.m3u') ||
        lowerName.endsWith('.m3u8') ||
        cleaned.startsWith('#EXTM3U')) {
      return _parseViaWishlist(
        cleaned,
        fileName: fileName ?? 'playlist.m3u8',
        name: defaultName,
        format: ImportedPlaylistFormat.m3u,
      );
    }

    if (lowerName.endsWith('.csv') || _looksLikeCsv(cleaned)) {
      return _parseViaWishlist(
        cleaned,
        fileName: fileName ?? 'playlist.csv',
        name: defaultName,
        format: ImportedPlaylistFormat.csv,
      );
    }

    return _parsePlainText(cleaned, name: defaultName);
  }

  static ImportedPlaylist? _tryParseJson(String content, String fallbackName) {
    try {
      final decoded = jsonDecode(content);
      String name = fallbackName;
      List<dynamic>? rawList;
      if (decoded is List) {
        rawList = decoded;
      } else if (decoded is Map) {
        final title = decoded['title'] ?? decoded['name'];
        if (title is String && title.trim().isNotEmpty) {
          name = title.trim();
        }
        final list =
            decoded['musicList'] ?? decoded['tracks'] ?? decoded['items'];
        if (list is List) {
          rawList = list;
        }
      }
      if (rawList == null) return null;

      final tracks = <PlaylistTrackSpec>[];
      final seen = <String>{};
      var skipped = 0;
      var duplicates = 0;

      for (final entry in rawList) {
        if (entry is! Map) {
          skipped++;
          continue;
        }
        final rawTitle = '${entry['title'] ?? entry['name'] ?? ''}'.trim();
        if (rawTitle.isEmpty) {
          skipped++;
          continue;
        }
        final rawArtist = '${entry['artist'] ?? entry['author'] ?? ''}'.trim();
        final rawAlbum = '${entry['album'] ?? ''}'.trim();
        final rawPlatform = '${entry['platform'] ?? entry['source'] ?? ''}'
            .trim();
        final durationSec = entry['duration'];
        Duration? duration;
        if (durationSec is num && durationSec > 0) {
          duration = durationSec > 10000
              ? Duration(milliseconds: durationSec.round())
              : Duration(seconds: durationSec.round());
        }
        final spec = _enrichTrack(
          title: rawTitle,
          artist: rawArtist.isEmpty ? null : rawArtist,
          album: rawAlbum.isEmpty ? null : rawAlbum,
          duration: duration,
          sourceHint: rawPlatform.isEmpty ? null : rawPlatform,
        );
        if (!seen.add(spec.dedupKey)) {
          duplicates++;
          continue;
        }
        tracks.add(spec);
      }

      return ImportedPlaylist(
        name: name,
        format: ImportedPlaylistFormat.musicFreeJson,
        tracks: tracks,
        skippedCount: skipped,
        duplicateCount: duplicates,
      );
    } on FormatException {
      return null;
    }
  }

  static ImportedPlaylist _parseViaWishlist(
    String content, {
    required String fileName,
    required String name,
    required ImportedPlaylistFormat format,
  }) {
    final parsed = CollectorWishlistParser.parseAuto(
      content,
      fileName: fileName,
    );
    final tracks = <PlaylistTrackSpec>[];
    final seen = <String>{};
    var duplicates = parsed.duplicateCount;
    for (final item in parsed.items) {
      final spec = _enrichTrack(
        title: item.title,
        artist: item.artist,
        album: item.album,
        year: item.year,
        edition: item.edition,
      );
      if (!seen.add(spec.dedupKey)) {
        duplicates++;
        continue;
      }
      tracks.add(spec);
    }
    return ImportedPlaylist(
      name: name,
      format: format,
      tracks: tracks,
      skippedCount: parsed.skippedPlaceholderCount,
      duplicateCount: duplicates,
    );
  }

  static ImportedPlaylist _parsePlainText(
    String content, {
    required String name,
  }) {
    final tracks = <PlaylistTrackSpec>[];
    final seen = <String>{};
    var skipped = 0;
    var duplicates = 0;

    for (final rawLine in content.split(RegExp(r'\r?\n'))) {
      final line = rawLine.replaceFirst(_leadingIndexPattern, '').trim();
      if (line.isEmpty || line.startsWith('#')) {
        if (line.isNotEmpty) skipped++;
        continue;
      }
      String? artist;
      String title = line;
      final dashMatch = RegExp(r'\s+[-–—]\s+').firstMatch(line);
      if (dashMatch != null) {
        artist = line.substring(0, dashMatch.start).trim();
        title = line.substring(dashMatch.end).trim();
      }
      if (title.isEmpty) {
        skipped++;
        continue;
      }
      final spec = _enrichTrack(title: title, artist: artist);
      if (!seen.add(spec.dedupKey)) {
        duplicates++;
        continue;
      }
      tracks.add(spec);
    }

    return ImportedPlaylist(
      name: name,
      format: ImportedPlaylistFormat.plainText,
      tracks: tracks,
      skippedCount: skipped,
      duplicateCount: duplicates,
    );
  }

  static PlaylistTrackSpec _enrichTrack({
    required String title,
    String? artist,
    String? album,
    String? year,
    String? edition,
    Duration? duration,
    String? sourceHint,
  }) {
    final detectedYear = year ?? _yearPattern.firstMatch(title)?.group(1);
    final detectedEdition =
        edition ?? _editionPattern.firstMatch(title)?.group(0)?.toLowerCase();
    return PlaylistTrackSpec(
      title: title.trim(),
      artist: artist?.trim().isEmpty == true ? null : artist?.trim(),
      album: album?.trim().isEmpty == true ? null : album?.trim(),
      year: detectedYear,
      edition: detectedEdition,
      duration: duration,
      sourceHint: sourceHint,
    );
  }

  static bool _looksLikeCsv(String content) {
    final firstLine = content.split(RegExp(r'\r?\n')).first.toLowerCase();
    return firstLine.contains(',') &&
        (firstLine.contains('title') ||
            firstLine.contains('artist') ||
            firstLine.contains('歌名') ||
            firstLine.contains('艺人') ||
            firstLine.contains('曲名'));
  }

  static String? _nameFromFile(String? fileName) {
    if (fileName == null || fileName.trim().isEmpty) return null;
    final base = fileName.trim().split(RegExp(r'[\\/]')).last;
    return base.replaceFirst(RegExp(r'\.[^.]+$'), '');
  }
}
