import '../../player/domain/repositories/local_media_library_repository.dart';
import '../../player/domain/services/playback_session_service.dart';
import '../../transfer/domain/services/bittorrent_engine_adapter.dart';
import '../../transfer/domain/services/unified_download_manager.dart';
import '../domain/services/album_archive_import_service.dart';
import '../domain/services/collector_wishlist_store.dart';
import '../domain/services/discover_search_history_store.dart';
import '../domain/services/open_audio_discovery_service.dart';
import '../domain/services/user_resource_import_service.dart';

class OpenAudioDiscoverDependencies {
  final OpenAudioDiscoveryService discoveryService;
  final LocalMediaLibraryRepository localLibrary;
  final PlaybackSessionService playbackSession;
  final DiscoverSearchHistoryStore? searchHistoryStore;
  final UserResourceImportService? resourceImportService;
  final UnifiedDownloadManager? downloadManager;
  final BitTorrentEngineAdapter bitTorrentAdapter;
  final CollectorWishlistStore? collectorWishlistStore;
  final AlbumArchiveImportService? albumArchiveImportService;

  const OpenAudioDiscoverDependencies({
    required this.discoveryService,
    required this.localLibrary,
    required this.playbackSession,
    this.searchHistoryStore,
    this.resourceImportService,
    this.downloadManager,
    this.bitTorrentAdapter = const UnavailableBitTorrentEngineAdapter(),
    this.collectorWishlistStore,
    this.albumArchiveImportService,
  });
}
