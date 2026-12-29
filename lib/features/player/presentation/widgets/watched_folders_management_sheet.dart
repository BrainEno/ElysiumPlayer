import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../domain/models/watched_folder_models.dart';
import '../../domain/services/watched_folder_sync_engine.dart';
import '../../domain/services/watched_roots_store.dart';

/// Modal management sheet for watched-folder auto-synchronization (#258).
///
/// Allows users to register/toggle/remove watched music roots, configure
/// startup/resume auto-sync and external-drive disconnect protection, run
/// manual scans with live progress + cancellation, and inspect recent sync
/// history.
class WatchedFoldersManagementSheet extends StatefulWidget {
  final WatchedFolderSyncEngine syncEngine;
  final Future<String?> Function()? folderPickerOverride;

  const WatchedFoldersManagementSheet({
    super.key,
    required this.syncEngine,
    this.folderPickerOverride,
  });

  @override
  State<WatchedFoldersManagementSheet> createState() =>
      _WatchedFoldersManagementSheetState();
}

class _WatchedFoldersManagementSheetState
    extends State<WatchedFoldersManagementSheet> {
  List<WatchedRootConfig> _roots = const <WatchedRootConfig>[];
  WatchedRootSyncPolicy _policy = const WatchedRootSyncPolicy();
  List<LibrarySyncReport> _history = const <LibrarySyncReport>[];

  WatchedSyncCancellationToken? _cancellationToken;
  WatchedFolderSyncProgress? _progress;
  bool _loading = true;
  bool _syncing = false;
  String? _statusMessage;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  @override
  void dispose() {
    _cancellationToken?.cancel();
    super.dispose();
  }

  Future<void> _loadState() async {
    setState(() {
      _loading = true;
      _errorMessage = null;
    });
    try {
      final roots = await widget.syncEngine.store.loadRoots();
      final policy = await widget.syncEngine.store.loadPolicy();
      final history = await widget.syncEngine.store.loadSyncHistory(limit: 10);
      if (!mounted) return;
      setState(() {
        _roots = roots;
        _policy = policy;
        _history = history;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorMessage = '读取同步文件夹配置失败：$error';
      });
    }
  }

  Future<void> _addFolder() async {
    try {
      final selectedPath = widget.folderPickerOverride != null
          ? await widget.folderPickerOverride!()
          : await FilePicker.platform.getDirectoryPath(
              dialogTitle: '选择要自动同步的音乐文件夹',
            );
      if (selectedPath == null || selectedPath.trim().isEmpty) return;
      final added = await widget.syncEngine.addWatchedFolder(
        path: selectedPath,
      );
      await _loadState();
      if (!mounted) return;
      setState(() {
        _statusMessage = '已添加监听目录：${added.label}';
      });
      await _runSync(
        trigger: LibrarySyncTrigger.folderAdded,
        onlyRootId: added.id,
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _errorMessage = '添加目录失败：$error';
      });
    }
  }

  Future<void> _toggleRootEnabled(WatchedRootConfig root, bool enabled) async {
    try {
      await widget.syncEngine.store.upsertRoot(root.copyWith(enabled: enabled));
      await _loadState();
    } catch (error) {
      if (!mounted) return;
      setState(() => _errorMessage = '更新目录状态失败：$error');
    }
  }

  Future<void> _removeRoot(WatchedRootConfig root) async {
    try {
      await widget.syncEngine.store.removeRoot(root.id);
      await _loadState();
      if (!mounted) return;
      setState(() => _statusMessage = '已移除监听目录：${root.label}');
    } catch (error) {
      if (!mounted) return;
      setState(() => _errorMessage = '移除目录失败：$error');
    }
  }

  Future<void> _updatePolicy(WatchedRootSyncPolicy updated) async {
    try {
      await widget.syncEngine.store.savePolicy(updated);
      if (!mounted) return;
      setState(() => _policy = updated);
    } catch (error) {
      if (!mounted) return;
      setState(() => _errorMessage = '保存同步策略失败：$error');
    }
  }

  Future<void> _runSync({
    LibrarySyncTrigger trigger = LibrarySyncTrigger.manual,
    String? onlyRootId,
  }) async {
    if (_syncing) return;
    final token = WatchedSyncCancellationToken();
    setState(() {
      _syncing = true;
      _cancellationToken = token;
      _progress = null;
      _errorMessage = null;
      _statusMessage = '正在扫描监听文件夹…';
    });
    try {
      final report = await widget.syncEngine.sync(
        trigger: trigger,
        force: trigger == LibrarySyncTrigger.manual,
        onlyRootId: onlyRootId,
        cancellationToken: token,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() => _progress = progress);
        },
      );
      await _loadState();
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _cancellationToken = null;
        _statusMessage = report.cancelled
            ? '同步已取消：已发现 ${report.totalDiscovered} 首。'
            : '同步完成：新增 ${report.totalAdded}，更新 ${report.totalModified}，'
                  '失联保护目录 ${report.unavailableRoots.length} 个。';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _cancellationToken = null;
        _errorMessage = '同步执行异常：$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      minChildSize: 0.55,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) {
        return Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.folder_copy_rounded, color: AppColors.accent),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      '文件夹自动同步（Watched Roots）',
                      style: textTheme.titleMedium,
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
                '启动与切回前台时按节流策略增量同步曲库；外接硬盘断开时自动保护已有条目不被误删。',
                style: textTheme.bodySmall?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                children: [
                  FilledButton.icon(
                    onPressed: _syncing ? null : _addFolder,
                    icon: const Icon(Icons.create_new_folder_rounded),
                    label: const Text('添加音乐文件夹'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _syncing || _roots.isEmpty
                        ? null
                        : () => _runSync(trigger: LibrarySyncTrigger.manual),
                    icon: const Icon(Icons.sync_rounded),
                    label: const Text('立即全量同步'),
                  ),
                  if (_syncing)
                    OutlinedButton.icon(
                      onPressed: () => _cancellationToken?.cancel(),
                      icon: const Icon(Icons.stop_circle_outlined),
                      label: const Text('停止扫描'),
                    ),
                ],
              ),
              if (_syncing) ...[
                const SizedBox(height: AppSpacing.sm),
                LinearProgressIndicator(value: _progress?.fraction),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  _progress == null
                      ? '正在准备扫描…'
                      : '进度：${_progress!.completedRoots}/${_progress!.totalRoots}'
                            ' · 已发现 ${_progress!.discoveredSoFar} 首',
                  style: textTheme.bodySmall?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
              if (_statusMessage != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  _statusMessage!,
                  style: textTheme.bodySmall?.copyWith(color: AppColors.accent),
                ),
              ],
              if (_errorMessage != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  _errorMessage!,
                  style: textTheme.bodySmall?.copyWith(
                    color: AppColors.errorText,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.sm),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : ListView(
                        controller: scrollController,
                        children: [
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('启动时自动同步'),
                            subtitle: Text(
                              '遵循 ${_policy.minAutoSyncInterval.inMinutes} 分钟节流间隔',
                              style: textTheme.bodySmall?.copyWith(
                                color: AppColors.textSecondary,
                              ),
                            ),
                            value: _policy.syncOnStartup,
                            onChanged: (v) => _updatePolicy(
                              _policy.copyWith(syncOnStartup: v),
                            ),
                          ),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('外接磁盘断连保护'),
                            subtitle: Text(
                              '根目录暂时不可访问时保留曲库记录不清理',
                              style: textTheme.bodySmall?.copyWith(
                                color: AppColors.textSecondary,
                              ),
                            ),
                            value: _policy.protectUnavailableRoots,
                            onChanged: (v) => _updatePolicy(
                              _policy.copyWith(protectUnavailableRoots: v),
                            ),
                          ),
                          const Divider(),
                          Text(
                            '已监听目录（${_roots.length}）',
                            style: textTheme.titleSmall,
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          if (_roots.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: AppSpacing.md,
                              ),
                              child: Text(
                                '尚未添加任何自动同步目录。点击上方「添加音乐文件夹」开始。',
                                style: textTheme.bodySmall?.copyWith(
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            )
                          else
                            ..._roots.map(
                              (root) => ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(
                                  root.enabled
                                      ? Icons.folder_rounded
                                      : Icons.folder_off_outlined,
                                  color: root.enabled
                                      ? AppColors.accent
                                      : AppColors.textTertiary,
                                ),
                                title: Text(root.label),
                                subtitle: Text(
                                  '${root.path} · 上次曲目：${root.lastTrackCount}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.bodySmall?.copyWith(
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Switch(
                                      value: root.enabled,
                                      onChanged: _syncing
                                          ? null
                                          : (v) => _toggleRootEnabled(root, v),
                                    ),
                                    IconButton(
                                      tooltip: '移除目录',
                                      onPressed: _syncing
                                          ? null
                                          : () => _removeRoot(root),
                                      icon: const Icon(
                                        Icons.delete_outline_rounded,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          if (_history.isNotEmpty) ...[
                            const Divider(),
                            Text('最近同步记录', style: textTheme.titleSmall),
                            const SizedBox(height: AppSpacing.xs),
                            ..._history.take(5).map((report) {
                              final label =
                                  '${report.trigger.name} · 发现 ${report.totalDiscovered} · '
                                  '新增 ${report.totalAdded} · 异常目录 ${report.unavailableRoots.length}';
                              return ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(
                                  report.unavailableRoots.isNotEmpty
                                      ? Icons.warning_amber_rounded
                                      : Icons.check_circle_outline_rounded,
                                  color: report.unavailableRoots.isNotEmpty
                                      ? AppColors.warning
                                      : AppColors.success,
                                ),
                                title: Text(label, style: textTheme.bodySmall),
                                subtitle: Text(
                                  report.finishedAt.toLocal().toIso8601String(),
                                  style: textTheme.labelSmall?.copyWith(
                                    color: AppColors.textTertiary,
                                  ),
                                ),
                              );
                            }),
                          ],
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}
