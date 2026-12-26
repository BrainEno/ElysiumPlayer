/// Match status of a collector wishlist item against the user's local library.
enum CollectorWishlistMatchStatus { owned, needsReview, missing }

/// Granular entity kind for a collector wishlist entry.
enum CollectorWishlistItemKind {
  unknown,
  track,
  album,
  artist,
  release;

  static CollectorWishlistItemKind tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return CollectorWishlistItemKind.unknown;
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return CollectorWishlistItemKind.unknown;
  }
}

/// One candidate local library match evaluated during wishlist matching.
class CollectorWishlistMatchCandidate {
  final String localPath;
  final String title;
  final String artist;
  final String album;
  final String year;
  final String edition;
  final double confidence;
  final String reason;

  const CollectorWishlistMatchCandidate({
    required this.localPath,
    required this.title,
    this.artist = '',
    this.album = '',
    this.year = '',
    this.edition = '',
    required this.confidence,
    required this.reason,
  });
}

/// One album, release, or track imported from a personal wishlist (Douban CSV,
/// M3U8 playlist, or plain-text list).
class CollectorWishlistItem {
  final String id;
  final String title;
  final String artist;
  final String album;
  final String year;
  final String edition;
  final CollectorWishlistItemKind kind;
  final List<String> tags;
  final String source;
  final String? matchedLocalPath;
  final CollectorWishlistMatchStatus? _explicitMatchStatus;
  final double? matchConfidence;
  final String? matchReason;
  final List<CollectorWishlistMatchCandidate> matchCandidates;
  final DateTime addedAt;

  const CollectorWishlistItem({
    required this.id,
    required this.title,
    this.artist = '',
    this.album = '',
    this.year = '',
    this.edition = '',
    this.kind = CollectorWishlistItemKind.unknown,
    this.tags = const <String>[],
    this.source = 'manual',
    this.matchedLocalPath,
    CollectorWishlistMatchStatus? matchStatus,
    this.matchConfidence,
    this.matchReason,
    this.matchCandidates = const <CollectorWishlistMatchCandidate>[],
    required this.addedAt,
  }) : _explicitMatchStatus = matchStatus;

  CollectorWishlistMatchStatus get matchStatus {
    final explicit = _explicitMatchStatus;
    if (explicit != null) {
      return explicit;
    }
    return matchedLocalPath != null && matchedLocalPath!.isNotEmpty
        ? CollectorWishlistMatchStatus.owned
        : CollectorWishlistMatchStatus.missing;
  }

  bool get isOwned => matchStatus == CollectorWishlistMatchStatus.owned;
  bool get needsReview =>
      matchStatus == CollectorWishlistMatchStatus.needsReview;
  bool get isMissing => matchStatus == CollectorWishlistMatchStatus.missing;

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
    String? edition,
    CollectorWishlistItemKind? kind,
    List<String>? tags,
    String? source,
    String? matchedLocalPath,
    bool clearMatchedLocalPath = false,
    CollectorWishlistMatchStatus? matchStatus,
    bool clearMatchStatus = false,
    double? matchConfidence,
    bool clearMatchConfidence = false,
    String? matchReason,
    bool clearMatchReason = false,
    List<CollectorWishlistMatchCandidate>? matchCandidates,
    DateTime? addedAt,
  }) {
    return CollectorWishlistItem(
      id: id,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      year: year ?? this.year,
      edition: edition ?? this.edition,
      kind: kind ?? this.kind,
      tags: tags ?? this.tags,
      source: source ?? this.source,
      matchedLocalPath: clearMatchedLocalPath
          ? null
          : (matchedLocalPath ?? this.matchedLocalPath),
      matchStatus: clearMatchStatus
          ? null
          : (matchStatus ?? _explicitMatchStatus),
      matchConfidence: clearMatchConfidence
          ? null
          : (matchConfidence ?? this.matchConfidence),
      matchReason: clearMatchReason ? null : (matchReason ?? this.matchReason),
      matchCandidates: matchCandidates ?? this.matchCandidates,
      addedAt: addedAt ?? this.addedAt,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'year': year,
    if (edition.isNotEmpty) 'edition': edition,
    if (kind != CollectorWishlistItemKind.unknown) 'kind': kind.name,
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
      edition: (json['edition'] as String? ?? '').trim(),
      kind: CollectorWishlistItemKind.tryParse(json['kind'] as String?),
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
  final int needsReviewCount;
  final int missingCount;

  const CollectorWishlistSummary({
    required this.items,
    required this.ownedCount,
    this.needsReviewCount = 0,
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
