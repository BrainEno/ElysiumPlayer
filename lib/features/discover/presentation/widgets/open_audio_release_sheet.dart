import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_button_spinner.dart';
import '../../../player/domain/repositories/local_media_library_repository.dart';
import '../../../player/domain/services/playback_session_service.dart';
import '../../../project/domain/models/audio_asset.dart';
import '../../domain/models/open_audio_models.dart';
import '../../domain/services/open_audio_discovery_service.dart';

class OpenAudioReleaseSheet extends StatefulWidget {
  final OpenAudioRelease release;
  final OpenAudioDiscoveryService discoveryService;
  final LocalMediaLibraryRepository localLibrary;
  final PlaybackSessionService playbackSession;

  const OpenAudioReleaseSheet({
    super.key,
    required this.release,
    required this.discoveryService,
    required this.localLibrary,
    required this.playbackSession,
  });

  @override
  State<OpenAudioReleaseSheet> createState() => _OpenAudioReleaseSheetState();
}

class _OpenAudioReleaseSheetState extends State<OpenAudioReleaseSheet> {
  List<OpenAudioTrack> _tracks = const <OpenAudioTrack>[];
  String _formatFilter = 'all';
  bool _loading = true;
  bool _batchDownloading = false;
  String? _error;

  final Map<String, double> _progressByTrackId = <String, double>{};
  final Map<String, String> _downloadedPathByTrackId = <String, String>{};
  final Set<String> _downloadingIds = <String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_loadTracks());
  }

  Future<void> _loadTracks() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final tracks = await widget.discoveryService.fetchReleaseTracks(
        widget.release,
      );
      if (!mounted) return;
      final existingDownloaded = await _matchExistingLibraryTracks(tracks);
      if (!mounted) return;
      final formats = tracks.map((t) => t.format).toSet();
      setState(() {
        _tracks = tracks;
        _downloadedPathByTrackId.addAll(existingDownloaded);
        if (formats.contains('mp3') && formats.length > 1) {
          _formatFilter = 'mp3';
        }
      });
    } catch (error) {
      if (mounted) setState(() => _error = '读取曲目列表失败：$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<Map<String, String>> _matchExistingLibraryTracks(
    List<OpenAudioTrack> tracks,
  ) async {
    try {
      final entries = await widget.localLibrary.getAll();
      final releaseSegment = widget.release.id
          .replaceAll(RegExp(r'[^a-zA-Z0-9._-]+'), '_')
          .toLowerCase();
      final matched = <String, String>{};
      for (final track in tracks) {
        final leaf = track.fileName.split('/').last.toLowerCase();
        for (final entry in entries) {
          if (entry.isMissing) continue;
          final normalized = entry.sourcePath
              .replaceAll('\\', '/')
              .toLowerCase();
          if (normalized.contains('/$releaseSegment/') &&
              normalized.endsWith('/$leaf')) {
            matched[track.id] = entry.sourcePath;
            break;
          }
        }
      }
      return matched;
    } catch (_) {
      // Best-effort offline badge lookup; failure only means tracks remain
      // downloadable without pre-marking offline icons.
      return const <String, String>{};
    }
  }

  List<String> get _availableFormats {
    final formats = _tracks.map((t) => t.format).toSet().toList()..sort();
    return formats;
  }

  List<OpenAudioTrack> get _visibleTracks {
    if (_formatFilter == 'all') return _tracks;
    return _tracks
        .where((track) => track.format == _formatFilter)
        .toList(growable: false);
  }

  PlaybackItem _playbackItemFor(OpenAudioTrack track) {
    final localPath = _downloadedPathByTrackId[track.id];
    if (localPath != null) {
      return PlaybackItem(
        id: 'local:$localPath',
        title: track.title,
        artist: track.artist,
        audioAsset: AudioAsset(
          originalPath: localPath,
          format: track.format,
          duration: track.duration,
          metadata: <String, dynamic>{
            'source': 'internet-archive',
            'releaseId': track.releaseId,
            if (track.album != null) 'album': track.album,
          },
        ),
      );
    }

    return PlaybackItem(
      id: 'open:${track.id}',
      title: track.title,
      artist: track.artist,
      streamUri: track.downloadUri,
      audioAsset: AudioAsset(
        originalPath: track.downloadUri.toString(),
        format: track.format,
        duration: track.duration,
        metadata: <String, dynamic>{
          'source': 'internet-archive-stream',
          'releaseId': track.releaseId,
          if (track.album != null) 'album': track.album,
          if (widget.release.artworkUri != null)
            'remoteArtworkUri': widget.release.artworkUri.toString(),
        },
      ),
    );
  }

  Future<void> _playTracks(
    List<OpenAudioTrack> tracks, {
    OpenAudioTrack? start,
  }) async {
    if (tracks.isEmpty) return;
    final rawIndex = start == null
        ? 0
        : tracks.indexWhere((t) => t.id == start.id);
    final startIndex = rawIndex < 0 ? 0 : rawIndex;
    try {
      await widget.playbackSession.setQueue(
        tracks.map(_playbackItemFor).toList(growable: false),
        startIndex: startIndex,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('正在播放：${tracks[startIndex].title}')),
        );
      }
    } catch (error) {
      if (mounted) setState(() => _error = '试听失败：$error');
    }
  }

  Future<bool> _downloadSingle(OpenAudioTrack track) async {
    if (_downloadingIds.contains(track.id) ||
        _downloadedPathByTrackId.containsKey(track.id)) {
      return true;
    }
    setState(() {
      _downloadingIds.add(track.id);
      _progressByTrackId[track.id] = 0.0;
      _error = null;
    });
    try {
      final savedPath = await widget.discoveryService.downloadTrack(
        track: track,
        onProgress: (received, total) {
          if (!mounted) return;
          if (total != null && total > 0) {
            setState(() {
              _progressByTrackId[track.id] = (received / total)
                  .clamp(0.0, 1.0)
                  .toDouble();
            });
          }
        },
      );
      await widget.localLibrary.addPaths(<String>[savedPath]);
      if (mounted) {
        setState(() {
          _downloadedPathByTrackId[track.id] = savedPath;
          _progressByTrackId[track.id] = 1.0;
        });
      }
      return true;
    } catch (error) {
      if (mounted) setState(() => _error = '下载“${track.title}”失败：$error');
      return false;
    } finally {
      if (mounted) setState(() => _downloadingIds.remove(track.id));
    }
  }

  Future<void> _downloadAllVisible() async {
    if (_batchDownloading) return;
    final pending = _visibleTracks
        .where((t) => !_downloadedPathByTrackId.containsKey(t.id))
        .toList(growable: false);
    if (pending.isEmpty) return;

    setState(() => _batchDownloading = true);
    var succeeded = 0;
    try {
      for (final track in pending) {
        if (!mounted) break;
        if (await _downloadSingle(track)) succeeded++;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已下载 $succeeded / ${pending.length} 首并自动加入本地音乐库'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _batchDownloading = false);
    }
  }

  String _formatBytes(int? bytes) {
    if (bytes == null || bytes <= 0) return '';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  String _formatDuration(Duration? duration) {
    if (duration == null) return '';
    final mins = duration.inMinutes;
    final secs = (duration.inSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visibleTracks;
    final formats = _availableFormats;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.82,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (context, controller) {
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.md,
                AppSpacing.md,
                AppSpacing.sm,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.release.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.w900),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          <String>[
                            if (widget.release.creator != null)
                              widget.release.creator!,
                            if (widget.release.year != null)
                              widget.release.year!,
                            widget.release.sourceName,
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: AppColors.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            if (!_loading && visible.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _batchDownloading
                            ? null
                            : _downloadAllVisible,
                        icon: _batchDownloading
                            ? const AppButtonSpinner(size: 16)
                            : const Icon(Icons.download_for_offline_rounded),
                        label: Text(
                          _batchDownloading
                              ? '正在批量下载…'
                              : '批量下载 (${visible.length} 首)',
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    FilledButton.tonalIcon(
                      onPressed: () => _playTracks(visible),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('试听'),
                    ),
                  ],
                ),
              ),
            if (formats.length > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.sm,
                  AppSpacing.md,
                  0,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        ChoiceChip(
                          label: Text('全部 (${_tracks.length})'),
                          selected: _formatFilter == 'all',
                          onSelected: (_) =>
                              setState(() => _formatFilter = 'all'),
                        ),
                        for (final fmt in formats) ...[
                          const SizedBox(width: AppSpacing.xs),
                          ChoiceChip(
                            label: Text(fmt.toUpperCase()),
                            selected: _formatFilter == fmt,
                            onSelected: (_) =>
                                setState(() => _formatFilter = fmt),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Text(
                  _error!,
                  style: TextStyle(color: AppColors.errorText),
                ),
              ),
            const Divider(height: AppSpacing.md),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : visible.isEmpty
                  ? const Center(child: Text('该合集暂无可播放的 MP3 / FLAC / OGG 音频文件'))
                  : ListView.builder(
                      controller: controller,
                      itemCount: visible.length,
                      itemBuilder: (context, index) {
                        final track = visible[index];
                        final downloading = _downloadingIds.contains(track.id);
                        final downloaded = _downloadedPathByTrackId.containsKey(
                          track.id,
                        );
                        final progress = _progressByTrackId[track.id];
                        final meta = <String>[
                          track.format.toUpperCase(),
                          if (_formatDuration(track.duration).isNotEmpty)
                            _formatDuration(track.duration),
                          if (_formatBytes(track.sizeBytes).isNotEmpty)
                            _formatBytes(track.sizeBytes),
                        ].join(' · ');

                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ListTile(
                              onTap: () => _playTracks(visible, start: track),
                              leading: CircleAvatar(
                                backgroundColor: AppColors.bgHighlight,
                                child: Text(
                                  '${index + 1}',
                                  style: Theme.of(
                                    context,
                                  ).textTheme.labelMedium,
                                ),
                              ),
                              title: Text(
                                track.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                meta,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: downloaded
                                  ? Icon(
                                      Icons.offline_pin_rounded,
                                      color: AppColors.success,
                                    )
                                  : downloading
                                  ? const AppButtonSpinner(size: 20)
                                  : IconButton(
                                      tooltip: '下载到手机曲库',
                                      onPressed: () =>
                                          unawaited(_downloadSingle(track)),
                                      icon: const Icon(Icons.download_rounded),
                                    ),
                            ),
                            if (downloading)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: AppSpacing.md,
                                ),
                                child: LinearProgressIndicator(value: progress),
                              ),
                          ],
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}
