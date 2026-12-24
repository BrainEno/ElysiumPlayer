import '../features/lyrics/data/services/audio_file_song_tag_reader.dart';
import '../features/player/domain/services/auto_online_lyrics_service.dart';
import '../features/player/domain/services/playback_lyrics_availability.dart';
import '../features/player/presentation/playback_screen_dependencies.dart';
import 'app_services.dart';
import 'local_library_assembly.dart';
import 'lyric_editor_assembly.dart';

final Expando<AutoOnlineLyricsService> _autoOnlineLyricsCache =
    Expando<AutoOnlineLyricsService>('autoOnlineLyricsService');

/// Builds the lyric resolver every playback surface shares.
///
/// The four collaborators (project repository, media metadata repository,
/// playback session, path canonicalizer) always travel together — resolution
/// writes the corrected `hasLyrics` flag back through the session — so the
/// assembly layer binds them once instead of each widget reaching for four
/// services of its own.
PlaybackLyricsResolver buildPlaybackLyricsResolver(AppServices services) {
  return PlaybackLyricsResolver(
    projectRepository: services.projectRepository,
    metadataRepository: services.localMediaMetadataRepository,
    playbackSession: services.playbackSessionService,
    pathCanonicalizer: services.audioPathCanonicalizer,
  );
}

/// Builds a shared [AutoOnlineLyricsService] per [AppServices] instance so
/// in-flight lookups and session miss caches are reused across Now Playing
/// and the mobile 歌词 screen.
AutoOnlineLyricsService buildAutoOnlineLyricsService(AppServices services) {
  final cached = _autoOnlineLyricsCache[services];
  if (cached != null) return cached;
  final created = AutoOnlineLyricsService(
    lookup: buildSongLyricsLookup(services),
    lyricsResolver: buildPlaybackLyricsResolver(services),
    tagReader: readAudioFileSongTags,
  );
  _autoOnlineLyricsCache[services] = created;
  return created;
}

/// What `/project/:id/player` is made of.
PlayerScreenDependencies assemblePlayerScreenDependencies(
  AppServices services,
) {
  return PlayerScreenDependencies(
    projectRepository: services.projectRepository,
    audioPlayer: services.audioPlayerService,
    playbackSession: services.playbackSessionService,
    immersiveKtv: assembleImmersiveKtvDependencies(services),
    lyricFileImport: services.lyricFileImportService,
    songLyricsLookup: buildSongLyricsLookup(services),
    songTagReader: readAudioFileSongTags,
  );
}

/// What `/now-playing` (and `/quick-play`'s remote fallback) is made of.
NowPlayingDependencies assembleNowPlayingDependencies(AppServices services) {
  return NowPlayingDependencies(
    playbackSession: services.playbackSessionService,
    audioPlayer: services.audioPlayerService,
    lyricsResolver: buildPlaybackLyricsResolver(services),
    localCollectionRepository: services.localMediaCollectionRepository,
    immersiveKtv: assembleImmersiveKtvDependencies(services),
    autoOnlineLyrics: buildAutoOnlineLyricsService(services),
    lyricsImport: assembleLyricsImportDependencies(services),
  );
}

/// What the one fullscreen KTV surface is made of.
///
/// Nine collaborators in one object: the five playback ones it already had,
/// plus microphone, recording, take history and the audition channel that made
/// up the KTV studio. Assembled here so the screen never reaches for the
/// locator and a widget test can hand it fakes instead of hardware.
ImmersiveKtvDependencies assembleImmersiveKtvDependencies(
  AppServices services,
) {
  return ImmersiveKtvDependencies(
    projectRepository: services.projectRepository,
    metadataRepository: services.localMediaMetadataRepository,
    audioPlayer: services.audioPlayerService,
    playbackSession: services.playbackSessionService,
    pathCanonicalizer: services.audioPathCanonicalizer,
    microphoneService: services.ktvMicrophoneService,
    recordingService: services.ktvRecordingService,
    takeHistoryStore: services.ktvTakeHistoryStore,
    previewService: services.audioPreviewService,
  );
}
