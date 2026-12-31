import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/navigation/app_chrome_scope.dart';
import '../../../../core/navigation/routes.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_button_spinner.dart';
import '../../domain/models/playback_state.dart';
import '../../domain/services/audio_player_service.dart';
import '../../domain/services/playback_session_service.dart';
import '../local_library_dependencies.dart';
import '../playback_screen_dependencies.dart';
import '../screens/immersive_ktv_screen.dart';
import 'desktop_lyrics_controller.dart';
import 'global_playback_shortcuts.dart';
import 'local_collection_actions.dart';
import 'local_media_metadata_dialog.dart';
import 'local_song_lyrics_import_action.dart';
import 'playback_action_feedback.dart';
import 'playback_artwork.dart';
import 'playback_mode_controls.dart';
import 'playback_queue_panel.dart';
import 'player_bar_semantics.dart';
import 'seekable_progress_bar.dart';

class GlobalPlayerBar extends StatefulWidget {
  /// Supplied by the app shell (`lib/app/app.dart`).
  final LocalLibraryDependencies dependencies;

  const GlobalPlayerBar({super.key, required this.dependencies});

  @override
  State<GlobalPlayerBar> createState() => _GlobalPlayerBarState();
}

class _GlobalPlayerBarState extends State<GlobalPlayerBar> {
  late final PlaybackSessionService _session;
  late final AudioPlayerService _audio;
  late final DesktopLyricsController _desktopLyrics;
  bool _queueExpanded = false;
  bool _openingKtv = false;
  double _volumeBeforeMute = 1.0;
  OverlayEntry? _queueOverlayEntry;

  @override
  void initState() {
    super.initState();
    _session = widget.dependencies.playbackSession;
    _audio = widget.dependencies.audioPlayer;
    _desktopLyrics = DesktopLyricsController(
      session: _session,
      audio: _audio,
      lyricsResolver: widget.dependencies.lyricsImport.lyricsResolver,
    );
  }

  @override
  void dispose() {
    _removeQueueOverlay();
    _desktopLyrics.dispose();
    super.dispose();
  }

  void _removeQueueOverlay() {
    _queueOverlayEntry?.remove();
    _queueOverlayEntry = null;
  }

  void _closeQueue() {
    _removeQueueOverlay();
    if (mounted && _queueExpanded) {
      setState(() => _queueExpanded = false);
    }
  }

  void _toggleQueueOverlay(BuildContext context) {
    if (_queueExpanded) {
      _closeQueue();
      return;
    }
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) {
      setState(() => _queueExpanded = true);
      return;
    }
    final entry = OverlayEntry(
      builder: (overlayContext) {
        final media = MediaQuery.of(overlayContext);
        final layout = AppResponsive.fromConstraints(
          BoxConstraints.tight(media.size),
        );
        const barHeight = 76.0;
        final availableHeight = (media.size.height - barHeight - 24)
            .clamp(220.0, 560.0)
            .toDouble();
        final narrow = media.size.width < 520;
        final panelWidth = narrow
            ? (media.size.width - layout.pageGutter * 2)
                  .clamp(260.0, 480.0)
                  .toDouble()
            : (media.size.width * 0.48).clamp(340.0, 440.0).toDouble();

        return Positioned(
          left: 0,
          right: 0,
          top: 0,
          bottom: barHeight,
          child: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _closeQueue,
                  child: ColoredBox(color: AppColors.pureBlack.withAlpha(72)),
                ),
              ),
              Positioned(
                right: narrow ? layout.pageGutter : AppSpacing.md,
                left: narrow ? layout.pageGutter : null,
                bottom: AppSpacing.sm,
                child: Material(
                  color: Colors.transparent,
                  elevation: 14,
                  shadowColor: AppColors.pureBlack.withAlpha(90),
                  borderRadius: BorderRadius.circular(AppSpacing.radiusLarge),
                  child: SizedBox(
                    width: panelWidth,
                    child: PlaybackQueuePanel(
                      session: _session,
                      collectionRepository:
                          widget.dependencies.collectionRepository,
                      playlistCoverStorage:
                          widget.dependencies.playlistCoverStorage,
                      height: availableHeight,
                      showBorder: true,
                      onClose: _closeQueue,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
    _queueOverlayEntry = entry;
    overlay.insert(entry);
    setState(() => _queueExpanded = true);
  }

  /// The bar is app chrome, outside the navigator: dialogs opened from it go
  /// through the navigator's context.
  BuildContext _host(BuildContext context) => AppChromeScope.contextOf(context);

  Future<void> _addToPlaylist(BuildContext context, PlaybackItem item) async {
    if (item.isRemoteStream) return;
    final host = _host(context);
    final playlist = await showAddToLocalPlaylistDialog(
      host,
      sourcePath: item.audioAsset.originalPath,
      title: item.title,
      repository: widget.dependencies.collectionRepository,
      coverStorage: widget.dependencies.playlistCoverStorage,
    );
    if (!host.mounted || playlist == null) return;
    ScaffoldMessenger.of(
      host,
    ).showSnackBar(SnackBar(content: Text('已加入“${playlist.name}”')));
  }

  Future<void> _toggleLyricsView(
    BuildContext context,
    PlaybackItem item,
  ) async {
    if (item.isRemoteStream) return;
    final currentRoute = AppChromeScope.routeOf(context)?.value;
    if (currentRoute == Routes.nowPlaying) {
      await AppChromeScope.navigatorOf(context)?.maybePop();
      return;
    }
    AppChromeScope.pushNamed<void>(
      context,
      Routes.nowPlaying,
      arguments: const NowPlayingRouteArgs(showLyrics: true),
    );
  }

  Future<void> _openKtvMode(BuildContext context, PlaybackItem item) async {
    if (item.isRemoteStream || _openingKtv) return;
    final ktvDeps = widget.dependencies.immersiveKtv;
    final navigator = AppChromeScope.navigatorOf(context);
    if (ktvDeps == null || navigator == null) {
      await _toggleLyricsView(context, item);
      return;
    }
    final host = _host(context);
    setState(() => _openingKtv = true);
    try {
      String? projectId = item.projectId;
      if (projectId == null || projectId.isEmpty) {
        final resolved = await widget.dependencies.lyricsImport.lyricsResolver
            .resolveAndSync(item);
        projectId = resolved.projectId;
      }
      if (projectId == null || projectId.isEmpty) {
        final project = await ensureLyricProjectForLocalItem(
          item: item,
          dependencies: widget.dependencies.lyricsImport,
        );
        projectId = project.id;
      }
      if (!mounted) return;
      await navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => ImmersiveKtvScreen(
            initialProjectId: projectId!,
            dependencies: ktvDeps,
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      if (host.mounted) {
        ScaffoldMessenger.of(
          host,
        ).showSnackBar(SnackBar(content: Text('无法进入 KTV 模式：$error')));
      }
    } finally {
      if (mounted) setState(() => _openingKtv = false);
    }
  }

  void _setVolume(double value) {
    final clamped = value.clamp(0.0, 1.0).toDouble();
    if (clamped > 0.01) {
      _volumeBeforeMute = clamped;
    }
    unawaited(_audio.setVolume(clamped));
  }

  void _toggleMute(double currentVolume) {
    if (currentVolume > 0.01) {
      _volumeBeforeMute = currentVolume;
      unawaited(_audio.setVolume(0.0));
    } else {
      final restored = _volumeBeforeMute > 0.05 ? _volumeBeforeMute : 0.8;
      unawaited(_audio.setVolume(restored));
    }
  }

  Future<void> _replaceOrImportLyrics(
    BuildContext context,
    PlaybackItem item,
  ) async {
    if (item.isRemoteStream) return;
    final host = _host(context);
    if (!host.mounted) return;
    await importLyricsForLocalPlaybackItem(
      host,
      item,
      widget.dependencies.lyricsImport,
      navigateAfterSave: false,
    );
  }

  Future<void> _editMetadata(BuildContext context, PlaybackItem item) {
    return showLocalMediaMetadataDialog(
      _host(context),
      item,
      repository: widget.dependencies.metadataRepository,
      session: widget.dependencies.playbackSession,
      projectRepository:
          widget.dependencies.lyricsImport.lyricsResolver.projectRepository,
      albumCoverSearchService: widget.dependencies.albumCoverSearchService,
    );
  }

  Future<void> _handleSongAction(
    BuildContext context,
    PlaybackItem item,
    String value,
  ) async {
    switch (value) {
      case 'add_to_playlist':
        if (!item.isRemoteStream) await _addToPlaylist(context, item);
        return;
      case 'ktv':
        if (!item.isRemoteStream) await _openKtvMode(context, item);
        return;
      case 'desktop_lyrics':
        await _desktopLyrics.toggle(_host(context));
        return;
      case 'replace_lyrics':
        if (!item.isRemoteStream) await _replaceOrImportLyrics(context, item);
        return;
      case 'edit':
        if (!item.isRemoteStream) await _editMetadata(context, item);
        return;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!AppResponsive.isDesktopTarget()) return const SizedBox.shrink();

    return StreamBuilder<PlaybackSessionState>(
      stream: _session.stateStream,
      initialData: _session.currentState,
      builder: (context, sessionSnapshot) {
        final session = sessionSnapshot.data ?? const PlaybackSessionState();
        final item = session.currentItem;
        if (item == null) {
          if (_queueExpanded || _queueOverlayEntry != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              _closeQueue();
            });
          }
          return const SizedBox.shrink();
        }

        final localSong = !item.isRemoteStream;
        final subtitle = PlayerBarSemantics.subtitleFor(
          item,
          projectLabel: '歌词工程',
          remoteLabel: '远程音乐',
          localLabel: '本地音乐',
        );
        void openNowPlaying({bool showLyrics = true}) {
          final currentRoute = AppChromeScope.routeOf(context)?.value;
          if (currentRoute == Routes.nowPlaying) {
            unawaited(AppChromeScope.navigatorOf(context)?.maybePop());
            return;
          }
          AppChromeScope.pushNamed<void>(
            context,
            Routes.nowPlaying,
            arguments: NowPlayingRouteArgs(showLyrics: showLyrics),
          );
        }

        return StreamBuilder<PlaybackState>(
          stream: _audio.stateStream,
          initialData: _audio.currentState,
          builder: (context, playbackSnapshot) {
            final playback =
                playbackSnapshot.data ?? const PlaybackState.idle();

            return LayoutBuilder(
              builder: (context, constraints) {
                final layout = AppResponsive.fromConstraints(constraints);
                final maxWidth = constraints.maxWidth;
                final minimal = layout.isCompact;
                final wideBar = maxWidth >= 1040;
                final compactQueue = maxWidth < 1120;
                // Parent chrome bar sits closer to window edges than the child
                // content gutter (docs/DESIGN.md §1.1).
                final double barGutter = minimal ? 12.0 : AppSpacing.md;
                final double rightGap = wideBar
                    ? 10
                    : maxWidth >= 740
                    ? 8
                    : maxWidth >= 680
                    ? 4
                    : 2;
                final double barIconBox = maxWidth >= 740
                    ? 36
                    : maxWidth >= 680
                    ? 34
                    : 32;
                final ButtonStyle barIconStyle = IconButton.styleFrom(
                  minimumSize: Size.square(barIconBox),
                  fixedSize: Size.square(barIconBox),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                );

                final leftZone = Row(
                  children: [
                    // Same destination as the title block, which
                    // carries the label for both.
                    ExcludeSemantics(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(
                          AppSpacing.radiusSmall,
                        ),
                        onTap: openNowPlaying,
                        child: PlaybackArtwork(
                          item: item,
                          size: minimal ? 40 : 48,
                        ),
                      ),
                    ),
                    SizedBox(width: minimal ? AppSpacing.sm : AppSpacing.md),
                    Expanded(
                      child: PlayerBarNowPlayingTarget(
                        title: item.title,
                        subtitle: subtitle,
                        onOpen: openNowPlaying,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(
                            AppSpacing.radiusSmall,
                          ),
                          onTap: openNowPlaying,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  item.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.titleSmall
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(color: AppColors.textTertiary),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );

                final centerZone = Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CompactPlaybackModeButton(
                      session: _session,
                      sessionState: session,
                      iconSize: 18,
                      buttonSize: barIconBox,
                    ),
                    if (!minimal) ...[
                      const SizedBox(width: AppSpacing.xs),
                      IconButton(
                        tooltip: GlobalPlaybackShortcuts.withHint(
                          '上一首 / 重新开始',
                          GlobalPlaybackCommand.previous,
                        ),
                        style: barIconStyle,
                        onPressed: session.canSkipPrevious
                            ? () => runPlaybackActionWithFeedback(
                                context,
                                _session.skipPrevious,
                              )
                            : null,
                        icon: const Icon(Icons.skip_previous_rounded, size: 22),
                      ),
                    ],
                    const SizedBox(width: AppSpacing.xs),
                    SizedBox(
                      width: minimal ? 38 : 40,
                      height: minimal ? 38 : 40,
                      child: IconButton(
                        tooltip: GlobalPlaybackShortcuts.withHint(
                          PlayerBarSemantics.playPause(playback),
                          GlobalPlaybackCommand.togglePlayPause,
                        ),
                        onPressed: PlayerBarSemantics.isBusy(playback)
                            ? null
                            : () => runPlaybackActionWithFeedback(
                                context,
                                _session.togglePlayPause,
                              ),
                        style: AppTheme.playDisc,
                        icon: PlayerBarSemantics.isBusy(playback)
                            ? const AppButtonSpinner()
                            : Icon(
                                playback.isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                              ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    if (!minimal) ...[
                      IconButton(
                        tooltip: GlobalPlaybackShortcuts.withHint(
                          '下一首',
                          GlobalPlaybackCommand.next,
                        ),
                        style: barIconStyle,
                        onPressed: session.canSkipNext
                            ? () => runPlaybackActionWithFeedback(
                                context,
                                _session.skipNext,
                              )
                            : null,
                        icon: const Icon(Icons.skip_next_rounded, size: 22),
                      ),
                      if (localSong) ...[
                        const SizedBox(width: AppSpacing.xs),
                        IconButton(
                          key: const ValueKey('player-bar:ktv-button'),
                          style: barIconStyle,
                          tooltip: '进入 KTV 模式',
                          onPressed: _openingKtv
                              ? null
                              : () => _openKtvMode(context, item),
                          icon: const Icon(Icons.mic_none_rounded, size: 18),
                        ),
                      ],
                    ],
                  ],
                );

                final rightZone = Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (localSong) ...[
                      _LyricsBarButton(
                        hasLyrics: item.hasLyrics,
                        buttonSize: barIconBox,
                        onPressed: () => _toggleLyricsView(context, item),
                      ),
                      SizedBox(width: rightGap),
                      LocalFavoriteButton(
                        key: ValueKey(
                          'favorite:${item.audioAsset.originalPath}',
                        ),
                        sourcePath: item.audioAsset.originalPath,
                        iconSize: 20,
                        buttonSize: barIconBox,
                        repository: widget.dependencies.collectionRepository,
                      ),
                      if (wideBar) ...[
                        SizedBox(width: rightGap),
                        IconButton(
                          key: const ValueKey(
                            'player-bar:add-to-playlist-button',
                          ),
                          style: barIconStyle,
                          tooltip: '添加到歌单',
                          onPressed: () => _addToPlaylist(context, item),
                          icon: const Icon(
                            Icons.playlist_add_rounded,
                            size: 20,
                          ),
                        ),
                      ],
                      SizedBox(width: rightGap),
                    ],
                    _VolumeBarControl(
                      volume: playback.volume,
                      buttonSize: barIconBox,
                      onChanged: _setVolume,
                      onToggleMute: () => _toggleMute(playback.volume),
                    ),
                    if (localSong) ...[
                      SizedBox(width: rightGap),
                      ValueListenableBuilder<bool>(
                        valueListenable: _desktopLyrics.enabled,
                        builder: (context, desktopLyricsOn, _) =>
                            _SongActionsMenu(
                              desktopLyricsEnabled: desktopLyricsOn,
                              hasLyrics: item.hasLyrics,
                              buttonSize: barIconBox,
                              includeAddToPlaylist: !wideBar,
                              includeKtv: minimal,
                              includeDesktopLyrics:
                                  AppResponsive.isDesktopTarget(),
                              onSelected: (value) =>
                                  _handleSongAction(context, item, value),
                            ),
                      ),
                    ],
                    SizedBox(width: rightGap),
                    PlayerBarQueueToggle(
                      count: session.queue.length,
                      expanded: _queueExpanded,
                      compact: compactQueue,
                      onToggle: () => _toggleQueueOverlay(context),
                    ),
                  ],
                );

                final mobileTrailing = Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (localSong) ...[
                      _LyricsBarButton(
                        hasLyrics: item.hasLyrics,
                        buttonSize: 36,
                        onPressed: () => _toggleLyricsView(context, item),
                      ),
                      const SizedBox(width: 2),
                      LocalFavoriteButton(
                        key: ValueKey(
                          'favorite:${item.audioAsset.originalPath}',
                        ),
                        sourcePath: item.audioAsset.originalPath,
                        iconSize: 20,
                        buttonSize: 36,
                        repository: widget.dependencies.collectionRepository,
                      ),
                      const SizedBox(width: 4),
                    ],
                    SizedBox(
                      width: 38,
                      height: 38,
                      child: IconButton(
                        tooltip: GlobalPlaybackShortcuts.withHint(
                          PlayerBarSemantics.playPause(playback),
                          GlobalPlaybackCommand.togglePlayPause,
                        ),
                        onPressed: PlayerBarSemantics.isBusy(playback)
                            ? null
                            : () => runPlaybackActionWithFeedback(
                                context,
                                _session.togglePlayPause,
                              ),
                        style: AppTheme.playDisc,
                        icon: PlayerBarSemantics.isBusy(playback)
                            ? const AppButtonSpinner()
                            : Icon(
                                playback.isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                              ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    if (localSong) ...[
                      ValueListenableBuilder<bool>(
                        valueListenable: _desktopLyrics.enabled,
                        builder: (context, desktopLyricsOn, _) =>
                            _SongActionsMenu(
                              desktopLyricsEnabled: desktopLyricsOn,
                              hasLyrics: item.hasLyrics,
                              buttonSize: 36,
                              includeAddToPlaylist: true,
                              includeKtv: true,
                              includeDesktopLyrics:
                                  AppResponsive.isDesktopTarget(),
                              onSelected: (value) =>
                                  _handleSongAction(context, item, value),
                            ),
                      ),
                      if (AppResponsive.isDesktopTarget() || maxWidth >= 460)
                        PlayerBarQueueToggle(
                          count: session.queue.length,
                          expanded: _queueExpanded,
                          compact: true,
                          onToggle: () => _toggleQueueOverlay(context),
                        ),
                    ] else
                      PlayerBarQueueToggle(
                        count: session.queue.length,
                        expanded: _queueExpanded,
                        compact: true,
                        onToggle: () => _toggleQueueOverlay(context),
                      ),
                  ],
                );

                return Material(
                  color: AppColors.bgElevated,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SeekableProgressBar.mini(
                        state: playback,
                        onSeek: _session.seek,
                        hitHeight: 14,
                      ),
                      Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: barGutter,
                          vertical: AppSpacing.sm,
                        ),
                        child: minimal
                            ? Row(
                                children: [
                                  Expanded(child: leftZone),
                                  const SizedBox(width: AppSpacing.sm),
                                  mobileTrailing,
                                ],
                              )
                            : Row(
                                children: [
                                  Expanded(child: leftZone),
                                  SizedBox(
                                    width: wideBar
                                        ? AppSpacing.md
                                        : AppSpacing.sm,
                                  ),
                                  centerZone,
                                  SizedBox(
                                    width: wideBar
                                        ? AppSpacing.md
                                        : AppSpacing.sm,
                                  ),
                                  Expanded(
                                    child: Align(
                                      alignment: AlignmentDirectional.centerEnd,
                                      child: rightZone,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }
}

class _LyricsBarButton extends StatelessWidget {
  const _LyricsBarButton({
    required this.hasLyrics,
    required this.buttonSize,
    required this.onPressed,
  });

  final bool hasLyrics;
  final double buttonSize;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final routeListenable = AppChromeScope.routeOf(context);
    Widget buildButton(String? currentRoute) {
      final isOpen = currentRoute == Routes.nowPlaying;
      return IconButton(
        key: const ValueKey('player-bar:lyrics-button'),
        style: IconButton.styleFrom(
          minimumSize: Size.square(buttonSize),
          fixedSize: Size.square(buttonSize),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        isSelected: isOpen,
        tooltip: isOpen
            ? '收起歌词'
            : hasLyrics
            ? '打开歌词'
            : '搜索或添加歌词',
        onPressed: onPressed,
        icon: Icon(
          isOpen || hasLyrics ? Icons.lyrics_rounded : Icons.lyrics_outlined,
          size: 20,
          color: isOpen ? AppColors.accent : null,
        ),
      );
    }

    if (routeListenable == null) {
      return buildButton(null);
    }
    return ValueListenableBuilder<String?>(
      valueListenable: routeListenable,
      builder: (context, routeName, _) => buildButton(routeName),
    );
  }
}

/// Overflow menu of the desktop player bar.
///
/// Only exposes actions that are NOT already direct buttons on the bar:
/// desktop floating lyrics toggle, replace/import lyrics, and edit metadata.
class _SongActionsMenu extends StatelessWidget {
  const _SongActionsMenu({
    required this.desktopLyricsEnabled,
    required this.hasLyrics,
    required this.buttonSize,
    required this.includeAddToPlaylist,
    required this.includeKtv,
    required this.includeDesktopLyrics,
    required this.onSelected,
  });

  final bool desktopLyricsEnabled;
  final bool hasLyrics;
  final double buttonSize;
  final bool includeAddToPlaylist;
  final bool includeKtv;
  final bool includeDesktopLyrics;
  final ValueChanged<String> onSelected;

  static const Key buttonKey = ValueKey('player-bar:song-actions');

  @override
  Widget build(BuildContext context) {
    MenuItemButton item(
      String value,
      IconData icon,
      String label, {
      bool active = false,
    }) {
      return MenuItemButton(
        leadingIcon: Icon(
          icon,
          size: 20,
          color: active ? AppColors.accent : null,
        ),
        onPressed: () => onSelected(value),
        child: Text(
          label,
          style: active
              ? TextStyle(color: AppColors.accent, fontWeight: FontWeight.w700)
              : null,
        ),
      );
    }

    return MenuAnchor(
      menuChildren: [
        if (includeAddToPlaylist)
          item('add_to_playlist', Icons.playlist_add_rounded, '添加到歌单'),
        if (includeKtv) item('ktv', Icons.mic_none_rounded, '进入 KTV 模式'),
        if (includeDesktopLyrics)
          item(
            'desktop_lyrics',
            desktopLyricsEnabled
                ? Icons.subtitles_rounded
                : Icons.subtitles_outlined,
            desktopLyricsEnabled ? '关闭桌面歌词' : '桌面歌词',
            active: desktopLyricsEnabled,
          ),
        item(
          'replace_lyrics',
          Icons.find_replace_rounded,
          hasLyrics ? '更换歌词' : '搜索或导入歌词',
        ),
        item('edit', Icons.edit_outlined, '编辑歌曲资料与封面'),
      ],
      builder: (context, controller, _) => IconButton(
        key: buttonKey,
        style: IconButton.styleFrom(
          minimumSize: Size.square(buttonSize),
          fixedSize: Size.square(buttonSize),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        tooltip: '更多歌曲操作',
        isSelected: controller.isOpen || desktopLyricsEnabled,
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
        icon: Icon(
          Icons.more_horiz_rounded,
          size: 20,
          color: desktopLyricsEnabled ? AppColors.accent : null,
        ),
      ),
    );
  }
}

class _VolumeBarControl extends StatefulWidget {
  const _VolumeBarControl({
    required this.volume,
    required this.buttonSize,
    required this.onChanged,
    required this.onToggleMute,
  });

  final double volume;
  final double buttonSize;
  final ValueChanged<double> onChanged;
  final VoidCallback onToggleMute;

  @override
  State<_VolumeBarControl> createState() => _VolumeBarControlState();
}

class _VolumeBarControlState extends State<_VolumeBarControl> {
  final ValueNotifier<double> _volumeNotifier = ValueNotifier<double>(1.0);
  OverlayEntry? _popupEntry;

  @override
  void initState() {
    super.initState();
    _volumeNotifier.value = widget.volume.clamp(0.0, 1.0).toDouble();
  }

  @override
  void didUpdateWidget(covariant _VolumeBarControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.volume.clamp(0.0, 1.0).toDouble();
    if (_volumeNotifier.value != next) {
      _volumeNotifier.value = next;
    }
  }

  @override
  void dispose() {
    _closePopup();
    _volumeNotifier.dispose();
    super.dispose();
  }

  IconData _iconFor(double v) {
    if (v <= 0.01) return Icons.volume_off_rounded;
    if (v < 0.5) return Icons.volume_down_rounded;
    return Icons.volume_up_rounded;
  }

  void _closePopup() {
    _popupEntry?.remove();
    _popupEntry = null;
  }

  void _handleVolumeChange(double next) {
    final clamped = next.clamp(0.0, 1.0).toDouble();
    _volumeNotifier.value = clamped;
    widget.onChanged(clamped);
  }

  void _togglePopup() {
    if (_popupEntry != null) {
      _closePopup();
      if (mounted) setState(() {});
      return;
    }
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final buttonBox = context.findRenderObject() as RenderBox?;
    if (overlay == null || buttonBox == null || !buttonBox.hasSize) return;

    final mediaSize = MediaQuery.sizeOf(context);
    final buttonOrigin = buttonBox.localToGlobal(Offset.zero);
    final buttonCenterX = buttonOrigin.dx + buttonBox.size.width / 2;
    const double popupWidth = 48;
    final double popupLeft = (buttonCenterX - popupWidth / 2)
        .clamp(AppSpacing.sm, mediaSize.width - popupWidth - AppSpacing.sm)
        .toDouble();
    final double popupBottom = (mediaSize.height - buttonOrigin.dy + 10)
        .clamp(AppSpacing.sm, mediaSize.height - 180)
        .toDouble();

    _popupEntry = OverlayEntry(
      builder: (overlayContext) {
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () {
                  _closePopup();
                  if (mounted) setState(() {});
                },
              ),
            ),
            Positioned(
              left: popupLeft,
              bottom: popupBottom,
              width: popupWidth,
              child: ValueListenableBuilder<double>(
                valueListenable: _volumeNotifier,
                builder: (context, clamped, _) {
                  final percent = (clamped * 100).round();
                  return Material(
                    color: AppColors.bgElevated,
                    elevation: 8,
                    shadowColor: AppColors.shadowNear,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppSpacing.radiusMedium,
                      ),
                      side: BorderSide(color: AppColors.borderSubtle),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xs,
                        vertical: AppSpacing.sm,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '$percent%',
                            maxLines: 1,
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(color: AppColors.textSecondary),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                          _VerticalVolumeSlider(
                            key: const ValueKey('player-bar:volume-slider'),
                            value: clamped,
                            onChanged: _handleVolumeChange,
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          IconButton(
                            key: const ValueKey('player-bar:volume-mute'),
                            style: IconButton.styleFrom(
                              minimumSize: const Size.square(30),
                              fixedSize: const Size.square(30),
                              padding: EdgeInsets.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            tooltip: clamped <= 0.01 ? '取消静音' : '静音',
                            onPressed: widget.onToggleMute,
                            icon: Icon(_iconFor(clamped), size: 18),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
    overlay.insert(_popupEntry!);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final clamped = widget.volume.clamp(0.0, 1.0).toDouble();
    final percent = (clamped * 100).round();
    final isOpen = _popupEntry != null;

    return IconButton(
      key: const ValueKey('player-bar:volume-button'),
      style: IconButton.styleFrom(
        minimumSize: Size.square(widget.buttonSize),
        fixedSize: Size.square(widget.buttonSize),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      isSelected: isOpen,
      tooltip: '音量 $percent%',
      onPressed: _togglePopup,
      icon: Icon(
        _iconFor(clamped),
        size: 20,
        color: isOpen ? AppColors.accent : null,
      ),
    );
  }
}

/// Self-contained vertical volume slider that avoids RotatedBox + Material
/// Slider overlay/hit-test assertions inside root overlays.
class _VerticalVolumeSlider extends StatelessWidget {
  const _VerticalVolumeSlider({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final double value;
  final ValueChanged<double> onChanged;

  static const double _trackHeight = 112;
  static const double _thumbRadius = 6;

  void _updateFromLocalY(double localY) {
    final usable = _trackHeight - _thumbRadius * 2;
    final fraction = 1.0 - ((localY - _thumbRadius) / usable).clamp(0.0, 1.0);
    onChanged(fraction);
  }

  @override
  Widget build(BuildContext context) {
    final clamped = value.clamp(0.0, 1.0).toDouble();
    final usable = _trackHeight - _thumbRadius * 2;
    final thumbTop = (1.0 - clamped) * usable;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (details) => _updateFromLocalY(details.localPosition.dy),
        onVerticalDragStart: (details) =>
            _updateFromLocalY(details.localPosition.dy),
        onVerticalDragUpdate: (details) =>
            _updateFromLocalY(details.localPosition.dy),
        child: SizedBox(
          width: 32,
          height: _trackHeight,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned(
                top: _thumbRadius,
                bottom: _thumbRadius,
                child: Container(
                  width: 4,
                  decoration: BoxDecoration(
                    color: AppColors.borderSubtle,
                    borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
                  ),
                ),
              ),
              Positioned(
                top: thumbTop + _thumbRadius,
                bottom: _thumbRadius,
                child: Container(
                  width: 4,
                  decoration: BoxDecoration(
                    color: AppColors.accent,
                    borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
                  ),
                ),
              ),
              Positioned(
                top: thumbTop,
                child: Container(
                  width: _thumbRadius * 2,
                  height: _thumbRadius * 2,
                  decoration: BoxDecoration(
                    color: AppColors.textPrimary,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.shadowNear,
                        blurRadius: 4,
                        offset: const Offset(0, 1),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
