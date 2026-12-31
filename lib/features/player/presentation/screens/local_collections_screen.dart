import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_catalog_card.dart';
import '../../../../core/widgets/app_loading_state.dart';
import '../../../../core/widgets/undo_snack_bar.dart';
import '../../domain/models/local_media_library_entry.dart';
import '../../domain/models/local_media_metadata.dart';
import '../../domain/models/local_playlist.dart';
import '../../domain/repositories/local_media_collection_repository.dart';
import '../../domain/repositories/local_media_library_repository.dart';
import '../../domain/repositories/local_media_metadata_repository.dart';
import '../../domain/services/playback_session_service.dart';
import '../local_library_dependencies.dart';
import '../widgets/local_collection_actions.dart';
import '../widgets/local_collection_song.dart';
import '../widgets/local_collection_song_tile.dart';
import '../widgets/local_collection_widgets.dart';
import '../widgets/local_store_integrity_banner.dart';
import '../widgets/playlist_cover_artwork.dart';

enum LocalCollectionView { favorites, playlists }

class LocalCollectionsScreen extends StatefulWidget {
  final LocalCollectionView view;

  /// Supplied by `LocalMusicLibraryShell`.
  final LocalLibraryDependencies dependencies;

  /// The playlist to open with, e.g. one picked in the global search
  /// (D-065) or desktop sidebar. Ignored when it no longer exists.
  final String? initialPlaylistId;

  const LocalCollectionsScreen({
    super.key,
    required this.view,
    required this.dependencies,
    this.initialPlaylistId,
  });

  @override
  State<LocalCollectionsScreen> createState() => _LocalCollectionsScreenState();
}

class _LocalCollectionsScreenState extends State<LocalCollectionsScreen> {
  late final LocalMediaCollectionRepository _collections;
  late final LocalMediaLibraryRepository _library;
  late final LocalMediaMetadataRepository _metadata;
  late final PlaybackSessionService _session;

  StreamSubscription<int>? _collectionSubscription;
  StreamSubscription<int>? _metadataSubscription;
  Map<String, LocalMediaLibraryEntry> _entryByPath = const {};
  Map<String, LocalMediaMetadata> _metadataByPath = const {};
  Set<String> _favoritePaths = const {};
  List<LocalPlaylist> _playlists = const [];
  String? _selectedPlaylistId;
  bool _loading = true;
  bool _working = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final dependencies = widget.dependencies;
    _collections = dependencies.collectionRepository;
    _library = dependencies.libraryRepository;
    _metadata = dependencies.metadataRepository;
    _session = dependencies.playbackSession;
    if (widget.view == LocalCollectionView.playlists) {
      _selectedPlaylistId = widget.initialPlaylistId;
    }
    _collectionSubscription = _collections.changes.listen((_) {
      unawaited(_reload());
    });
    _metadataSubscription = localMediaMetadataChangesOf(_metadata).listen((_) {
      unawaited(_reload());
    });
    unawaited(_reload());
  }

  @override
  void didUpdateWidget(covariant LocalCollectionsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.view != widget.view &&
        widget.view == LocalCollectionView.favorites) {
      _selectedPlaylistId = null;
    } else if (widget.view == LocalCollectionView.playlists &&
        oldWidget.initialPlaylistId != widget.initialPlaylistId) {
      _selectedPlaylistId = widget.initialPlaylistId;
    }
    unawaited(_reload());
  }

  @override
  void dispose() {
    unawaited(_collectionSubscription?.cancel());
    unawaited(_metadataSubscription?.cancel());
    super.dispose();
  }

  String _pathKey(String path) {
    final canonical = File(path).absolute.path;
    return Platform.isWindows ? canonical.toLowerCase() : canonical;
  }

  String? _artworkForPath(String sourcePath) => _song(sourcePath).artworkPath;

  Future<void> _reload() async {
    if (mounted) setState(() => _loading = true);
    try {
      final entries = await _library.getAll();
      final overrides = await _metadata.getAll();
      final favorites = await _collections.getFavoritePaths();
      final playlists = await _collections.getPlaylists();

      final entryByPath = <String, LocalMediaLibraryEntry>{
        for (final entry in entries) _pathKey(entry.sourcePath): entry,
      };
      final metadataByPath = <String, LocalMediaMetadata>{
        for (final item in overrides) _pathKey(item.sourcePath): item,
      };

      if (!mounted) return;
      setState(() {
        _entryByPath = entryByPath;
        _metadataByPath = metadataByPath;
        _favoritePaths = Set<String>.unmodifiable(favorites);
        _playlists = playlists;
        if (_selectedPlaylistId != null &&
            !_playlists.any((item) => item.id == _selectedPlaylistId)) {
          _selectedPlaylistId = null;
        }
        _error = null;
      });
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = '收藏与歌单加载失败：${describeLocalLibraryError(error)}',
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _withWork(Future<void> Function() work) async {
    if (_working) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await work();
    } catch (error) {
      if (mounted) setState(() => _error = describeLocalLibraryError(error));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  LocalCollectionSong _song(String sourcePath) {
    final key = _pathKey(sourcePath);
    return LocalCollectionSong(
      sourcePath: sourcePath,
      entry: _entryByPath[key],
      override: _metadataByPath[key],
    );
  }

  List<LocalCollectionSong> get _favoriteSongs {
    final songs = _favoritePaths.map(_song).toList(growable: false);
    songs.sort(
      (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
    );
    return songs;
  }

  LocalPlaylist? get _selectedPlaylist {
    final id = _selectedPlaylistId;
    if (id == null) return null;
    for (final item in _playlists) {
      if (item.id == id) return item;
    }
    return null;
  }

  Future<void> _playSongs(
    List<LocalCollectionSong> songs, {
    int requestedIndex = 0,
    bool shuffle = false,
  }) async {
    if (songs.isEmpty) return;
    final playable = <PlaybackItem>[];
    var playableBeforeRequested = 0;

    for (var i = 0; i < songs.length; i++) {
      final item = songs[i].playbackItem;
      if (item == null) continue;
      if (i < requestedIndex) playableBeforeRequested += 1;
      playable.add(item);
    }

    if (playable.isEmpty) return;
    if (shuffle) {
      playable.shuffle();
      await _session.setQueue(playable, startIndex: 0);
      return;
    }
    final startIndex = playableBeforeRequested
        .clamp(0, playable.length - 1)
        .toInt();
    await _session.setQueue(playable, startIndex: startIndex);
  }

  Future<void> _playNext(LocalCollectionSong song) async {
    final item = song.playbackItem;
    if (item == null) return;
    final session = _session;
    if (session is QueueErgonomicsController) {
      await (session as QueueErgonomicsController).playNext(item);
    } else {
      await session.enqueue(item);
    }
  }

  Future<void> _enqueue(LocalCollectionSong song) async {
    final item = song.playbackItem;
    if (item == null) return;
    await _session.enqueue(item);
  }

  Future<void> _removeFavorite(LocalCollectionSong song) async {
    final messenger = ScaffoldMessenger.of(context);
    var removed = false;
    await _withWork(() async {
      await _collections.setFavorite(song.sourcePath, false);
      removed = true;
      await _reload();
    });
    if (!removed) return;
    showUndoSnackBar(
      messenger,
      message: '已取消收藏“${song.title}”',
      onUndo: () async {
        await _collections.setFavorite(song.sourcePath, true);
        if (mounted) await _reload();
        return null;
      },
    );
  }

  Future<void> _addFavoriteToPlaylist(LocalCollectionSong song) async {
    await showAddToLocalPlaylistDialog(
      context,
      sourcePath: song.sourcePath,
      title: song.title,
      repository: _collections,
      coverStorage: widget.dependencies.playlistCoverStorage,
      artworkForPath: _artworkForPath,
    );
    await _reload();
  }

  Future<void> _createPlaylist() async {
    final playlist = await showCreateLocalPlaylistDialog(
      context,
      repository: _collections,
      coverStorage: widget.dependencies.playlistCoverStorage,
    );
    if (playlist == null || !mounted) return;
    await _reload();
    if (mounted) setState(() => _selectedPlaylistId = playlist.id);
  }

  Future<void> _editPlaylist(LocalPlaylist playlist) async {
    final firstArtwork = resolveFirstTrackArtworkPath(
      playlist,
      _artworkForPath,
    );
    final updated = await showEditLocalPlaylistDialog(
      context,
      playlist,
      repository: _collections,
      firstTrackArtworkPath: firstArtwork,
      coverStorage: widget.dependencies.playlistCoverStorage,
    );
    if (updated == null) return;
    await _reload();
  }

  Future<void> _clearPlaylistCover(LocalPlaylist playlist) async {
    await _withWork(() async {
      await _collections.updatePlaylist(playlist.id, clearCoverImage: true);
      try {
        await widget.dependencies.playlistCoverStorage
            ?.deleteManagedCoverIfOwned(playlist.coverImagePath);
      } catch (_) {
        // Best-effort cleanup; never fail after playlist metadata is cleared.
      }
      await _reload();
    });
  }

  Future<void> _renamePlaylist(LocalPlaylist playlist) async {
    final updated = await showRenameLocalPlaylistDialog(
      context,
      playlist,
      repository: _collections,
    );
    if (updated == null) return;
    await _reload();
  }

  Future<void> _pickAndAddSongs(LocalPlaylist playlist) async {
    final candidates =
        _entryByPath.values
            .map((entry) {
              final song = _song(entry.sourcePath);
              return PlaylistSongPickCandidate(
                sourcePath: entry.sourcePath,
                title: song.title,
                subtitle: song.secondary,
                artworkPath: song.artworkPath,
              );
            })
            .toList(growable: false)
          ..sort(
            (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
          );

    final picked = await showPickSongsForPlaylistDialog(
      context,
      playlist: playlist,
      candidates: candidates,
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    await _withWork(() async {
      await _collections.addToPlaylist(playlist.id, picked);
      await _reload();
    });
  }

  /// Deletes at once and offers 撤销 (D-064): the list is rebuilt with
  /// its name, description, cover and songs in order. No audio file is touched.
  Future<void> _deletePlaylist(LocalPlaylist playlist) async {
    final messenger = ScaffoldMessenger.of(context);
    var deleted = false;
    await _withWork(() async {
      await _collections.deletePlaylist(playlist.id);
      deleted = true;
      if (mounted) setState(() => _selectedPlaylistId = null);
      await _reload();
    });
    if (!deleted) return;
    showUndoSnackBar(
      messenger,
      message: '已删除歌单“${playlist.name}”（音频文件不受影响）',
      onUndo: () async {
        final restored = await _collections.createPlaylist(
          playlist.name,
          description: playlist.description,
          coverImagePath: playlist.coverImagePath,
        );
        if (playlist.sourcePaths.isNotEmpty) {
          await _collections.addToPlaylist(restored.id, playlist.sourcePaths);
        }
        if (mounted) {
          setState(() => _selectedPlaylistId = restored.id);
          await _reload();
        }
        return '歌单已恢复';
      },
    );
  }

  Future<void> _addCurrentToPlaylist(LocalPlaylist playlist) async {
    final current = _session.currentState.currentItem;
    if (current == null || current.projectId != null) return;
    await _withWork(() async {
      await _collections.addToPlaylist(playlist.id, [
        current.audioAsset.originalPath,
      ]);
      await _reload();
    });
  }

  Future<void> _removeFromPlaylist(
    LocalPlaylist playlist,
    LocalCollectionSong song,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final position = playlist.sourcePaths.indexOf(song.sourcePath);
    var removed = false;
    await _withWork(() async {
      await _collections.removeFromPlaylist(playlist.id, song.sourcePath);
      removed = true;
      await _reload();
    });
    if (!removed) return;
    showUndoSnackBar(
      messenger,
      message: '已从“${playlist.name}”移除“${song.title}”',
      onUndo: () async {
        final updated = await _collections.addToPlaylist(playlist.id, [
          song.sourcePath,
        ]);
        final last = updated.sourcePaths.length - 1;
        if (position >= 0 && position < last) {
          await _collections.moveInPlaylist(playlist.id, last, position);
        }
        if (mounted) await _reload();
        return null;
      },
    );
  }

  Future<void> _moveInPlaylist(
    LocalPlaylist playlist,
    int oldIndex,
    int newIndex,
  ) async {
    // [ReorderableListView.onReorderItem] already gives the index after the
    // moved song is taken out of the list.
    if (newIndex == oldIndex) return;
    await _withWork(() async {
      await _collections.moveInPlaylist(playlist.id, oldIndex, newIndex);
      await _reload();
    });
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final title = widget.view == LocalCollectionView.favorites ? '已收藏' : '歌单';

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(
        backgroundColor: AppColors.bgBase,
        title: Text(title),
        actions: [
          if (widget.view == LocalCollectionView.playlists)
            spec.isCompact
                ? IconButton(
                    tooltip: '新建歌单',
                    onPressed: _working ? null : _createPlaylist,
                    icon: const Icon(Icons.playlist_add_rounded),
                  )
                : Padding(
                    padding: const EdgeInsets.only(right: AppSpacing.xs),
                    child: FilledButton.tonalIcon(
                      onPressed: _working ? null : _createPlaylist,
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('新建歌单'),
                    ),
                  ),
          IconButton(
            tooltip: '刷新',
            onPressed: _working ? null : _reload,
            icon: const Icon(Icons.refresh_rounded),
          ),
          SizedBox(width: spec.isCompact ? 0 : AppSpacing.sm),
        ],
      ),
      body: Column(
        children: [
          if (_working) const LinearProgressIndicator(minHeight: 2),
          if (_error != null)
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: spec.pageGutter,
                vertical: AppSpacing.sm,
              ),
              child: Text(
                _error!,
                style: TextStyle(color: AppColors.errorText),
              ),
            ),
          Expanded(
            child: _loading
                ? const AppLoadingState()
                : widget.view == LocalCollectionView.favorites
                ? _buildFavorites(spec)
                : _buildPlaylists(spec),
          ),
        ],
      ),
    );
  }

  Widget _buildFavorites(AppLayoutSpec spec) {
    final songs = _favoriteSongs;
    if (songs.isEmpty) {
      return const CollectionEmptyState(
        icon: Icons.favorite_border_rounded,
        title: '还没有收藏歌曲',
        message: '播放本地音乐时点击心形按钮，歌曲会出现在这里。',
      );
    }

    final playableCount = songs
        .where((song) => song.playbackItem != null)
        .length;
    return Column(
      children: [
        CollectionHero(
          icon: Icons.favorite_rounded,
          title: '喜欢的歌曲',
          subtitle: '${songs.length} 首 · $playableCount 首当前可播放',
          primaryLabel: '播放全部',
          onPrimary: playableCount == 0 ? null : () => _playSongs(songs),
        ),
        Expanded(
          child: ListView.separated(
            padding: EdgeInsets.fromLTRB(
              spec.pageGutter,
              0,
              spec.pageGutter,
              spec.sectionGap,
            ),
            itemCount: songs.length,
            separatorBuilder: (_, _) => const SizedBox(height: 2),
            itemBuilder: (context, index) {
              final song = songs[index];
              return LocalCollectionSongTile(
                song: song,
                dependencies: widget.dependencies,
                onTap: song.playbackItem == null
                    ? null
                    : () => _playSongs(songs, requestedIndex: index),
                trailing: FavoriteCollectionSongActions(
                  compact: spec.isCompactOrMedium,
                  canPlay: song.playbackItem != null,
                  onPlayNext: () => _playNext(song),
                  onEnqueue: () => _enqueue(song),
                  onRemoveFavorite: () => _removeFavorite(song),
                  onAddToPlaylist: () => _addFavoriteToPlaylist(song),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildPlaylists(AppLayoutSpec spec) {
    final selected = _selectedPlaylist;
    if (selected != null) return _buildPlaylistDetail(selected, spec);

    if (_playlists.isEmpty) {
      return CollectionEmptyState(
        icon: Icons.queue_music_rounded,
        title: '建立你的第一个歌单',
        message: '歌单只保存本地歌曲引用，不会复制、移动或修改原音频文件。',
        actionLabel: '新建歌单',
        onAction: _createPlaylist,
      );
    }

    return GridView.builder(
      padding: EdgeInsets.all(spec.pageGutter),
      gridDelegate: AppCatalogCard.gridDelegateFor(spec),
      itemCount: _playlists.length,
      itemBuilder: (context, index) {
        final playlist = _playlists[index];
        final songs = playlist.sourcePaths.map(_song).toList(growable: false);
        final missing = songs.where((song) => song.playbackItem == null).length;
        final firstArtwork = resolveFirstTrackArtworkPath(
          playlist,
          _artworkForPath,
        );

        return LocalPlaylistCard(
          playlist: playlist,
          artworkPath: firstArtwork,
          missing: missing,
          onOpen: () => setState(() => _selectedPlaylistId = playlist.id),
          onEdit: () => _editPlaylist(playlist),
          onRename: () => _renamePlaylist(playlist),
          onDelete: () => _deletePlaylist(playlist),
        );
      },
    );
  }

  Widget _buildPlaylistDetail(LocalPlaylist playlist, AppLayoutSpec spec) {
    final songs = playlist.sourcePaths.map(_song).toList(growable: false);
    final playableCount = songs
        .where((song) => song.playbackItem != null)
        .length;
    final current = _session.currentState.currentItem;
    final canAddCurrent = current != null && current.projectId == null;
    final firstArtwork = resolveFirstTrackArtworkPath(
      playlist,
      _artworkForPath,
    );

    return Column(
      children: [
        PlaylistDetailHeader(
          playlist: playlist,
          firstTrackArtworkPath: firstArtwork,
          description: playlist.description,
          hasCustomCover:
              playlist.coverImagePath != null &&
              playlist.coverImagePath!.trim().isNotEmpty,
          name: playlist.name,
          subtitle: '${songs.length} 首歌曲 · $playableCount 首当前可播放',
          canPlay: playableCount > 0,
          canAddCurrent: canAddCurrent,
          onBack: () => setState(() => _selectedPlaylistId = null),
          onPlay: () => _playSongs(songs),
          onShuffle: playableCount > 1
              ? () => _playSongs(songs, shuffle: true)
              : null,
          onAddSongs: _entryByPath.isEmpty
              ? null
              : () => _pickAndAddSongs(playlist),
          onAddCurrent: () => _addCurrentToPlaylist(playlist),
          onEdit: () => _editPlaylist(playlist),
          onClearCover: () => _clearPlaylistCover(playlist),
          onRename: () => _renamePlaylist(playlist),
          onDelete: () => _deletePlaylist(playlist),
        ),
        const Divider(height: 1),
        Expanded(
          child: songs.isEmpty
              ? CollectionEmptyState(
                  icon: Icons.music_note_rounded,
                  title: '这个歌单还是空的',
                  message: _entryByPath.isEmpty
                      ? '先向音乐库导入歌曲，或播放本地歌曲后使用“加入当前歌曲”。'
                      : '你可以直接从本地音乐库批量挑选歌曲加入这个歌单。',
                  actionLabel: _entryByPath.isEmpty ? null : '添加歌曲',
                  onAction: _entryByPath.isEmpty
                      ? null
                      : () => _pickAndAddSongs(playlist),
                )
              : ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  padding: EdgeInsets.fromLTRB(
                    spec.pageGutter,
                    AppSpacing.sm,
                    spec.pageGutter,
                    spec.sectionGap,
                  ),
                  itemCount: songs.length,
                  onReorderItem: (oldIndex, newIndex) =>
                      _moveInPlaylist(playlist, oldIndex, newIndex),
                  itemBuilder: (context, index) {
                    final song = songs[index];
                    return Container(
                      key: ValueKey('${playlist.id}:${song.sourcePath}'),
                      child: LocalCollectionSongTile(
                        song: song,
                        dependencies: widget.dependencies,
                        leadingIndex: index + 1,
                        onTap: song.playbackItem == null
                            ? null
                            : () => _playSongs(songs, requestedIndex: index),
                        trailing: PlaylistCollectionSongActions(
                          index: index,
                          compact: spec.isCompactOrMedium,
                          canPlay: song.playbackItem != null,
                          onPlayNext: () => _playNext(song),
                          onEnqueue: () => _enqueue(song),
                          onRemove: () => _removeFromPlaylist(playlist, song),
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
