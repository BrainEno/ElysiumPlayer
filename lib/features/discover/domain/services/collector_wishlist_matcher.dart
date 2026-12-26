import '../../../player/domain/models/local_media_library_entry.dart';
import '../models/collector_wishlist_models.dart';

/// Pure-Dart matcher that compares collector wishlist entries against the
/// user's local media library to identify already-owned vs. missing releases.
class CollectorWishlistMatcher {
  static CollectorWishlistSummary matchAgainstLibrary({
    required List<CollectorWishlistItem> items,
    required List<LocalMediaLibraryEntry> libraryEntries,
  }) {
    final indexed = libraryEntries
        .where((e) => !e.isMissing)
        .map(_IndexedTrack.fromEntry)
        .toList(growable: false);

    final matched = <CollectorWishlistItem>[];
    var ownedCount = 0;

    for (final item in items) {
      final hitPath = _findMatch(item, indexed);
      if (hitPath != null) {
        ownedCount++;
        matched.add(item.copyWith(matchedLocalPath: hitPath));
      } else {
        matched.add(item.copyWith(clearMatchedLocalPath: true));
      }
    }

    return CollectorWishlistSummary(
      items: List<CollectorWishlistItem>.unmodifiable(matched),
      ownedCount: ownedCount,
      missingCount: matched.length - ownedCount,
    );
  }

  static String? _findMatch(
    CollectorWishlistItem item,
    List<_IndexedTrack> library,
  ) {
    final targetTitle = normalizeText(item.title);
    final targetAlbum = normalizeText(item.album);
    final targetArtist = normalizeText(item.artist);

    if (targetTitle.isEmpty && targetAlbum.isEmpty) {
      return null;
    }

    for (final track in library) {
      final titleHit =
          targetTitle.isNotEmpty &&
          (track.title == targetTitle ||
              track.album == targetTitle ||
              (targetTitle.length >= 4 &&
                  track.pathStem.contains(targetTitle)));
      final albumHit =
          targetAlbum.isNotEmpty &&
          (track.album == targetAlbum ||
              (targetAlbum.length >= 4 &&
                  track.pathStem.contains(targetAlbum)));

      if (!titleHit && !albumHit) {
        continue;
      }

      if (targetArtist.isEmpty) {
        return track.sourcePath;
      }

      final artistHit =
          track.artist == targetArtist ||
          track.artist.contains(targetArtist) ||
          targetArtist.contains(track.artist) && track.artist.length >= 3 ||
          track.pathNormalized.contains(targetArtist);
      if (artistHit) {
        return track.sourcePath;
      }
    }

    return null;
  }

  /// Normalizes strings for resilient matching across Japanese, Chinese,
  /// accented Latin, and parenthetical edition/remaster tags.
  static String normalizeText(String raw) {
    var s = raw.trim().toLowerCase();
    // Strip common edition suffixes like "(Remastered)", "[FLAC]", "（再版）".
    s = s.replaceAll(RegExp(r'[\(\[（【][^)\]）】]{1,40}[\)\]）】]'), ' ');
    // Strip punctuation while preserving CJK, Hiragana/Katakana, and alphanumerics.
    s = s.replaceAll(RegExp(r'''[^\p{L}\p{N}]+''', unicode: true), ' ');
    return s.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}

class _IndexedTrack {
  final String sourcePath;
  final String title;
  final String artist;
  final String album;
  final String pathStem;
  final String pathNormalized;

  const _IndexedTrack({
    required this.sourcePath,
    required this.title,
    required this.artist,
    required this.album,
    required this.pathStem,
    required this.pathNormalized,
  });

  factory _IndexedTrack.fromEntry(LocalMediaLibraryEntry entry) {
    final normalizedPath = entry.sourcePath.replaceAll('\\', '/');
    final fileName = normalizedPath.split('/').last;
    final dot = fileName.lastIndexOf('.');
    final stem = dot > 0 ? fileName.substring(0, dot) : fileName;

    return _IndexedTrack(
      sourcePath: entry.sourcePath,
      title: CollectorWishlistMatcher.normalizeText(
        entry.embeddedTitle ?? stem,
      ),
      artist: CollectorWishlistMatcher.normalizeText(
        entry.embeddedArtist ?? '',
      ),
      album: CollectorWishlistMatcher.normalizeText(entry.embeddedAlbum ?? ''),
      pathStem: CollectorWishlistMatcher.normalizeText(stem),
      pathNormalized: CollectorWishlistMatcher.normalizeText(normalizedPath),
    );
  }
}
