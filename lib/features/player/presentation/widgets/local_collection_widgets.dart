import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_artwork.dart';
import '../../../../core/widgets/app_catalog_card.dart';
import '../../../../core/widgets/app_empty_state.dart';
import '../../domain/models/local_playlist.dart';
import 'local_library_semantics.dart';
import 'playlist_cover_artwork.dart';

class FavoriteCollectionSongActions extends StatelessWidget {
  final bool compact;
  final bool canPlay;
  final VoidCallback? onPlayNext;
  final VoidCallback onEnqueue;
  final VoidCallback onRemoveFavorite;
  final VoidCallback onAddToPlaylist;

  const FavoriteCollectionSongActions({
    super.key,
    required this.compact,
    required this.canPlay,
    this.onPlayNext,
    required this.onEnqueue,
    required this.onRemoveFavorite,
    required this.onAddToPlaylist,
  });

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return PopupMenuButton<String>(
        tooltip: '歌曲操作',
        position: PopupMenuPosition.under,
        offset: const Offset(0, 6),
        onSelected: (value) {
          if (value == 'play_next' && canPlay) onPlayNext?.call();
          if (value == 'queue' && canPlay) onEnqueue();
          if (value == 'unfavorite') onRemoveFavorite();
          if (value == 'playlist') onAddToPlaylist();
        },
        itemBuilder: (_) => [
          if (onPlayNext != null)
            PopupMenuItem(
              value: 'play_next',
              enabled: canPlay,
              child: const Text('下一首播放'),
            ),
          PopupMenuItem(
            value: 'queue',
            enabled: canPlay,
            child: const Text('加入播放队列'),
          ),
          const PopupMenuItem(value: 'playlist', child: Text('添加到歌单')),
          const PopupMenuDivider(),
          const PopupMenuItem(value: 'unfavorite', child: Text('取消收藏')),
        ],
      );
    }

    return Wrap(
      spacing: AppSpacing.xs,
      children: [
        if (onPlayNext != null)
          IconButton(
            tooltip: '下一首播放',
            onPressed: canPlay ? onPlayNext : null,
            icon: const Icon(Icons.playlist_play_rounded),
          ),
        IconButton(
          tooltip: '加入播放队列',
          onPressed: canPlay ? onEnqueue : null,
          icon: const Icon(Icons.queue_music_rounded),
        ),
        IconButton(
          tooltip: '取消收藏',
          onPressed: onRemoveFavorite,
          icon: const Icon(Icons.favorite_rounded),
        ),
        IconButton(
          tooltip: '添加到歌单',
          onPressed: onAddToPlaylist,
          icon: const Icon(Icons.playlist_add_rounded),
        ),
      ],
    );
  }
}

class PlaylistCollectionSongActions extends StatelessWidget {
  final int index;
  final bool compact;
  final bool canPlay;
  final VoidCallback? onPlayNext;
  final VoidCallback onEnqueue;
  final VoidCallback onRemove;

  const PlaylistCollectionSongActions({
    super.key,
    required this.index,
    required this.compact,
    required this.canPlay,
    this.onPlayNext,
    required this.onEnqueue,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final dragHandle = Tooltip(
      message: '拖动排序',
      child: ReorderableDragStartListener(
        index: index,
        child: const SizedBox(
          width: 48,
          height: 48,
          child: Icon(Icons.drag_handle_rounded),
        ),
      ),
    );

    if (compact) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          PopupMenuButton<String>(
            tooltip: '歌曲操作',
            position: PopupMenuPosition.under,
            offset: const Offset(0, 6),
            onSelected: (value) {
              if (value == 'play_next' && canPlay) onPlayNext?.call();
              if (value == 'queue' && canPlay) onEnqueue();
              if (value == 'remove') onRemove();
            },
            itemBuilder: (_) => [
              if (onPlayNext != null)
                PopupMenuItem(
                  value: 'play_next',
                  enabled: canPlay,
                  child: const Text('下一首播放'),
                ),
              PopupMenuItem(
                value: 'queue',
                enabled: canPlay,
                child: const Text('加入播放队列'),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(value: 'remove', child: Text('从歌单移除')),
            ],
          ),
          dragHandle,
        ],
      );
    }

    return Wrap(
      spacing: AppSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (onPlayNext != null)
          IconButton(
            tooltip: '下一首播放',
            onPressed: canPlay ? onPlayNext : null,
            icon: const Icon(Icons.playlist_play_rounded),
          ),
        IconButton(
          tooltip: '加入播放队列',
          onPressed: canPlay ? onEnqueue : null,
          icon: const Icon(Icons.queue_music_rounded),
        ),
        IconButton(
          tooltip: '从歌单移除',
          onPressed: onRemove,
          icon: const Icon(Icons.remove_circle_outline_rounded),
        ),
        dragHandle,
      ],
    );
  }
}

class CollectionHero extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final String primaryLabel;
  final VoidCallback? onPrimary;

  const CollectionHero({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.primaryLabel,
    required this.onPrimary,
  });

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final compact = spec.isCompactOrMedium || spec.isShort;
    final extent = spec.isCompact ? 56.0 : 72.0;
    final button = FilledButton.icon(
      onPressed: onPrimary,
      icon: const Icon(Icons.play_arrow_rounded),
      label: Text(primaryLabel),
      style: FilledButton.styleFrom(
        minimumSize: Size(0, spec.minimumInteractiveExtent),
      ),
    );

    return Padding(
      padding: EdgeInsets.all(spec.pageGutter),
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.all(spec.isCompact ? AppSpacing.md : AppSpacing.lg),
        decoration: BoxDecoration(
          color: AppColors.bgElevated,
          borderRadius: BorderRadius.circular(AppSpacing.radiusLarge),
          border: Border.all(color: AppColors.borderMuted),
        ),
        child: compact
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _HeroIcon(icon: icon, extent: extent),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: _HeroText(
                          title: title,
                          subtitle: subtitle,
                          compact: true,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  SizedBox(width: double.infinity, child: button),
                ],
              )
            : Row(
                children: [
                  _HeroIcon(icon: icon, extent: extent),
                  const SizedBox(width: AppSpacing.lg),
                  Expanded(
                    child: _HeroText(title: title, subtitle: subtitle),
                  ),
                  const SizedBox(width: AppSpacing.lg),
                  button,
                ],
              ),
      ),
    );
  }
}

class _HeroIcon extends StatelessWidget {
  final IconData icon;
  final double extent;

  const _HeroIcon({required this.icon, required this.extent});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: extent,
      height: extent,
      decoration: BoxDecoration(
        color: AppColors.bgHighlight,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLarge),
      ),
      child: Icon(icon, size: extent * 0.52),
    );
  }
}

class _HeroText extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool compact;

  const _HeroText({
    required this.title,
    required this.subtitle,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style:
              (compact
                      ? Theme.of(context).textTheme.titleLarge
                      : Theme.of(context).textTheme.headlineSmall)
                  ?.copyWith(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: AppColors.textSecondary),
        ),
      ],
    );
  }
}

class PlaylistDetailHeader extends StatelessWidget {
  final LocalPlaylist? playlist;
  final String? firstTrackArtworkPath;
  final String? description;
  final bool hasCustomCover;
  final String name;
  final String subtitle;
  final bool canPlay;
  final bool canAddCurrent;
  final VoidCallback onBack;
  final VoidCallback onPlay;
  final VoidCallback? onShuffle;
  final VoidCallback? onAddSongs;
  final VoidCallback onAddCurrent;
  final VoidCallback? onEdit;
  final VoidCallback? onClearCover;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  const PlaylistDetailHeader({
    super.key,
    this.playlist,
    this.firstTrackArtworkPath,
    this.description,
    this.hasCustomCover = false,
    required this.name,
    required this.subtitle,
    required this.canPlay,
    required this.canAddCurrent,
    required this.onBack,
    required this.onPlay,
    this.onShuffle,
    this.onAddSongs,
    required this.onAddCurrent,
    this.onEdit,
    this.onClearCover,
    required this.onRename,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final compact = spec.isCompactOrMedium || spec.isShort;
    final coverSize = compact ? 64.0 : 88.0;

    final menu = PopupMenuButton<String>(
      tooltip: '歌单操作',
      position: PopupMenuPosition.under,
      offset: const Offset(0, 6),
      onSelected: (value) {
        if (value == 'edit') onEdit?.call();
        if (value == 'clear_cover') onClearCover?.call();
        if (value == 'rename') onRename();
        if (value == 'add_current' && canAddCurrent) onAddCurrent();
        if (value == 'delete') onDelete();
      },
      itemBuilder: (_) => [
        if (onEdit != null)
          const PopupMenuItem(value: 'edit', child: Text('编辑歌单与封面')),
        if (hasCustomCover && onClearCover != null)
          const PopupMenuItem(value: 'clear_cover', child: Text('恢复默认封面')),
        const PopupMenuItem(value: 'rename', child: Text('重命名')),
        if (compact && onAddSongs != null)
          PopupMenuItem(
            value: 'add_current',
            enabled: canAddCurrent,
            child: const Text('加入当前歌曲'),
          ),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'delete', child: Text('删除歌单')),
      ],
    );

    final cover = Tooltip(
      message: onEdit != null ? '点击编辑歌单或更换封面' : name,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppSpacing.radiusLarge),
        onTap: onEdit,
        child: PlaylistCoverArtwork(
          playlist: playlist,
          firstTrackArtworkPath: firstTrackArtworkPath,
          title: name,
          seed: playlist?.id ?? name,
          size: coverSize,
          borderRadius: AppSpacing.radiusLarge,
        ),
      ),
    );

    final double buttonHeight = compact ? 36.0 : 40.0;
    const buttonPadding = EdgeInsets.symmetric(
      horizontal: AppSpacing.md,
      vertical: 0,
    );
    final playButton = FilledButton.icon(
      onPressed: canPlay ? onPlay : null,
      icon: const Icon(Icons.play_arrow_rounded, size: 18),
      label: const Text('播放全部'),
      style: FilledButton.styleFrom(
        minimumSize: Size(0, buttonHeight),
        padding: buttonPadding,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: Theme.of(
          context,
        ).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
      ),
    );
    final shuffleButton = onShuffle == null
        ? null
        : OutlinedButton.icon(
            onPressed: canPlay ? onShuffle : null,
            icon: const Icon(Icons.shuffle_rounded, size: 16),
            label: const Text('随机播放'),
            style: OutlinedButton.styleFrom(
              minimumSize: Size(0, buttonHeight),
              padding: buttonPadding,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              textStyle: Theme.of(
                context,
              ).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
            ),
          );
    final addSongsButton = onAddSongs == null
        ? null
        : OutlinedButton.icon(
            key: const ValueKey('playlist-detail-add-songs'),
            onPressed: onAddSongs,
            icon: const Icon(Icons.library_add_rounded, size: 16),
            label: const Text('添加歌曲'),
            style: OutlinedButton.styleFrom(
              minimumSize: Size(0, buttonHeight),
              padding: buttonPadding,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              textStyle: Theme.of(
                context,
              ).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
            ),
          );
    final addCurrentButton = OutlinedButton.icon(
      onPressed: canAddCurrent ? onAddCurrent : null,
      icon: const Icon(Icons.add_rounded, size: 16),
      label: const Text('加入当前歌曲'),
      style: OutlinedButton.styleFrom(
        minimumSize: Size(0, buttonHeight),
        padding: buttonPadding,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: Theme.of(
          context,
        ).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
      ),
    );

    return Padding(
      padding: EdgeInsets.fromLTRB(
        spec.pageGutter,
        AppSpacing.md,
        spec.pageGutter,
        AppSpacing.md,
      ),
      child: compact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    cover,
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: _PlaylistTitleBlock(
                        name: name,
                        subtitle: subtitle,
                        description: description,
                        compact: true,
                      ),
                    ),
                    menu,
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: [
                    playButton,
                    if (shuffleButton != null) shuffleButton,
                    if (addSongsButton != null)
                      addSongsButton
                    else
                      addCurrentButton,
                  ],
                ),
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                IconButton(
                  tooltip: '返回歌单列表',
                  onPressed: onBack,
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
                const SizedBox(width: AppSpacing.xs),
                cover,
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _PlaylistTitleBlock(
                        name: name,
                        subtitle: subtitle,
                        description: description,
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      Wrap(
                        spacing: AppSpacing.sm,
                        runSpacing: AppSpacing.xs,
                        children: [
                          playButton,
                          if (shuffleButton != null) shuffleButton,
                          if (addSongsButton != null) addSongsButton,
                          addCurrentButton,
                        ],
                      ),
                    ],
                  ),
                ),
                menu,
              ],
            ),
    );
  }
}

class _PlaylistTitleBlock extends StatelessWidget {
  final String name;
  final String subtitle;
  final String? description;
  final bool compact;

  const _PlaylistTitleBlock({
    required this.name,
    required this.subtitle,
    this.description,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final trimmedDesc = description?.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style:
              (compact
                      ? Theme.of(context).textTheme.titleLarge
                      : Theme.of(context).textTheme.headlineSmall)
                  ?.copyWith(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 2),
        Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: AppColors.textSecondary),
        ),
        if (trimmedDesc != null && trimmedDesc.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            trimmedDesc,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppColors.textTertiary),
          ),
        ],
      ],
    );
  }
}

class LocalPlaylistCard extends StatelessWidget {
  final LocalPlaylist playlist;
  final String? artworkPath;
  final int missing;
  final VoidCallback onOpen;
  final VoidCallback? onEdit;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  const LocalPlaylistCard({
    super.key,
    required this.playlist,
    required this.artworkPath,
    required this.missing,
    required this.onOpen,
    this.onEdit,
    required this.onRename,
    required this.onDelete,
  });

  /// 12 首歌曲 · 2 首不可用.
  String get summary => [
    '${playlist.sourcePaths.length} 首歌曲',
    if (missing > 0) '$missing 首不可用',
  ].join(' · ');

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);

    return AppCatalogCard(
      semanticLabel: LocalLibrarySemantics.playlistCard(
        name: playlist.name,
        songs: playlist.sourcePaths.length,
        missing: missing,
      ),
      semanticHint: LocalLibrarySemantics.openPlaylistHint,
      onTap: onOpen,
      semanticActions: {
        if (onEdit != null) '编辑歌单与封面': onEdit,
        '重命名': onRename,
        '删除歌单': onDelete,
      },
      compact: spec.isCompact,
      artwork: PlaylistCoverArtwork(
        playlist: playlist,
        firstTrackArtworkPath: artworkPath,
        borderRadius: AppArtwork.tileRadius,
      ),
      artworkOverlay: Material(
        color: AppColors.pureBlack.withAlpha(90),
        borderRadius: BorderRadius.circular(AppSpacing.radiusCircular),
        child: PopupMenuButton<String>(
          tooltip: '歌单操作',
          position: PopupMenuPosition.under,
          offset: const Offset(0, 6),
          // White on the dimmed cover in either theme.
          iconColor: AppColors.pureWhite,
          onSelected: (value) {
            if (value == 'edit') onEdit?.call();
            if (value == 'rename') onRename();
            if (value == 'delete') onDelete();
          },
          itemBuilder: (_) => [
            if (onEdit != null)
              const PopupMenuItem(value: 'edit', child: Text('编辑歌单与封面')),
            const PopupMenuItem(value: 'rename', child: Text('重命名')),
            const PopupMenuDivider(),
            const PopupMenuItem(value: 'delete', child: Text('删除歌单')),
          ],
        ),
      ),
      title: playlist.name,
      subtitle: summary,
      subtitleIsAlert: missing > 0,
    );
  }
}

class CollectionEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  const CollectionEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final label = actionLabel;
    final action = onAction;
    return AppEmptyState(
      icon: icon,
      title: title,
      message: message,
      actions: [
        if (label != null && action != null)
          FilledButton.icon(
            onPressed: action,
            icon: const Icon(Icons.add_rounded),
            label: Text(label),
            style: FilledButton.styleFrom(
              minimumSize: Size(
                0,
                AppResponsive.of(context).minimumInteractiveExtent,
              ),
            ),
          ),
      ],
    );
  }
}
