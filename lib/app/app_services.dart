import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'diagnostics_assembly.dart';
import 'ktv_recording_assembly.dart';
import 'online_lyric_diagnostics_assembly.dart';

import '../core/audio/audio_file_integrity_validator.dart';
import '../core/diagnostics/app_diagnostics.dart';
import '../core/diagnostics/app_logger.dart';
import '../core/onboarding/file_getting_started_store.dart';
import '../core/onboarding/getting_started_store.dart';
import '../core/theme/app_appearance.dart';
import '../features/discover/data/services/compliant_catalog_providers.dart';
import '../features/discover/data/services/composite_music_discovery_service.dart';
import '../features/discover/data/services/default_album_archive_import_service.dart';
import '../features/discover/data/services/default_user_resource_import_service.dart';
import '../features/discover/data/services/file_collector_wishlist_store.dart';
import '../features/discover/data/services/file_discover_search_history_store.dart';
import '../features/discover/data/services/internet_archive_audio_service.dart';
import '../features/discover/data/services/radio_browser_music_provider.dart';
import '../features/discover/data/services/ubuweb_sound_music_provider.dart';
import '../features/discover/data/services/wikimedia_commons_music_provider.dart';
import '../features/discover/domain/services/album_archive_import_service.dart';
import '../features/discover/domain/services/collector_wishlist_store.dart';
import '../features/discover/domain/services/discover_search_history_store.dart';
import '../features/discover/domain/services/music_resource_provider.dart';
import '../features/discover/domain/services/open_audio_discovery_service.dart';
import '../features/discover/domain/services/unified_music_provider.dart';
import '../features/discover/domain/services/user_resource_import_service.dart';
import '../features/lyrics/data/services/local_lyric_file_export_service.dart';
import '../features/lyrics/data/services/local_multiformat_lyric_export_service.dart';
import '../features/lyrics/data/services/multiformat_export_recovery_registry.dart';
import '../features/lyrics/domain/services/multiformat_lyric_export_service.dart';
import '../features/lyrics/data/services/online_lyrics/file_online_lyric_match_cache.dart';
import '../features/lyrics/domain/online/online_lyric_match_cache.dart';
import '../features/lyrics/domain/online/source_health.dart';
import '../features/lyrics/data/services/local_lyric_file_import_service.dart';
import '../features/lyrics/domain/services/lyric_file_export_service.dart';
import '../features/lyrics/domain/services/lyric_file_import_service.dart';
import '../features/player/data/repositories/file_local_media_collection_repository.dart';
import '../features/player/data/repositories/file_local_media_library_repository.dart';
import '../features/player/data/repositories/file_local_media_metadata_repository.dart';
import '../features/player/data/repositories/file_play_history_repository.dart';
import '../features/player/data/repositories/file_playback_session_store.dart';
import '../features/player/data/services/default_playback_session_service.dart';
import '../features/player/data/services/default_ab_loop_service.dart';
import '../features/player/data/services/default_sleep_timer_service.dart';
import '../features/player/data/services/http_album_cover_search_service.dart';
import '../features/player/data/services/local_media_import_service.dart';
import '../features/player/data/services/method_channel_media_audio_extractor.dart';
import '../features/player/data/services/exclusive_audio_preview_service.dart';
import '../features/player/data/services/just_audio_audio_preview_service.dart';
import '../features/player/data/services/file_audio_path_canonicalizer.dart';
import '../features/player/data/services/file_ktv_microphone_preference_store.dart';
import '../features/player/data/services/file_ktv_take_history_store.dart';
import '../features/player/data/services/file_library_folder_store.dart';
import '../features/player/data/services/file_local_media_relink_service.dart';
import '../features/player/data/services/file_watched_roots_store.dart';
import '../features/player/data/services/record_soloud_ktv_microphone_service.dart';
import '../features/player/data/services/just_audio_player_service.dart';
import '../features/player/data/services/library_metadata_playback_session_service.dart';
import '../features/player/data/services/local_audio_library_import_service.dart';
import '../features/player/data/services/playlist_cover_storage.dart';
import '../features/player/data/services/pure_dart_embedded_audio_metadata_reader.dart';
import '../features/player/data/services/remote_rebinding_playback_session_service.dart';
import '../features/player/domain/repositories/local_media_collection_repository.dart';
import '../features/player/domain/repositories/local_media_library_repository.dart';
import '../features/player/domain/repositories/local_media_metadata_repository.dart';
import '../features/player/domain/repositories/play_history_repository.dart';
import '../features/player/domain/repositories/playback_session_store.dart';
import '../features/player/domain/services/album_cover_search_service.dart';
import '../features/player/domain/services/audio_library_import_service.dart';
import '../features/player/domain/services/audio_path_canonicalizer.dart';
import '../features/player/domain/services/audio_preview_service.dart';
import '../features/player/domain/services/media_import_service.dart';
import '../features/player/domain/services/playlist_cover_storage.dart';
import '../features/player/domain/services/audio_player_service.dart';
import '../features/player/domain/services/ktv_microphone_service.dart';
import '../features/player/domain/services/ktv_recording_service.dart';
import '../features/player/domain/services/ktv_take_history_store.dart';
import '../features/player/domain/services/embedded_audio_metadata_reader.dart';
import '../features/player/domain/services/library_folder_settings.dart';
import '../features/player/domain/services/library_lyrics_auto_linker.dart';
import '../features/player/domain/services/local_media_relink_service.dart';
import '../features/player/domain/services/playback_session_service.dart';
import '../features/discover/domain/services/playback_source_failover_service.dart';
import '../features/player/domain/services/ab_loop_service.dart';
import '../features/player/domain/services/sleep_timer_service.dart';
import '../features/player/domain/services/watched_folder_sync_engine.dart';
import '../features/player/domain/services/watched_roots_store.dart';
import '../features/project/data/repositories/file_project_repository.dart';
import '../features/project/data/services/local_project_deletion_service.dart';
import '../features/project/domain/repositories/project_repository.dart';
import '../features/project/domain/services/project_deletion_service.dart';
import '../features/settings/data/services/file_appearance_store.dart';
import '../features/transcription/data/services/file_batch_transcription_queue.dart';
import '../features/transcription/data/services/file_transcription_settings_store.dart';
import '../features/transcription/data/services/asr_download_connection_checker.dart';
import '../features/transcription/data/services/asr_download_http_client_factory.dart';
import '../features/transcription/data/services/asr_stereo_downmix_probe.dart';
import '../features/transcription/data/services/high_quality_transcription_service.dart';
import '../features/transcription/data/services/local_asr_end_to_end_smoke_test_service.dart';
import '../features/transcription/data/services/local_asr_managed_storage_service.dart';
import '../features/transcription/data/services/local_asr_storage_preflight_service.dart';
import '../features/transcription/data/services/local_project_transcription_workflow.dart';
import '../features/transcription/data/services/local_project_vocal_separator.dart';
import '../features/transcription/data/services/local_transcription_vocal_check.dart';
import '../features/transcription/data/services/local_transcription_vocal_gap_fill.dart';
import '../features/transcription/data/services/managed_asr_runtime_manager.dart';
import '../features/transcription/data/services/managed_model_asr_runtime_manager.dart';
import '../features/transcription/data/services/native_transcription_profile_resolver.dart';
import '../features/transcription/data/services/qwen3_asr_native_transcription_service.dart';
import '../features/transcription/data/services/resilient_asr_runtime_manager.dart';
import '../features/transcription/data/services/resumable_chunked_transcription_service.dart';
import '../features/transcription/data/services/retrying_asr_runtime_manager.dart';
import '../features/transcription/data/services/storage_preflight_asr_runtime_manager.dart';
import '../features/transcription/data/services/timed_transcription_service.dart';
import '../features/transcription/data/services/vocal_separator_location.dart';
import '../features/transcription/data/services/vocal_separator_runtime.dart';
import '../features/transcription/data/services/wav_postprocess_runner.dart';
import '../features/transcription/data/services/whisper_cpp_transcription_service.dart';
import '../features/transcription/data/services/whisper_spoken_language_detector.dart';
import '../features/transcription/domain/services/asr_end_to_end_smoke_test_service.dart';
import '../features/transcription/domain/services/asr_download_connection_checker.dart';
import '../features/transcription/domain/services/asr_resource_coordinator.dart';
import '../features/transcription/domain/services/asr_runtime_manager.dart';
import '../features/transcription/domain/services/asr_storage_preflight_service.dart';
import '../features/transcription/domain/services/batch_transcription_queue.dart';
import '../features/transcription/domain/services/project_transcription_workflow.dart';
import '../features/transcription/domain/services/transcription_profile_resolver.dart';
import '../features/transcription/domain/services/transcription_service.dart';
import '../features/transcription/domain/services/transcription_settings_store.dart';
import '../features/transcription/domain/services/vocal_stem_auditor.dart';
import '../features/transfer/data/services/discoverable_media_hub_service.dart';
import '../features/transfer/data/services/file_media_hub_connection_store.dart';
import '../features/transfer/data/services/file_media_hub_device_identity_store.dart';
import '../features/transfer/data/services/file_media_transfer_queue_service.dart';
import '../features/transfer/data/services/file_unified_download_manager.dart';
import '../features/transfer/data/services/http_media_hub_client_service.dart';
import '../features/transfer/data/services/http_media_hub_service.dart';
import '../features/transfer/data/services/local_library_media_share_catalog.dart';
import '../features/transfer/data/services/local_media_transfer_service.dart';
import '../features/transfer/data/services/local_project_share_catalog.dart';
import '../features/transfer/data/services/media_hub_rebinding_audio_player_service.dart';
import '../features/transfer/data/services/media_hub_remote_playback_item_resolver.dart';
import '../features/transfer/data/services/remote_project_import_service.dart';
import '../features/transfer/data/services/udp_media_hub_discovery_service.dart';
import '../features/transfer/domain/services/bittorrent_engine_adapter.dart';
import '../features/transfer/domain/services/media_hub_client_service.dart';
import '../features/transfer/domain/services/media_hub_connection_store.dart';
import '../features/transfer/domain/services/media_hub_service.dart';
import '../features/transfer/domain/services/media_share_catalog.dart';
import '../features/transfer/domain/services/media_transfer_queue_service.dart';
import '../features/transfer/domain/services/media_transfer_service.dart';
import '../features/transfer/domain/services/unified_download_manager.dart';

/// The composition root's product: every app-scoped service, built once.
///
/// Phase 4.2 moved this out of `lib/core/services/service_locator.dart`. The
/// construction order below *is* the dependency graph, so it belongs in the
/// assembly layer (`lib/app/`) rather than in `core/`, which the rest of the app
/// is allowed to depend on without also depending on concrete implementations.
///
/// [instance] is the transitional global. Screens should take what they need as
/// constructor parameters (see `LyricEditorScreen.dependencies`); the ratchet in
/// `test/architecture/app_assembly_contract_test.dart` only lets the number of
/// callers shrink.
class AppServices {
  static final AppServices instance = AppServices._();
  AppServices._();

  bool _initialized = false;

  /// Whether [initialize] has run, i.e. whether the `late final` services can
  /// be read.
  ///
  /// The app shell can be built before bootstrap in tests (`ElysiumPlayerApp`
  /// renders a `MaterialApp` without pumping routes); reading a service then
  /// would throw `LateInitializationError` instead of leaving the shell idle.
  bool get isInitialized => _initialized;

  /// The theme in use and the user's choice of it (decision D-042).
  ///
  /// Exists before [initialize], with nothing saved, so a shell built
  /// without bootstrap still has a theme; [initialize] replaces it with one
  /// that reads and writes the preference file.
  AppAppearanceController get appearance => _appearance;
  AppAppearanceController _appearance = AppAppearanceController(
    store: MemoryAppearanceStore(),
  );

  /// Where the dashboard's 开始使用 checklist is remembered (D-070). In
  /// memory before [initialize], a small file after it.
  GettingStartedStore gettingStartedStore = MemoryGettingStartedStore();

  /// Local logs, crash records, operation timings and the exportable
  /// diagnostics report. Built first so the rest of start-up is measured.
  late final AppDiagnostics diagnostics;

  late final ProjectRepository projectRepository;

  /// The same file-backed store seen through the restore contract, used by
  /// remote KTV project imports (Slice F of the Media Hub plan).
  late final ProjectRecordRestorer projectRecordRestorer;
  late final RemoteProjectImportService remoteProjectImportService;
  late final AudioPlayerService audioPlayerService;

  /// App-scoped audition channel for loose files (KTV takes, exported mixes).
  /// Separate from [audioPlayerService] on purpose: an audition must never be
  /// mistaken for the queue's current item, but the two must not sound at once.
  late final AudioPreviewService audioPreviewService;
  late final KtvMicrophoneService ktvMicrophoneService;
  late final KtvRecordingService ktvRecordingService;
  late final KtvTakeHistoryStore ktvTakeHistoryStore;
  late final AudioLibraryImportService audioLibraryImportService;
  late final EmbeddedAudioMetadataReader embeddedAudioMetadataReader;
  late final LocalMediaLibraryRepository localMediaLibraryRepository;
  late final WatchedRootsStore watchedRootsStore;
  late final WatchedFolderSyncEngine watchedFolderSyncEngine;
  late final LocalMediaCollectionRepository localMediaCollectionRepository;
  final PlaylistCoverStorage playlistCoverStorage =
      const FilePlaylistCoverStorage();
  late final AlbumCoverSearchService albumCoverSearchService;
  late final LocalMediaMetadataRepository localMediaMetadataRepository;
  late final LocalMediaRelinkService localMediaRelinkService;
  late final LyricFileImportService lyricFileImportService;

  /// 导入音频或视频 on iOS and Android (D-056); null on desktop.
  MediaImportService? mediaImportService;
  late final LyricFileExportService lyricFileExportService;
  late final MultiformatLyricExportService multiformatLyricExportService;
  late final OnlineLyricMatchCache onlineLyricMatchCache;

  /// The 曲库目录 setting (decision D-033).
  late final LibraryFolderSettings libraryFolderSettings;

  /// Pairs lyric files in the library folder with songs (decision D-033).
  late final LibraryLyricsAutoLinker libraryLyricsAutoLinker;
  late final PlayHistoryRepository playHistoryRepository;
  late final PlaybackSessionStore playbackSessionStore;
  late final PlaybackSessionService playbackSessionService;
  late final UnifiedMusicProviderRegistry unifiedMusicProviderRegistry;
  late final PlaybackSourceFailoverService playbackSourceFailoverService;
  late final SleepTimerService sleepTimerService;
  late final AbLoopService abLoopService;
  late final AudioPathCanonicalizer audioPathCanonicalizer;
  late final MediaHubService mediaHubService;
  late final MediaShareCatalog mediaShareCatalog;
  late final TranscriptionService transcriptionService;
  late final Qwen3AsrNativeTranscriptionService qwenNativeTranscriptionService;
  late final AsrStereoDownmixProbe downmixProbe;
  late final AsrRuntimeManager asrRuntimeManager;
  late final LocalAsrManagedStorageService asrManagedStorageService;
  late final AsrStoragePreflightService asrStoragePreflightService;
  late final TranscriptionProfileResolver transcriptionProfileResolver;
  late final TranscriptionSettingsStore transcriptionSettingsStore;
  late final TranscriptionDownloadProxyStore transcriptionDownloadProxyStore;
  late final AsrDownloadConnectionChecker asrDownloadConnectionChecker;
  late final AsrResourceCoordinator asrResourceCoordinator;

  /// Shared so concurrent workflows reuse one separator download (D-043).
  late final VocalSeparatorRuntime vocalSeparatorRuntime;
  late final AsrEndToEndSmokeTestService asrEndToEndSmokeTestService;
  late final BatchTranscriptionQueue transcriptionQueue;

  /// Deletes projects into 最近删除 (D-063, D-064). One instance, so every
  /// open project list hears an undo.
  late final ProjectDeletionService projectDeletionService;
  late final MediaHubClientService mediaHubClientService;
  late final MediaHubConnectionStore mediaHubConnectionStore;
  late final MediaTransferService mediaTransferService;
  late final MediaTransferQueueService mediaTransferQueueService;
  late final OpenAudioDiscoveryService openAudioDiscoveryService;
  late final DiscoverSearchHistoryStore discoverSearchHistoryStore;
  late final UserResourceImportService userResourceImportService;
  late final CollectorWishlistStore collectorWishlistStore;
  late final AlbumArchiveImportService albumArchiveImportService;
  late final BitTorrentEngineAdapter bitTorrentEngineAdapter;
  late final UnifiedDownloadManager unifiedDownloadManager;

  void initialize() {
    _initialized = true;
    diagnostics = createAppDiagnostics();
    // Before the first frame, so the app opens in the dark theme and moves
    // to the saved one as soon as the small file is read.
    _appearance = AppAppearanceController(store: const FileAppearanceStore());
    unawaited(_appearance.restore());
    gettingStartedStore = const FileGettingStartedStore();
    // Connection state and discovery exist before the player is built so a
    // restored remote session can recover a moved/restarted desktop from its
    // stable paired device identity at the lowest audio-load layer.
    mediaHubConnectionStore = FileMediaHubConnectionStore();
    final discoveryService = UdpMediaHubDiscoveryService();
    mediaHubClientService = HttpMediaHubClientService(
      discoveryService: discoveryService,
      onConnectionResolved: (connection) {
        // Older UI surfaces still write the connection argument they started
        // with immediately after connectTo returns. Persist the verified /
        // auto-discovered endpoint on the next event turn so it remains the
        // final cached value without forcing a destructive rewrite of them.
        unawaited(
          Future<void>.delayed(
            Duration.zero,
            () => mediaHubConnectionStore.saveConnection(connection),
          ),
        );
      },
    );
    final rawAudioPlayer = JustAudioPlayerService();
    ktvMicrophoneService = RecordSoloudKtvMicrophoneService(
      preferenceStore: const FileKtvMicrophonePreferenceStore(),
    );
    unawaited(ktvMicrophoneService.refreshInputDevices());
    audioPlayerService = MediaHubRebindingAudioPlayerService(
      delegate: rawAudioPlayer,
      client: mediaHubClientService,
      connectionStore: mediaHubConnectionStore,
    );
    audioPreviewService = ExclusiveAudioPreviewService(
      delegate: JustAudioAudioPreviewService(),
      primaryPlayer: audioPlayerService,
    );

    embeddedAudioMetadataReader = const PureDartEmbeddedAudioMetadataReader();
    localMediaLibraryRepository = FileLocalMediaLibraryRepository(
      metadataReader: embeddedAudioMetadataReader,
    );
    watchedRootsStore = LazyFileWatchedRootsStore(
      resolveFile: () async {
        final dir = await getApplicationSupportDirectory();
        await dir.create(recursive: true);
        return File('${dir.path}${Platform.pathSeparator}watched_roots.json');
      },
    );
    watchedFolderSyncEngine = WatchedFolderSyncEngine(
      store: watchedRootsStore,
      localLibrary: localMediaLibraryRepository,
      scanner: const IoWatchedFolderFileScanner(),
    );
    localMediaCollectionRepository = FileLocalMediaCollectionRepository();
    albumCoverSearchService = HttpAlbumCoverSearchService();
    audioLibraryImportService = LocalAudioLibraryImportService(
      onFilesPicked: (paths) async {
        await localMediaLibraryRepository.addPaths(paths);
      },
      onDirectoryPicked: (rootPath, paths) async {
        await localMediaLibraryRepository.addRoot(rootPath);
        await localMediaLibraryRepository.addPaths(paths);
      },
    );
    if (Platform.isIOS || Platform.isAndroid) {
      mediaImportService = LocalMediaImportService(
        extractor: const MethodChannelMediaAudioExtractor(),
        onImported: (paths) async {
          // The import folder is a library root, so songs copied into it
          // with the 文件 App appear on the next 刷新音乐文件夹.
          final folder = await LocalMediaImportService.defaultImportDirectory();
          await localMediaLibraryRepository.addRoot(folder.path);
          await localMediaLibraryRepository.addPaths(paths);
        },
      );
    }
    localMediaMetadataRepository = FileLocalMediaMetadataRepository();
    lyricFileImportService = LocalLyricFileImportService();
    onlineLyricMatchCache = LazyFileOnlineLyricMatchCache(
      resolveFile: () async {
        final dir = await getApplicationSupportDirectory();
        await dir.create(recursive: true);
        return File(
          '${dir.path}${Platform.pathSeparator}online_lyric_match_cache.json',
        );
      },
    );
    libraryFolderSettings = LibraryFolderSettings(
      store: const FileLibraryFolderStore(),
      library: localMediaLibraryRepository,
      systemMusicFolder: systemMusicFolder(
        operatingSystem: Platform.operatingSystem,
        environment: Platform.environment,
      ),
    );
    lyricFileExportService = LocalLyricFileExportService(
      initialDirectory: libraryFolderSettings.currentPath,
    );
    final multiformatRecoveryRegistry = MultiformatExportRecoveryRegistry(
      resolveFile: () async {
        final dir = await getApplicationSupportDirectory();
        await dir.create(recursive: true);
        return File(
          '${dir.path}${Platform.pathSeparator}multiformat_export_recovery_registry.json',
        );
      },
    );
    multiformatLyricExportService = LocalMultiformatLyricExportService(
      initialDirectory: libraryFolderSettings.currentPath,
      recoveryRegistry: multiformatRecoveryRegistry,
      onDiagnostic: (message, {error, stackTrace}) {
        diagnostics.logger.warning(
          'multiformat_export',
          message,
          error: error,
          stackTrace: stackTrace,
        );
      },
    );
    unawaited(
      multiformatLyricExportService.recoverPendingTransactionsWithReport().then(
        (report) {
          if (report.recoveredCount > 0 || report.hasDiagnostics) {
            diagnostics.logger.info(
              'multiformat_export',
              'Startup recovery finished: recovered=${report.recoveredCount}, '
                  'scanned=${report.scannedDirectories.length}, '
                  'skipped=${report.skippedDirectories.length}, '
                  'manual=${report.manualInterventionTargets.length}, '
                  'failures=${report.failures.length}',
            );
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          diagnostics.logger.warning(
            'multiformat_export',
            'Startup recovery failed unexpectedly.',
            error: error,
            stackTrace: stackTrace,
          );
        },
      ),
    );
    final filePlayHistoryRepository = FilePlayHistoryRepository();
    playHistoryRepository = filePlayHistoryRepository;
    localMediaRelinkService = FileLocalMediaRelinkService(
      libraryRepository: localMediaLibraryRepository,
      collectionRepository: localMediaCollectionRepository,
      metadataRepository: localMediaMetadataRepository,
      historyRepository: filePlayHistoryRepository,
      supportedExtensions: audioLibraryImportService.supportedExtensions,
    );
    playbackSessionStore = FilePlaybackSessionStore();
    final basePlaybackSession = DefaultPlaybackSessionService(
      audioPlayerService,
      playHistoryRepository: playHistoryRepository,
      localMediaMetadataRepository: localMediaMetadataRepository,
      sessionStore: playbackSessionStore,
    );
    final metadataPlaybackSession = LibraryMetadataPlaybackSessionService(
      delegate: basePlaybackSession,
      libraryRepository: localMediaLibraryRepository,
    );
    final remoteResolver = MediaHubRemotePlaybackItemResolver(
      client: mediaHubClientService,
      connectionStore: mediaHubConnectionStore,
    );
    playbackSessionService = RemoteRebindingPlaybackSessionService(
      delegate: metadataPlaybackSession,
      resolver: remoteResolver,
    );
    sleepTimerService = DefaultSleepTimerService(
      playbackSession: playbackSessionService,
      audioPlayer: audioPlayerService,
    );
    abLoopService = DefaultAbLoopService(
      playbackSession: playbackSessionService,
      audioPlayer: audioPlayerService,
    );

    audioPathCanonicalizer = const FileAudioPathCanonicalizer();
    final fileProjectRepository = FileProjectRepository(
      mediaMetadataRepository: localMediaMetadataRepository,
      playbackSession: playbackSessionService,
      pathCanonicalizer: audioPathCanonicalizer,
    );
    projectRepository = fileProjectRepository;
    projectRecordRestorer = fileProjectRepository;
    libraryLyricsAutoLinker = LibraryLyricsAutoLinker(
      library: localMediaLibraryRepository,
      metadata: localMediaMetadataRepository,
      projects: projectRepository,
      importer: lyricFileImportService,
      playbackSession: playbackSessionService,
      pathCanonicalizer: audioPathCanonicalizer,
      folderSettings: libraryFolderSettings,
      listFiles: listLyricFiles,
    );

    remoteProjectImportService = RemoteProjectImportService(
      client: mediaHubClientService,
      restorer: projectRecordRestorer,
    );
    mediaShareCatalog = LocalLibraryMediaShareCatalog(
      libraryRepository: localMediaLibraryRepository,
      metadataRepository: localMediaMetadataRepository,
      projectRepository: projectRepository,
    );
    final rawMediaHub = HttpMediaHubService(
      projectCatalog: LocalProjectShareCatalog(
        projectRepository: projectRepository,
      ),
      shareCatalog: mediaShareCatalog,
      onIncomingFile: (path) async {
        if (!_isSupportedIncomingAudio(path)) {
          throw UnsupportedError('不支持的音频格式');
        }
        await localMediaLibraryRepository.addPaths([path]);
      },
    );
    mediaHubService = DiscoverableMediaHubService(
      delegate: rawMediaHub,
      identityStore: FileMediaHubDeviceIdentityStore(),
    );
    mediaTransferService = LocalMediaTransferService(
      client: mediaHubClientService,
      libraryRepository: localMediaLibraryRepository,
      metadataRepository: localMediaMetadataRepository,
      projectRepository: projectRepository,
    );
    mediaTransferQueueService = FileMediaTransferQueueService(
      transfers: mediaTransferService,
      client: mediaHubClientService,
    );
    unawaited(mediaTransferQueueService.initialize());
    Future<String> resolveOpenAudioRoot() async {
      final dir = await getApplicationDocumentsDirectory();
      return '${dir.path}/open_audio';
    }

    openAudioDiscoveryService = CompositeMusicDiscoveryService(
      providers: <MusicResourceProvider>[
        InternetArchiveAudioService(),
        RadioBrowserMusicProvider(),
        WikimediaCommonsMusicProvider(
          downloadRootResolver: resolveOpenAudioRoot,
        ),
        UbuWebSoundMusicProvider(downloadRootResolver: resolveOpenAudioRoot),
      ],
    );
    discoverSearchHistoryStore = FileDiscoverSearchHistoryStore();
    userResourceImportService = DefaultUserResourceImportService();
    collectorWishlistStore = FileCollectorWishlistStore(
      filePathResolver: () async {
        final dir = await getApplicationDocumentsDirectory();
        return '${dir.path}/collector_wishlist.json';
      },
    );
    albumArchiveImportService = DefaultAlbumArchiveImportService(
      extractRootResolver: () async {
        final dir = await getApplicationDocumentsDirectory();
        return '${dir.path}/imported_albums';
      },
      localLibrary: localMediaLibraryRepository,
      metadataReader: embeddedAudioMetadataReader,
    );
    bitTorrentEngineAdapter = UnavailableBitTorrentEngineAdapter(
      platform: Platform.operatingSystem,
    );
    unifiedDownloadManager = FileUnifiedDownloadManager(
      localLibrary: localMediaLibraryRepository,
      fileValidator: const AudioFileIntegrityValidator(),
      bitTorrentAdapter: bitTorrentEngineAdapter,
    );
    unifiedMusicProviderRegistry = UnifiedMusicProviderRegistry([
      for (final p in openAudioDiscoveryService.downloadableProviders)
        MusicResourceProviderBridge(
          legacyProvider: p,
          allowOfflineDownload: p.providerId != 'radio_browser',
        ),
      BandcampCatalogProvider(archiveImporter: albumArchiveImportService),
      QqMusicCatalogProvider(),
      NeteaseMusicCatalogProvider(),
      FreesoundOpenAudioProvider(),
    ]);
    playbackSourceFailoverService = PlaybackSourceFailoverService(
      providerRegistry: unifiedMusicProviderRegistry,
      playbackSession: playbackSessionService,
      localLibrary: localMediaLibraryRepository,
      fileExists: (path) => File(path).exists(),
    );
    unawaited(unifiedDownloadManager.initialize());
    transcriptionProfileResolver = NativeTranscriptionProfileResolver();
    asrManagedStorageService = LocalAsrManagedStorageService();
    asrStoragePreflightService = LocalAsrStoragePreflightService(
      profileResolver: transcriptionProfileResolver,
      managedRootResolver: asrManagedStorageService.resolveRoot,
    );
    final downloadHttpClientFactory = AsrDownloadHttpClientFactory();
    asrDownloadConnectionChecker = HttpAsrDownloadConnectionChecker(
      clientFactory: downloadHttpClientFactory,
    );
    final runtimeInstaller = ManagedAsrRuntimeManager(
      profileResolver: transcriptionProfileResolver,
      managedRootResolver: asrManagedStorageService.resolveRoot,
      httpClientFactory: downloadHttpClientFactory,
    );
    final managedRuntime = ManagedModelAsrRuntimeManager(
      delegate: runtimeInstaller,
      profileResolver: transcriptionProfileResolver,
      managedRootResolver: asrManagedStorageService.resolveRoot,
      httpClientFactory: downloadHttpClientFactory,
    );
    final retryingRuntime = RetryingAsrRuntimeManager(delegate: managedRuntime);
    final resilientRuntime = ResilientAsrRuntimeManager(
      delegate: retryingRuntime,
      managedRootResolver: asrManagedStorageService.resolveRoot,
      httpClientFactory: downloadHttpClientFactory,
    );
    asrRuntimeManager = StoragePreflightAsrRuntimeManager(
      delegate: resilientRuntime,
      storagePreflightService: asrStoragePreflightService,
    );
    // One measured guard against stereo-to-mono phase cancellation for every
    // normalization in the ASR pipeline (see `StereoDownmixPolicy`). The
    // probe only measures; a failed probe keeps the historical average.
    downmixProbe = AsrStereoDownmixProbe();
    final qwenNativeTranscriptionService = Qwen3AsrNativeTranscriptionService(
      downmixProbe: downmixProbe,
    );
    this.qwenNativeTranscriptionService = qwenNativeTranscriptionService;
    // Whole song in one pass: the wrapper only kicks in above 20 minutes, where
    // resuming a long inference run beats keeping the song seamless. Both
    // engines already window audio internally, so chunking here would put a
    // second, coarser split above them and create the seams we were fixing.
    // Outermost: one timing sample per user-visible recognition run, whatever
    // engines and chunks it used underneath.
    transcriptionService = TimedTranscriptionService(
      delegate: ResumableChunkedTranscriptionService(
        delegate: HighQualityTranscriptionService(
          primary: qwenNativeTranscriptionService,
          fallback: WhisperCppTranscriptionService(downmixProbe: downmixProbe),
        ),
        downmixProbe: downmixProbe,
      ),
      timings: diagnostics.timings,
    );
    final transcriptionSettings = FileTranscriptionSettingsStore();
    transcriptionSettingsStore = transcriptionSettings;
    transcriptionDownloadProxyStore = transcriptionSettings;
    ktvRecordingService = assembleKtvRecordingService(
      audioService: audioPlayerService,
      microphoneService: ktvMicrophoneService,
      settingsStore: transcriptionSettingsStore,
      timings: diagnostics.timings,
    );
    ktvTakeHistoryStore = const FileKtvTakeHistoryStore();
    asrResourceCoordinator = AsrResourceCoordinator();
    // The separator lives in the shared model folder too, so every model the
    // program downloads is in the one folder the settings show (D-049).
    final vocalSeparatorLocation = VocalSeparatorLocation(
      modelRoot: asrManagedStorageService.resolveRoot,
    );
    vocalSeparatorRuntime = ManagedVocalSeparatorRuntime(
      rootResolver: vocalSeparatorLocation.resolve,
      httpClientFactory: downloadHttpClientFactory,
    );
    asrEndToEndSmokeTestService = LocalAsrEndToEndSmokeTestService(
      projectRepository: projectRepository,
      // The smoke test checks the recognition engines on a short clip; a
      // separator download would only slow it down.
      workflow: createProjectTranscriptionWorkflow(separateVocals: false),
      settingsStore: transcriptionSettingsStore,
      runtimeManager: asrRuntimeManager,
    );
    transcriptionQueue = FileBatchTranscriptionQueue(
      projectRepository: projectRepository,
      workflow: createProjectTranscriptionWorkflow(),
    );
    unawaited(transcriptionQueue.initialize());
    projectDeletionService = LocalProjectDeletionService(
      projectRepository: projectRepository,
      playbackSession: playbackSessionService,
      transcriptionQueue: transcriptionQueue,
    );
    // Listing 最近删除 deletes what is past the 30 days.
    unawaited(
      projectDeletionService.trashed().then<void>(
        (_) {},
        onError: (Object error, StackTrace stackTrace) => appLog.warning(
          'project',
          'Could not tidy 最近删除',
          error: error,
          stackTrace: stackTrace,
        ),
      ),
    );
    registerAppDiagnosticsSections(
      diagnostics,
      settingsStore: transcriptionSettingsStore,
      runtimeManager: asrRuntimeManager,
      microphoneService: ktvMicrophoneService,
      projectRepository: projectRepository,
      libraryRepository: localMediaLibraryRepository,
      onlineLyricDiagnostics: buildOnlineLyricDiagnostics(),
      ktvTakeHistoryStore: ktvTakeHistoryStore,
    );
    // Warm the source self-check quietly at launch (round 69): one probe
    // per day, no dialog, no user data. Failures are not worth a banner.
    unawaited(buildOnlineLyricDiagnostics().probeIfStale());
  }

  /// Per-consumer cancellation ownership with one shared resource gate.
  ProjectTranscriptionWorkflow createProjectTranscriptionWorkflow({
    bool separateVocals = true,
  }) => LocalProjectTranscriptionWorkflow(
    projectRepository: projectRepository,
    transcriptionService: transcriptionService,
    settingsStore: transcriptionSettingsStore,
    profileResolver: transcriptionProfileResolver,
    runtimeManager: asrRuntimeManager,
    resources: asrResourceCoordinator,
    mediaMetadataRepository: localMediaMetadataRepository,
    playbackSession: playbackSessionService,
    pathCanonicalizer: audioPathCanonicalizer,
    vocalSeparator: separateVocals
        ? LocalProjectVocalSeparator(
            runtime: vocalSeparatorRuntime,
            // Process exit codes cannot prove a stem holds vocals; the audit
            // checks the written bytes (silent, truncated, amplified, or a
            // copy of the mix are all rejected before ASR sees them).
            auditor: const VocalStemAuditor(),
          )
        : null,
    // The end-to-end smoke test keeps the draft exactly as recognised.
    vocalCheck: separateVocals ? const LocalTranscriptionVocalCheck() : null,
    // Reuses the Qwen3-ASR model the song was just recognised with.
    vocalGapFill: separateVocals
        ? LocalTranscriptionVocalGapFill(
            sharedQwen: qwenNativeTranscriptionService,
          )
        : null,
    // Listens to the sung parts before recognising in 自动检测 (D-061).
    languageDetector: separateVocals
        ? WhisperSpokenLanguageDetector(downmixProbe: downmixProbe)
        : null,
    acousticPostprocessor: separateVocals ? const WavPostprocessRunner() : null,
  );
}

bool _isSupportedIncomingAudio(String path) {
  final dot = path.lastIndexOf('.');
  if (dot < 0 || dot == path.length - 1) return false;
  final extension = path.substring(dot + 1).toLowerCase();
  return const {
    'mp3',
    'flac',
    'wav',
    'm4a',
    'mp4',
    'ogg',
    'aac',
  }.contains(extension);
}
