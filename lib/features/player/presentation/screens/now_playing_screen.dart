import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/navigation/routes.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_empty_state.dart';
import '../../domain/models/playback_state.dart';
import '../../domain/services/ab_loop_service.dart';
import '../../domain/services/audio_player_service.dart';
import '../../domain/services/playback_lyrics_availability.dart';
import '../../domain/repositories/local_media_collection_repository.dart';
import '../../domain/services/playback_session_service.dart';
import '../../domain/services/playlist_cover_storage.dart';
import '../../domain/services/sleep_timer_service.dart';
import '../playback_screen_dependencies.dart';
import '../widgets/now_playing_lyrics_project_action.dart';
import '../widgets/playback_artwork.dart';
import '../widgets/playback_facts.dart';
import '../widgets/playback_mode_controls.dart';
import '../widgets/playback_queue_panel.dart';
import '../widgets/seekable_progress_bar.dart';
import '../widgets/session_transport_bar.dart';

/// Full-screen view of the app-scoped playback session.
///
/// Unlike [QuickPlayScreen], this screen is source-agnostic: local files,
/// desktop Media Hub streams and lyric projects all share the same transport
/// state while presenting source-appropriate metadata and artwork.
class NowPlayingScreen extends StatefulWidget {
  /// Supplied by the routing table (`lib/app/playback_assembly.dart`).
  final NowPlayingDependencies dependencies;

  const NowPlayingScreen({super.key, required this.dependencies});

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen> {
  late final PlaybackSessionService _session;
  late final AudioPlayerService _audio;

  @override
  void initState() {
    super.initState();
    final dependencies = widget.dependencies;
    _session = dependencies.playbackSession;
    _audio = dependencies.audioPlayer;
  }

  Future<void> _seekRelative(Duration delta) async {
    final state = _audio.currentState;
    var target = state.position + delta;
    if (target < Duration.zero) target = Duration.zero;
    final duration = state.duration;
    if (duration != null && target > duration) target = duration;
    await _session.seek(target);
  }

  Future<void> _showQueue() async {
    final height = (MediaQuery.sizeOf(context).height * 0.68)
        .clamp(320.0, 620.0)
        .toDouble();
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: AppColors.bgSurface,
      builder: (sheetContext) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            0,
            AppSpacing.md,
            AppSpacing.md,
          ),
          child: PlaybackQueuePanel(
            session: _session,
            collectionRepository: widget.dependencies.localCollectionRepository,
            playlistCoverStorage: widget.dependencies.playlistCoverStorage,
            height: height,
            allowClearAll: true,
          ),
        );
      },
    );
  }

  Future<void> _showSleepTimerSheet(SleepTimerService sleepTimer) async {
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: AppColors.bgSurface,
      builder: (sheetContext) {
        return StreamBuilder<SleepTimerState>(
          stream: sleepTimer.stateStream,
          initialData: sleepTimer.currentState,
          builder: (context, snapshot) {
            final state = snapshot.data ?? sleepTimer.currentState;
            const presets = <(String, Duration)>[
              ('15 分钟', Duration(minutes: 15)),
              ('30 分钟', Duration(minutes: 30)),
              ('45 分钟', Duration(minutes: 45)),
              ('60 分钟', Duration(minutes: 60)),
            ];
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  0,
                  AppSpacing.md,
                  AppSpacing.md,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          '睡眠定时',
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        const Spacer(),
                        if (state.isActive)
                          Text(
                            state.mode == SleepTimerMode.afterCurrentTrack
                                ? '播完当前曲目后停止'
                                : '剩余 ${state.shortLabel}',
                            style: Theme.of(context).textTheme.labelMedium
                                ?.copyWith(
                                  color: AppColors.accent,
                                  fontWeight: FontWeight.w700,
                                ),
                          ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    for (final preset in presets)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.timer_outlined),
                        title: Text(preset.$1),
                        onTap: () {
                          sleepTimer.start(preset.$2);
                          Navigator.pop(sheetContext);
                        },
                      ),
                    ListTile(
                      dense: true,
                      leading: Icon(
                        Icons.skip_next_rounded,
                        color: state.mode == SleepTimerMode.afterCurrentTrack
                            ? AppColors.accent
                            : null,
                      ),
                      title: const Text('播完当前曲目后停止'),
                      trailing: state.mode == SleepTimerMode.afterCurrentTrack
                          ? Icon(Icons.check_rounded, color: AppColors.accent)
                          : null,
                      onTap: () {
                        sleepTimer.stopAfterCurrentTrack();
                        Navigator.pop(sheetContext);
                      },
                    ),
                    if (state.isActive)
                      ListTile(
                        dense: true,
                        leading: Icon(
                          Icons.timer_off_outlined,
                          color: AppColors.errorText,
                        ),
                        title: Text(
                          '关闭定时',
                          style: TextStyle(color: AppColors.errorText),
                        ),
                        onTap: () {
                          sleepTimer.cancel();
                          Navigator.pop(sheetContext);
                        },
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final sleepTimer = widget.dependencies.sleepTimer;
    final abLoop = widget.dependencies.abLoop;
    return StreamBuilder<PlaybackSessionState>(
      stream: _session.stateStream,
      initialData: _session.currentState,
      builder: (context, sessionSnapshot) {
        final session = sessionSnapshot.data ?? _session.currentState;
        final item = session.currentItem;

        return Scaffold(
          backgroundColor: AppColors.bgBase,
          appBar: AppBar(
            backgroundColor: AppColors.bgBase,
            title: const Text('正在播放'),
            actions: [
              if (item != null && abLoop != null)
                StreamBuilder<AbLoopState>(
                  stream: abLoop.stateStream,
                  initialData: abLoop.currentState,
                  builder: (context, abSnap) {
                    final abState = abSnap.data ?? abLoop.currentState;
                    final tooltip = switch (abState.phase) {
                      AbLoopPhase.inactive => '设置 A-B 复读起点 A',
                      AbLoopPhase.pointASet => '设置 A-B 复读终点 B',
                      AbLoopPhase.active => '取消 A-B 复读',
                    };
                    if (abState.hasPointA) {
                      return TextButton.icon(
                        key: const ValueKey('now-playing:ab-loop'),
                        onPressed: abLoop.toggleAtCurrentPosition,
                        icon: Icon(
                          Icons.repeat_rounded,
                          size: 18,
                          color: AppColors.accent,
                        ),
                        label: Text(
                          abState.shortLabel,
                          style: TextStyle(
                            color: AppColors.accent,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      );
                    }
                    return IconButton(
                      key: const ValueKey('now-playing:ab-loop'),
                      onPressed: abLoop.toggleAtCurrentPosition,
                      tooltip: tooltip,
                      icon: const Icon(Icons.repeat_rounded),
                    );
                  },
                ),
              if (item != null && sleepTimer != null)
                StreamBuilder<SleepTimerState>(
                  stream: sleepTimer.stateStream,
                  initialData: sleepTimer.currentState,
                  builder: (context, timerSnap) {
                    final timerState =
                        timerSnap.data ?? sleepTimer.currentState;
                    if (timerState.isActive) {
                      return TextButton.icon(
                        onPressed: () => _showSleepTimerSheet(sleepTimer),
                        icon: Icon(
                          Icons.bedtime_rounded,
                          size: 18,
                          color: AppColors.accent,
                        ),
                        label: Text(
                          timerState.shortLabel,
                          style: TextStyle(
                            color: AppColors.accent,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      );
                    }
                    return IconButton(
                      onPressed: () => _showSleepTimerSheet(sleepTimer),
                      tooltip: '睡眠定时',
                      icon: const Icon(Icons.bedtime_outlined),
                    );
                  },
                ),
              if (item != null)
                IconButton(
                  onPressed: _showQueue,
                  tooltip: '播放队列',
                  icon: const Icon(Icons.queue_music_rounded),
                ),
              const SizedBox(width: AppSpacing.xs),
            ],
          ),
          body: SafeArea(
            child: item == null
                ? const _EmptyNowPlaying()
                : StreamBuilder<PlaybackState>(
                    stream: _audio.stateStream,
                    initialData: _audio.currentState,
                    builder: (context, playbackSnapshot) {
                      final playback =
                          playbackSnapshot.data ?? _audio.currentState;
                      return _NowPlayingBody(
                        item: item,
                        lyricsResolver: widget.dependencies.lyricsResolver,
                        immersiveKtv: widget.dependencies.immersiveKtv,
                        collectionRepository:
                            widget.dependencies.localCollectionRepository,
                        playlistCoverStorage:
                            widget.dependencies.playlistCoverStorage,
                        sessionState: session,
                        playback: playback,
                        session: _session,
                        audio: _audio,
                        abLoop: abLoop,
                        onSeekBack: () =>
                            _seekRelative(const Duration(seconds: -10)),
                        onSeekForward: () =>
                            _seekRelative(const Duration(seconds: 10)),
                      );
                    },
                  ),
          ),
        );
      },
    );
  }
}

class _EmptyNowPlaying extends StatelessWidget {
  const _EmptyNowPlaying();

  @override
  Widget build(BuildContext context) {
    final layout = AppResponsive.of(context);
    return AppEmptyState(
      icon: Icons.music_off_rounded,
      title: '当前没有正在播放的音乐',
      actions: [
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            minimumSize: Size(
              layout.minimumInteractiveExtent,
              layout.minimumInteractiveExtent,
            ),
          ),
          onPressed: () =>
              Navigator.pushReplacementNamed(context, Routes.library),
          icon: const Icon(Icons.library_music_rounded),
          label: const Text('打开音乐库'),
        ),
      ],
    );
  }
}

class _NowPlayingBody extends StatelessWidget {
  final PlaybackItem item;
  final PlaybackLyricsResolver lyricsResolver;
  final ImmersiveKtvDependencies immersiveKtv;
  final LocalMediaCollectionRepository collectionRepository;
  final PlaylistCoverStorage? playlistCoverStorage;
  final PlaybackSessionState sessionState;
  final PlaybackState playback;
  final PlaybackSessionService session;
  final AudioPlayerService audio;
  final AbLoopService? abLoop;
  final VoidCallback onSeekBack;
  final VoidCallback onSeekForward;

  const _NowPlayingBody({
    required this.item,
    required this.lyricsResolver,
    required this.immersiveKtv,
    required this.collectionRepository,
    this.playlistCoverStorage,
    required this.sessionState,
    required this.playback,
    required this.session,
    required this.audio,
    this.abLoop,
    required this.onSeekBack,
    required this.onSeekForward,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final layout = AppResponsive.fromConstraints(constraints);
        final content = _NowPlayingCard(
          item: item,
          lyricsResolver: lyricsResolver,
          immersiveKtv: immersiveKtv,
          sessionState: sessionState,
          playback: playback,
          session: session,
          audio: audio,
          abLoop: abLoop,
          onSeekBack: onSeekBack,
          onSeekForward: onSeekForward,
        );

        if (layout.supportsTwoPane) {
          final queueHeight = constraints.maxHeight.isFinite
              ? (constraints.maxHeight - layout.pageGutter * 2)
                    .clamp(360.0, 760.0)
                    .toDouble()
              : 560.0;
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: layout.contentMaxWidth),
              child: Padding(
                padding: EdgeInsets.all(layout.pageGutter),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: content),
                    SizedBox(width: layout.sectionGap),
                    SizedBox(
                      width: layout.sidePanelWidth,
                      child: PlaybackQueuePanel(
                        session: session,
                        collectionRepository: collectionRepository,
                        playlistCoverStorage: playlistCoverStorage,
                        height: queueHeight,
                        allowClearAll: true,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return Padding(
          padding: EdgeInsets.all(layout.pageGutter),
          child: Center(child: content),
        );
      },
    );
  }
}

class _NowPlayingCard extends StatelessWidget {
  final PlaybackItem item;
  final PlaybackLyricsResolver lyricsResolver;
  final ImmersiveKtvDependencies immersiveKtv;
  final PlaybackSessionState sessionState;
  final PlaybackState playback;
  final PlaybackSessionService session;
  final AudioPlayerService audio;
  final AbLoopService? abLoop;
  final VoidCallback onSeekBack;
  final VoidCallback onSeekForward;

  const _NowPlayingCard({
    required this.item,
    required this.lyricsResolver,
    required this.immersiveKtv,
    required this.sessionState,
    required this.playback,
    required this.session,
    required this.audio,
    this.abLoop,
    required this.onSeekBack,
    required this.onSeekForward,
  });

  @override
  Widget build(BuildContext context) {
    final layout = AppResponsive.of(context);
    final album = item.audioAsset.metadata['album'];
    final albumText = album is String && album.trim().isNotEmpty
        ? album.trim()
        : null;
    final origin = PlaybackOrigin.of(item);

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: layout.isCompact ? 560 : 820,
        maxHeight: layout.isCompact ? double.infinity : 760,
      ),
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.all(
          layout.isCompact ? AppSpacing.md : AppSpacing.xl,
        ),
        decoration: BoxDecoration(
          gradient: AppColors.cardGradient,
          borderRadius: BorderRadius.circular(AppSpacing.radiusXLarge),
          border: Border.all(color: AppColors.borderMuted),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final vertical = layout.isCompact || constraints.maxWidth < 680;
            final details = _NowPlayingDetails(
              item: item,
              lyricsResolver: lyricsResolver,
              immersiveKtv: immersiveKtv,
              album: albumText,
              origin: origin,
              sessionState: sessionState,
              playback: playback,
              session: session,
              audio: audio,
              abLoop: abLoop,
              onSeekBack: onSeekBack,
              onSeekForward: onSeekForward,
            );
            if (vertical) {
              final artworkExtent = constraints.maxHeight.isFinite
                  ? (constraints.maxHeight * 0.42)
                        .clamp(150.0, 340.0)
                        .toDouble()
                  : (constraints.maxWidth - AppSpacing.md * 2)
                        .clamp(180.0, 340.0)
                        .toDouble();
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Center(
                      child: SizedBox(
                        width: artworkExtent,
                        height: artworkExtent,
                        child: _PlaybackArtwork(item: item),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  details,
                ],
              );
            }

            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 300,
                  height: 300,
                  child: _PlaybackArtwork(item: item),
                ),
                const SizedBox(width: AppSpacing.xl),
                Expanded(child: details),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _NowPlayingDetails extends StatelessWidget {
  final PlaybackItem item;
  final PlaybackLyricsResolver lyricsResolver;
  final ImmersiveKtvDependencies immersiveKtv;
  final String? album;
  final PlaybackOrigin origin;
  final PlaybackSessionState sessionState;
  final PlaybackState playback;
  final PlaybackSessionService session;
  final AudioPlayerService audio;
  final AbLoopService? abLoop;
  final VoidCallback onSeekBack;
  final VoidCallback onSeekForward;

  const _NowPlayingDetails({
    required this.item,
    required this.lyricsResolver,
    required this.immersiveKtv,
    required this.album,
    required this.origin,
    required this.sessionState,
    required this.playback,
    required this.session,
    required this.audio,
    this.abLoop,
    required this.onSeekBack,
    required this.onSeekForward,
  });

  @override
  Widget build(BuildContext context) {
    final artist = item.artist?.trim();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          origin.label,
          style: Theme.of(context).textTheme.labelLarge?.copyWith(
            color: AppColors.accent,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          item.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w900,
            height: 1.08,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          artist?.isNotEmpty == true ? artist! : '未知艺人',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            color: AppColors.textSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (album != null) ...[
          const SizedBox(height: 2),
          Text(
            album!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppColors.textTertiary),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        PlaybackFactBadges(item: item, showMissingLyrics: false),
        const SizedBox(height: AppSpacing.md),
        if (abLoop != null)
          StreamBuilder<AbLoopState>(
            stream: abLoop!.stateStream,
            initialData: abLoop!.currentState,
            builder: (context, abSnap) {
              final abState = abSnap.data ?? abLoop!.currentState;
              return SeekableProgressBar(
                state: playback,
                onSeek: session.seek,
                loopStart: abState.pointA,
                loopEnd: abState.pointB,
              );
            },
          )
        else
          SeekableProgressBar(state: playback, onSeek: session.seek),
        const SizedBox(height: AppSpacing.sm),
        SessionTransportBar(
          session: session,
          playback: playback,
          queue: sessionState,
          onSeekBack: onSeekBack,
          onSeekForward: onSeekForward,
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: [
            Icon(
              Icons.volume_down_rounded,
              size: 20,
              color: AppColors.textTertiary,
            ),
            Expanded(
              child: Slider(
                value: playback.volume.clamp(0.0, 1.0).toDouble(),
                min: 0,
                max: 1,
                onChanged: audio.setVolume,
              ),
            ),
            Icon(
              Icons.volume_up_rounded,
              size: 20,
              color: AppColors.textTertiary,
            ),
          ],
        ),
        Row(
          children: [
            PlaybackModeControls(session: session, compact: true),
            const SizedBox(width: AppSpacing.xs),
            _PlaybackSpeedButton(speed: playback.speed, audio: audio),
            const Spacer(),
            NowPlayingLyricsProjectAction(
              item: item,
              lyricsResolver: lyricsResolver,
              immersiveKtv: immersiveKtv,
            ),
          ],
        ),
      ],
    );
  }
}

class _PlaybackSpeedButton extends StatelessWidget {
  final double speed;
  final AudioPlayerService audio;

  const _PlaybackSpeedButton({required this.speed, required this.audio});

  static const _presets = <double>[0.75, 1.0, 1.25, 1.5, 2.0];

  String _formatSpeed(double value) {
    if ((value - value.roundToDouble()).abs() < 0.001) {
      return '${value.toStringAsFixed(1)}x';
    }
    return '${value.toStringAsFixed(2).replaceAll(RegExp(r'0+$'), '')}x';
  }

  Future<void> _applySpeed(BuildContext context, double preset) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await audio.setSpeed(preset);
    } on UnsupportedError {
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            '当前音频后端暂不支持调整播放倍速',
            style: TextStyle(color: AppColors.errorText),
          ),
        ),
      );
    } catch (error) {
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            '切换播放倍速失败：$error',
            style: TextStyle(color: AppColors.errorText),
          ),
        ),
      );
    }
  }

  Future<void> _showSpeedSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: AppColors.bgSurface,
      builder: (sheetContext) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.md,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '播放倍速',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                for (final preset in _presets)
                  ListTile(
                    dense: true,
                    title: Text(_formatSpeed(preset)),
                    trailing: (speed - preset).abs() < 0.01
                        ? Icon(Icons.check_rounded, color: AppColors.accent)
                        : null,
                    onTap: () {
                      Navigator.pop(sheetContext);
                      _applySpeed(context, preset);
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isNormal = (speed - 1.0).abs() < 0.01;
    return Tooltip(
      message: '播放倍速',
      child: TextButton(
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          minimumSize: const Size(44, 36),
        ),
        onPressed: () => _showSpeedSheet(context),
        child: Text(
          _formatSpeed(speed),
          style: TextStyle(
            color: isNormal ? AppColors.textSecondary : AppColors.accent,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _PlaybackArtwork extends StatelessWidget {
  final PlaybackItem item;

  const _PlaybackArtwork({required this.item});

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: PlaybackArtwork(item: item, borderRadius: AppSpacing.radiusXLarge),
    );
  }
}
