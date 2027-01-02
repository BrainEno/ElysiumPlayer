import '../features/import/presentation/transcription_import_dependencies.dart';
import '../features/lyrics/data/services/audio_file_song_tag_reader.dart';
import '../features/lyrics/domain/models/lyric_review_queue.dart';
import '../features/lyrics/presentation/controllers/lyric_export_coordinator.dart';
import '../features/player/domain/services/playback_lyrics_project_linker.dart';
import '../features/player/domain/services/playback_session_service.dart';
import '../features/player/presentation/widgets/lyrics_source_sheet.dart';
import '../features/player/presentation/widgets/song_lyrics_acquisition.dart';
import '../features/player/presentation/widgets/song_lyrics_preview_dialog.dart';
import '../features/project/data/services/file_project_accompaniment_importer.dart';
import '../features/project/domain/models/lyric_review_overview.dart';
import '../features/project/domain/models/project_manifest.dart';
import '../features/project/domain/services/project_deletion_service.dart';
import '../features/project/presentation/project_detail_dependencies.dart';
import '../features/project/presentation/project_list_dependencies.dart';
import '../features/transcription/data/services/desktop_video_audio_extractor.dart';
import '../features/transcription/data/services/independent_project_rerun_workflow.dart';
import '../features/transcription/data/services/video_audio_probe_service.dart';
import '../features/transcription/presentation/movie_subtitle_workshop_dependencies.dart';
import 'agent_mcp_assembly.dart';
import 'app_services.dart';
import 'lyric_editor_assembly.dart';
import 'transcription_assembly.dart';

/// Builds dependencies for screens outside the playback and library surfaces.
ProjectDetailDependencies assembleProjectDetailDependencies(
  AppServices services,
) {
  // One coordinator per detail page keeps the last export format handy.
  final lyricExport = LyricExportCoordinator();
  return ProjectDetailDependencies(
    projectRepository: services.projectRepository,
    accompanimentImporter: FileProjectAccompanimentImporter(
      projectRepository: services.projectRepository,
    ),
    vocalImporter: FileProjectAccompanimentImporter(
      projectRepository: services.projectRepository,
    ),
    playbackSourceUpdater:
        services.playbackSessionService is ActiveProjectPlaybackSourceUpdater
        ? services.playbackSessionService as ActiveProjectPlaybackSourceUpdater
        : null,
    transcriptionWorkflow: services.createProjectTranscriptionWorkflow(),
    asrRuntimeSetupDependencies: assembleAsrRuntimeSetupDependencies(services),
    deletionService: assembleProjectDeletionService(services),
    reviewCounter: countProjectLyricReview,
    independentRerun: IndependentProjectRerunWorkflow(
      projects: services.projectRepository,
      settings: services.transcriptionSettingsStore,
      profiles: services.transcriptionProfileResolver,
      runtime: services.asrRuntimeManager,
      resources: services.asrResourceCoordinator,
    ),
    exportLyrics: (context, project) async {
      await lyricExport.export(
        context,
        service: services.lyricFileExportService,
        projects: services.projectRepository,
        project: project,
        document: project.lyricDocument,
      );
    },
    fetchOnlineLyrics: (context, project, {onFallbackToLocalAsr}) =>
        addLyricsToProject(
          context,
          project: project,
          repository: services.projectRepository,
          importer: services.lyricFileImportService,
          lookup: buildSongLyricsLookup(services),
          choice: LyricsSourceChoice.online,
          tagReader: readAudioFileSongTags,
          onFallbackToLocalAsr: onFallbackToLocalAsr,
          playback: SongLyricsPreviewPlayback(
            positionStream: services.audioPlayerService.positionStream,
            currentPosition: () =>
                services.audioPlayerService.currentState.position,
            isCurrentSong: () =>
                services
                    .playbackSessionService
                    .currentState
                    .currentItem
                    ?.projectId ==
                project.id,
            seek: services.playbackSessionService.seek,
            togglePlayPause: services.playbackSessionService.togglePlayPause,
          ),
        ),
    importLyricsFile: (context, project, {onFallbackToLocalAsr}) =>
        addLyricsToProject(
          context,
          project: project,
          repository: services.projectRepository,
          importer: services.lyricFileImportService,
          lookup: buildSongLyricsLookup(services),
          choice: LyricsSourceChoice.file,
          tagReader: readAudioFileSongTags,
        ),
    applyLyricsToSong: (project) async {
      final audioPath = project.audioAsset?.originalPath.trim() ?? '';
      if (audioPath.isEmpty) {
        throw StateError('当前工程缺少音频文件，无法应用到歌曲');
      }
      await linkPlaybackLyricsProject(
        audioPath: audioPath,
        projectId: project.id,
        metadataRepository: services.localMediaMetadataRepository,
        playbackSession: services.playbackSessionService,
        pathCanonicalizer: services.audioPathCanonicalizer,
      );
    },
  );
}

/// The lyric editor's 建议复核 counts for the project page (D-069), with the
/// audio length the editor uses so both pages report the same number.
ProjectLyricReviewOverview countProjectLyricReview(ProjectManifest project) {
  final document = project.lyricDocument;
  if (document == null) {
    return const ProjectLyricReviewOverview(
      suggested: 0,
      mustCheck: 0,
      reviewed: 0,
    );
  }
  final queue = LyricReviewQueue.build(
    document,
    audioDuration: project.audioAsset?.duration,
  );
  return ProjectLyricReviewOverview(
    suggested: queue.needsReviewCount,
    mustCheck: queue.mustCheckCount,
    reviewed: queue.reviewedLines,
  );
}

/// Deletes projects into 最近删除 (D-063, D-064).
ProjectDeletionService assembleProjectDeletionService(AppServices services) =>
    services.projectDeletionService;

ProjectListDependencies assembleProjectListDependencies(AppServices services) {
  return ProjectListDependencies(
    projectRepository: services.projectRepository,
    deletionService: assembleProjectDeletionService(services),
    canonicalizeAudioPath: services.audioPathCanonicalizer.canonicalize,
  );
}

TranscriptionImportDependencies assembleTranscriptionImportDependencies(
  AppServices services,
) {
  return TranscriptionImportDependencies(
    audioLibraryImportService: services.audioLibraryImportService,
    transcriptionQueue: services.transcriptionQueue,
    asrRuntimeSetupDependencies: assembleAsrRuntimeSetupDependencies(services),
  );
}

MovieSubtitleWorkshopDependencies assembleMovieSubtitleWorkshopDependencies(
  AppServices services,
) {
  return MovieSubtitleWorkshopDependencies(
    projectRepository: services.projectRepository,
    transcriptionService: services.transcriptionService,
    transcriptionSettingsStore: services.transcriptionSettingsStore,
    transcriptionProfileResolver: services.transcriptionProfileResolver,
    agentMcpService: buildAgentMcpService(services),
    videoProbeService: const VideoAudioProbeService(),
    videoAudioExtractor: const DesktopVideoAudioExtractor(),
  );
}
