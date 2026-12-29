import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../../core/audio/audio_file_integrity_validator.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../player/domain/repositories/local_media_library_repository.dart';
import '../../domain/services/collector_wishlist_store.dart';
import '../../domain/services/music_resource_provider.dart';
import '../../domain/services/playlist_auto_download_service.dart';
import '../../domain/services/playlist_import_parser.dart';

/// Modal sheet for importing external playlists (MusicFree JSON, M3U/M3U8,
/// CSV/TSV, or plain-text tracklists) and automatically downloading matched
/// open-archive audio to the local library with niche-music alias expansion,
/// multi-source fallback, edition conflict review, and Wishlist handoff.
class PlaylistAutoDownloadSheet extends StatefulWidget {
  final List<MusicResourceProvider> providers;
  final LocalMediaLibraryRepository localLibrary;
  final CollectorWishlistStore? wishlistStore;
  final PlaylistAutoDownloadService? serviceOverride;

  const PlaylistAutoDownloadSheet({
    super.key,
    required this.providers,
    required this.localLibrary,
    this.wishlistStore,
    this.serviceOverride,
  });

  @override
  State<PlaylistAutoDownloadSheet> createState() =>
      _PlaylistAutoDownloadSheetState();
}

class _PlaylistAutoDownloadSheetState extends State<PlaylistAutoDownloadSheet> {
  final TextEditingController _inputController = TextEditingController();

  PlaylistDownloadCancellationToken? _cancellationToken;
  PlaylistAutoDownloadProgress? _progress;
  int _totalTracks = 0;
  PlaylistAutoDownloadReport? _report;
  String? _statusMessage;
  String? _errorMessage;
  bool _running = false;
  bool _exportingWishlist = false;
  final Set<int> _downloadingReviewIndices = <int>{};

  @override
  void dispose() {
    _cancellationToken?.cancel();
    _inputController.dispose();
    super.dispose();
  }

  PlaylistAutoDownloadService _createService() {
    if (widget.serviceOverride != null) {
      return widget.serviceOverride!;
    }
    final downloadableProviders = widget.providers
        .where((p) => p.providerId != 'radio_browser')
        .toList(growable: false);
    return PlaylistAutoDownloadService(
      providers: downloadableProviders,
      fileValidator: const AudioFileIntegrityValidator(),
      localLibraryRepository: widget.localLibrary,
    );
  }

  Future<void> _pickFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const <String>[
          'json',
          'm3u',
          'm3u8',
          'csv',
          'tsv',
          'txt',
        ],
      );
      if (result == null || result.files.isEmpty) return;
      final path = result.files.single.path;
      if (path == null || path.isEmpty) return;
      final content = await File(path).readAsString();
      if (!mounted) return;
      _inputController.text = content;
      setState(() {
        _statusMessage = '已载入文件：${result.files.single.name}';
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = '读取歌单文件失败：$e';
      });
    }
  }

  Future<void> _startAutoDownload() async {
    final rawText = _inputController.text.trim();
    if (rawText.isEmpty) {
      setState(() => _errorMessage = '请先粘贴歌单内容或选择本地歌单文件。');
      return;
    }

    final playlist = PlaylistImportParser.parseAuto(rawText);
    if (playlist.tracks.isEmpty) {
      setState(() => _errorMessage = '未能从输入内容中解析出有效曲目。');
      return;
    }

    final token = PlaylistDownloadCancellationToken();
    setState(() {
      _running = true;
      _cancellationToken = token;
      _progress = null;
      _totalTracks = playlist.tracks.length;
      _report = null;
      _errorMessage = null;
      _statusMessage =
          '已解析 ${playlist.tracks.length} 首曲目（${playlist.format.name}），开始跨源检索与自动下载…';
    });

    try {
      final localLibraryEntries = await widget.localLibrary.getAll();
      final service = _createService();
      final report = await service.run(
        playlist: playlist,
        localLibrary: localLibraryEntries,
        cancellationToken: token,
        onProgress: (p) {
          if (!mounted) return;
          setState(() => _progress = p);
        },
      );

      final downloadedPaths = report.items
          .where(
            (i) =>
                i.status == PlaylistDownloadItemStatus.downloaded &&
                i.localPath != null &&
                i.localPath!.isNotEmpty,
          )
          .map((i) => i.localPath!)
          .toList(growable: false);

      if (downloadedPaths.isNotEmpty) {
        await widget.localLibrary.addPaths(downloadedPaths);
      }

      if (!mounted) return;
      setState(() {
        _running = false;
        _report = report;
        _cancellationToken = null;
        _statusMessage = report.cancelled
            ? '任务已停止：已下载 ${report.downloadedCount} 首，本地已有 ${report.alreadyOwnedCount} 首。'
            : '完成：自动下载 ${report.downloadedCount} 首，本地已有 ${report.alreadyOwnedCount} 首，待确认 ${report.needsReviewCount} 首，待补源 ${report.wishlistCount} 首。';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _cancellationToken = null;
        _errorMessage = '自动下载过程异常：$e';
      });
    }
  }

  void _cancelRun() {
    _cancellationToken?.cancel();
    setState(() {
      _statusMessage = '正在停止当前下载任务…';
    });
  }

  Future<void> _approveReviewCandidate(
    int itemIndex,
    ScoredTrackCandidate candidate,
  ) async {
    final report = _report;
    if (report == null) return;
    setState(() {
      _downloadingReviewIndices.add(itemIndex);
      _errorMessage = null;
    });
    try {
      final localPath = await candidate.provider.downloadTrack(
        track: candidate.track,
      );
      await widget.localLibrary.addPaths(<String>[localPath]);
      if (!mounted) return;
      final updatedItems = List<PlaylistDownloadItemResult>.of(report.items);
      final oldItem = updatedItems[itemIndex];
      updatedItems[itemIndex] = PlaylistDownloadItemResult(
        spec: oldItem.spec,
        status: PlaylistDownloadItemStatus.downloaded,
        localPath: localPath,
        usedProviderId: candidate.provider.providerId,
        candidates: oldItem.candidates,
        reason: '人工确认后已下载并入库',
      );
      setState(() {
        _report = PlaylistAutoDownloadReport(
          playlistName: report.playlistName,
          items: List<PlaylistDownloadItemResult>.unmodifiable(updatedItems),
          cancelled: report.cancelled,
        );
        _downloadingReviewIndices.remove(itemIndex);
        _statusMessage = '已确认下载：${oldItem.spec.displayLabel}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloadingReviewIndices.remove(itemIndex);
        _errorMessage = '手动确认下载失败：$e';
      });
    }
  }

  Future<void> _exportUnmatchedToWishlist() async {
    final store = widget.wishlistStore;
    final report = _report;
    if (store == null || report == null) return;
    final unmatched = report.items
        .where((i) => i.status == PlaylistDownloadItemStatus.unmatchedWishlist)
        .toList(growable: false);
    if (unmatched.isEmpty) return;

    setState(() {
      _exportingWishlist = true;
      _errorMessage = null;
    });
    try {
      final lines = unmatched.map((i) => i.spec.displayLabel).join('\n');
      await store.importText(lines, sourceName: 'playlist-auto-download');
      if (!mounted) return;
      setState(() {
        _exportingWishlist = false;
        _statusMessage = '已将 ${unmatched.length} 首冷门待补源曲目加入收藏清单 (Wishlist)。';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _exportingWishlist = false;
        _errorMessage = '导入收藏清单失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    final progress = _progress;
    final completed = progress?.completed ?? 0;
    final total = progress?.total ?? _totalTracks;
    final fraction = total > 0 ? completed / total : null;

    return DraggableScrollableSheet(
      initialChildSize: 0.88,
      minChildSize: 0.55,
      maxChildSize: 0.96,
      expand: false,
      builder: (context, scrollController) {
        return Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.download_for_offline_rounded,
                    color: AppColors.accent,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      '导入歌单自动下载（冷门/跨语种增强）',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '支持 MusicFree JSON、M3U/M3U8、CSV/TSV 或纯文本（艺人 - 歌名）。自动执行日文/罗马音别名扩展、本地曲库去重、多开放源换源下载及冷门曲目 Wishlist 兜底。',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
              ),
              const SizedBox(height: AppSpacing.sm),
              TextField(
                controller: _inputController,
                enabled: !_running,
                maxLines: 5,
                decoration: InputDecoration(
                  hintText:
                      '粘贴歌单文本、M3U8 或 MusicFree JSON…\n示例：\n裸のラリーズ - Night of the Assassins\n非常階段 - King of Noise\nCan - Paperhouse',
                  border: const OutlineInputBorder(),
                  filled: true,
                  fillColor: AppColors.bgBase,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: [
                  OutlinedButton.icon(
                    onPressed: _running ? null : _pickFile,
                    icon: const Icon(Icons.upload_file_rounded, size: 18),
                    label: const Text('选择歌单文件'),
                  ),
                  FilledButton.icon(
                    onPressed: _running ? null : _startAutoDownload,
                    icon: const Icon(Icons.bolt_rounded, size: 18),
                    label: const Text('解析并自动下载'),
                  ),
                  if (_running)
                    OutlinedButton.icon(
                      onPressed: _cancelRun,
                      icon: const Icon(Icons.stop_circle_outlined, size: 18),
                      label: const Text('停止'),
                    ),
                  if (report != null &&
                      report.wishlistCount > 0 &&
                      widget.wishlistStore != null)
                    OutlinedButton.icon(
                      onPressed: _exportingWishlist
                          ? null
                          : _exportUnmatchedToWishlist,
                      icon: const Icon(Icons.playlist_add_rounded, size: 18),
                      label: Text('转入 Wishlist (${report.wishlistCount})'),
                    ),
                ],
              ),
              if (_running) ...[
                const SizedBox(height: AppSpacing.sm),
                LinearProgressIndicator(value: fraction),
                const SizedBox(height: 4),
                Text(
                  '进度：$completed/$total'
                  '${progress != null ? ' · ${progress.latestItem.spec.displayLabel}' : ''}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
              if (_statusMessage != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  _statusMessage!,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: AppColors.accent),
                ),
              ],
              if (_errorMessage != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  _errorMessage!,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: AppColors.errorText),
                ),
              ],
              const SizedBox(height: AppSpacing.sm),
              if (report != null)
                Expanded(
                  child: ListView.separated(
                    controller: scrollController,
                    itemCount: report.items.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final item = report.items[index];
                      return _buildResultTile(context, index, item);
                    },
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildResultTile(
    BuildContext context,
    int index,
    PlaylistDownloadItemResult item,
  ) {
    final (IconData icon, Color color, String badge) = switch (item.status) {
      PlaylistDownloadItemStatus.downloaded => (
        Icons.check_circle_rounded,
        AppColors.success,
        '已下载',
      ),
      PlaylistDownloadItemStatus.alreadyOwned => (
        Icons.library_music_rounded,
        AppColors.info,
        '本地已有',
      ),
      PlaylistDownloadItemStatus.needsReview => (
        Icons.help_outline_rounded,
        AppColors.warning,
        '待确认',
      ),
      PlaylistDownloadItemStatus.unmatchedWishlist => (
        Icons.bookmark_add_outlined,
        AppColors.accent,
        '待补源',
      ),
      PlaylistDownloadItemStatus.failed => (
        Icons.error_outline_rounded,
        AppColors.errorText,
        '失败',
      ),
      PlaylistDownloadItemStatus.cancelled => (
        Icons.cancel_outlined,
        AppColors.textTertiary,
        '已取消',
      ),
    };

    final topCandidate = item.candidates.isNotEmpty
        ? item.candidates.first
        : null;
    final isDownloadingReview = _downloadingReviewIndices.contains(index);

    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: color, size: 20),
      title: Text(
        item.spec.displayLabel,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        item.status == PlaylistDownloadItemStatus.downloaded
            ? '来源：${item.usedProviderId ?? '-'} · ${item.localPath ?? ''}'
            : (item.reason ?? badge),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
      ),
      trailing:
          item.status == PlaylistDownloadItemStatus.needsReview &&
              topCandidate != null
          ? TextButton(
              onPressed: isDownloadingReview
                  ? null
                  : () => _approveReviewCandidate(index, topCandidate),
              child: Text(
                isDownloadingReview
                    ? '下载中…'
                    : '确认下载 (${(topCandidate.score * 100).round()}%)',
              ),
            )
          : Text(
              badge,
              style: Theme.of(
                context,
              ).textTheme.labelSmall?.copyWith(color: color),
            ),
    );
  }
}
