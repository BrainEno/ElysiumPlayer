import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../domain/models/playback_state.dart';
import '../../domain/services/ab_loop_service.dart';
import '../../domain/services/audio_player_service.dart';
import '../../domain/services/playback_lyrics_availability.dart';
import '../../domain/services/playback_session_service.dart';
import '../playback_screen_dependencies.dart';
import 'now_playing_lyrics_project_action.dart';
import 'playback_artwork.dart';
import 'playback_facts.dart';
import 'playback_mode_controls.dart';
import 'seekable_progress_bar.dart';
import 'session_transport_bar.dart';

/// Metadata, seek bar, volume, speed, and lyric actions for [NowPlayingScreen].
class NowPlayingDetails extends StatelessWidget {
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
  final Widget? favoriteAction;
  final VoidCallback? onOpenMoreActions;

  const NowPlayingDetails({
    super.key,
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
    this.favoriteAction,
    this.onOpenMoreActions,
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
                  IconButton(
                    key: const ValueKey('now-playing:lyrics-cta'),
                    onPressed: onToggleLyrics,
                    tooltip: showLyrics
                        ? '收起歌词'
                        : item.hasLyrics
                        ? '查看歌词'
                        : '搜索歌词',
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(40),
                      fixedSize: const Size.square(40),
                      padding: EdgeInsets.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: Icon(
                      showLyrics || item.hasLyrics
                          ? Icons.lyrics_rounded
                          : Icons.lyrics_outlined,
                      size: 20,
                      color: showLyrics || item.hasLyrics
                          ? AppColors.accent
                          : AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 2),
                  favoriteAction ??
                      IconButton(
                        tooltip: '收藏',
                        onPressed: null,
                        style: IconButton.styleFrom(
                          minimumSize: const Size.square(40),
                          fixedSize: const Size.square(40),
                          padding: EdgeInsets.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: const Icon(
                          Icons.favorite_border_rounded,
                          size: 20,
                        ),
                      ),
                  const SizedBox(width: 2),
                  IconButton(
                    key: const ValueKey('now-playing:more-actions'),
                    tooltip: '更多选项',
                    onPressed: onOpenMoreActions,
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(40),
                      fixedSize: const Size.square(40),
                      padding: EdgeInsets.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: Icon(
                      Icons.more_horiz_rounded,
                      size: 22,
                      color: onOpenMoreActions != null
                          ? AppColors.textSecondary
                          : AppColors.textTertiary,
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

class NowPlayingEditableTitle extends StatefulWidget {
  final String title;
  final bool canEdit;
  final Future<void> Function(String nextTitle) onSaveTitle;
  final VoidCallback onOpenMetadataDialog;

  const NowPlayingEditableTitle({
    super.key,
    required this.title,
    required this.canEdit,
    required this.onSaveTitle,
    required this.onOpenMetadataDialog,
  });

  @override
  State<NowPlayingEditableTitle> createState() =>
      _NowPlayingEditableTitleState();
}

class _NowPlayingEditableTitleState extends State<NowPlayingEditableTitle> {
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
  void didUpdateWidget(covariant NowPlayingEditableTitle oldWidget) {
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

class NowPlayingArtwork extends StatelessWidget {
  final PlaybackItem item;
  final bool canEditMetadata;
  final ValueChanged<Offset> onCoverContextMenu;

  const NowPlayingArtwork({
    super.key,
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
class MobileLyricsTransportBar extends StatelessWidget {
  const MobileLyricsTransportBar({
    super.key,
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
