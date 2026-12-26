/// Match status of a collector wishlist item against the user's local library.
enum CollectorWishlistMatchStatus { owned, missing }

/// One album, release, or track imported from a personal wishlist (Douban CSV,
/// M3U8 playlist, or plain-text list).
class CollectorWishlistItem {
  final String id;
  final String title;
  final String artist;
  final String album;
  final String year;
  final List<String> tags;
  final String source;
  final String? matchedLocalPath;
  final DateTime addedAt;

  const CollectorWishlistItem({
    required this.id,
    required this.title,
    this.artist = '',
    this.album = '',
    this.year = '',
    this.tags = const <String>[],
    this.source = 'manual',
    this.matchedLocalPath,
    required this.addedAt,
  });

  CollectorWishlistMatchStatus get matchStatus =>
      matchedLocalPath != null && matchedLocalPath!.isNotEmpty
      ? CollectorWishlistMatchStatus.owned
      : CollectorWishlistMatchStatus.missing;

  bool get isOwned => matchStatus == CollectorWishlistMatchStatus.owned;

  String get displayQuery {
    final parts = <String>[
      if (artist.trim().isNotEmpty) artist.trim(),
      if (title.trim().isNotEmpty) title.trim(),
    ];
    return parts.isEmpty ? album.trim() : parts.join(' ');
  }

  CollectorWishlistItem copyWith({
    String? title,
    String? artist,
    String? album,
    String? year,
    List<String>? tags,
    String? source,
    String? matchedLocalPath,
    bool clearMatchedLocalPath = false,
    DateTime? addedAt,
  }) {
    return CollectorWishlistItem(
      id: id,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      year: year ?? this.year,
      tags: tags ?? this.tags,
      source: source ?? this.source,
      matchedLocalPath: clearMatchedLocalPath
          ? null
          : (matchedLocalPath ?? this.matchedLocalPath),
      addedAt: addedAt ?? this.addedAt,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'year': year,
    'tags': tags,
    'source': source,
    if (matchedLocalPath != null) 'matchedLocalPath': matchedLocalPath,
    'addedAt': addedAt.toUtc().toIso8601String(),
  };

  factory CollectorWishlistItem.fromJson(Map<String, Object?> json) {
    final rawTags = json['tags'];
    final tags = rawTags is List
        ? rawTags.whereType<String>().toList(growable: false)
        : const <String>[];
    return CollectorWishlistItem(
      id: (json['id'] as String? ?? '').trim(),
      title: (json['title'] as String? ?? '').trim(),
      artist: (json['artist'] as String? ?? '').trim(),
      album: (json['album'] as String? ?? '').trim(),
      year: (json['year'] as String? ?? '').trim(),
      tags: tags,
      source: (json['source'] as String? ?? 'manual').trim(),
      matchedLocalPath: (json['matchedLocalPath'] as String?)?.trim(),
      addedAt:
          DateTime.tryParse(json['addedAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }
}

/// Aggregated wishlist summary after matching against the local library.
class CollectorWishlistSummary {
  final List<CollectorWishlistItem> items;
  final int ownedCount;
  final int missingCount;

  const CollectorWishlistSummary({
    required this.items,
    required this.ownedCount,
    required this.missingCount,
  });

  int get total => items.length;
}

/// Official storefront & open-archive lookup URLs for a wishlist entry.
class CollectorLookupLinks {
  final Uri bandcamp;
  final Uri ototoy;
  final Uri discogs;
  final Uri internetArchive;

  const CollectorLookupLinks({
    required this.bandcamp,
    required this.ototoy,
    required this.discogs,
    required this.internetArchive,
  });

  factory CollectorLookupLinks.forItem(CollectorWishlistItem item) {
    final q = item.displayQuery;
    return CollectorLookupLinks(
      bandcamp: Uri.https('bandcamp.com', '/search', <String, String>{'q': q}),
      ototoy: Uri.https('ototoy.jp', '/find/', <String, String>{'q': q}),
      discogs: Uri.https('www.discogs.com', '/search/', <String, String>{
        'q': q,
        'type': 'release',
      }),
      internetArchive: Uri.https('archive.org', '/search', <String, String>{
        'query': q,
        'and[]': 'mediatype:"audio"',
      }),
    );
  }
}
