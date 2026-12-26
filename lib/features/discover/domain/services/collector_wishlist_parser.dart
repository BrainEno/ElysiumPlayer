import '../models/collector_wishlist_models.dart';

/// Result of parsing a CSV, M3U/M3U8, or plain-text wishlist.
class CollectorWishlistParseResult {
  final List<CollectorWishlistItem> items;
  final int skippedPlaceholderCount;
  final int duplicateCount;

  const CollectorWishlistParseResult({
    required this.items,
    this.skippedPlaceholderCount = 0,
    this.duplicateCount = 0,
  });
}

/// Pure-Dart parser for collector wishlists: Douban Notion CSV exports,
/// generic CSV spreadsheets, M3U/M3U8 playlists, and `Artist - Title` text.
class CollectorWishlistParser {
  static const Set<String> _placeholderValues = <String>{
    '',
    '嗯…',
    '嗯...',
    'n/a',
    'na',
    '-',
    '—',
    'unknown',
    'untitled',
  };

  static const Set<String> _titleHeaders = <String>{
    'title',
    'name',
    'release',
    'track',
    '标题',
    '唱片',
    '曲名',
    '歌名',
    '名称',
  };

  static const Set<String> _albumHeaders = <String>{
    'album',
    'album title',
    'record',
    '专辑',
    '专辑名',
  };

  static const Set<String> _artistHeaders = <String>{
    'artist',
    'artists',
    'creator',
    'performer',
    'musician',
    'band',
    '艺人',
    '表演者',
    '音乐人',
    '歌手',
    '乐队',
    '作者',
  };

  static const Set<String> _yearHeaders = <String>{
    'year',
    'date',
    'release date',
    'released',
    '年份',
    '发行时间',
    '发行年份',
    '日期',
  };

  static const Set<String> _editionHeaders = <String>{
    'edition',
    'version',
    'pressing',
    'release type',
    '版本',
    '发行版本',
  };

  static const Set<String> _tagHeaders = <String>{
    'tag',
    'tags',
    'genre',
    'genres',
    'category',
    'style',
    '标签',
    '流派',
    '风格',
    '分类',
  };

  static CollectorWishlistParseResult parseAuto(
    String rawContent, {
    String? fileName,
    DateTime? now,
  }) {
    final cleaned = _stripBom(rawContent).trim();
    if (cleaned.isEmpty) {
      return const CollectorWishlistParseResult(
        items: <CollectorWishlistItem>[],
      );
    }

    final lowerName = (fileName ?? '').toLowerCase();
    if (lowerName.endsWith('.m3u') ||
        lowerName.endsWith('.m3u8') ||
        cleaned.startsWith('#EXTM3U')) {
      return parseM3u(cleaned, source: fileName ?? 'm3u', now: now);
    }

    if (lowerName.endsWith('.csv') || _looksLikeCsv(cleaned)) {
      return parseCsv(cleaned, source: fileName ?? 'csv', now: now);
    }

    return parsePlainText(cleaned, source: fileName ?? 'text', now: now);
  }

  static CollectorWishlistParseResult parseCsv(
    String rawContent, {
    String source = 'csv',
    DateTime? now,
  }) {
    final timestamp = (now ?? DateTime.now()).toUtc();
    final rows = parseCsvRows(_stripBom(rawContent));
    if (rows.isEmpty) {
      return const CollectorWishlistParseResult(
        items: <CollectorWishlistItem>[],
      );
    }

    final header = rows.first.map((c) => c.trim().toLowerCase()).toList();
    final hasHeader =
        header.any(_titleHeaders.contains) ||
        header.any(_albumHeaders.contains) ||
        header.any(_artistHeaders.contains);

    int titleCol = -1;
    int albumCol = -1;
    int artistCol = -1;
    int yearCol = -1;
    int editionCol = -1;
    int tagCol = -1;

    if (hasHeader) {
      for (var i = 0; i < header.length; i++) {
        final col = header[i];
        if (titleCol < 0 && _titleHeaders.contains(col)) {
          titleCol = i;
        } else if (albumCol < 0 && _albumHeaders.contains(col)) {
          albumCol = i;
        } else if (artistCol < 0 && _artistHeaders.contains(col)) {
          artistCol = i;
        } else if (yearCol < 0 && _yearHeaders.contains(col)) {
          yearCol = i;
        } else if (editionCol < 0 && _editionHeaders.contains(col)) {
          editionCol = i;
        } else if (tagCol < 0 && _tagHeaders.contains(col)) {
          tagCol = i;
        }
      }
    }

    final hasExplicitAlbumCol = albumCol >= 0;
    final hasExplicitTrackTitleCol =
        titleCol >= 0 &&
        hasHeader &&
        (header[titleCol] == 'track' ||
            header[titleCol] == '曲名' ||
            header[titleCol] == '歌名');

    if (titleCol < 0 && albumCol >= 0) {
      titleCol = albumCol;
    }
    if (titleCol < 0) {
      titleCol = 0;
    }
    if (artistCol < 0 && rows.first.length > 1 && !hasHeader) {
      artistCol = 1;
    }

    final items = <CollectorWishlistItem>[];
    final seenKeys = <String>{};
    var skippedPlaceholders = 0;
    var duplicates = 0;

    final startRow = hasHeader ? 1 : 0;
    for (var r = startRow; r < rows.length; r++) {
      final row = rows[r];
      if (row.every((cell) => cell.trim().isEmpty)) {
        continue;
      }
      final rawTitle = titleCol < row.length ? row[titleCol].trim() : '';
      final rawAlbum = albumCol >= 0 && albumCol < row.length
          ? row[albumCol].trim()
          : '';
      final rawArtist = artistCol >= 0 && artistCol < row.length
          ? row[artistCol].trim()
          : '';
      if (_isPlaceholder(rawTitle) && _isPlaceholder(rawAlbum)) {
        skippedPlaceholders++;
        continue;
      }

      var title = _isPlaceholder(rawTitle) ? rawAlbum : rawTitle;
      var artist = _isPlaceholder(rawArtist) ? '' : rawArtist;
      if (artist.isEmpty && title.contains(' - ')) {
        final split = title.split(' - ');
        if (split.length >= 2) {
          artist = split.first.trim();
          title = split.sublist(1).join(' - ').trim();
        }
      }

      final album = !_isPlaceholder(rawAlbum)
          ? rawAlbum
          : (hasExplicitTrackTitleCol ? '' : title);
      final kind = hasExplicitTrackTitleCol
          ? CollectorWishlistItemKind.track
          : (hasExplicitAlbumCol && albumCol == titleCol
                ? CollectorWishlistItemKind.album
                : CollectorWishlistItemKind.release);

      final rawYear = yearCol >= 0 && yearCol < row.length
          ? row[yearCol].trim()
          : '';
      final yearMatch = RegExp(r'\b(19|20)\d{2}\b').firstMatch(rawYear);
      final rawEdition = editionCol >= 0 && editionCol < row.length
          ? row[editionCol].trim()
          : '';
      final rawTags = tagCol >= 0 && tagCol < row.length
          ? row[tagCol].trim()
          : '';
      final tags = rawTags.isEmpty
          ? const <String>[]
          : rawTags
                .split(RegExp(r'[,;/、|]+'))
                .map((t) => t.trim())
                .where((t) => t.isNotEmpty)
                .toList(growable: false);

      final year = yearMatch?.group(0) ?? '';
      final dedupKey = _dedupKey(
        artist,
        title,
        year: year,
        edition: rawEdition,
      );
      if (!seenKeys.add(dedupKey)) {
        duplicates++;
        continue;
      }

      items.add(
        CollectorWishlistItem(
          id: 'wl:$dedupKey',
          title: title,
          artist: artist,
          album: album,
          year: year,
          edition: _isPlaceholder(rawEdition) ? '' : rawEdition,
          kind: kind,
          tags: tags,
          source: source,
          addedAt: timestamp,
        ),
      );
    }

    return CollectorWishlistParseResult(
      items: items,
      skippedPlaceholderCount: skippedPlaceholders,
      duplicateCount: duplicates,
    );
  }

  static CollectorWishlistParseResult parseM3u(
    String rawContent, {
    String source = 'm3u',
    DateTime? now,
  }) {
    final timestamp = (now ?? DateTime.now()).toUtc();
    final lines = _stripBom(rawContent).split(RegExp(r'\r?\n'));
    final items = <CollectorWishlistItem>[];
    final seenKeys = <String>{};
    var duplicates = 0;

    String? pendingTitle;
    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) {
        continue;
      }
      if (line.startsWith('#EXTINF:')) {
        final comma = line.indexOf(',');
        if (comma >= 0 && comma + 1 < line.length) {
          pendingTitle = line.substring(comma + 1).trim();
        }
        continue;
      }
      if (line.startsWith('#')) {
        continue;
      }

      final display = (pendingTitle != null && pendingTitle.isNotEmpty)
          ? pendingTitle
          : _stemFromPath(line);
      pendingTitle = null;

      if (_isPlaceholder(display)) {
        continue;
      }

      var artist = '';
      var title = display;
      if (display.contains(' - ')) {
        final parts = display.split(' - ');
        artist = parts.first.trim();
        title = parts.sublist(1).join(' - ').trim();
      }
      final key = _dedupKey(artist, title);
      if (!seenKeys.add(key)) {
        duplicates++;
        continue;
      }
      items.add(
        CollectorWishlistItem(
          id: 'wl:$key',
          title: title,
          artist: artist,
          kind: CollectorWishlistItemKind.track,
          source: source,
          addedAt: timestamp,
        ),
      );
    }

    return CollectorWishlistParseResult(
      items: items,
      duplicateCount: duplicates,
    );
  }

  static CollectorWishlistParseResult parsePlainText(
    String rawContent, {
    String source = 'text',
    DateTime? now,
  }) {
    final timestamp = (now ?? DateTime.now()).toUtc();
    final lines = _stripBom(rawContent).split(RegExp(r'\r?\n'));
    final items = <CollectorWishlistItem>[];
    final seenKeys = <String>{};
    var skipped = 0;
    var duplicates = 0;

    for (final rawLine in lines) {
      var line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) {
        continue;
      }
      // Strip common bullet / numbering prefixes (`- `, `1. `, `* `).
      line = line.replaceFirst(RegExp(r'^(\d+[\.\)]\s*|[-*•]\s*)'), '').trim();
      if (_isPlaceholder(line)) {
        skipped++;
        continue;
      }

      var artist = '';
      var title = line;
      final dashMatch = RegExp(r'\s+[-–—]\s+').firstMatch(line);
      if (dashMatch != null) {
        artist = line.substring(0, dashMatch.start).trim();
        title = line.substring(dashMatch.end).trim();
      }
      if (_isPlaceholder(title)) {
        skipped++;
        continue;
      }

      final key = _dedupKey(artist, title);
      if (!seenKeys.add(key)) {
        duplicates++;
        continue;
      }
      items.add(
        CollectorWishlistItem(
          id: 'wl:$key',
          title: title,
          artist: artist,
          source: source,
          addedAt: timestamp,
        ),
      );
    }

    return CollectorWishlistParseResult(
      items: items,
      skippedPlaceholderCount: skipped,
      duplicateCount: duplicates,
    );
  }

  /// RFC 4180 compliant CSV parser handling quoted fields, escaped quotes
  /// (`""`), and embedded commas/newlines.
  static List<List<String>> parseCsvRows(String input) {
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var inQuotes = false;

    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < input.length && input[i + 1] == '"') {
            cell.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          cell.write(ch);
        }
      } else {
        if (ch == '"') {
          inQuotes = true;
        } else if (ch == ',') {
          row.add(cell.toString());
          cell.clear();
        } else if (ch == '\r') {
          row.add(cell.toString());
          cell.clear();
          rows.add(row);
          row = <String>[];
          if (i + 1 < input.length && input[i + 1] == '\n') {
            i++;
          }
        } else if (ch == '\n') {
          row.add(cell.toString());
          cell.clear();
          rows.add(row);
          row = <String>[];
        } else {
          cell.write(ch);
        }
      }
    }

    if (cell.isNotEmpty || row.isNotEmpty) {
      row.add(cell.toString());
      rows.add(row);
    }
    return rows;
  }

  static bool _looksLikeCsv(String content) {
    final firstLine = content.split(RegExp(r'\r?\n')).first.toLowerCase();
    if (!firstLine.contains(',')) {
      return false;
    }
    final cols = firstLine.split(',').map((c) => c.trim().replaceAll('"', ''));
    return cols.any(_titleHeaders.contains) ||
        cols.any(_albumHeaders.contains) ||
        cols.any(_artistHeaders.contains);
  }

  static bool _isPlaceholder(String value) {
    final normalized = value.trim().toLowerCase();
    return _placeholderValues.contains(normalized);
  }

  static String _dedupKey(
    String artist,
    String title, {
    String year = '',
    String edition = '',
  }) {
    final normArtist = artist.trim().toLowerCase().replaceAll(
      RegExp(r'\s+'),
      ' ',
    );
    final normTitle = title.trim().toLowerCase().replaceAll(
      RegExp(r'\s+'),
      ' ',
    );
    final suffix = <String>[
      if (year.trim().isNotEmpty) year.trim(),
      if (edition.trim().isNotEmpty) edition.trim().toLowerCase(),
    ].join('|');
    return suffix.isEmpty
        ? '$normArtist::$normTitle'
        : '$normArtist::$normTitle::$suffix';
  }

  static String _stemFromPath(String path) {
    final normalized = path.replaceAll('\\', '/');
    final fileName = normalized.split('/').last;
    final dot = fileName.lastIndexOf('.');
    return dot > 0 ? fileName.substring(0, dot) : fileName;
  }

  static String _stripBom(String input) {
    if (input.startsWith('\uFEFF')) {
      return input.substring(1);
    }
    return input;
  }
}
