import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_empty_state.dart';
import '../../../project/domain/repositories/project_repository.dart';
import '../../domain/models/remote_project.dart';
import '../../domain/models/shared_project_summary.dart';
import '../transfer_screen_dependencies.dart';
import '../widgets/remote_projects_text.dart';
import '../widgets/transfer_list_states.dart';

/// Projects tab of [MobileRemoteLibraryShell]: the KTV projects the paired
/// desktop offers for transfer (Slice F of the Media Hub plan). Downloading
/// one imports it into the local project list as a new copy — never
/// overwriting a local project with the same id.
class MobileRemoteProjectsScreen extends StatefulWidget {
  final MobileRemoteLibraryDependencies dependencies;

  const MobileRemoteProjectsScreen({super.key, required this.dependencies});

  @override
  State<MobileRemoteProjectsScreen> createState() =>
      _MobileRemoteProjectsScreenState();
}

class _ImportStatus {
  const _ImportStatus({
    this.transferred,
    this.total,
    this.done = false,
    this.error,
  });

  final int? transferred;
  final int? total;
  final bool done;
  final String? error;

  bool get running =>
      !done && error == null && (transferred != null || total != null);
}

class _MobileRemoteProjectsScreenState
    extends State<MobileRemoteProjectsScreen> {
  List<RemoteProject> _projects = const <RemoteProject>[];
  final Map<String, _ImportStatus> _importStatuses = <String, _ImportStatus>{};
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final projects = await widget.dependencies.client.fetchProjects();
      if (!mounted) return;
      setState(() {
        _projects = projects;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _import(RemoteProject project) async {
    if (_importStatuses[project.id]?.running == true) return;
    setState(() {
      _importStatuses[project.id] = const _ImportStatus(transferred: 0);
    });
    try {
      await widget.dependencies.projectImport.importProject(
        projectId: project.id,
        onProgress: (bytes, total) {
          if (!mounted) return;
          setState(() {
            _importStatuses[project.id] = _ImportStatus(
              transferred: bytes,
              total: total,
            );
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _importStatuses[project.id] = const _ImportStatus(done: true);
      });
    } on ProjectRepositoryException {
      if (!mounted) return;
      setState(() {
        _importStatuses[project.id] = const _ImportStatus(
          error: RemoteProjectsText.projectExists,
        );
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _importStatuses[project.id] = _ImportStatus(error: '$error');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(
        backgroundColor: AppColors.bgBase,
        title: const Text(RemoteProjectsText.title),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(child: _buildBody(context)),
    );
  }

  Widget _buildBody(BuildContext context) {
    final error = _error;
    if (_loading && _projects.isEmpty) {
      return const TransferListLoading(message: RemoteProjectsText.loading);
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(AppSpacing.contentPadding),
        children: [
          if (error != null)
            TransferErrorBanner(message: error, onDismiss: _clearError),
          if (_projects.isEmpty && !_loading)
            AppEmptyState(
              icon: Icons.folder_copy_outlined,
              title: RemoteProjectsText.emptyTitle,
              message: RemoteProjectsText.emptyMessage,
              actions: [TextButton(onPressed: _load, child: const Text('刷新'))],
            )
          else
            for (final project in _projects)
              _ProjectRow(
                project: project,
                status: _importStatuses[project.id],
                onImport: () => _import(project),
              ),
        ],
      ),
    );
  }

  void _clearError() {
    setState(() => _error = null);
  }
}

class _ProjectRow extends StatelessWidget {
  const _ProjectRow({
    required this.project,
    required this.status,
    required this.onImport,
  });

  final RemoteProject project;
  final _ImportStatus? status;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final details = <String>[
      '${project.lyricLineCount} ${RemoteProjectsText.lyricsCountLabel}',
      if (project.takeCount > 0)
        '${project.takeCount} ${RemoteProjectsText.recordingCountLabel}',
      if (project.components.containsKey(ProjectShareComponentKind.original))
        RemoteProjectsText.originalLabel,
      if (project.components.containsKey(
        ProjectShareComponentKind.instrumental,
      ))
        RemoteProjectsText.instrumentalLabel,
      if (project.components.containsKey(ProjectShareComponentKind.vocals))
        RemoteProjectsText.vocalsLabel,
      if (project.components.containsKey(ProjectShareComponentKind.cover))
        RemoteProjectsText.coverLabel,
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.bgSurface,
          borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
        ),
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    project.name,
                    style: theme.textTheme.titleSmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    [
                      if (project.artist != null) project.artist!,
                      _formatDate(project.updatedAt),
                      details.join(' · '),
                    ].join(' · '),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (status != null) _StatusLine(status: status!),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            if (status?.running == true)
              const Padding(
                padding: EdgeInsets.all(AppSpacing.sm),
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IconButton(
                tooltip: RemoteProjectsText.downloadTooltip,
                onPressed: status?.done == true ? null : onImport,
                icon: Icon(
                  status?.done == true
                      ? Icons.download_done_rounded
                      : Icons.download_rounded,
                  color: status?.done == true
                      ? AppColors.success
                      : AppColors.textSecondary,
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _formatDate(DateTime value) {
    final month = value.month.toString().padLeft(2, '0');
    final day = value.day.toString().padLeft(2, '0');
    return '${value.year}-$month-$day';
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.status});

  final _ImportStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final error = status.error;
    if (error != null) {
      return Padding(
        padding: const EdgeInsets.only(top: AppSpacing.xs),
        child: Text(
          '${RemoteProjectsText.importFailedPrefix}$error',
          style: theme.textTheme.bodySmall?.copyWith(
            color: AppColors.errorText,
          ),
        ),
      );
    }
    if (status.done) {
      return Padding(
        padding: const EdgeInsets.only(top: AppSpacing.xs),
        child: Text(
          RemoteProjectsText.imported,
          style: theme.textTheme.bodySmall?.copyWith(color: AppColors.success),
        ),
      );
    }
    final transferred = status.transferred;
    final total = status.total;
    var label = RemoteProjectsText.importing;
    if (transferred != null && total != null && total > 0) {
      label = '${RemoteProjectsText.importing} ${transferred * 100 ~/ total}%';
    }
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs),
      child: Text(
        label,
        style: theme.textTheme.bodySmall?.copyWith(
          color: AppColors.textSecondary,
        ),
      ),
    );
  }
}
