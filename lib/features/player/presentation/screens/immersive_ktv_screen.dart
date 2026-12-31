import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/navigation/app_chrome_controller.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_button_spinner.dart';
import '../../../../core/widgets/app_error_state.dart';
import '../../../project/domain/models/audio_asset.dart';
import '../../../project/domain/models/lyric_timing.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../../project/domain/repositories/project_repository.dart';
import '../../domain/models/ktv_microphone_state.dart';
import '../../domain/models/ktv_recording_session.dart';
import '../../domain/models/playback_state.dart';
import '../../domain/repositories/local_media_metadata_repository.dart';
import '../../domain/services/audio_path_canonicalizer.dart';
import '../../domain/services/audio_player_service.dart';
import '../../domain/services/audio_preview_service.dart';
import '../../domain/services/ktv_microphone_service.dart';
import '../../domain/services/ktv_recording_service.dart';
import '../../domain/services/ktv_take_history_store.dart';
import '../../domain/services/playback_lyrics_project_resolver.dart';
import '../../domain/services/playback_session_service.dart';
import '../playback_screen_dependencies.dart';
import '../recording_time_format.dart';
import '../widgets/bilingual_lyric_display.dart';
import '../widgets/fullscreen_ktv_interaction_surface.dart';
import '../widgets/fullscreen_ktv_lyric_stage.dart';
import '../widgets/global_playback_shortcuts.dart';
import '../widgets/ktv_microphone_sheet.dart';
import '../widgets/ktv_recording_toolbar.dart';
import '../widgets/ktv_take_history_sheet.dart';
import '../widgets/ktv_take_result_sheet.dart';
import '../widgets/seekable_progress_bar.dart';

/// Immersive lyrics view backed by the app-scoped playback session, and the
/// only place a KTV take can be recorded, auditioned, exported or managed.
///
/// All nine collaborators arrive in one [ImmersiveKtvDependencies] bundle from
/// `lib/app/playback_assembly.dart`. That is deliberate: this screen used to
/// fall back to the app-wide locator per field, and the microphone/recording
/// half of it sat in a second, unreachable fullscreen view — which is how the
/// app ended up with recording code and no way to reach it.
class ImmersiveKtvScreen extends StatefulWidget {
  final String initialProjectId;

  /// Supplied by the routing table / the screen that opens fullscreen KTV.
  final ImmersiveKtvDependencies dependencies;

  const ImmersiveKtvScreen({
    super.key,
    required this.initialProjectId,
    required this.dependencies,
  });

  /// Shown in place of the lyrics when they could not be loaded.
  static const String errorTitle = '歌词加载失败';

  static const Key errorKey = ValueKey('immersive-ktv-error');
  static const Key titleKey = ValueKey('immersive-ktv-title');
  static const Key topScrimKey = ValueKey('immersive-ktv-top-scrim');
  static const Key bottomScrimKey = ValueKey('immersive-ktv-bottom-scrim');
  static const Key keyHintKey = ValueKey('immersive-ktv-key-hint');
  static const Key bilingualToggleKey = ValueKey(
    'immersive-ktv-bilingual-toggle',
  );
  static const Key vocalToggleKey = ValueKey('immersive-ktv-vocal-toggle');
  static const Key instrumentalToggleKey = ValueKey(
    'immersive-ktv-instrumental-toggle',
  );
  static const Key restartButtonKey = ValueKey('immersive-ktv-restart-button');

  static const String exitTooltip = '退出全屏 KTV（Esc）';

  /// Opacity of the scrims at the screen edge; they fade to nothing towards
  /// the lyrics, so the controls stay readable over a bright karaoke line.
  static const double scrimAlpha = 0.72;

  @override
  State<ImmersiveKtvScreen> createState() => _ImmersiveKtvScreenState();
}

class _ImmersiveKtvScreenState extends State<ImmersiveKtvScreen>
    with WidgetsBindingObserver {
  late final ProjectRepository _projects;
  late final LocalMediaMetadataRepository _metadata;
  late final AudioPlayerService _audio;
  late final PlaybackSessionService _session;
  late final AudioPathCanonicalizer _pathCanonicalizer;
  late final KtvMicrophoneService _microphone;
  late final KtvRecordingService _recording;
  late final KtvTakeHistoryStore _takeHistory;
  late final AudioPreviewService _preview;
  StreamSubscription<PlaybackSessionState>? _sessionSub;
  StreamSubscription<PlaybackState>? _audioSub;
  ProjectManifest? _project;
  Object? _error;
  int _loadGeneration = 0;
  bool _showSecondary = true;
  int _takeCount = 0;
  bool _autoStoppingOnComplete = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final dependencies = widget.dependencies;
    _projects = dependencies.projectRepository;
    _metadata = dependencies.metadataRepository;
    _audio = dependencies.audioPlayer;
    _session = dependencies.playbackSession;
    _pathCanonicalizer = dependencies.pathCanonicalizer;
    _microphone = dependencies.microphoneService;
    _recording = dependencies.recordingService;
    _takeHistory = dependencies.takeHistoryStore;
    _preview = dependencies.previewService;
    // App chrome is observed above the Navigator, so notifying it while this
    // route is mounting would ask an ancestor to rebuild during its build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) AppChromeController.enterImmersive();
    });
    unawaited(_loadProject(widget.initialProjectId));
    _sessionSub = _session.stateStream.listen(_syncProjectToPlayback);
    _audioSub = _audio.stateStream.listen(_handlePlaybackCompletion);
  }

  void _handlePlaybackCompletion(PlaybackState playback) {
    if (!mounted || _autoStoppingOnComplete) return;
    if (playback.isCompleted && _recording.currentState.isRecording) {
      _autoStoppingOnComplete = true;
      unawaited(_finishRecordingOnSongEnd());
    }
  }

  Future<void> _finishRecordingOnSongEnd() async {
    try {
      final completed = await _recording.stopRecording();
      if (!mounted || completed == null) return;
      await _showTakeResult(completed);
    } finally {
      _autoStoppingOnComplete = false;
    }
  }

  Future<void> _refreshTakeCount(ProjectManifest? project) async {
    if (project == null) {
      if (mounted && _takeCount != 0) setState(() => _takeCount = 0);
      return;
    }
    try {
      final takes = await _takeHistory.listProject(project);
      if (!mounted || _project?.id != project.id) return;
      if (_takeCount != takes.length) {
        setState(() => _takeCount = takes.length);
      }
    } catch (_) {
      // Non-blocking badge refresh; history sheet surfaces any load error.
    }
  }

  Future<void> _loadProject(String projectId) async {
    final generation = ++_loadGeneration;
    try {
      final project = await _projects.getProjectById(projectId);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _project = project;
        _error = null;
      });
      unawaited(_refreshTakeCount(project));
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() => _error = error);
    }
  }

  Future<void> _syncProjectToPlayback(PlaybackSessionState state) async {
    final item = state.currentItem;
    if (item == null) return;
    final generation = ++_loadGeneration;
    try {
      final projectId = await resolvePlaybackLyricsProjectId(
        item: item,
        projectRepository: _projects,
        metadataRepository: _metadata,
        pathCanonicalizer: _pathCanonicalizer,
      );
      if (!mounted || generation != _loadGeneration) return;
      if (projectId == null) {
        setState(() {
          _project = null;
          _error = null;
          _takeCount = 0;
        });
        return;
      }
      final project = await _projects.getProjectById(projectId);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _project = project;
        _error = null;
      });
      unawaited(_refreshTakeCount(project));
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() => _error = error);
    }
  }

  bool get _takeMutationLocked {
    final state = _recording.currentState;
    return state.isRecording || state.isExporting;
  }

  void _showTakeMutationLockedMessage() {
    if (!mounted) return;
    final state = _recording.currentState;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          state.isExporting
              ? KtvTakeHistorySheet.lockedExportMessage
              : KtvTakeHistorySheet.lockedRecordingMessage,
        ),
      ),
    );
  }

  bool get _hasAccompaniment {
    final projectAudio = _project?.audioAsset;
    if (projectAudio != null &&
        projectAudio.hasSource(AudioSourceType.instrumental)) {
      return true;
    }
    final currentAudio = _session.currentState.currentItem?.audioAsset;
    return currentAudio?.hasSource(AudioSourceType.instrumental) ?? false;
  }

  Future<void> _switchBackingSource(AudioSourceType target) async {
    if (target == AudioSourceType.instrumental && !_hasAccompaniment) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前歌曲暂无伴奏音轨，可在「工程」页分离人声或导入伴奏')),
      );
      return;
    }
    if (_audio.currentState.currentSource == target) return;
    try {
      await _audio.switchSource(target);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('切换音轨失败：$error')));
    }
  }

  Future<void> _restartSong() async {
    await _session.seek(Duration.zero);
    if (!_audio.currentState.isPlaying) {
      await _session.togglePlayPause();
    }
  }

  Future<void> _toggleRecording() async {
    final project = _project;
    if (project == null) return;
    try {
      if (_recording.currentState.isRecording) {
        final completed = await _recording.stopRecording();
        unawaited(_refreshTakeCount(project));
        if (!mounted || completed == null) return;
        await _showTakeResult(completed);
        return;
      }
      await _recording.startRecording(project);
      final playback = _audio.currentState;
      final duration = playback.duration;
      if (!playback.isPlaying && duration != null && duration > Duration.zero) {
        await _session.togglePlayPause();
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('KTV 录音失败：$error')));
    }
  }

  Future<void> _showTakeResult(KtvRecordingSession session) async {
    if (!mounted) return;
    if (_microphone.currentState.isMonitoring) {
      await _microphone.stopMonitoring();
    }
    if (!mounted) return;
    final project = _project;
    final songDuration =
        _audio.currentState.duration ?? project?.audioAsset?.duration;
    final originalTrackPath =
        project?.audioAsset?.originalPath ?? session.originalTrackPath;
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: AppColors.bgElevated,
      builder: (context) => KtvTakeResultSheet(
        initialSession: session,
        recordingService: _recording,
        previewService: _preview,
        songDuration: songDuration,
        originalTrackPath: originalTrackPath,
        onDiscardTake: project == null
            ? null
            : (take) => _takeHistory.deleteProjectTake(project, take),
      ),
    );
    unawaited(_refreshTakeCount(_project));
  }

  Future<void> _openTakeHistory() async {
    final project = _project;
    if (project == null) return;
    if (_takeMutationLocked) {
      _showTakeMutationLockedMessage();
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: AppColors.bgElevated,
      builder: (context) => KtvTakeHistorySheet(
        project: project,
        takeHistoryStore: _takeHistory,
        recordingService: _recording,
        previewService: _preview,
      ),
    );
    unawaited(_refreshTakeCount(_project));
  }

  Future<void> _openMicrophoneControls() async {
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: AppColors.bgElevated,
      builder: (context) => KtvMicrophoneSheet(
        microphoneService: _microphone,
        audioService: _audio,
        recordingLocked: _recording.currentState.isRecording,
      ),
    );
  }

  Future<void> _shutdownKtvAudio() async {
    if (_recording.currentState.isRecording) {
      await _recording.stopRecording();
    }
    await _microphone.stopMonitoring();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (!_recording.currentState.isRecording &&
          _microphone.currentState.isMonitoring) {
        unawaited(_microphone.stopMonitoring());
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sessionSub?.cancel();
    _audioSub?.cancel();
    unawaited(_shutdownKtvAudio());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      AppChromeController.exitImmersive();
    });
    super.dispose();
  }

  /// Reloads the lyrics of the song that is playing, or of the project the
  /// screen was opened with when nothing plays.
  void _retryLoad() {
    setState(() => _error = null);
    final state = _session.currentState;
    if (state.currentItem != null) {
      unawaited(_syncProjectToPlayback(state));
    } else {
      unawaited(_loadProject(widget.initialProjectId));
    }
  }

  @override
  Widget build(BuildContext context) => FullscreenKtvInteractionSurface(
    onExit: () => Navigator.maybePop(context),
    onCommand: (command) => GlobalPlaybackShortcuts.run(command, _session),
    builder: (context, controlsVisible) => Material(
      color: AppColors.stage,
      child: SafeArea(
        child: StreamBuilder<PlaybackSessionState>(
          stream: _session.stateStream,
          initialData: _session.currentState,
          builder: (context, sessionSnapshot) => StreamBuilder<PlaybackState>(
            stream: _audio.stateStream,
            initialData: _audio.currentState,
            builder: (context, playbackSnapshot) {
              final session = sessionSnapshot.data ?? _session.currentState;
              final playback = playbackSnapshot.data ?? _audio.currentState;
              final lyricDocument = _project?.lyricDocument;
              final hasBilingual =
                  _error == null &&
                  lyricDocument != null &&
                  !lyricDocument.isUntimed &&
                  hasBilingualLyricLines(lyricDocument.lines);
              return Stack(
                children: [
                  Positioned.fill(
                    child: _error == null
                        ? FullscreenKtvLyricStage(
                            document: lyricDocument,
                            position: playback.position,
                            isPlaying: playback.isPlaying,
                            showSecondary: _showSecondary,
                          )
                        : AppErrorState(
                            key: ImmersiveKtvScreen.errorKey,
                            title: ImmersiveKtvScreen.errorTitle,
                            message: '$_error',
                            onRetry: _retryLoad,
                          ),
                  ),
                  // Above the lyrics and outside the fading chrome: a running
                  // take must stay visible while the controls are hidden.
                  Positioned(
                    top: AppSpacing.md,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: KtvRecordingIndicator(
                        recordingService: _recording,
                      ),
                    ),
                  ),
                  _ControlLayer(
                    visible: controlsVisible,
                    title:
                        _project?.name ?? session.currentItem?.title ?? 'KTV',
                    subtitle: session.currentItem?.artist,
                    playback: playback,
                    hasAccompaniment: _hasAccompaniment,
                    recordingEnabled: _project != null,
                    takeCount: _takeCount,
                    recordingService: _recording,
                    microphoneService: _microphone,
                    onExit: () => Navigator.maybePop(context),
                    onSeek: _session.seek,
                    onPlayPause: _session.togglePlayPause,
                    onRestart: () => unawaited(_restartSong()),
                    onSwitchBackingSource: (source) =>
                        unawaited(_switchBackingSource(source)),
                    onToggleRecording: () => unawaited(_toggleRecording()),
                    onOpenHistory: () => unawaited(_openTakeHistory()),
                    onOpenMicrophone: () =>
                        unawaited(_openMicrophoneControls()),
                    showBilingualToggle: hasBilingual,
                    showSecondary: _showSecondary,
                    onToggleSecondary: () =>
                        setState(() => _showSecondary = !_showSecondary),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}

class _ControlLayer extends StatelessWidget {
  final bool visible;
  final String title;
  final String? subtitle;
  final PlaybackState playback;
  final bool hasAccompaniment;
  final bool recordingEnabled;
  final int takeCount;
  final KtvRecordingService recordingService;
  final KtvMicrophoneService microphoneService;
  final VoidCallback onExit;
  final ValueChanged<Duration> onSeek;
  final VoidCallback onPlayPause;
  final VoidCallback onRestart;
  final ValueChanged<AudioSourceType> onSwitchBackingSource;
  final VoidCallback onToggleRecording;
  final VoidCallback onOpenHistory;
  final VoidCallback onOpenMicrophone;
  final bool showBilingualToggle;
  final bool showSecondary;
  final VoidCallback onToggleSecondary;

  const _ControlLayer({
    required this.visible,
    required this.title,
    required this.playback,
    required this.hasAccompaniment,
    required this.recordingEnabled,
    required this.takeCount,
    required this.recordingService,
    required this.microphoneService,
    required this.onExit,
    required this.onSeek,
    required this.onPlayPause,
    required this.onRestart,
    required this.onSwitchBackingSource,
    required this.onToggleRecording,
    required this.onOpenHistory,
    required this.onOpenMicrophone,
    required this.showBilingualToggle,
    required this.showSecondary,
    required this.onToggleSecondary,
    this.subtitle,
  });

  static BoxDecoration _scrim({required bool top}) => BoxDecoration(
    gradient: LinearGradient(
      begin: top ? Alignment.topCenter : Alignment.bottomCenter,
      end: top ? Alignment.bottomCenter : Alignment.topCenter,
      colors: [
        AppColors.stage.withValues(alpha: ImmersiveKtvScreen.scrimAlpha),
        AppColors.stage.withValues(alpha: 0),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final artist = subtitle?.trim() ?? '';
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: const Duration(milliseconds: 180),
        child: Column(
          children: [
            _Scrimmed(
              scrimKey: ImmersiveKtvScreen.topScrimKey,
              decoration: _scrim(top: true),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.md,
                  AppSpacing.xl,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            key: ImmersiveKtvScreen.titleKey,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.titleLarge?.copyWith(
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (artist.isNotEmpty)
                            Text(
                              artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.bodyMedium?.copyWith(
                                color: AppColors.textSecondary,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (showBilingualToggle) ...[
                      const SizedBox(width: AppSpacing.sm),
                      Tooltip(
                        message: showSecondary ? '隐藏双语副行' : '显示双语副行',
                        child: TextButton.icon(
                          key: ImmersiveKtvScreen.bilingualToggleKey,
                          onPressed: onToggleSecondary,
                          icon: Icon(
                            showSecondary
                                ? Icons.translate_rounded
                                : Icons.subtitles_off_outlined,
                            size: 18,
                          ),
                          label: Text(showSecondary ? '双语' : '仅原文'),
                          style: TextButton.styleFrom(
                            foregroundColor: showSecondary
                                ? AppColors.accent
                                : AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(width: AppSpacing.sm),
                    IconButton(
                      tooltip: ImmersiveKtvScreen.exitTooltip,
                      onPressed: onExit,
                      icon: const Icon(Icons.fullscreen_exit_rounded),
                    ),
                  ],
                ),
              ),
            ),
            const Spacer(),
            _Scrimmed(
              scrimKey: ImmersiveKtvScreen.bottomScrimKey,
              decoration: _scrim(top: false),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.xl,
                  AppSpacing.lg,
                  AppSpacing.lg,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 920),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SeekableProgressBar(state: playback, onSeek: onSeek),
                        const SizedBox(height: AppSpacing.sm),
                        _KtvConsoleDock(
                          playback: playback,
                          hasAccompaniment: hasAccompaniment,
                          recordingEnabled: recordingEnabled,
                          takeCount: takeCount,
                          recordingService: recordingService,
                          microphoneService: microphoneService,
                          onPlayPause: onPlayPause,
                          onRestart: onRestart,
                          onSwitchBackingSource: onSwitchBackingSource,
                          onToggleRecording: onToggleRecording,
                          onOpenHistory: onOpenHistory,
                          onOpenMicrophone: onOpenMicrophone,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Floating 3-zone KTV console dock with clear visual hierarchy:
/// - Left: `原唱 / 伴奏` segmented toggle + `重唱`
/// - Center: Play/Pause disc + hero `开始录音 / 停止录音` pill
/// - Right: `麦克风` + `演唱历史` (with saved take count badge)
class _KtvConsoleDock extends StatelessWidget {
  final PlaybackState playback;
  final bool hasAccompaniment;
  final bool recordingEnabled;
  final int takeCount;
  final KtvRecordingService recordingService;
  final KtvMicrophoneService microphoneService;
  final VoidCallback onPlayPause;
  final VoidCallback onRestart;
  final ValueChanged<AudioSourceType> onSwitchBackingSource;
  final VoidCallback onToggleRecording;
  final VoidCallback onOpenHistory;
  final VoidCallback onOpenMicrophone;

  const _KtvConsoleDock({
    required this.playback,
    required this.hasAccompaniment,
    required this.recordingEnabled,
    required this.takeCount,
    required this.recordingService,
    required this.microphoneService,
    required this.onPlayPause,
    required this.onRestart,
    required this.onSwitchBackingSource,
    required this.onToggleRecording,
    required this.onOpenHistory,
    required this.onOpenMicrophone,
  });

  @override
  Widget build(BuildContext context) {
    final isBusy = playback.isLoading || playback.isBuffering;
    final isInstrumental =
        hasAccompaniment &&
        playback.currentSource == AudioSourceType.instrumental;

    return StreamBuilder<KtvRecordingState>(
      stream: recordingService.stateStream,
      initialData: recordingService.currentState,
      builder: (context, recordingSnapshot) {
        final recording =
            recordingSnapshot.data ?? recordingService.currentState;
        final takeBusy = recording.isRecording || recording.isExporting;
        return StreamBuilder<KtvMicrophoneState>(
          stream: microphoneService.stateStream,
          initialData: microphoneService.currentState,
          builder: (context, microphoneSnapshot) {
            final microphone =
                microphoneSnapshot.data ?? microphoneService.currentState;

            final leftZone = Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _KtvTrackModeSegmented(
                  isInstrumental: isInstrumental,
                  hasAccompaniment: hasAccompaniment,
                  onSelect: onSwitchBackingSource,
                ),
                const SizedBox(width: AppSpacing.xs),
                _KtvDockUtilityButton(
                  buttonKey: ImmersiveKtvScreen.restartButtonKey,
                  icon: Icons.replay_rounded,
                  label: '重唱',
                  tooltip: '重唱（回到 00:00）',
                  onPressed: onRestart,
                ),
              ],
            );

            final centerZone = Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 44,
                  height: 44,
                  child: IconButton(
                    tooltip: playback.isPlaying ? '暂停' : '播放',
                    onPressed: isBusy ? null : onPlayPause,
                    style: IconButton.styleFrom(
                      backgroundColor: AppColors.textPrimary,
                      foregroundColor: AppColors.bgBase,
                      disabledBackgroundColor: AppColors.bgSurface,
                      disabledForegroundColor: AppColors.textTertiary,
                      padding: EdgeInsets.zero,
                    ),
                    icon: isBusy
                        ? const AppButtonSpinner()
                        : Icon(
                            playback.isPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            size: 24,
                          ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                _KtvHeroRecordButton(
                  enabled: recordingEnabled && !recording.isExporting,
                  recording: recording,
                  onPressed: onToggleRecording,
                ),
              ],
            );

            final rightZone = Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _KtvDockUtilityButton(
                  buttonKey: KtvRecordingToolbar.microphoneButtonKey,
                  icon: microphone.isMonitoring
                      ? Icons.mic_rounded
                      : Icons.mic_none_rounded,
                  label: '麦克风',
                  tooltip: microphone.isMonitoring ? '麦克风监听已开启' : '麦克风与音量',
                  active: microphone.isMonitoring,
                  onPressed: recordingEnabled ? onOpenMicrophone : null,
                ),
                const SizedBox(width: AppSpacing.xs),
                _KtvDockUtilityButton(
                  buttonKey: KtvRecordingToolbar.historyButtonKey,
                  icon: Icons.history_rounded,
                  label: '演唱历史',
                  tooltip: takeBusy ? '录音或导出期间不能查看演唱历史' : '演唱历史',
                  badgeCount: takeCount > 0 ? takeCount : null,
                  onPressed: recordingEnabled && !takeBusy
                      ? onOpenHistory
                      : null,
                ),
              ],
            );

            return Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              decoration: BoxDecoration(
                color: AppColors.bgElevated.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(AppSpacing.radiusXLarge),
                border: Border.all(color: AppColors.borderMuted),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.stage.withValues(alpha: 0.36),
                    blurRadius: 20,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth >= 700) {
                    return Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: leftZone,
                          ),
                        ),
                        centerZone,
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: rightZone,
                          ),
                        ),
                      ],
                    );
                  }
                  return Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.sm,
                    children: [centerZone, leftZone, rightZone],
                  );
                },
              ),
            );
          },
        );
      },
    );
  }
}

class _KtvTrackModeSegmented extends StatelessWidget {
  final bool isInstrumental;
  final bool hasAccompaniment;
  final ValueChanged<AudioSourceType> onSelect;

  const _KtvTrackModeSegmented({
    required this.isInstrumental,
    required this.hasAccompaniment,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCircular),
        border: Border.all(color: AppColors.borderMuted),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _KtvSegmentOption(
            segmentKey: ImmersiveKtvScreen.vocalToggleKey,
            label: '原唱',
            selected: !isInstrumental,
            muted: false,
            onTap: () => onSelect(AudioSourceType.original),
          ),
          _KtvSegmentOption(
            segmentKey: ImmersiveKtvScreen.instrumentalToggleKey,
            label: '伴奏',
            selected: isInstrumental,
            muted: !hasAccompaniment,
            onTap: () => onSelect(AudioSourceType.instrumental),
          ),
        ],
      ),
    );
  }
}

class _KtvSegmentOption extends StatelessWidget {
  final Key segmentKey;
  final String label;
  final bool selected;
  final bool muted;
  final VoidCallback onTap;

  const _KtvSegmentOption({
    required this.segmentKey,
    required this.label,
    required this.selected,
    required this.muted,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final foreground = selected
        ? AppColors.accent
        : muted
        ? AppColors.textTertiary
        : AppColors.textSecondary;
    return Tooltip(
      message: muted ? '暂无伴奏音轨（点击查看说明）' : '切换到$label',
      child: InkWell(
        key: segmentKey,
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCircular),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm + 2,
            vertical: AppSpacing.xs + 2,
          ),
          decoration: BoxDecoration(
            color: selected ? AppColors.accentMuted : Colors.transparent,
            borderRadius: BorderRadius.circular(AppSpacing.radiusCircular),
          ),
          child: Text(
            label,
            style: textTheme.labelMedium?.copyWith(
              color: foreground,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _KtvHeroRecordButton extends StatelessWidget {
  final bool enabled;
  final KtvRecordingState recording;
  final VoidCallback onPressed;

  const _KtvHeroRecordButton({
    required this.enabled,
    required this.recording,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final isRecording = recording.isRecording;
    final label = isRecording
        ? '停止 ${formatRecordingTime(recording.recordedDuration)}'
        : '开始录音';
    return Tooltip(
      message: isRecording ? '停止录音' : '开始 KTV 录音',
      child: FilledButton.icon(
        key: KtvRecordingToolbar.recordButtonKey,
        onPressed: enabled ? onPressed : null,
        style: FilledButton.styleFrom(
          minimumSize: const Size(124, 44),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          backgroundColor: isRecording ? AppColors.error : AppColors.accent,
          foregroundColor: isRecording ? AppColors.onError : AppColors.onAccent,
          disabledBackgroundColor: AppColors.bgSurface,
          disabledForegroundColor: AppColors.textTertiary,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppSpacing.radiusCircular),
          ),
        ),
        icon: Icon(
          isRecording ? Icons.stop_rounded : Icons.fiber_manual_record_rounded,
          size: 18,
        ),
        label: Text(
          label,
          style: textTheme.labelLarge?.copyWith(
            color: enabled
                ? (isRecording ? AppColors.onError : AppColors.onAccent)
                : AppColors.textTertiary,
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

class _KtvDockUtilityButton extends StatelessWidget {
  final Key buttonKey;
  final IconData icon;
  final String label;
  final String tooltip;
  final bool active;
  final int? badgeCount;
  final VoidCallback? onPressed;

  const _KtvDockUtilityButton({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.tooltip,
    this.active = false,
    this.badgeCount,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final foreground = onPressed == null
        ? AppColors.textTertiary
        : active
        ? AppColors.accent
        : AppColors.textSecondary;
    return Tooltip(
      message: tooltip,
      child: TextButton(
        key: buttonKey,
        onPressed: onPressed,
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 36),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm + 2,
            vertical: AppSpacing.xs + 2,
          ),
          backgroundColor: active ? AppColors.accentMuted : Colors.transparent,
          foregroundColor: foreground,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppSpacing.radiusCircular),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: foreground),
            const SizedBox(width: AppSpacing.xs),
            Text(
              label,
              style: textTheme.labelMedium?.copyWith(
                color: foreground,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
            if (badgeCount != null) ...[
              const SizedBox(width: AppSpacing.xs),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: AppColors.accentMuted,
                  borderRadius: BorderRadius.circular(
                    AppSpacing.radiusCircular,
                  ),
                ),
                child: Text(
                  '$badgeCount',
                  style: textTheme.labelSmall?.copyWith(
                    color: AppColors.accent,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// [child] over a gradient that fills the same area but never takes a tap,
/// so a control group's scrim does not hide what lies below it (the retry
/// button of the error state, the lyrics) from the pointer.
class _Scrimmed extends StatelessWidget {
  final Key scrimKey;
  final Decoration decoration;
  final Widget child;

  const _Scrimmed({
    required this.scrimKey,
    required this.decoration,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(key: scrimKey, decoration: decoration),
          ),
        ),
        child,
      ],
    );
  }
}
