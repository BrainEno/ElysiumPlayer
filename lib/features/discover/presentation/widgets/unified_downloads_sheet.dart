import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../transfer/domain/models/unified_download_task.dart';
import '../../../transfer/domain/services/unified_download_manager.dart';

/// Unified Download Manager sheet displaying HTTP, Internet Archive,
/// cloud share, M3U, and BitTorrent/Magnet tasks with batch pause/resume,
/// retry, speed/ETA telemetry, and temporary `.part` cleanup.
class UnifiedDownloadsSheet extends StatelessWidget {
  final UnifiedDownloadManager manager;

  const UnifiedDownloadsSheet({super.key, required this.manager});

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  String _formatSpeed(double bytesPerSec) {
    if (bytesPerSec <= 0) return '';
    return '${_formatBytes(bytesPerSec.round())}/s';
  }

  String _formatEta(Duration? eta) {
    if (eta == null) return '';
    if (eta.inMinutes >= 1) {
      return '剩余 ${eta.inMinutes}m${eta.inSeconds % 60}s';
    }
    return '剩余 ${eta.inSeconds}s';
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.82,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (context, controller) {
        return StreamBuilder<List<UnifiedDownloadTask>>(
          stream: manager.tasksStream,
          initialData: manager.tasks,
          builder: (context, snapshot) {
            final tasks = snapshot.data ?? manager.tasks;
            final hasActive = tasks.any((t) => t.status.isActive);
            final hasPaused = tasks.any(
              (t) => t.status == UnifiedDownloadStatus.paused,
            );
            final hasFailed = tasks.any(
              (t) => t.status == UnifiedDownloadStatus.failed,
            );

            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    AppSpacing.md,
                    AppSpacing.md,
                    AppSpacing.xs,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '统一下载管理 (${tasks.length})',
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.w900),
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
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                  ),
                  child: Row(
                    children: [
                      if (hasActive) ...[
                        OutlinedButton.icon(
                          onPressed: () => unawaited(manager.pauseAll()),
                          icon: const Icon(Icons.pause_rounded, size: 18),
                          label: const Text('全部暂停'),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                      ],
                      if (hasPaused) ...[
                        OutlinedButton.icon(
                          onPressed: () => unawaited(manager.resumeAll()),
                          icon: const Icon(Icons.play_arrow_rounded, size: 18),
                          label: const Text('全部继续'),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                      ],
                      if (hasFailed) ...[
                        OutlinedButton.icon(
                          onPressed: () => unawaited(manager.retryFailed()),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('重试失败'),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                      ],
                      OutlinedButton.icon(
                        onPressed: () async {
                          final removed = await manager.cleanupStaleTempFiles();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('已清理 $removed 个无效临时分片文件')),
                            );
                          }
                        },
                        icon: const Icon(
                          Icons.cleaning_services_outlined,
                          size: 18,
                        ),
                        label: const Text('清理临时文件'),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      TextButton(
                        onPressed: () => unawaited(manager.clearFinished()),
                        child: const Text('清除已完成'),
                      ),
                    ],
                  ),
                ),
                const Divider(height: AppSpacing.md),
                Expanded(
                  child: tasks.isEmpty
                      ? Center(
                          child: Text(
                            '当前没有下载任务。可在发现页或资源导入中批量加入下载队列。',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(color: AppColors.textSecondary),
                          ),
                        )
                      : ListView.separated(
                          controller: controller,
                          padding: const EdgeInsets.fromLTRB(
                            AppSpacing.md,
                            0,
                            AppSpacing.md,
                            AppSpacing.xl,
                          ),
                          itemCount: tasks.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: AppSpacing.xs),
                          itemBuilder: (context, index) =>
                              _buildTaskTile(context, tasks[index]),
                        ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildTaskTile(BuildContext context, UnifiedDownloadTask task) {
    final speed = _formatSpeed(task.speedBytesPerSec);
    final eta = _formatEta(task.etaDuration);
    final sizeText = task.totalBytes != null && task.totalBytes! > 0
        ? '${_formatBytes(task.downloadedBytes)} / ${_formatBytes(task.totalBytes!)}'
        : _formatBytes(task.downloadedBytes);

    final subtitleParts = <String>[
      task.sourceLabel,
      task.status.label,
      if (task.downloadedBytes > 0 || (task.totalBytes ?? 0) > 0) sizeText,
      if (speed.isNotEmpty) speed,
      if (eta.isNotEmpty) eta,
    ];

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    task.resourceName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (task.status == UnifiedDownloadStatus.downloading ||
                    task.status == UnifiedDownloadStatus.pending)
                  IconButton(
                    tooltip: '暂停',
                    onPressed: task.canPause
                        ? () => unawaited(manager.pause(task.id))
                        : null,
                    icon: const Icon(Icons.pause_rounded),
                  ),
                if (task.status == UnifiedDownloadStatus.paused)
                  IconButton(
                    tooltip: '继续',
                    onPressed: task.canResume
                        ? () => unawaited(manager.resume(task.id))
                        : null,
                    icon: const Icon(Icons.play_arrow_rounded),
                  ),
                if (task.status == UnifiedDownloadStatus.failed)
                  IconButton(
                    tooltip: '重试',
                    onPressed: () => unawaited(manager.retry(task.id)),
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                if (!task.status.isTerminal)
                  IconButton(
                    tooltip: '取消',
                    onPressed: () => unawaited(manager.cancel(task.id)),
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
            Text(
              subtitleParts.join(' · '),
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
            ),
            if (task.status == UnifiedDownloadStatus.downloading ||
                task.status == UnifiedDownloadStatus.verifying) ...[
              const SizedBox(height: 6),
              LinearProgressIndicator(value: task.progress),
            ],
            if (task.errorMessage != null && task.errorMessage!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                task.errorMessage!,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: AppColors.errorText),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
