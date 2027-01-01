import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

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
import '../widgets/local_collection_actions.dart';
import '../widgets/local_media_metadata_dialog.dart';
import '../widgets/now_playing_details.dart';
import '../widgets/now_playing_lyrics_panel.dart';
import '../widgets/playback_facts.dart';
import '../widgets/playback_queue_panel.dart';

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

  Future<void> _showMoreActionsSheet(
    BuildContext context,
    PlaybackItem item,
  ) async {
    final isLocal = !item.isRemoteStream;
    final canEdit = isLocal && widget.dependencies.metadataRepository != null;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isLocal)
              ListTile(
                leading: const Icon(Icons.playlist_add_rounded),
                title: const Text('添加到歌单'),
                onTap: () => Navigator.pop(sheetContext, 'add-to-playlist'),
              ),
            if (canEdit && widget.dependencies.albumCoverSearchService != null)
              ListTile(
                leading: const Icon(Icons.travel_explore_rounded),
                title: const Text('在线搜索封面'),
                onTap: () => Navigator.pop(sheetContext, 'search-cover'),
              ),
            if (canEdit)
              ListTile(
                leading: const Icon(Icons.image_outlined),
                title: const Text('从本地选择封面'),
                onTap: () => Navigator.pop(sheetContext, 'pick-cover'),
              ),
            if (canEdit)
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('编辑歌曲资料与封面'),
                onTap: () => Navigator.pop(sheetContext, 'edit-info'),
              ),
            ListTile(
              leading: const Icon(Icons.queue_music_rounded),
              title: const Text('播放队列'),
              onTap: () => Navigator.pop(sheetContext, 'queue'),
            ),
            const SizedBox(height: AppSpacing.xs),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'add-to-playlist':
        await showAddToLocalPlaylistDialog(
          this.context,
          repository: widget.dependencies.localCollectionRepository,
          coverStorage: widget.dependencies.playlistCoverStorage,
          sourcePath: item.audioAsset.originalPath,
          title: item.title,
        );
        return;
      case 'search-cover':
        await _searchCoverOnline(item);
        return;
      case 'pick-cover':
        await _pickLocalCover(item);
        return;
      case 'edit-info':
        await _openMetadataDialog(item);
        return;
      case 'queue':
        _showQueue();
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
                        icon: _SleepTimerIcon(
                          size: 20,
                          color: AppColors.accent,
                          active: true,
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
                      icon: const _SleepTimerIcon(size: 22),
                    );
                  },
                ),
              if (item != null && hasDesktopGlobalBar)
                IconButton(
                  key: const ValueKey('now-playing:view-mode-toggle'),
                  onPressed: () => setState(() => _showLyrics = !_showLyrics),
                  tooltip: _showLyrics ? '切换到封面视图' : '切换到歌词视图',
                  icon: Icon(
                    _showLyrics ? Icons.album_outlined : Icons.lyrics_outlined,
                  ),
                ),
              if (item != null && !hasDesktopGlobalBar)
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
                        favoriteAction: item.isRemoteStream
                            ? null
                            : LocalFavoriteButton(
                                repository: widget
                                    .dependencies
                                    .localCollectionRepository,
                                sourcePath: item.audioAsset.originalPath,
                              ),
                        onOpenMoreActions: () =>
                            _showMoreActionsSheet(context, item),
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
  final Widget? favoriteAction;
  final VoidCallback? onOpenMoreActions;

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
    this.favoriteAction,
    this.onOpenMoreActions,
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
          favoriteAction: favoriteAction,
          onOpenMoreActions: onOpenMoreActions,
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
                      child: showLyrics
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

        if (showLyrics) {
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
                MobileLyricsTransportBar(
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
              child: NowPlayingArtwork(
                item: item,
                canEditMetadata: canEditMetadata,
                onCoverContextMenu: onCoverContextMenu,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            NowPlayingEditableTitle(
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
  final Widget? favoriteAction;
  final VoidCallback? onOpenMoreActions;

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
    this.favoriteAction,
    this.onOpenMoreActions,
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
            final details = NowPlayingDetails(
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
              favoriteAction: favoriteAction,
              onOpenMoreActions: onOpenMoreActions,
            );
            final artwork = NowPlayingArtwork(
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

/// Sleep timer icon: crescent moon paired with three staggered "Z" marks
/// so it clearly reads as a sleep timer rather than a dark-mode toggle.
class _SleepTimerIcon extends StatelessWidget {
  const _SleepTimerIcon({
    this.size = 22,
    this.color,
    this.active = false,
  });

  final double size;
  final Color? color;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final effectiveColor =
        color ?? IconTheme.of(context).color ?? AppColors.textPrimary;
    return SizedBox(
      width: size + 4,
      height: size + 2,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            bottom: 0,
            child: Icon(
              active ? Icons.bedtime_rounded : Icons.bedtime_outlined,
              size: size * 0.88,
              color: effectiveColor,
            ),
          ),
          Positioned(
            right: 0,
            top: -1,
            child: Text(
              'Z',
              style: TextStyle(
                fontSize: size * 0.36,
                fontWeight: FontWeight.w800,
                height: 1,
                color: effectiveColor,
              ),
            ),
          ),
          Positioned(
            right: 6,
            top: 4,
            child: Text(
              'z',
              style: TextStyle(
                fontSize: size * 0.28,
                fontWeight: FontWeight.w800,
                height: 1,
                color: effectiveColor,
              ),
            ),
          ),
          Positioned(
            right: 10,
            top: 8,
            child: Text(
              'z',
              style: TextStyle(
                fontSize: size * 0.22,
                fontWeight: FontWeight.w800,
                height: 1,
                color: effectiveColor,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
