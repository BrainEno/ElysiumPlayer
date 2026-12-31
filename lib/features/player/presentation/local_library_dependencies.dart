import '../../../core/onboarding/getting_started_store.dart';
import '../../lyrics/domain/online/online_lyric_match_cache.dart';
import '../../lyrics/domain/online/song_lyrics_lookup.dart';
import '../../lyrics/domain/online/song_tags.dart';
import '../../lyrics/domain/services/lyric_file_import_service.dart';
import '../domain/repositories/local_media_collection_repository.dart';
import '../domain/repositories/local_media_library_repository.dart';
import '../domain/repositories/local_media_metadata_repository.dart';
import '../domain/repositories/play_history_repository.dart';
import '../domain/services/album_cover_search_service.dart';
import '../domain/services/audio_library_import_service.dart';
import '../domain/services/audio_player_service.dart';
import '../domain/services/library_lyrics_auto_linker.dart';
import '../domain/services/local_media_relink_service.dart';
import '../domain/services/media_import_service.dart';
import '../domain/services/playback_lyrics_availability.dart';
import '../domain/services/playback_session_service.dart';
import '../domain/services/playlist_cover_storage.dart';
import '../domain/services/watched_folder_sync_engine.dart';
import 'playback_screen_dependencies.dart';

/// What "add lyrics to this local song" is made of.
///
/// Two required things: the resolver that decides whether the song already
/// has a lyric project (and repairs the queue flag while it is there), and the
/// file importer; the online lookup and the player for its timing preview are
/// optional (D-054). The resolver already bundles the project repository, the media
/// metadata repository, the playback session and the path canonicalizer — the
/// exact quartet the import writes back through — so this object does not
/// repeat them.
class LyricsImportDependencies {
  final PlaybackLyricsResolver lyricsResolver;
  final LyricFileImportService importer;

  /// Searches the lyric sites for 联网获取歌词 (D-054); null hides the option.
  final SongLyricsLookup? songLyricsLookup;

  /// Lets the timing preview follow and seek the song; null shows the
  /// fetched lyrics without the listen-and-check controls.
  final AudioPlayerService? audioPlayer;

  /// Reads the song file's tags for a second search when its name finds
  /// nothing (D-055); null searches by the name only.
  final SongTagReader? songTagReader;

  /// Optional persistent offline cache for online lyric matches and negative
  /// misses; null runs without persistent cross-session caching.
  final OnlineLyricMatchCache? onlineLyricMatchCache;

  const LyricsImportDependencies({
    required this.lyricsResolver,
    required this.importer,
    this.songLyricsLookup,
    this.audioPlayer,
    this.songTagReader,
    this.onlineLyricMatchCache,
  });
}

/// What the local-music library surfaces are made of.
///
/// One bundle for the whole area — the five library sections (songs, artists,
/// albums, favourites, playlists), the two player bars and quick play. They used
/// to each reach for the app-wide singleton in `initState`, which is why none of
/// them could be built in a test without the real on-disk library, the real
/// audio engine and the real session.
///
/// Split by use rather than by screen on purpose: a section needs the library,
/// the metadata overrides and the session; quick play needs the importer and the
/// audio player; the bars need the collection repository. Passing one object the
/// assembly layer owns keeps a screen from growing three optional fields with
/// three locator fallbacks, and keeps the number of dependency classes from
/// tracking the number of screens.
class LocalLibraryDependencies {
  final LocalMediaLibraryRepository libraryRepository;
  final LocalMediaCollectionRepository collectionRepository;
  final LocalMediaMetadataRepository metadataRepository;
  final PlayHistoryRepository playHistoryRepository;
  final LocalMediaRelinkService relinkService;
  final AudioLibraryImportService libraryImportService;
  final PlaybackSessionService playbackSession;
  final AudioPlayerService audioPlayer;
  final LyricsImportDependencies lyricsImport;

  /// Pairs lyric files in the library folder with songs when the library
  /// opens or rescans (decision D-033). Null in tests that do not need it.
  final LibraryLyricsAutoLinker? lyricsAutoLinker;

  /// The phone's 导入音频或视频 (D-056): picks audio or video, keeps a copy
  /// in the app's folder and extracts the sound of videos. Null on desktop,
  /// where songs stay where they are.
  final MediaImportService? mediaImport;

  /// Where the phone's 开始使用 checklist (D-071) is remembered; null hides
  /// it.
  final GettingStartedStore? gettingStartedStore;

  /// Manages watched music folders with startup/resume throttled auto-sync and
  /// external-drive disconnect protection (#258); null hides the entry.
  final WatchedFolderSyncEngine? watchedFolderSyncEngine;

  /// Persists custom playlist cover images inside managed app storage.
  final PlaylistCoverStorage? playlistCoverStorage;

  /// Searches and downloads album covers from public online sources (#617).
  final AlbumCoverSearchService? albumCoverSearchService;

  /// Optional KTV screen collaborators so the global player bar can enter KTV
  /// mode directly from the microphone button.
  final ImmersiveKtvDependencies? immersiveKtv;

  const LocalLibraryDependencies({
    required this.libraryRepository,
    required this.collectionRepository,
    required this.metadataRepository,
    required this.playHistoryRepository,
    required this.relinkService,
    required this.libraryImportService,
    required this.playbackSession,
    required this.audioPlayer,
    required this.lyricsImport,
    this.lyricsAutoLinker,
    this.mediaImport,
    this.gettingStartedStore,
    this.watchedFolderSyncEngine,
    this.playlistCoverStorage,
    this.albumCoverSearchService,
    this.immersiveKtv,
  });
}
