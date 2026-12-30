import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:flutter/widgets.dart';

import '../features/lyrics/data/services/audio_file_song_tag_reader.dart';
import '../features/lyrics/data/services/wav_waveform_extractor.dart';
import '../features/lyrics/data/services/online_lyrics/online_lyric_http.dart';
import '../features/lyrics/data/services/online_lyrics/online_lyric_sources.dart';
import '../features/lyrics/data/services/online_lyrics/resilient_online_lyric_source.dart';
import '../features/lyrics/domain/online/online_lyric_candidate.dart';
import '../features/lyrics/domain/online/online_lyric_match_cache.dart';
import '../features/lyrics/domain/online/online_lyric_rate_limiter.dart';
import '../features/lyrics/domain/online/online_lyric_query.dart';
import '../features/lyrics/domain/online/song_lyrics_lookup.dart';
import '../features/lyrics/domain/proofreading/forced_alignment_proofread_service.dart';
import '../features/lyrics/domain/services/project_lyric_retranscription.dart';
import '../features/lyrics/presentation/lyric_editor_dependencies.dart';
import '../features/player/data/services/stem_audio_health_probe.dart';
import '../features/player/domain/services/playback_lyrics_project_linker.dart';
import '../features/player/presentation/widgets/song_lyrics_acquisition.dart';
import '../features/player/presentation/widgets/song_lyrics_preview_dialog.dart';
import '../features/project/domain/models/project_manifest.dart';
import 'online_lyric_diagnostics_assembly.dart';
import '../features/transcription/data/services/asr_download_http_client_factory.dart';
import '../features/transcription/data/services/project_proofread_evidence_loader.dart';
import '../features/transcription/data/services/project_span_recognition_service.dart';
import '../features/transcription/data/services/reference_alignment_audio_guard.dart';
import '../features/transcription/domain/models/transcription_models.dart';
import '../features/transcription/domain/services/asr_resource_coordinator.dart';
import '../features/transcription/domain/services/asr_runtime_manager.dart';
import '../features/transcription/domain/services/project_transcription_workflow.dart';
import 'agent_mcp_assembly.dart';
import 'app_services.dart';
import 'screen_assembly.dart';

/// Builds what the lyric editor needs, including the forced-alignment runner.
///
/// The runner used to be constructed inside `_openSmartProofread`: it loaded
/// the saved transcription settings, resolved the hardware profile, inspected
/// the runtime components and only then called the native aligner — four
/// service lookups and three error messages buried in a dialog handler, where
/// the only way to test them was to open the editor on a machine with a real
/// runtime.
///
/// It lives here because it is assembly: the editor asks for word-level timing
/// and gets either spans or an error it can show. The `qwenRuntime` +
/// `qwenAligner` readiness question stays exactly where it can be answered.
LyricEditorDependencies assembleLyricEditorDependencies(AppServices services) {
  final evidenceLoader = VerifiedProjectProofreadEvidenceLoader(
    projects: services.projectRepository,
  );
  return LyricEditorDependencies(
    projectRepository: services.projectRepository,
    playbackSession: services.playbackSessionService,
    audioPlayer: services.audioPlayerService,
    lyricFileExport: services.lyricFileExportService,
    lyricFileImport: services.lyricFileImportService,
    forcedAlignmentRunner: buildForcedAlignmentRunner(services),
    referenceAlignmentAudioGuard: ProjectReferenceAlignmentAudioGuard(
      projects: services.projectRepository,
    ),
    projectProofreadEvidenceLoader: evidenceLoader.load,
    projectProofreadEvidencePreviewer: evidenceLoader.preview,
    spanRecognizer: ProjectSpanRecognitionService(
      projects: services.projectRepository,
      settings: services.transcriptionSettingsStore,
      profiles: services.transcriptionProfileResolver,
      runtime: services.asrRuntimeManager,
      resources: services.asrResourceCoordinator,
      // Reuses a Qwen model server still loaded from a full recognition.
      sharedQwen: services.qwenNativeTranscriptionService,
      // The span service already holds the shared lease for its whole run.
      alignClip: _alignWithReadyRuntime(services),
    ),
    onlineLyricSearch: buildOnlineLyricSearch(
      cache: services.onlineLyricMatchCache,
    ),
    songTagReader: readAudioFileSongTags,
    outcomeJournal: buildOnlineLyricDiagnostics().outcomeJournal,
    agentMcp: buildAgentMcpService(services),
    retranscriber: buildProjectLyricRetranscriber(services),
    isCorruptedStemFile: isCorruptedStemWavSync,
    pickOnlineLyrics: _buildOnlineLyricsReplacementPicker(services),
    multiformatLyricExport: services.multiformatLyricExportService,
    waveformLoader: const WavWaveformExtractor().extractFromFile,
    applyLyricsToSong: (project) =>
        _applyProjectLyricsToSong(services, project),
    deleteProject: (project) async {
      await assembleProjectDeletionService(services).delete(project);
      return true;
    },
    exportSidecarLrcForSong: (project) =>
        _exportSidecarLrcForSong(services, project),
  );
}

Future<void> _applyProjectLyricsToSong(
  AppServices services,
  ProjectManifest project,
) async {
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
}

Future<String?> _exportSidecarLrcForSong(
  AppServices services,
  ProjectManifest project,
) async {
  final latest =
      await services.projectRepository.getProjectById(project.id) ?? project;
  final audioPath = latest.audioAsset?.originalPath.trim() ?? '';
  final document = latest.lyricDocument;
  if (audioPath.isEmpty || document == null || document.lines.isEmpty) {
    return null;
  }
  final lrcContent = services.lyricFileExportService.encodeLrc(
    document,
    title: latest.name,
    artist: latest.artist,
  );
  final lrcPath = '${p.withoutExtension(audioPath)}.lrc';
  await File(lrcPath).writeAsString(lrcContent);
  return lrcPath;
}

OnlineLyricsReplacementPicker _buildOnlineLyricsReplacementPicker(
  AppServices services,
) {
  final lookup = buildSongLyricsLookup(services);
  return (
    BuildContext context,
    ProjectManifest project, {
    required bool hasExistingLines,
    required bool canFallbackToLocalAsr,
  }) async {
    final audio = project.audioAsset;
    final rawQueries = await songLyricsQueries(
      name: project.name,
      artist: project.artist,
      duration: audio?.duration,
      audioPath: audio?.originalPath,
      tagReader: readAudioFileSongTags,
    );
    final queries = List<OnlineLyricQuery>.from(rawQueries);
    final cleanedTitle = OnlineLyricQuery.cleanTitle(project.name);
    if (cleanedTitle.isNotEmpty &&
        queries.every(
          (q) => q.title.toLowerCase() != cleanedTitle.toLowerCase(),
        )) {
      queries.add(
        OnlineLyricQuery(
          title: cleanedTitle,
          artist: project.artist ?? '',
          duration: audio?.duration,
        ),
      );
    }
    if (!context.mounted) return null;
    final playback = audio == null
        ? null
        : SongLyricsPreviewPlayback(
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
          );
    var fallbackRequested = false;
    final picked = await showSongLyricsPreviewDialog(
      context,
      lookup: lookup,
      query: queries.first,
      fallbackQueries: queries.skip(1).toList(),
      playback: playback,
      canAlignToLocalTimeline: hasExistingLines,
      onFallbackToLocalAsr: canFallbackToLocalAsr
          ? () => fallbackRequested = true
          : null,
    );
    if (fallbackRequested) {
      return const OnlineLyricsEditorSelection(
        action: OnlineLyricsEditorAction.fallbackToLocalAsr,
      );
    }
    if (picked == null) return null;
    if (picked.mode == SongLyricsApplyMode.alignToLocalTimeline) {
      final plainText = [
        for (final line in picked.result.document.lines) line.text,
      ].join('\n');
      return OnlineLyricsEditorSelection(
        action: OnlineLyricsEditorAction.alignToLocalTimeline,
        document: picked.result.document,
        title: picked.result.title,
        artist: picked.result.artist,
        plainText: plainText,
      );
    }
    return OnlineLyricsEditorSelection(
      action: OnlineLyricsEditorAction.replaceDocument,
      document: picked.result.document,
    );
  };
}

/// Builds the desktop-only full-song local ASR retranscriber shared by the
/// lyric editor and the player's no-lyrics / online-fallback flows (#614).
ProjectLyricRetranscriber? buildProjectLyricRetranscriber(
  AppServices services,
) {
  if (!(Platform.isWindows || Platform.isMacOS || Platform.isLinux)) {
    return null;
  }
  return _AppProjectLyricRetranscriber(services);
}

class _AppProjectLyricRetranscriber implements ProjectLyricRetranscriber {
  _AppProjectLyricRetranscriber(this._services);

  final AppServices _services;
  ProjectTranscriptionWorkflow? _workflow;

  ProjectTranscriptionWorkflow get _activeWorkflow =>
      _workflow ??= _services.createProjectTranscriptionWorkflow();

  @override
  Stream<LyricRetranscriptionProgress> get progressStream =>
      _activeWorkflow.progressStream.map(
        (progress) => LyricRetranscriptionProgress(
          fraction: progress.displayFraction,
          stageLabel: _retranscribeStageLabel(progress.step, progress.stage),
          message: progress.message,
        ),
      );

  @override
  Future<void> retranscribeProject(String projectId) async {
    final config = await _services.transcriptionSettingsStore.load();
    if (config == null) {
      throw const LyricRetranscriptionUnavailableException(
        '尚未配置本地转写运行时，请先到「设置 › 语音转写」完成配置。',
      );
    }
    final status = await _services.asrRuntimeManager.inspect(config);
    if (!status.isBaselineReady) {
      throw const LyricRetranscriptionUnavailableException(
        '本地语音识别环境尚未就绪，请先到「设置 › 语音转写」准备运行环境。',
      );
    }
    try {
      await _activeWorkflow.transcribeProject(projectId);
    } on TranscriptionException catch (error) {
      if (error.kind == TranscriptionFailureKind.cancelled) {
        throw LyricRetranscriptionCancelledException(error.message);
      }
      rethrow;
    }
  }

  @override
  Future<void> cancel() => _activeWorkflow.cancel();
}

String _retranscribeStageLabel(
  TranscriptionRunStep? step,
  TranscriptionStage stage,
) {
  if (step != null) {
    return switch (step) {
      TranscriptionRunStep.preparing => '准备识别环境',
      TranscriptionRunStep.separating => '分离人声与伴奏',
      TranscriptionRunStep.recognizing => '识别歌词与对齐时间',
      TranscriptionRunStep.checking => '对照人声核查草稿',
      TranscriptionRunStep.fillingGaps => '补全漏唱段落',
      TranscriptionRunStep.saving => '保存识别草稿',
    };
  }
  return switch (stage) {
    TranscriptionStage.validating => '校验音频与环境',
    TranscriptionStage.preprocessing => '预处理音频',
    TranscriptionStage.loadingModel => '加载识别模型',
    TranscriptionStage.transcribing => '识别歌词文本',
    TranscriptionStage.aligning => '对齐逐字时间',
    TranscriptionStage.fallback => '运行备选识别引擎',
    TranscriptionStage.parsing => '整理歌词草稿',
    TranscriptionStage.completed => '识别完成',
    TranscriptionStage.cancelled => '已取消',
    TranscriptionStage.failed => '识别失败',
  };
}

/// The lyric sites 一键校对 searches. Requests honour the same system or
/// environment proxy as the model downloads, so a machine that can download
/// models can also reach the lyric sites.
final OnlineLyricRateLimiter _sharedOnlineLyricRateLimiter =
    OnlineLyricRateLimiter();

OnlineLyricSearchService buildOnlineLyricSearch({
  OnlineLyricMatchCache? cache,
}) {
  final proxies = AsrDownloadHttpClientFactory();
  final http = IoOnlineLyricHttp(
    createClient: () async {
      HttpClient client;
      try {
        client = await proxies.create();
      } on Object {
        // An unreadable proxy setting must not block the search; a direct
        // connection still works on most networks.
        client = HttpClient();
      }
      return client..connectionTimeout = const Duration(seconds: 8);
    },
  );
  final rawSources = <OnlineLyricSource>[
    NeteaseLyricSource(get: http.get),
    KugouLyricSource(get: http.get),
    LrclibLyricSource(get: http.get),
  ];
  if (cache != null) {
    return CachedOnlineLyricSearchService.resilient(
      sources: rawSources,
      cache: cache,
      limiter: _sharedOnlineLyricRateLimiter,
    );
  }
  return OnlineLyricSearchService(
    sources: [
      for (final source in rawSources)
        ResilientOnlineLyricSource(
          inner: source,
          limiter: _sharedOnlineLyricRateLimiter,
        ),
    ],
  );
}

/// 联网获取歌词 for a song that has none yet (D-054): the same sites and
/// proxy handling as 一键校对, read with the app's own lyric parser.
SongLyricsLookup buildSongLyricsLookup(AppServices services) {
  return SongLyricsLookup(
    search: buildOnlineLyricSearch(cache: services.onlineLyricMatchCache),
    importer: services.lyricFileImportService,
  );
}

/// Adapts the native path to [ForcedAlignmentRunner].
///
/// A busy resource is reported separately so the user can retry. Other
/// failures retain the proofreading service's unavailable-evidence fallback.
ForcedAlignmentRunner buildForcedAlignmentRunner(AppServices services) {
  return coordinateForcedAlignmentRunner(
    resources: services.asrResourceCoordinator,
    delegate: _alignWithReadyRuntime(services),
  );
}

/// The native alignment call with its readiness checks, without taking the
/// shared resource lease; callers own the lease.
ForcedAlignmentRunner _alignWithReadyRuntime(AppServices services) {
  return ({
    required String audioPath,
    required String text,
    required String language,
    required Duration audioDuration,
  }) async {
    final savedConfig = await services.transcriptionSettingsStore.load();
    if (savedConfig == null) {
      throw Exception('尚未配置本地转写运行时。');
    }
    final resolved = await services.transcriptionProfileResolver.resolve(
      savedConfig,
    );
    final runtimeStatus = await services.asrRuntimeManager.inspect(
      resolved.config,
    );
    final runtimeReady = runtimeStatus.hasReadyComponents(const {
      AsrRuntimeComponent.qwenRuntime,
      AsrRuntimeComponent.qwenAligner,
    });
    if (!runtimeReady) {
      throw Exception('Qwen ForcedAligner 运行时未就绪；请先在转写设置中准备高质量运行环境。');
    }
    return services.qwenNativeTranscriptionService.alignReference(
      audioPath: audioPath,
      text: text,
      language: language,
      audioDuration: audioDuration,
      config: resolved.config,
    );
  };
}

/// Holds the shared resource through preflight, native alignment and cleanup.
/// The delegate is not called when busy and is not cancelled by this wrapper.
ForcedAlignmentRunner coordinateForcedAlignmentRunner({
  required AsrResourceCoordinator resources,
  required ForcedAlignmentRunner delegate,
}) {
  return ({
    required String audioPath,
    required String text,
    required String language,
    required Duration audioDuration,
  }) async {
    final lease = resources.tryAcquire(AsrResourceUse.alignment);
    if (lease == null) throw const ForcedAlignmentResourceBusyException();
    try {
      return await delegate(
        audioPath: audioPath,
        text: text,
        language: language,
        audioDuration: audioDuration,
      );
    } finally {
      lease.release();
    }
  };
}
