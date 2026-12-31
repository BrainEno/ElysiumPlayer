import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/navigation/routes.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_button_spinner.dart';
import '../../../../core/widgets/app_song_row.dart';
import '../transfer_screen_dependencies.dart';
import '../../../player/domain/models/local_media_library_entry.dart';
import '../../../player/domain/repositories/local_media_library_repository.dart';
import '../../../player/domain/services/playback_session_service.dart';
import '../../../project/domain/models/audio_asset.dart';
import '../../domain/models/media_hub_connection.dart';
import '../../domain/models/media_transfer_batch.dart';
import '../../domain/models/media_transfer_queue.dart';
import '../../domain/models/remote_audio_track.dart';
import '../../domain/services/media_hub_client_service.dart';
import '../../domain/services/media_hub_connection_store.dart';
import '../../domain/services/media_transfer_queue_service.dart';
import '../widgets/remote_library_semantics.dart';
import '../widgets/remote_media_artwork.dart';
import '../widgets/remote_track_download.dart';
import '../widgets/transfer_list_states.dart';
import 'remote_catalog_utils.dart';

/// Songs tab of [MobileRemoteLibraryShell]: the flat desktop track list
/// with search and filters (all, downloaded, with lyrics), streaming and
/// download actions. Also owns connecting when no hub is connected yet.
class MobileRemoteMusicLibraryScreen extends StatefulWidget {
  final MobileRemoteLibraryDependencies dependencies;

  const MobileRemoteMusicLibraryScreen({super.key, required this.dependencies});

  @override
  State<MobileRemoteMusicLibraryScreen> createState() =>
      _MobileRemoteMusicLibraryScreenState();
}

enum _RemoteLibraryFilter { all, downloaded, lyrics }

class _MobileRemoteMusicLibraryScreenState
    extends State<MobileRemoteMusicLibraryScreen> {
  late final MediaHubClientService _client;
  late final MediaHubConnectionStore _connectionStore;
  late final MediaTransferQueueService _transferQueue;
  late final LocalMediaLibraryRepository _localLibrary;
  late final PlaybackSessionService _playbackSession;

  final TextEditingController _pairingCodeController = TextEditingController();
  final TextEditingController _pairingController = TextEditingController();
  final TextEditingController _searchController = TextEditingController();
  final Map<String, LocalMediaLibraryEntry> _downloaded =
      <String, LocalMediaLibraryEntry>{};
  final Set<String> _handledCompletedTasks = <String>{};
  final Set<String> _selectedTrackIds = <String>{};

  StreamSubscription<MediaTransferQueueSnapshot>? _queueSubscription;
  List<RemoteAudioTrack> _tracks = const <RemoteAudioTrack>[];
  MediaHubConnection? _savedConnection;
  _RemoteLibraryFilter _filter = _RemoteLibraryFilter.all;
  bool _selectionMode = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _client = widget.dependencies.client;
    _connectionStore = widget.dependencies.connectionStore;
    _transferQueue = widget.dependencies.transferQueue;
    _localLibrary = widget.dependencies.localLibrary;
    _playbackSession = widget.dependencies.playbackSession;
    _searchController.addListener(_refreshSearch);

    _handledCompletedTasks.addAll(
      _transferQueue.currentState.completed.map((item) => item.id),
    );
    _queueSubscription = _transferQueue.stateStream.listen(_onQueueChanged);

    if (_client.isConnected) {
      unawaited(_loadTracks());
    } else {
      unawaited(_restoreConnection());
    }
  }

  @override
  void dispose() {
    unawaited(_queueSubscription?.cancel());
    _pairingCodeController.dispose();
    _pairingController.dispose();
    _searchController
      ..removeListener(_refreshSearch)
      ..dispose();
    super.dispose();
  }

  void _refreshSearch() {
    if (mounted) setState(() {});
  }

  void _onQueueChanged(MediaTransferQueueSnapshot snapshot) {
    if (!mounted) return;
    var completedNewDownload = false;
    for (final item in snapshot.completed) {
      if (item.direction != MediaTransferDirection.downloadFromDesktop) {
        continue;
      }
      if (_handledCompletedTasks.add(item.id)) completedNewDownload = true;
    }
    setState(() {});
    if (completedNewDownload) unawaited(_syncDownloadedState());
  }

  List<RemoteAudioTrack> get _visibleTracks {
    final query = _searchController.text.trim().toLowerCase();
    return _tracks
        .where((track) {
          if (_filter == _RemoteLibraryFilter.downloaded &&
              !_downloaded.containsKey(track.id)) {
            return false;
          }
          if (_filter == _RemoteLibraryFilter.lyrics && !track.hasLyrics) {
            return false;
          }
          if (query.isEmpty) return true;
          return track.title.toLowerCase().contains(query) ||
              (track.artist?.toLowerCase().contains(query) ?? false) ||
              (track.album?.toLowerCase().contains(query) ?? false) ||
              track.format.toLowerCase().contains(query);
        })
        .toList(growable: false);
  }

  Future<void> _restoreConnection() async {
    final saved = await _connectionStore.loadLastConnection();
    if (!mounted) return;
    setState(() => _savedConnection = saved);
    if (saved != null) await _connectTo(saved, quiet: true);
  }

  Future<void> _scan() async {
    final value = await Navigator.pushNamed<String>(
      context,
      Routes.mediaHubScanner,
    );
    if (!mounted || value == null || value.trim().isEmpty) return;
    _pairingController.text = value.trim();
    await _connectRaw(value.trim());
  }

  void _dismissError() => setState(() => _error = null);

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (text == null || text.isEmpty) return;
    _pairingController.text = text;
  }

  Future<void> _connectWithCode() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final code = _pairingCodeController.text.replaceAll(RegExp(r'\s+'), '');
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() => _error = '请输入 6 位数字配对码。');
      return;
    }

    final client = _client;
    if (client is! PairingCodeMediaHubClient) {
      setState(() => _error = '当前客户端不支持 6 位配对码连接，请改用扫码。');
      return;
    }
    final pairingClient = client as PairingCodeMediaHubClient;

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final connection = await pairingClient.connectWithPairingCode(code: code);
      await _connectionStore.saveConnection(connection);
      final tracks = await _client.fetchTracks();
      if (!mounted) return;
      setState(() {
        _savedConnection = connection;
        _tracks = tracks;
      });
      await _syncDownloadedState();
      final queueState = _transferQueue.currentState;
      if (queueState.isPaused &&
          queueState.pauseReason?.contains('尚未连接') == true) {
        unawaited(_transferQueue.resume());
      } else {
        unawaited(_transferQueue.processPending());
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectRaw([String? value]) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final raw = (value ?? _pairingController.text).trim();
    if (raw.isEmpty) return;
    try {
      final connection = MediaHubConnection.fromPairingUri(Uri.parse(raw));
      await _connectTo(connection);
    } catch (error) {
      if (mounted) setState(() => _error = '配对信息无效：$error');
    }
  }

  Future<void> _connectTo(
    MediaHubConnection connection, {
    bool quiet = false,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _client.connectTo(connection);
      await _connectionStore.saveConnection(connection);
      final tracks = await _client.fetchTracks();
      if (!mounted) return;
      setState(() {
        _savedConnection = connection;
        _tracks = tracks;
      });
      await _syncDownloadedState();
      final queueState = _transferQueue.currentState;
      if (queueState.isPaused &&
          queueState.pauseReason?.contains('尚未连接') == true) {
        unawaited(_transferQueue.resume());
      } else {
        unawaited(_transferQueue.processPending());
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = quiet ? '上次桌面端暂时无法连接，可以重试或重新扫码。' : '无法连接桌面端：$error';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadTracks() async {
    if (_busy || !_client.isConnected) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final tracks = await _client.fetchTracks();
      if (!mounted) return;
      setState(() => _tracks = tracks);
      await _syncDownloadedState();
    } catch (error) {
      if (mounted) setState(() => _error = '刷新音乐库失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _syncDownloadedState() async {
    final entries = await _localLibrary.getAll();
    if (!mounted) return;
    final next = <String, LocalMediaLibraryEntry>{};
    for (final track in _tracks) {
      for (final entry in entries) {
        if (!entry.isMissing &&
            remoteTrackMatchesDownloadedEntry(track, entry)) {
          next[track.id] = entry;
          break;
        }
      }
    }
    setState(() {
      _downloaded
        ..clear()
        ..addAll(next);
    });
  }

  Future<void> _disconnect({bool forget = false}) async {
    if (_playbackSession.currentState.currentItem?.isRemoteStream == true) {
      await _playbackSession.clearQueue(keepCurrent: false);
    }
    await _client.disconnect();
    if (forget) await _connectionStore.clear();
    if (!mounted) return;
    setState(() {
      _tracks = const <RemoteAudioTrack>[];
      _downloaded.clear();
      _error = null;
      if (forget) {
        _savedConnection = null;
        _pairingController.clear();
      }
    });
  }

  Uri? _remoteArtwork(RemoteAudioTrack track) =>
      remoteArtworkUriFor(_client, track);

  PlaybackItem _itemFor(RemoteAudioTrack track) {
    final local = _downloaded[track.id];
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
    final artworkUri = _remoteArtwork(track);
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

  Future<void> _play(RemoteAudioTrack track) async {
    final visible = _visibleTracks;
    final index = visible.indexWhere((candidate) => candidate.id == track.id);
    if (index < 0) return;
    try {
      await _playbackSession.setQueue(
        visible.map(_itemFor).toList(growable: false),
        startIndex: index,
      );
    } catch (error) {
      if (mounted) setState(() => _error = '播放失败：$error');
    }
  }

  Future<void> _playAll() async {
    final visible = _visibleTracks;
    if (visible.isEmpty) return;
    try {
      await _playbackSession.setQueue(
        visible.map(_itemFor).toList(growable: false),
        startIndex: 0,
      );
    } catch (error) {
      if (mounted) setState(() => _error = '播放失败：$error');
    }
  }

  MediaTransferQueueItem? _queueItemFor(RemoteAudioTrack track) {
    final items = _transferQueue.currentState.items;
    for (var i = items.length - 1; i >= 0; i--) {
      final item = items[i];
      if (item.direction == MediaTransferDirection.downloadFromDesktop &&
          item.remoteTrack?.id == track.id) {
        return item;
      }
    }
    return null;
  }

  Future<void> _download(RemoteAudioTrack track) async {
    if (_downloaded.containsKey(track.id)) return;
    setState(() => _error = null);
    try {
      final existing = _queueItemFor(track);
      if (existing?.status == MediaTransferQueueStatus.completed) {
        await _transferQueue.remove(existing!.id);
      } else if (existing?.status == MediaTransferQueueStatus.failed) {
        await _transferQueue.retry(existing!.id);
        _showMessage('已重新加入下载队列');
        return;
      } else if (existing?.status == MediaTransferQueueStatus.queued ||
          existing?.status == MediaTransferQueueStatus.transferring) {
        return;
      }
      if (!mounted) return;
      final options = await promptRemoteDownloadOptions(context, [track]);
      if (options == null || !mounted) return;
      await _transferQueue.enqueueDownloads(
        <RemoteAudioTrack>[track],
        includeLyrics: options.includeLyrics,
        includeArtwork: options.includeArtwork,
      );
      _showMessage('“${track.title}”已加入下载队列');
    } catch (error) {
      if (mounted) setState(() => _error = '加入下载队列失败：$error');
    }
  }

  void _enterSelection([RemoteAudioTrack? initial]) {
    setState(() {
      _selectionMode = true;
      if (initial != null) {
        _selectedTrackIds.add(initial.id);
      }
    });
  }

  void _exitSelection() {
    setState(() {
      _selectionMode = false;
      _selectedTrackIds.clear();
    });
  }

  void _toggleTrackSelection(String trackId) {
    setState(() {
      if (!_selectedTrackIds.remove(trackId)) {
        _selectedTrackIds.add(trackId);
      }
    });
  }

  void _selectAllUndownloaded(List<RemoteAudioTrack> visible) {
    setState(() {
      _selectionMode = true;
      for (final track in visible) {
        if (!_downloaded.containsKey(track.id)) {
          _selectedTrackIds.add(track.id);
        }
      }
    });
  }

  Future<void> _downloadBatch(List<RemoteAudioTrack> tracks) async {
    final pending = <RemoteAudioTrack>[];
    for (final track in tracks) {
      if (_downloaded.containsKey(track.id)) continue;
      final existing = _queueItemFor(track);
      if (existing?.status == MediaTransferQueueStatus.queued ||
          existing?.status == MediaTransferQueueStatus.transferring) {
        continue;
      }
      if (existing?.status == MediaTransferQueueStatus.completed) {
        await _transferQueue.remove(existing!.id);
      }
      pending.add(track);
    }

    if (pending.isEmpty) {
      _showMessage('所选歌曲均已下载或正在队列中');
      if (_selectionMode) _exitSelection();
      return;
    }

    setState(() => _error = null);
    try {
      if (!mounted) return;
      final options = await promptRemoteDownloadOptions(context, pending);
      if (options == null || !mounted) return;
      await _transferQueue.enqueueDownloads(
        pending,
        includeLyrics: options.includeLyrics,
        includeArtwork: options.includeArtwork,
      );
      await _transferQueue.resume();
      if (mounted && _selectionMode) _exitSelection();
      _showMessage('已将 ${pending.length} 首歌曲加入离线下载队列');
    } catch (error) {
      if (mounted) setState(() => _error = '批量加入下载队列失败：$error');
    }
  }

  Future<void> _playSelected(List<RemoteAudioTrack> visible) async {
    final selected = visible
        .where((track) => _selectedTrackIds.contains(track.id))
        .toList(growable: false);
    if (selected.isEmpty) return;
    try {
      await _playbackSession.setQueue(
        selected.map(_itemFor).toList(growable: false),
        startIndex: 0,
      );
      if (mounted) _exitSelection();
    } catch (error) {
      if (mounted) setState(() => _error = '播放失败：$error');
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final connection = _client.currentConnection;
    final visible = _visibleTracks;
    final selectedTracks = visible
        .where((track) => _selectedTrackIds.contains(track.id))
        .toList(growable: false);
    final selectedPendingCount = selectedTracks
        .where((track) => !_downloaded.containsKey(track.id))
        .length;

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: _selectionMode
            ? IconButton(
                tooltip: '取消多选',
                onPressed: _exitSelection,
                icon: const Icon(Icons.close_rounded),
              )
            : (Navigator.of(context).canPop() ? const BackButton() : null),
        backgroundColor: AppColors.bgBase,
        title: Text(
          _selectionMode ? '已选 ${_selectedTrackIds.length} 首' : '桌面音乐库',
        ),
        actions: [
          if (_client.isConnected && _selectionMode) ...[
            TextButton(
              onPressed: () => _selectAllUndownloaded(visible),
              child: const Text('全选未下载'),
            ),
            if (_selectedTrackIds.isNotEmpty)
              TextButton(
                onPressed: () => setState(_selectedTrackIds.clear),
                child: const Text('清空'),
              ),
          ] else ...[
            if (_client.isConnected && _tracks.isNotEmpty)
              IconButton(
                tooltip: '多选批量下载',
                onPressed: _busy ? null : () => _enterSelection(),
                icon: const Icon(Icons.checklist_rounded),
              ),
            if (_client.isConnected)
              IconButton(
                tooltip: '刷新',
                onPressed: _busy ? null : _loadTracks,
                icon: const Icon(Icons.refresh_rounded),
              ),
            if (_client.isConnected)
              PopupMenuButton<String>(
                onSelected: (value) {
                  if (value == 'download_all') {
                    unawaited(_downloadBatch(visible));
                  }
                  if (value == 'disconnect') unawaited(_disconnect());
                  if (value == 'forget') unawaited(_disconnect(forget: true));
                },
                itemBuilder: (_) => const <PopupMenuEntry<String>>[
                  PopupMenuItem(
                    value: 'download_all',
                    child: Text('下载当前列表全部未下载'),
                  ),
                  PopupMenuItem(value: 'disconnect', child: Text('断开连接')),
                  PopupMenuItem(value: 'forget', child: Text('忘记此桌面端')),
                ],
              ),
          ],
        ],
      ),
      bottomNavigationBar: _client.isConnected && _selectionMode
          ? SafeArea(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
                decoration: BoxDecoration(
                  color: AppColors.bgElevated,
                  border: Border(top: BorderSide(color: AppColors.borderMuted)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: selectedPendingCount == 0
                            ? null
                            : () => _downloadBatch(selectedTracks),
                        icon: const Icon(Icons.download_for_offline_rounded),
                        label: Text(
                          selectedPendingCount == 0
                              ? '所选已下载'
                              : '批量下载 ($selectedPendingCount)',
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    OutlinedButton.icon(
                      onPressed: selectedTracks.isEmpty
                          ? null
                          : () => _playSelected(visible),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('播放'),
                    ),
                  ],
                ),
              ),
            )
          : null,
      body: SafeArea(
        child: connection == null || !_client.isConnected
            ? _buildConnectState()
            : _buildLibrary(connection),
      ),
    );
  }

  Widget _buildConnectState() {
    final layout = AppResponsive.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () => FocusScope.of(context).unfocus(),
      child: Center(
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: EdgeInsets.all(layout.pageGutter),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Container(
              padding: const EdgeInsets.all(AppSpacing.lg),
              decoration: BoxDecoration(
                color: AppColors.bgElevated,
                borderRadius: BorderRadius.circular(AppSpacing.radiusLarge),
                border: Border.all(color: AppColors.borderMuted),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(
                    Icons.devices_rounded,
                    size: 54,
                    color: AppColors.accent,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    '连接你的桌面音乐库',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    '同一 Wi-Fi 或手机开热点连电脑即可零流量高速互传；配对过一次后换 IP 会自动局域网重连。',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  FilledButton.icon(
                    onPressed: _busy ? null : _scan,
                    icon: const Icon(Icons.qr_code_scanner_rounded),
                    label: const Text('扫描桌面二维码'),
                  ),
                  if (_savedConnection != null) ...[
                    const SizedBox(height: AppSpacing.sm),
                    OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _connectTo(_savedConnection!),
                      icon: const Icon(Icons.history_rounded),
                      label: Text('重新连接 ${_savedConnection!.host}'),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.lg),
                  Text(
                    '或输入 6 位配对码',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  TextField(
                    controller: _pairingCodeController,
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _connectWithCode(),
                    onTapOutside: (_) => FocusScope.of(context).unfocus(),
                    maxLength: 6,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      letterSpacing: 8,
                      fontWeight: FontWeight.w800,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: InputDecoration(
                      counterText: '',
                      hintText: '000000',
                      prefixIcon: const Icon(Icons.pin_rounded),
                      suffixIcon: IconButton(
                        tooltip: '收起键盘',
                        onPressed: () => FocusScope.of(context).unfocus(),
                        icon: const Icon(Icons.keyboard_hide_rounded),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  FilledButton.tonalIcon(
                    onPressed: _busy ? null : _connectWithCode,
                    icon: _busy
                        ? const AppButtonSpinner()
                        : const Icon(Icons.verified_user_outlined),
                    label: Text(_busy ? '连接中…' : '使用 6 位配对码连接'),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: AppSpacing.sm),
                    TransferErrorBanner(
                      message: _error!,
                      onDismiss: _dismissError,
                    ),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  Theme(
                    data: Theme.of(
                      context,
                    ).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      childrenPadding: const EdgeInsets.only(
                        top: AppSpacing.xs,
                      ),
                      title: Text(
                        '手动粘贴完整配对链接',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                      children: [
                        TextField(
                          controller: _pairingController,
                          minLines: 1,
                          maxLines: 3,
                          autocorrect: false,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _connectRaw(),
                          onTapOutside: (_) => FocusScope.of(context).unfocus(),
                          decoration: InputDecoration(
                            labelText: '配对信息',
                            suffixIcon: IconButton(
                              tooltip: '粘贴',
                              onPressed: _paste,
                              icon: const Icon(Icons.content_paste_rounded),
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: _busy ? null : _connectRaw,
                            icon: _busy
                                ? const AppButtonSpinner()
                                : const Icon(Icons.link_rounded),
                            label: Text(_busy ? '连接中…' : '使用配对信息连接'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLibrary(MediaHubConnection connection) {
    final layout = AppResponsive.of(context);
    final visible = _visibleTracks;

    return RefreshIndicator(
      onRefresh: _loadTracks,
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          layout.pageGutter,
          layout.pageGutter,
          layout.pageGutter,
          AppSpacing.xl,
        ),
        children: [
          Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              gradient: AppColors.cardGradient,
              borderRadius: BorderRadius.circular(AppSpacing.radiusLarge),
              border: Border.all(color: AppColors.borderMuted),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: AppSpacing.avatarRadius,
                  backgroundColor: AppColors.bgHighlight,
                  child: Icon(Icons.computer_rounded, color: AppColors.accent),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        connection.host,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                      Text(
                        '${_tracks.length} 首歌曲 · ${_downloaded.length} 首已下载',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: AppColors.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
                FilledButton.tonalIcon(
                  onPressed: visible.isEmpty ? null : _playAll,
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('播放'),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          TextField(
            controller: _searchController,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: '搜索歌曲、艺人或专辑',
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
          const SizedBox(height: AppSpacing.sm),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                ChoiceChip(
                  label: const Text('全部'),
                  selected: _filter == _RemoteLibraryFilter.all,
                  onSelected: (_) =>
                      setState(() => _filter = _RemoteLibraryFilter.all),
                ),
                const SizedBox(width: AppSpacing.sm),
                ChoiceChip(
                  label: const Text('已下载'),
                  selected: _filter == _RemoteLibraryFilter.downloaded,
                  onSelected: (_) =>
                      setState(() => _filter = _RemoteLibraryFilter.downloaded),
                ),
                const SizedBox(width: AppSpacing.sm),
                ChoiceChip(
                  label: const Text('有歌词'),
                  selected: _filter == _RemoteLibraryFilter.lyrics,
                  onSelected: (_) =>
                      setState(() => _filter = _RemoteLibraryFilter.lyrics),
                ),
              ],
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: AppSpacing.sm),
            TransferErrorBanner(message: _error!, onDismiss: _dismissError),
          ],
          const SizedBox(height: AppSpacing.md),
          if (_busy && _tracks.isEmpty)
            const TransferListLoading(message: TransferListText.libraryLoading)
          else if (visible.isEmpty)
            TransferEmptyResult(
              icon: Icons.library_music_outlined,
              noun: '歌曲',
              emptyTitle: TransferListText.libraryEmptyTitle,
              emptyMessage: TransferListText.libraryEmptyMessage,
              query: _searchController.text,
              onClearSearch: _searchController.clear,
              filteredTitle: switch (_filter) {
                _RemoteLibraryFilter.all => null,
                _RemoteLibraryFilter.downloaded =>
                  TransferListText.downloadedFilterTitle,
                _RemoteLibraryFilter.lyrics =>
                  TransferListText.lyricsFilterTitle,
              },
              onShowAll: () =>
                  setState(() => _filter = _RemoteLibraryFilter.all),
            )
          else
            for (final track in visible) ...[
              _RemoteTrackTile(
                track: track,
                client: _client,
                localEntry: _downloaded[track.id],
                queueItem: _queueItemFor(track),
                selectionMode: _selectionMode,
                selected: _selectedTrackIds.contains(track.id),
                onPlay: () => _play(track),
                onDownload: () => _download(track),
                onToggleSelect: () => _toggleTrackSelection(track.id),
                onLongPress: () => _enterSelection(track),
              ),
              const SizedBox(height: AppSpacing.xs),
            ],
        ],
      ),
    );
  }
}

class _RemoteTrackTile extends StatelessWidget {
  final RemoteAudioTrack track;
  final MediaHubClientService client;
  final LocalMediaLibraryEntry? localEntry;
  final MediaTransferQueueItem? queueItem;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onPlay;
  final VoidCallback onDownload;
  final VoidCallback onToggleSelect;
  final VoidCallback onLongPress;

  const _RemoteTrackTile({
    required this.track,
    required this.client,
    required this.localEntry,
    required this.queueItem,
    required this.selectionMode,
    required this.selected,
    required this.onPlay,
    required this.onDownload,
    required this.onToggleSelect,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final download = RemoteTrackDownload.resolve(
      downloaded: localEntry != null,
      queueItem: queueItem,
    );

    return AppSongRow(
      card: true,
      title: track.title,
      subtitle: <String>[
        if (track.artist?.trim().isNotEmpty == true) track.artist!.trim(),
        if (track.album?.trim().isNotEmpty == true) track.album!.trim(),
        track.format.toUpperCase(),
      ].join(' · '),
      artwork: RemoteMediaArtwork(
        track: track,
        client: client,
        localPath: localEntry?.embeddedArtworkPath,
      ),
      badges: [
        if (localEntry != null)
          AppSongRowBadge(
            icon: Icons.offline_pin_rounded,
            color: AppColors.vinylAccent,
          ),
        if (track.hasLyrics) const AppSongRowBadge(icon: Icons.lyrics_rounded),
      ],
      showProgress: download.showsProgress,
      progress: download.progressValue,
      notice: download.notice,
      noticeIsError: download.noticeIsError,
      onTap: selectionMode ? onToggleSelect : onPlay,
      onLongPress: selectionMode ? onToggleSelect : onLongPress,
      semanticLabel: RemoteLibrarySemantics.trackTile(
        title: track.title,
        artist: track.artist?.trim(),
        album: track.album?.trim(),
        format: track.format,
        hasLyrics: track.hasLyrics,
        state: download.state,
        fraction: download.fraction,
        error: download.error,
      ),
      semanticHint: selectionMode
          ? (selected ? '取消勾选' : '勾选以批量下载')
          : RemoteLibrarySemantics.playHint,
      semanticActions: {
        download.tooltip: download.canDownload ? onDownload : null,
      },
      trailing: selectionMode
          ? Checkbox(value: selected, onChanged: (_) => onToggleSelect())
          : IconButton(
              tooltip: download.tooltip,
              onPressed: download.canDownload ? onDownload : null,
              icon: download.showsSpinner
                  ? const AppButtonSpinner(size: 20)
                  : Icon(download.icon),
            ),
    );
  }
}
