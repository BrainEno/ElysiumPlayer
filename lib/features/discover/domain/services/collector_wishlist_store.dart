import '../models/collector_wishlist_models.dart';
import 'collector_wishlist_parser.dart';

/// Diagnostic exception thrown when reading or persisting the collector
/// wishlist fails (e.g., corrupted JSON, invalid schema, or I/O failure).
class CollectorWishlistStorageException implements Exception {
  final String message;
  final String? path;
  final Object? cause;

  const CollectorWishlistStorageException(
    this.message, {
    this.path,
    this.cause,
  });

  @override
  String toString() => message;
}

/// Persistent local store for the user's collector wishlist (imported from
/// Douban CSV, M3U8 playlists, or pasted text).
abstract class CollectorWishlistStore {
  Future<List<CollectorWishlistItem>> loadItems();

  Future<CollectorWishlistParseResult> importText(
    String rawText, {
    String? sourceName,
  });

  Future<CollectorWishlistParseResult> importFile(String filePath);

  Future<void> removeItem(String id);

  Future<void> clear();
}
