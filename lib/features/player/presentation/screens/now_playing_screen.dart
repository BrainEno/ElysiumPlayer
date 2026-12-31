import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/navigation/app_chrome_scope.dart';
import '../../../../core/navigation/routes.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_empty_state.dart';
import '../../domain/models/local_media_metadata.dart';
import '../../domain/models/playback_state.dart';
import '../../domain/repositories/local_media_collection_repository.dart';
import '../../domain/repositories/local_media_metadata_repository.dart';
import '../../domain/services/ab_loop_service.dart';
import '../../domain/services/audio_player_service.dart';
import '../../domain/services/playback_lyrics_availability.dart';
import '../../domain/services/playback_session_service.dart';
import '../../domain/services/playlist_cover_storage.dart';
import '../../domain/services/sleep_timer_service.dart';
import '../../domain/services/song_info_update.dart';
import '../local_library_dependencies.dart';
import '../playback_screen_dependencies.dart';
import '../widgets/album_cover_search_dialog.dart';
import '../widgets/local_media_metadata_dialog.dart';
import '../widgets/now_playing_lyrics_panel.dart';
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

  /// When true, opens directly into the listening lyrics view.
  final bool initialShowLyrics;

  const NowPlayingScreen({
    super.key,
    required this.dependencies,
    this.initialShowLyrics = false,
  });

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen> {
  late final PlaybackSessionService _session;
  late final AudioPlayerService _audio;
  late bool _showLyrics;

  @override
  void initState() {
    super.initState();
    final dependencies = widget.dependencies;
    _session = dependencies.playbackSession;
    _audio = dependencies.audioPlayer;
    _showLyrics = widget.initialShowLyrics;
  }

  Future<void> _saveInlineTitle(PlaybackItem item, String nextTitle) async {
    final trimmed = nextTitle.trim();
    if (trimmed.isEmpty || trimmed == item.title || item.isRemoteStream) return;
    final repo = widget.dependencies.metadataRepository;
    if (repo == null) return;
    try {
      final stored = await readCompleteLocalMediaMetadataForAudio(
        repo,
        item.audioAsset.originalPath,
      );
      final updated =
          (stored ??
                  LocalMediaMetadata(
                    sourcePath: item.audioAsset.originalPath,
                    updatedAt: DateTime.now(),
                  ))
              .copyWith(title: trimmed, updatedAt: DateTime.now());
      await repo.save(updated);
      await applySongInfoUpdate(
        saved: updated,
        fallbackTitle: item.title,
        session: _session,
        projectRepository: widget.dependencies.lyricsResolver.projectRepository,
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('保存歌名失败：$error')));
    }
  }

  Future<void> _openMetadataDialog(PlaybackItem item) async {
    final repo = widget.dependencies.metadataRepository;
    if (repo == null || item.isRemoteStream) return;
    await showLocalMediaMetadataDialog(
      context,
      item,
      repository: repo,
      session: _session,
      projectRepository: widget.dependencies.lyricsResolver.projectRepository,
      albumCoverSearchService: widget.dependencies.albumCoverSearchService,
    );
  }

  Future<void> _applyCoverImagePath(
    PlaybackItem item,
    String imagePath, {
    bool isTempDownloaded = false,
  }) async {
    final repo = widget.dependencies.metadataRepository;
    if (repo == null || item.isRemoteStream) return;
    try {
      final importedPath = await repo.importArtwork(
        sourcePath: item.audioAsset.originalPath,
        imagePath: imagePath,
      );
      final stored = await readCompleteLocalMediaMetadataForAudio(
        repo,
        item.audioAsset.originalPath,
      );
      final updated =
          (stored ??
                  LocalMediaMetadata(
                    sourcePath: item.audioAsset.originalPath,
                    title: item.title,
                    artist: item.artist,
                    updatedAt: DateTime.now(),
                  ))
              .copyWith(artworkPath: importedPath, updatedAt: DateTime.now());
      await repo.save(updated);
      await applySongInfoUpdate(
        saved: updated,
        fallbackTitle: item.title,
        session: _session,
        projectRepository: widget.dependencies.lyricsResolver.projectRepository,
      );
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('歌曲封面已更新')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('更新封面失败：$error')));
      }
    } finally {
      if (isTempDownloaded) {
        final service = widget.dependencies.albumCoverSearchService;
        if (service != null) {
          unawaited(
            service.deleteTemporaryCover(imagePath).catchError((Object _) {
              // Best-effort cleanup of downloaded temporary cover file.
            }),
          );
        }
      }
    }
  }

  Future<void> _searchCoverOnline(PlaybackItem item) async {
    final service = widget.dependencies.albumCoverSearchService;
    if (service == null || item.isRemoteStream) return;
    final album = item.audioAsset.metadata['album'];
    final path = await showAlbumCoverSearchDialog(
      context,
      searchService: service,
      albumTitle: album is String ? album : '',
      artistName: item.artist ?? '',
      songTitle: item.title,
    );
    if (path == null || path.isEmpty || !mounted) return;
    await _applyCoverImagePath(item, path, isTempDownloaded: true);
  }

  Future<void> _pickLocalCover(PlaybackItem item) async {
    if (item.isRemoteStream) return;
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择歌曲封面',
      type: FileType.custom,
      allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'],
      allowMultiple: false,
    );
    final path = result?.files.single.path;
    if (path == null || path.isEmpty || !mounted) return;
    await _applyCoverImagePath(item, path);
  }

  Future<void> _showCoverContextMenu(
    BuildContext context,
    Offset globalPosition,
    PlaybackItem item,
  ) async {
    if (item.isRemoteStream || widget.dependencies.metadataRepository == null) {
      return;
    }
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        if (widget.dependencies.albumCoverSearchService != null)
          const PopupMenuItem<String>(
            value: 'search-cover',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.travel_explore_rounded, size: 20),
              title: Text('在线搜索封面'),
            ),
          ),
        const PopupMenuItem<String>(
          value: 'pick-cover',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.image_outlined, size: 20),
            title: Text('从本地选择封面'),
          ),
        ),
        const PopupMenuItem<String>(
          value: 'edit-info',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.edit_outlined, size: 20),
            title: Text('编辑歌曲资料与封面'),
          ),
        ),
      ],
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'search-cover':
        await _searchCoverOnline(item);
        return;
      case 'pick-cover':
        await _pickLocalCover(item);
        return;
      case 'edit-info':
        await _openMetadataDialog(item);
        return;
    }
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
    final hasDesktopGlobalBar =
        AppResponsive.isDesktopTarget() &&
        AppChromeScope.maybeOf(context) != null;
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
            title: Text(
              _showLyrics && item != null ? item.title : '正在播放',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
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
                    return Tooltip(
                      message: tooltip,
                      child: TextButton(
                        key: const ValueKey('now-playing:ab-loop'),
                        onPressed: abLoop.toggleAtCurrentPosition,
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                          ),
                          foregroundColor: abState.hasPointA
                              ? AppColors.accent
                              : AppColors.textSecondary,
                        ),
                        child: Text(
                          abState.hasPointA ? abState.shortLabel : 'A-B',
                          style: Theme.of(context).textTheme.labelMedium
                              ?.copyWith(
                                color: abState.hasPointA
                                    ? AppColors.accent
                                    : AppColors.textSecondary,
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                      ),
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
              if (item != null && !item.isRemoteStream && hasDesktopGlobalBar)
                IconButton(
                  key: const ValueKey('now-playing:view-mode-toggle'),
                  onPressed: () => setState(() => _showLyrics = !_showLyrics),
                  tooltip: _showLyrics ? '切换到封面视图' : '切换到歌词视图',
                  icon: Icon(
                    _showLyrics ? Icons.album_outlined : Icons.lyrics_outlined,
                  ),
                ),
              if (item != null && !item.isRemoteStream && !hasDesktopGlobalBar)
                IconButton(
                  key: const ValueKey('now-playing:lyrics-toggle'),
                  isSelected: _showLyrics,
                  onPressed: () => setState(() => _showLyrics = !_showLyrics),
                  tooltip: _showLyrics ? '收起歌词' : '歌词',
                  icon: Icon(
                    _showLyrics ? Icons.lyrics_rounded : Icons.lyrics_outlined,
                    color: _showLyrics ? AppColors.accent : null,
                  ),
                ),
              if (item != null && !hasDesktopGlobalBar)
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
                      final canEditMetadata =
                          !item.isRemoteStream &&
                          widget.dependencies.metadataRepository != null;
                      return _NowPlayingBody(
                        item: item,
                        lyricsResolver: widget.dependencies.lyricsResolver,
                        immersiveKtv: widget.dependencies.immersiveKtv,
                        lyricsImport: widget.dependencies.lyricsImport,
                        collectionRepository:
                            widget.dependencies.localCollectionRepository,
                        playlistCoverStorage:
                            widget.dependencies.playlistCoverStorage,
                        sessionState: session,
                        playback: playback,
                        session: _session,
                        audio: _audio,
                        abLoop: abLoop,
                        showLyrics: _showLyrics,
                        hasDesktopGlobalBar: hasDesktopGlobalBar,
                        canEditMetadata: canEditMetadata,
                        onToggleLyrics: () =>
                            setState(() => _showLyrics = !_showLyrics),
                        onSeekBack: () =>
                            _seekRelative(const Duration(seconds: -10)),
                        onSeekForward: () =>
                            _seekRelative(const Duration(seconds: 10)),
                        onSaveInlineTitle: (nextTitle) =>
                            _saveInlineTitle(item, nextTitle),
                        onOpenMetadataDialog: () => _openMetadataDialog(item),
                        onCoverContextMenu: (pos) =>
                            _showCoverContextMenu(context, pos, item),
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
  final LyricsImportDependencies? lyricsImport;
  final LocalMediaCollectionRepository collectionRepository;
  final PlaylistCoverStorage? playlistCoverStorage;
  final PlaybackSessionState sessionState;
  final PlaybackState playback;
  final PlaybackSessionService session;
  final AudioPlayerService audio;
  final AbLoopService? abLoop;
  final bool showLyrics;
  final bool hasDesktopGlobalBar;
  final bool canEditMetadata;
  final VoidCallback onToggleLyrics;
  final VoidCallback onSeekBack;
  final VoidCallback onSeekForward;
  final Future<void> Function(String nextTitle) onSaveInlineTitle;
  final VoidCallback onOpenMetadataDialog;
  final ValueChanged<Offset> onCoverContextMenu;

  const _NowPlayingBody({
    required this.item,
    required this.lyricsResolver,
    required this.immersiveKtv,
    this.lyricsImport,
    required this.collectionRepository,
    this.playlistCoverStorage,
    required this.sessionState,
    required this.playback,
    required this.session,
    required this.audio,
    this.abLoop,
    required this.showLyrics,
    required this.hasDesktopGlobalBar,
    required this.canEditMetadata,
    required this.onToggleLyrics,
    required this.onSeekBack,
    required this.onSeekForward,
    required this.onSaveInlineTitle,
    required this.onOpenMetadataDialog,
    required this.onCoverContextMenu,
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
          showLyrics: showLyrics,
          hasDesktopGlobalBar: hasDesktopGlobalBar,
          canEditMetadata: canEditMetadata,
          onToggleLyrics: onToggleLyrics,
          onSeekBack: onSeekBack,
          onSeekForward: onSeekForward,
          onSaveInlineTitle: onSaveInlineTitle,
          onOpenMetadataDialog: onOpenMetadataDialog,
          onCoverContextMenu: onCoverContextMenu,
        );

        final lyricsPanel = NowPlayingLyricsPanel(
          item: item,
          playback: playback,
          session: session,
          lyricsResolver: lyricsResolver,
          immersiveKtv: immersiveKtv,
          lyricsImport: lyricsImport,
        );

        if (layout.supportsTwoPane &&
            showLyrics &&
            !item.isRemoteStream &&
            hasDesktopGlobalBar) {
          final artworkWidth = constraints.maxWidth >= 1200 ? 340.0 : 288.0;
          final album = item.audioAsset.metadata['album'];
          final albumText = album is String && album.trim().isNotEmpty
              ? album.trim()
              : null;
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: layout.contentMaxWidth),
              child: Padding(
                padding: EdgeInsets.all(layout.pageGutter),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: artworkWidth,
                      child: _MinimalLyricsArtworkColumn(
                        item: item,
                        album: albumText,
                        canEditMetadata: canEditMetadata,
                        onSaveInlineTitle: onSaveInlineTitle,
                        onOpenMetadataDialog: onOpenMetadataDialog,
                        onCoverContextMenu: onCoverContextMenu,
                      ),
                    ),
                    SizedBox(width: layout.sectionGap * 1.5),
                    Expanded(child: lyricsPanel),
                  ],
                ),
              ),
            ),
          );
        }

        if (layout.supportsTwoPane) {
          final sideHeight = constraints.maxHeight.isFinite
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
                      height: sideHeight,
                      child: showLyrics && !item.isRemoteStream
                          ? lyricsPanel
                          : PlaybackQueuePanel(
                              session: session,
                              collectionRepository: collectionRepository,
                              playlistCoverStorage: playlistCoverStorage,
                              height: sideHeight,
                              allowClearAll: true,
                            ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        if (showLyrics && !item.isRemoteStream) {
          if (!hasDesktopGlobalBar) {
            return Column(
              children: [
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: layout.pageGutter,
                    ),
                    child: lyricsPanel,
                  ),
                ),
                _MobileLyricsTransportBar(
                  playback: playback,
                  sessionState: sessionState,
                  session: session,
                  onToggleLyrics: onToggleLyrics,
                ),
              ],
            );
          }
          return Padding(
            padding: EdgeInsets.symmetric(horizontal: layout.pageGutter),
            child: lyricsPanel,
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

/// Minimalist left-pane column used when lyrics are open on wide desktop
/// screens where [GlobalPlayerBar] already provides playback controls.
///
/// Keeps only the square album cover and song identity so the right-side
/// lyrics stage can expand to occupy the majority of the viewport.
class _MinimalLyricsArtworkColumn extends StatelessWidget {
  final PlaybackItem item;
  final String? album;
  final bool canEditMetadata;
  final Future<void> Function(String nextTitle) onSaveInlineTitle;
  final VoidCallback onOpenMetadataDialog;
  final ValueChanged<Offset> onCoverContextMenu;

  const _MinimalLyricsArtworkColumn({
    required this.item,
    required this.album,
    required this.canEditMetadata,
    required this.onSaveInlineTitle,
    required this.onOpenMetadataDialog,
    required this.onCoverContextMenu,
  });

  @override
  Widget build(BuildContext context) {
    final artist = item.artist?.trim();
    return Center(
      key: const ValueKey('now-playing-minimal-lyrics-artwork'),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: _PlaybackArtwork(
                item: item,
                canEditMetadata: canEditMetadata,
                onCoverContextMenu: onCoverContextMenu,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            _EditableSongTitle(
              title: item.title,
              canEdit: canEditMetadata,
              onSaveTitle: onSaveInlineTitle,
              onOpenMetadataDialog: onOpenMetadataDialog,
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
          ],
        ),
      ),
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
  final bool showLyrics;
  final bool hasDesktopGlobalBar;
  final bool canEditMetadata;
  final VoidCallback onToggleLyrics;
  final VoidCallback onSeekBack;
  final VoidCallback onSeekForward;
  final Future<void> Function(String nextTitle) onSaveInlineTitle;
  final VoidCallback onOpenMetadataDialog;
  final ValueChanged<Offset> onCoverContextMenu;

  const _NowPlayingCard({
    required this.item,
    required this.lyricsResolver,
    required this.immersiveKtv,
    required this.sessionState,
    required this.playback,
    required this.session,
    required this.audio,
    this.abLoop,
    required this.showLyrics,
    required this.hasDesktopGlobalBar,
    required this.canEditMetadata,
    required this.onToggleLyrics,
    required this.onSeekBack,
    required this.onSeekForward,
    required this.onSaveInlineTitle,
    required this.onOpenMetadataDialog,
    required this.onCoverContextMenu,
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
              showLyrics: showLyrics,
              hasDesktopGlobalBar: hasDesktopGlobalBar,
              canEditMetadata: canEditMetadata,
              onToggleLyrics: onToggleLyrics,
              onSeekBack: onSeekBack,
              onSeekForward: onSeekForward,
              onSaveInlineTitle: onSaveInlineTitle,
              onOpenMetadataDialog: onOpenMetadataDialog,
            );
            final artwork = _PlaybackArtwork(
              item: item,
              canEditMetadata: canEditMetadata,
              onCoverContextMenu: onCoverContextMenu,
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
                        child: artwork,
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
                SizedBox(width: 300, height: 300, child: artwork),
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
  final bool showLyrics;
  final bool hasDesktopGlobalBar;
  final bool canEditMetadata;
  final VoidCallback onToggleLyrics;
  final VoidCallback onSeekBack;
  final VoidCallback onSeekForward;
  final Future<void> Function(String nextTitle) onSaveInlineTitle;
  final VoidCallback onOpenMetadataDialog;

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
    required this.showLyrics,
    required this.hasDesktopGlobalBar,
    required this.canEditMetadata,
    required this.onToggleLyrics,
    required this.onSeekBack,
    required this.onSeekForward,
    required this.onSaveInlineTitle,
    required this.onOpenMetadataDialog,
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
        _EditableSongTitle(
          title: item.title,
          canEdit: canEditMetadata,
          onSaveTitle: onSaveInlineTitle,
          onOpenMetadataDialog: onOpenMetadataDialog,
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
        if (!hasDesktopGlobalBar) ...[
          SizedBox(
            width: double.infinity,
            child: Center(
              child: SessionTransportBar(
                key: const ValueKey('now-playing:transport-bar'),
                session: session,
                playback: playback,
                queue: sessionState,
                onSeekBack: onSeekBack,
                onSeekForward: onSeekForward,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
        ] else ...[
          SizedBox(
            width: double.infinity,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  tooltip: '快退 10 秒',
                  onPressed: onSeekBack,
                  icon: const Icon(Icons.replay_10_rounded),
                ),
                const SizedBox(width: AppSpacing.md),
                IconButton(
                  tooltip: '快进 10 秒',
                  onPressed: onSeekForward,
                  icon: const Icon(Icons.forward_10_rounded),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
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
        SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!hasDesktopGlobalBar) ...[
                    PlaybackModeControls(session: session, compact: true),
                    const SizedBox(width: AppSpacing.xs),
                  ],
                  _PlaybackSpeedButton(speed: playback.speed, audio: audio),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!item.isRemoteStream)
                    TextButton.icon(
                      key: const ValueKey('now-playing:lyrics-cta'),
                      onPressed: onToggleLyrics,
                      icon: Icon(
                        item.hasLyrics
                            ? Icons.lyrics_rounded
                            : Icons.lyrics_outlined,
                      ),
                      label: Text(
                        showLyrics
                            ? '收起歌词'
                            : item.hasLyrics
                            ? '查看歌词'
                            : '搜索歌词',
                      ),
                    ),
                  NowPlayingLyricsProjectAction(
                    item: item,
                    lyricsResolver: lyricsResolver,
                    immersiveKtv: immersiveKtv,
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _EditableSongTitle extends StatefulWidget {
  final String title;
  final bool canEdit;
  final Future<void> Function(String nextTitle) onSaveTitle;
  final VoidCallback onOpenMetadataDialog;

  const _EditableSongTitle({
    required this.title,
    required this.canEdit,
    required this.onSaveTitle,
    required this.onOpenMetadataDialog,
  });

  @override
  State<_EditableSongTitle> createState() => _EditableSongTitleState();
}

class _EditableSongTitleState extends State<_EditableSongTitle> {
  bool _editing = false;
  late TextEditingController _controller;
  late FocusNode _focusNode;
  late FocusNode _keyListenerFocusNode;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.title);
    _focusNode = FocusNode();
    _keyListenerFocusNode = FocusNode();
  }

  @override
  void didUpdateWidget(covariant _EditableSongTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_editing && oldWidget.title != widget.title) {
      _controller.text = widget.title;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    _keyListenerFocusNode.dispose();
    super.dispose();
  }

  void _startEditing() {
    if (!widget.canEdit) return;
    setState(() {
      _editing = true;
      _controller.text = widget.title;
      _controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _controller.text.length,
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  void _cancelEditing() {
    setState(() {
      _editing = false;
      _controller.text = widget.title;
    });
  }

  Future<void> _submitEditing() async {
    final value = _controller.text.trim();
    setState(() => _editing = false);
    if (value.isNotEmpty && value != widget.title) {
      await widget.onSaveTitle(value);
    }
  }

  Future<void> _showContextMenu(Offset globalPosition) async {
    if (!widget.canEdit) return;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 1, 1),
        Offset.zero & overlay.size,
      ),
      items: const [
        PopupMenuItem<String>(
          value: 'rename',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.drive_file_rename_outline_rounded, size: 20),
            title: Text('编辑歌名'),
          ),
        ),
        PopupMenuItem<String>(
          value: 'edit-info',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.edit_outlined, size: 20),
            title: Text('编辑歌曲资料与封面'),
          ),
        ),
      ],
    );
    if (!mounted || choice == null) return;
    if (choice == 'rename') {
      _startEditing();
    } else if (choice == 'edit-info') {
      widget.onOpenMetadataDialog();
    }
  }

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.headlineSmall?.copyWith(
      fontWeight: FontWeight.w900,
      height: 1.08,
    );
    if (_editing) {
      return KeyboardListener(
        focusNode: _keyListenerFocusNode,
        onKeyEvent: (event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            _cancelEditing();
          }
        },
        child: Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('now-playing:inline-title-field'),
                controller: _controller,
                focusNode: _focusNode,
                style: style,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _submitEditing(),
              ),
            ),
            IconButton(
              key: const ValueKey('now-playing:inline-title-save'),
              tooltip: '保存歌名',
              onPressed: _submitEditing,
              icon: const Icon(Icons.check_rounded),
            ),
            IconButton(
              tooltip: '取消',
              onPressed: _cancelEditing,
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      );
    }

    final text = Text(
      widget.title,
      key: const ValueKey('now-playing:song-title'),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
    if (!widget.canEdit) return text;

    return Tooltip(
      message: '双击或右键编辑歌名',
      waitDuration: const Duration(milliseconds: 600),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTap: _startEditing,
          onSecondaryTapDown: (details) =>
              _showContextMenu(details.globalPosition),
          child: text,
        ),
      ),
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
  final bool canEditMetadata;
  final ValueChanged<Offset> onCoverContextMenu;

  const _PlaybackArtwork({
    required this.item,
    required this.canEditMetadata,
    required this.onCoverContextMenu,
  });

  @override
  Widget build(BuildContext context) {
    final artwork = RepaintBoundary(
      child: PlaybackArtwork(
        key: const ValueKey('now-playing:artwork'),
        item: item,
        borderRadius: AppSpacing.radiusXLarge,
      ),
    );
    if (!canEditMetadata) return artwork;
    return Tooltip(
      message: '右键更换或在线搜索封面',
      waitDuration: const Duration(milliseconds: 600),
      child: GestureDetector(
        onSecondaryTapDown: (details) =>
            onCoverContextMenu(details.globalPosition),
        child: artwork,
      ),
    );
  }
}

/// Compact fixed bottom transport bar shown in mobile lyrics view (where
/// [GlobalPlayerBar] is hidden on [Routes.nowPlaying]).
class _MobileLyricsTransportBar extends StatelessWidget {
  const _MobileLyricsTransportBar({
    required this.playback,
    required this.sessionState,
    required this.session,
    required this.onToggleLyrics,
  });

  final PlaybackState playback;
  final PlaybackSessionState sessionState;
  final PlaybackSessionService session;
  final VoidCallback onToggleLyrics;

  @override
  Widget build(BuildContext context) {
    final isBusy = playback.isLoading || playback.isBuffering;
    return Container(
      key: const ValueKey('now-playing:mobile-lyrics-transport'),
      decoration: BoxDecoration(
        color: AppColors.bgElevated,
        border: Border(top: BorderSide(color: AppColors.borderSubtle)),
      ),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SeekableProgressBar(state: playback, onSeek: session.seek),
          const SizedBox(height: AppSpacing.xs),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              CompactPlaybackModeButton(
                session: session,
                sessionState: sessionState,
                iconSize: 20,
                buttonSize: 40,
              ),
              IconButton(
                tooltip: '上一首',
                onPressed: sessionState.canSkipPrevious
                    ? session.skipPrevious
                    : null,
                icon: const Icon(Icons.skip_previous_rounded, size: 26),
              ),
              SizedBox(
                width: 44,
                height: 44,
                child: IconButton(
                  tooltip: playback.isPlaying ? '暂停' : '播放',
                  onPressed: isBusy ? null : session.togglePlayPause,
                  style: IconButton.styleFrom(
                    backgroundColor: AppColors.textPrimary,
                    foregroundColor: AppColors.bgBase,
                    disabledBackgroundColor: AppColors.bgSurface,
                    disabledForegroundColor: AppColors.textTertiary,
                    padding: EdgeInsets.zero,
                  ),
                  icon: Icon(
                    playback.isPlaying
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: 26,
                  ),
                ),
              ),
              IconButton(
                tooltip: '下一首',
                onPressed: sessionState.canSkipNext ? session.skipNext : null,
                icon: const Icon(Icons.skip_next_rounded, size: 26),
              ),
              IconButton(
                tooltip: '收起歌词',
                onPressed: onToggleLyrics,
                icon: const Icon(Icons.album_outlined, size: 22),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
