import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_artwork.dart';
import '../../../../core/widgets/app_catalog_card.dart';
import '../transfer_screen_dependencies.dart';
import '../../../player/domain/models/local_media_library_entry.dart';
import '../../../player/domain/repositories/local_media_library_repository.dart';
import '../../../player/domain/services/playback_session_service.dart';
import '../../../project/domain/models/audio_asset.dart';
import '../../domain/models/remote_audio_track.dart';
import '../../domain/services/media_hub_client_service.dart';
import '../../domain/services/media_transfer_queue_service.dart';
import '../widgets/remote_library_semantics.dart';
import '../widgets/remote_media_artwork.dart';
import '../widgets/remote_track_download.dart';
import '../widgets/transfer_list_states.dart';
import 'remote_catalog_utils.dart';

/// How [MobileRemoteGroupedLibraryScreen] groups the desktop tracks.
enum RemoteCatalogView { artists, albums }

/// Artists and albums tabs of [MobileRemoteLibraryShell]: the same desktop
/// catalog grouped by [view], one card per group, opening its tracks.
class MobileRemoteGroupedLibraryScreen extends StatefulWidget {
  final RemoteCatalogView view;
  final MobileRemoteLibraryDependencies dependencies;

  const MobileRemoteGroupedLibraryScreen({
    super.key,
    required this.view,
    required this.dependencies,
  });

  @override
  State<MobileRemoteGroupedLibraryScreen> createState() =>
      _MobileRemoteGroupedLibraryScreenState();
}

class _MobileRemoteGroupedLibraryScreenState
    extends State<MobileRemoteGroupedLibraryScreen> {
  late final MediaHubClientService _client;
  late final MediaTransferQueueService _queue;
  late final LocalMediaLibraryRepository _localLibrary;
  late final PlaybackSessionService _session;
  final TextEditingController _searchController = TextEditingController();

  List<RemoteAudioTrack> _tracks = const <RemoteAudioTrack>[];
  Map<String, LocalMediaLibraryEntry> _localEntries = const {};
  bool _loading = false;
  String? _error;

  RemoteCatalogGrouping get _grouping =>
      widget.view == RemoteCatalogView.artists
      ? RemoteCatalogGrouping.artists
      : RemoteCatalogGrouping.albums;

  String get _title => widget.view == RemoteCatalogView.artists ? '艺人' : '专辑';

  IconData get _fallbackIcon => widget.view == RemoteCatalogView.artists
      ? Icons.person_rounded
      : Icons.album_rounded;

  @override
  void initState() {
    super.initState();
    _client = widget.dependencies.client;
    _queue = widget.dependencies.transferQueue;
    _localLibrary = widget.dependencies.localLibrary;
    _session = widget.dependencies.playbackSession;
    _searchController.addListener(_onSearchChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    _searchController
      ..removeListener(_onSearchChanged)
      ..dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    if (_loading) return;
    if (!_client.isConnected) {
      if (mounted) {
        setState(() {
          _tracks = const <RemoteAudioTrack>[];
          _localEntries = const {};
          _error = null;
        });
      }
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final tracks = await _client.fetchTracks();
      final entries = await _localLibrary.getAll();
      final localByTrack = <String, LocalMediaLibraryEntry>{};
      for (final track in tracks) {
        for (final entry in entries) {
          if (!entry.isMissing &&
              remoteTrackMatchesDownloadedEntry(track, entry)) {
            localByTrack[track.id] = entry;
            break;
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _tracks = tracks;
        _localEntries = Map.unmodifiable(localByTrack);
      });
    } catch (error) {
      if (mounted) setState(() => _error = '读取桌面音乐库失败：$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<RemoteAudioTrack> get _visibleTracks {
    final query = _searchController.text.trim().toLowerCase();
    if (query.isEmpty) return _tracks;
    return _tracks
        .where((track) {
          return track.title.toLowerCase().contains(query) ||
              (track.artist?.toLowerCase().contains(query) ?? false) ||
              (track.album?.toLowerCase().contains(query) ?? false);
        })
        .toList(growable: false);
  }

  PlaybackItem _itemFor(RemoteAudioTrack track) {
    final local = _localEntries[track.id];
    if (local != null && File(local.sourcePath).existsSync()) {
      return PlaybackItem(
        id: 'local:${local.sourcePath}',
        title: track.title,
        artist: track.artist,
        artworkPath: local.embeddedArtworkPath,
        hasLyrics: track.hasLyrics,
        audioAsset: AudioAsset(
          originalPath: local.sourcePath,
          format: track.format,
          duration: track.duration,
          thumbnailPath: local.embeddedArtworkPath,
          metadata: <String, dynamic>{
            'transferSource': 'media-hub',
            'remoteTrackId': track.id,
            if (track.album?.trim().isNotEmpty == true)
              'album': track.album!.trim(),
          },
        ),
      );
    }

    final uri = _client.playbackUriFor(track);
    final artworkUri = remoteArtworkUriFor(_client, track);
    final host = _client.currentConnection?.host ?? 'desktop';
    return PlaybackItem(
      id: 'remote:$host:${track.id}',
      title: track.title,
      artist: track.artist,
      hasLyrics: track.hasLyrics,
      streamUri: uri,
      audioAsset: AudioAsset(
        originalPath: uri.toString(),
        format: track.format,
        duration: track.duration,
        metadata: <String, dynamic>{
          'transferSource': 'media-hub-stream',
          'remoteTrackId': track.id,
          if (track.album?.trim().isNotEmpty == true)
            'album': track.album!.trim(),
          if (artworkUri != null) 'remoteArtworkUri': artworkUri.toString(),
        },
      ),
    );
  }

  Future<void> _playTracks(
    List<RemoteAudioTrack> tracks, {
    RemoteAudioTrack? start,
  }) async {
    if (tracks.isEmpty) return;
    final rawIndex = start == null
        ? 0
        : tracks.indexWhere((track) => track.id == start.id);
    final startIndex = rawIndex < 0 ? 0 : rawIndex;
    try {
      await _session.setQueue(
        tracks.map(_itemFor).toList(growable: false),
        startIndex: startIndex,
      );
    } catch (error) {
      if (mounted) setState(() => _error = '播放失败：$error');
    }
  }

  RemoteAudioTrack _representativeTrack(List<RemoteAudioTrack> tracks) {
    for (final track in tracks) {
      final localArtwork = _localEntries[track.id]?.embeddedArtworkPath;
      if (localArtwork != null && File(localArtwork).existsSync()) return track;
    }
    for (final track in tracks) {
      if (track.hasArtwork) return track;
    }
    return tracks.first;
  }

  Future<void> _downloadTracks(
    String label,
    List<RemoteAudioTrack> tracks,
  ) async {
    final pending = tracks
        .where((track) => !_localEntries.containsKey(track.id))
        .toList(growable: false);
    if (pending.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('“$label”已全部下载到手机')));
      }
      return;
    }
    try {
      final options = await promptRemoteDownloadOptions(context, pending);
      if (options == null || !mounted) return;
      await _queue.enqueueDownloads(
        pending,
        includeLyrics: options.includeLyrics,
        includeArtwork: options.includeArtwork,
      );
      await _queue.resume();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已将“$label”的 ${pending.length} 首歌曲加入离线下载队列')),
        );
      }
    } catch (error) {
      if (mounted) setState(() => _error = '批量下载失败：$error');
    }
  }

  Future<void> _openGroup(String name, List<RemoteAudioTrack> tracks) async {
    final undownloadedCount = tracks
        .where((track) => !_localEntries.containsKey(track.id))
        .length;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.bgSurface,
      builder: (sheetContext) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.72,
          minChildSize: 0.42,
          maxChildSize: 0.94,
          builder: (context, controller) {
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    AppSpacing.sm,
                    AppSpacing.md,
                    AppSpacing.sm,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleLarge
                                  ?.copyWith(fontWeight: FontWeight.w900),
                            ),
                            Text(
                              '${tracks.length} 首歌曲 · ${tracks.length - undownloadedCount} 首已离线',
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(color: AppColors.textTertiary),
                            ),
                          ],
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: undownloadedCount == 0
                            ? null
                            : () {
                                Navigator.pop(sheetContext);
                                unawaited(_downloadTracks(name, tracks));
                              },
                        icon: const Icon(Icons.download_for_offline_rounded),
                        label: Text(
                          undownloadedCount == 0
                              ? '已离线'
                              : '下载($undownloadedCount)',
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      FilledButton.tonalIcon(
                        onPressed: () => _playTracks(tracks),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: const Text('播放'),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    controller: controller,
                    itemCount: tracks.length,
                    itemBuilder: (context, index) {
                      final track = tracks[index];
                      final local = _localEntries[track.id];
                      return ListTile(
                        onTap: () => _playTracks(tracks, start: track),
                        leading: RemoteMediaArtwork(
                          track: track,
                          client: _client,
                          localPath: local?.embeddedArtworkPath,
                          fallbackIcon: _fallbackIcon,
                          extent: 46,
                        ),
                        title: Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          widget.view == RemoteCatalogView.artists
                              ? (track.album?.trim().isNotEmpty == true
                                    ? track.album!
                                    : track.format.toUpperCase())
                              : (track.artist?.trim().isNotEmpty == true
                                    ? track.artist!
                                    : track.format.toUpperCase()),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: local == null
                            ? IconButton(
                                tooltip: '下载到手机',
                                onPressed: () => unawaited(
                                  _downloadTracks(track.title, [track]),
                                ),
                                icon: Icon(
                                  Icons.download_for_offline_outlined,
                                  size: 20,
                                  color: AppColors.textSecondary,
                                ),
                              )
                            : Icon(
                                Icons.offline_pin_rounded,
                                size: 18,
                                color: AppColors.accent,
                              ),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final layout = AppResponsive.of(context);
    final groups = groupRemoteCatalog(_visibleTracks, _grouping);

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(
        backgroundColor: AppColors.bgBase,
        automaticallyImplyLeading: false,
        leading: Navigator.of(context).canPop() ? const BackButton() : null,
        title: Text(_title),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: !_client.isConnected
            ? const _DisconnectedCatalogState()
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  padding: EdgeInsets.all(layout.pageGutter),
                  children: [
                    TextField(
                      controller: _searchController,
                      decoration: InputDecoration(
                        hintText: widget.view == RemoteCatalogView.artists
                            ? '搜索艺人或歌曲'
                            : '搜索专辑、艺人或歌曲',
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: _searchController.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: '清除',
                                onPressed: _searchController.clear,
                                icon: const Icon(Icons.close_rounded),
                              ),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: AppSpacing.sm),
                      TransferErrorBanner(
                        message: _error!,
                        onDismiss: () => setState(() => _error = null),
                      ),
                    ],
                    const SizedBox(height: AppSpacing.md),
                    if (_loading && _tracks.isEmpty)
                      const TransferListLoading(
                        message: TransferListText.libraryLoading,
                      )
                    else if (groups.isEmpty)
                      TransferEmptyResult(
                        icon: _fallbackIcon,
                        noun: _title,
                        emptyTitle: TransferListText.libraryEmptyTitle,
                        emptyMessage: TransferListText.libraryEmptyMessage,
                        query: _searchController.text,
                        onClearSearch: _searchController.clear,
                      )
                    else
                      GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: groups.length,
                        gridDelegate: AppCatalogCard.gridDelegateFor(layout),
                        itemBuilder: (context, index) {
                          final name = groups.keys.elementAt(index);
                          final tracks = groups[name]!;
                          final representative = _representativeTrack(tracks);
                          final local = _localEntries[representative.id];
                          return _CatalogGroupCard(
                            name: name,
                            count: tracks.length,
                            track: representative,
                            client: _client,
                            localArtworkPath: local?.embeddedArtworkPath,
                            icon: _fallbackIcon,
                            round: widget.view == RemoteCatalogView.artists,
                            openHint: widget.view == RemoteCatalogView.artists
                                ? RemoteLibrarySemantics.openArtistHint
                                : RemoteLibrarySemantics.openAlbumHint,
                            onTap: () => _openGroup(name, tracks),
                          );
                        },
                      ),
                  ],
                ),
              ),
      ),
    );
  }
}

class _DisconnectedCatalogState extends StatelessWidget {
  const _DisconnectedCatalogState();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.link_off_rounded,
              size: 52,
              color: AppColors.textTertiary,
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              '请先在“歌曲”页连接电脑',
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '连接成功后，艺人和专辑会自动按桌面音乐库资料分组。',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

class _CatalogGroupCard extends StatelessWidget {
  final String name;
  final int count;
  final RemoteAudioTrack track;
  final MediaHubClientService client;
  final String? localArtworkPath;
  final IconData icon;

  /// Artists are round, as in the local library.
  final bool round;

  /// 打开歌手 or 打开专辑, spoken after the card's name.
  final String openHint;
  final VoidCallback onTap;

  const _CatalogGroupCard({
    required this.name,
    required this.count,
    required this.track,
    required this.client,
    required this.localArtworkPath,
    required this.icon,
    required this.round,
    required this.openHint,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return AppCatalogCard(
      semanticLabel: RemoteLibrarySemantics.groupCard(name: name, count: count),
      semanticHint: openHint,
      onTap: onTap,
      compact: AppResponsive.of(context).isCompact,
      artwork: RemoteMediaArtwork(
        track: track,
        client: client,
        localPath: localArtworkPath,
        fallbackIcon: icon,
        borderRadius: AppArtwork.tileRadius,
        circle: round,
      ),
      title: name,
      subtitle: '$count 首',
    );
  }
}
