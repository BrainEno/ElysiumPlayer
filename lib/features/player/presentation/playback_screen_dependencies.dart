import '../../lyrics/domain/online/song_lyrics_lookup.dart';
import '../../lyrics/domain/online/song_tags.dart';
import '../../lyrics/domain/services/lyric_file_import_service.dart';
import '../../lyrics/domain/services/project_lyric_retranscription.dart';
import '../../project/domain/repositories/project_repository.dart';
import '../domain/repositories/local_media_collection_repository.dart';
import '../domain/repositories/local_media_metadata_repository.dart';
import '../domain/services/ab_loop_service.dart';
import '../domain/services/album_cover_search_service.dart';
import '../domain/services/audio_path_canonicalizer.dart';
import '../domain/services/audio_player_service.dart';
import '../domain/services/audio_preview_service.dart';
import '../domain/services/ktv_microphone_service.dart';
import '../domain/services/ktv_recording_service.dart';
import '../domain/services/ktv_take_history_store.dart';
import '../domain/services/playback_lyrics_availability.dart';
import '../domain/services/playback_session_service.dart';
import '../domain/services/playlist_cover_storage.dart';
import '../domain/services/sleep_timer_service.dart';
import 'local_library_dependencies.dart';

/// What the lyric-project player screen needs, decided outside of it.
///
/// Phase 4.2 migration: the screen used to read these three from
/// `AppServices.instance` in `initState`. The assembly layer
/// (`lib/app/playback_assembly.dart`) now builds this object, so the screen can
/// be handed a fake repository and a fake session without the process-wide
/// singleton — the same seam the lyric editor and the review inbox already use.
///
/// The fullscreen KTV surface travels as one bundle ([immersiveKtv]) instead of
/// as two loose repositories: everything it needs from playback is decided in
/// the same place as the rest of this object.
class PlayerScreenDependencies {
  final ProjectRepository projectRepository;
  final AudioPlayerService audioPlayer;
  final PlaybackSessionService playbackSession;

  /// Only used when opening the fullscreen KTV view from this screen.
  final ImmersiveKtvDependencies immersiveKtv;

  /// Reads pasted text and lyric files for 添加歌词 on a project without
  /// timed lyrics (D-054); null hides those actions.
  final LyricFileImportService? lyricFileImport;

  /// Searches the lyric sites for the same action; null hides 联网获取.
  final SongLyricsLookup? songLyricsLookup;

  /// Reads the audio file's tags so 联网获取 still finds the song when the
  /// project is named after a recording (D-055).
  final SongTagReader? songTagReader;

  /// Runs desktop local ASR recognition directly on the current project when
  /// the song has no lyrics or online lookup fails (#614); null on mobile.
  final ProjectLyricRetranscriber? lyricRetranscriber;

  const PlayerScreenDependencies({
    required this.projectRepository,
    required this.audioPlayer,
    required this.playbackSession,
    required this.immersiveKtv,
    this.lyricFileImport,
    this.songLyricsLookup,
    this.songTagReader,
    this.lyricRetranscriber,
  });

  /// The importer for pasted text and files, from either field.
  LyricFileImportService? get lyricsImporter =>
      lyricFileImport ?? songLyricsLookup?.importer;
}

/// Route arguments for [Routes.nowPlaying].
class NowPlayingRouteArgs {
  /// Opens Now Playing directly in lyrics mode when true (e.g. tapping the
  /// player bar's album artwork or lyrics button).
  final bool showLyrics;

  const NowPlayingRouteArgs({this.showLyrics = false});
}

/// What the app-scoped Now Playing screen needs.
///
/// Three things travel together: the session drives the transport, the audio
/// player answers "where are we", and the lyrics resolver answers "is there a
/// lyric project behind this song" (which also repairs the queue's cached
/// `hasLyrics` flag). The resolver bundles four services into one field; see
/// [PlaybackLyricsResolver].
class NowPlayingDependencies {
  final PlaybackSessionService playbackSession;
  final AudioPlayerService audioPlayer;
  final PlaybackLyricsResolver lyricsResolver;

  /// Only used by the queue panel's "save queue as playlist".
  final LocalMediaCollectionRepository localCollectionRepository;

  /// Only used when opening the fullscreen KTV view from Now Playing.
  final ImmersiveKtvDependencies immersiveKtv;

  /// Optional app-scoped sleep timer; null hides the sleep timer button.
  final SleepTimerService? sleepTimer;

  /// Optional app-scoped A-B section repeat service; null hides the A-B button.
  final AbLoopService? abLoop;

  /// Persists custom playlist cover images when creating a playlist from queue.
  final PlaylistCoverStorage? playlistCoverStorage;

  /// Edits song title, artist, album and cover directly from Now Playing.
  final LocalMediaMetadataRepository? metadataRepository;

  /// Online album cover search service for cover right-click / edit dialog.
  final AlbumCoverSearchService? albumCoverSearchService;

  /// Lyrics import / online lookup bundle for direct listening lyrics.
  final LyricsImportDependencies? lyricsImport;

  /// Desktop local AI recognition entry point (creates a lyric project only
  /// when explicitly requested).
  final ProjectLyricRetranscriber? lyricRetranscriber;

  const NowPlayingDependencies({
    required this.playbackSession,
    required this.audioPlayer,
    required this.lyricsResolver,
    required this.localCollectionRepository,
    required this.immersiveKtv,
    this.sleepTimer,
    this.abLoop,
    this.playlistCoverStorage,
    this.metadataRepository,
    this.albumCoverSearchService,
    this.lyricsImport,
    this.lyricRetranscriber,
  });
}

/// Everything the one fullscreen KTV surface is made of.
///
/// The five playback collaborators plus the four KTV services. They used to be
/// split: `ImmersiveKtvScreen` took the playback five while the unreachable
/// `_FullScreenKtvView` kept microphone, recording and take history to itself,
/// which is how the recording UI lost every entry point when that view was
/// deleted. One bundle means one place to see — and one place to test — that a
/// screen gets the whole studio or none of it.
class ImmersiveKtvDependencies {
  final ProjectRepository projectRepository;
  final LocalMediaMetadataRepository metadataRepository;
  final AudioPlayerService audioPlayer;
  final PlaybackSessionService playbackSession;
  final AudioPathCanonicalizer pathCanonicalizer;
  final KtvMicrophoneService microphoneService;
  final KtvRecordingService recordingService;
  final KtvTakeHistoryStore takeHistoryStore;

  /// Independent preview channel for auditing a take; never the queue player.
  final AudioPreviewService previewService;

  const ImmersiveKtvDependencies({
    required this.projectRepository,
    required this.metadataRepository,
    required this.audioPlayer,
    required this.playbackSession,
    required this.pathCanonicalizer,
    required this.microphoneService,
    required this.recordingService,
    required this.takeHistoryStore,
    required this.previewService,
  });
}
