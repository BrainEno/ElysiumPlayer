import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../../../core/navigation/app_chrome_scope.dart';
import '../../../../core/navigation/routes.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../domain/models/local_playlist.dart';
import '../../domain/repositories/local_media_collection_repository.dart';
import '../../domain/repositories/local_media_metadata_repository.dart';
import '../../domain/services/playlist_cover_storage.dart';
import 'local_collection_actions.dart';
import 'playlist_cover_artwork.dart';

/// Live-updating custom playlist section inside the desktop left sidebar.
class DesktopPlaylistSidebarSection extends StatefulWidget {
  final LocalMediaCollectionRepository collectionRepository;
  final LocalMediaMetadataRepository? metadataRepository;
  final PlaylistCoverStorage? playlistCoverStorage;
  final bool extended;
  final String? currentRoute;
  final ValueChanged<String>? onOpenRoute;
  final BuildContext Function(BuildContext context)? dialogContextResolver;

  const DesktopPlaylistSidebarSection({
    super.key,
    required this.collectionRepository,
    required this.extended,
    this.metadataRepository,
    this.playlistCoverStorage,
    this.currentRoute,
    this.onOpenRoute,
    this.dialogContextResolver,
  });

  static const createButtonKey = ValueKey('sidebar-create-playlist-button');

  @override
  State<DesktopPlaylistSidebarSection> createState() =>
      _DesktopPlaylistSidebarSectionState();
}

class _DesktopPlaylistSidebarSectionState
    extends State<DesktopPlaylistSidebarSection> {
  StreamSubscription<int>? _subscription;
  List<LocalPlaylist> _playlists = const [];
  Map<String, String> _artworkByPath = const {};

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(covariant DesktopPlaylistSidebarSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
          oldWidget.collectionRepository,
          widget.collectionRepository,
        ) ||
        !identical(oldWidget.metadataRepository, widget.metadataRepository)) {
      unawaited(_subscription?.cancel());
      _subscribe();
    }
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  void _subscribe() {
    _subscription = widget.collectionRepository.changes.listen((_) {
      unawaited(_reload());
    });
    unawaited(_reload());
  }

  String _normalizeKey(String path) {
    final canonical = File(path).absolute.path;
    return Platform.isWindows ? canonical.toLowerCase() : canonical;
  }

  Future<void> _reload() async {
    try {
      final playlists = await widget.collectionRepository.getPlaylists();
      final artworkMap = <String, String>{};
      final metadataRepo = widget.metadataRepository;
      if (metadataRepo != null) {
        try {
          final allMetadata = await metadataRepo.getAll();
          for (final item in allMetadata) {
            final art = item.artworkPath?.trim();
            if (art != null && art.isNotEmpty) {
              artworkMap[_normalizeKey(item.sourcePath)] = art;
            }
          }
        } catch (_) {
          // Best-effort album cover resolution for sidebar thumbnails.
        }
      }
      if (!mounted) return;
      setState(() {
        _playlists = playlists;
        _artworkByPath = artworkMap;
      });
    } catch (_) {
      // Keep previous list if read fails transiently.
    }
  }

  String? _artworkForPath(String sourcePath) =>
      _artworkByPath[_normalizeKey(sourcePath)];

  void _openRoute(String route) {
    final custom = widget.onOpenRoute;
    if (custom != null) {
      custom(route);
      return;
    }
    final navigator = AppChromeScope.navigatorOf(context);
    if (navigator != null) {
      unawaited(navigator.pushNamed<void>(route));
    }
  }

  Future<void> _createPlaylist() async {
    final dialogContext =
        widget.dialogContextResolver?.call(context) ??
        AppChromeScope.contextOf(context);
    final created = await showCreateLocalPlaylistDialog(
      dialogContext,
      repository: widget.collectionRepository,
      coverStorage: widget.playlistCoverStorage,
    );
    if (created == null || !mounted) return;
    _openRoute(Routes.playlistDetailPath(created.id));
  }

  String? _activePlaylistId(String? routeName) {
    if (routeName == null || routeName.isEmpty) return null;
    final uri = Uri.tryParse(routeName);
    if (uri == null || uri.path != Routes.playlists) return null;
    final id = uri.queryParameters['playlist']?.trim();
    return (id == null || id.isEmpty) ? null : id;
  }

  @override
  Widget build(BuildContext context) {
    final routeListenable = AppChromeScope.routeOf(context);
    if (widget.currentRoute != null || routeListenable == null) {
      return _buildContent(context, widget.currentRoute);
    }
    return ValueListenableBuilder<String?>(
      valueListenable: routeListenable,
      builder: (context, routeName, _) => _buildContent(context, routeName),
    );
  }

  Widget _buildContent(BuildContext context, String? routeName) {
    if (!widget.extended) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Divider(height: 1),
          const SizedBox(height: AppSpacing.xs),
          IconButton(
            key: DesktopPlaylistSidebarSection.createButtonKey,
            tooltip: '新建歌单',
            onPressed: _createPlaylist,
            icon: const Icon(Icons.playlist_add_rounded),
          ),
          IconButton(
            tooltip: '我的歌单（${_playlists.length}）',
            onPressed: () => _openRoute(Routes.playlists),
            icon: const Icon(Icons.queue_music_rounded),
          ),
        ],
      );
    }

    final activeId = _activePlaylistId(routeName);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 6, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '我的歌单',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: AppColors.textSecondary,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.2,
                  ),
                ),
              ),
              IconButton(
                key: DesktopPlaylistSidebarSection.createButtonKey,
                tooltip: '新建歌单',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                onPressed: _createPlaylist,
                icon: const Icon(Icons.add_rounded),
              ),
            ],
          ),
        ),
        Expanded(
          child: _playlists.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: TextButton.icon(
                      onPressed: _createPlaylist,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        foregroundColor: AppColors.textSecondary,
                      ),
                      icon: const Icon(
                        Icons.add_circle_outline_rounded,
                        size: 16,
                      ),
                      label: const Text(
                        '新建第一个歌单',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  itemCount: _playlists.length,
                  itemBuilder: (context, index) {
                    final playlist = _playlists[index];
                    final selected = activeId == playlist.id;
                    final firstArtwork = resolveFirstTrackArtworkPath(
                      playlist,
                      _artworkForPath,
                    );
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Material(
                        color: selected
                            ? AppColors.accent.withAlpha(32)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(
                          AppSpacing.radiusMedium,
                        ),
                        child: InkWell(
                          key: ValueKey('sidebar-playlist-item:${playlist.id}'),
                          borderRadius: BorderRadius.circular(
                            AppSpacing.radiusMedium,
                          ),
                          onTap: () => _openRoute(
                            Routes.playlistDetailPath(playlist.id),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 6,
                            ),
                            child: Row(
                              children: [
                                PlaylistCoverArtwork(
                                  playlist: playlist,
                                  firstTrackArtworkPath: firstArtwork,
                                  size: 26,
                                  borderRadius: 6,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    playlist.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(
                                          color: selected
                                              ? AppColors.accent
                                              : AppColors.textPrimary,
                                          fontWeight: selected
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                        ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '${playlist.sourcePaths.length}',
                                  style: Theme.of(context).textTheme.labelSmall
                                      ?.copyWith(
                                        color: selected
                                            ? AppColors.accent
                                            : AppColors.textTertiary,
                                      ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
