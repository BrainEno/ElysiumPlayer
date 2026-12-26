import '../models/collector_wishlist_models.dart';
import 'collector_wishlist_parser.dart';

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
