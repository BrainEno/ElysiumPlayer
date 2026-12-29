import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../domain/models/local_media_library_entry.dart';
import '../../domain/models/smart_playlist_models.dart';
import '../../domain/repositories/local_media_library_repository.dart';
import '../../domain/services/library_health_auditor.dart';
import '../../domain/services/listening_analytics_engine.dart';
import '../../domain/services/smart_playlist_evaluator.dart';

/// 3-tab Collector Intelligence Workbench Sheet:
/// 1. Smart Playlists (dynamic collector rules & built-in presets)
/// 2. Library Health Auditor (metadata completeness, lossless ratio, duplicates)
/// 3. Listening Analytics (play hours, streak, artist diversity, top charts)
class SmartPlaylistWorkbenchSheet extends StatefulWidget {
  final LocalMediaLibraryRepository localLibrary;
  final SmartPlaylistStore? playlistStore;
  final ListeningHistoryStore? historyStore;
  final ValueChanged<List<LocalMediaLibraryEntry>>? onPlaySmartPlaylist;

  const SmartPlaylistWorkbenchSheet({
    super.key,
    required this.localLibrary,
    this.playlistStore,
    this.historyStore,
    this.onPlaySmartPlaylist,
  });

  @override
  State<SmartPlaylistWorkbenchSheet> createState() =>
      _SmartPlaylistWorkbenchSheetState();
}

class _SmartPlaylistWorkbenchSheetState
    extends State<SmartPlaylistWorkbenchSheet> {
  final SmartPlaylistEvaluator _evaluator = SmartPlaylistEvaluator();
  final LibraryHealthAuditor _auditor = const LibraryHealthAuditor();
  final ListeningAnalyticsEngine _analyticsEngine = ListeningAnalyticsEngine();

  bool _loading = true;
  String? _error;
  List<SmartPlaylistEvaluationResult> _playlistResults =
      const <SmartPlaylistEvaluationResult>[];
  LibraryHealthReport? _healthReport;
  ListeningAnalyticsReport? _analyticsReport;

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  Future<void> _loadAll() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final entries = await widget.localLibrary.getAll();
      final customPlaylists = widget.playlistStore != null
          ? await widget.playlistStore!.loadCustomPlaylists()
          : const <SmartPlaylistDefinition>[];
      final events = widget.historyStore != null
          ? await widget.historyStore!.loadEvents()
          : const <PlaySessionEvent>[];

      final analyticsReport = _analyticsEngine.analyze(events);
      final healthReport = _auditor.audit(entries);
      final allDefinitions = <SmartPlaylistDefinition>[
        ...SmartPlaylistDefinition.builtInPresets(),
        ...customPlaylists,
      ];
      final playlistResults = allDefinitions
          .map(
            (def) => _evaluator.evaluate(
              definition: def,
              entries: entries,
              statsByPath: analyticsReport.statsByPath,
            ),
          )
          .toList(growable: false);

      if (!mounted) return;
      setState(() {
        _playlistResults = playlistResults;
        _healthReport = healthReport;
        _analyticsReport = analyticsReport;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '加载曲库智能分析失败：$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return DraggableScrollableSheet(
      initialChildSize: 0.88,
      minChildSize: 0.55,
      maxChildSize: 0.96,
      expand: false,
      builder: (context, scrollController) {
        return DefaultTabController(
          length: 3,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.auto_awesome_rounded, color: AppColors.accent),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text('曲库智能工作台', style: textTheme.titleMedium),
                    ),
                    IconButton(
                      tooltip: '刷新',
                      onPressed: _loading ? null : _loadAll,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const TabBar(
                  tabs: <Tab>[
                    Tab(text: '智能歌单'),
                    Tab(text: '曲库体检'),
                    Tab(text: '听歌洞察'),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                    child: Text(
                      _error!,
                      style: textTheme.bodySmall?.copyWith(
                        color: AppColors.errorText,
                      ),
                    ),
                  ),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : TabBarView(
                          children: <Widget>[
                            _buildSmartPlaylistsTab(context, scrollController),
                            _buildHealthTab(context, scrollController),
                            _buildAnalyticsTab(context, scrollController),
                          ],
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildSmartPlaylistsTab(
    BuildContext context,
    ScrollController scrollController,
  ) {
    final textTheme = Theme.of(context).textTheme;
    return ListView.separated(
      controller: scrollController,
      itemCount: _playlistResults.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final result = _playlistResults[index];
        return ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            result.definition.isBuiltIn
                ? Icons.auto_fix_high_rounded
                : Icons.playlist_play_rounded,
            color: AppColors.accent,
          ),
          title: Text(result.definition.name, style: textTheme.titleSmall),
          subtitle: Text(
            '${result.definition.description} · 命中 ${result.matches.length} 首',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: textTheme.bodySmall?.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          trailing: FilledButton.tonal(
            onPressed:
                result.matches.isEmpty || widget.onPlaySmartPlaylist == null
                ? null
                : () {
                    widget.onPlaySmartPlaylist!(result.matches);
                    Navigator.of(context).pop();
                  },
            child: const Text('播放'),
          ),
        );
      },
    );
  }

  Widget _buildHealthTab(
    BuildContext context,
    ScrollController scrollController,
  ) {
    final textTheme = Theme.of(context).textTheme;
    final report = _healthReport;
    if (report == null) return const SizedBox.shrink();

    final scoreColor = report.healthScore >= 85
        ? AppColors.success
        : (report.healthScore >= 60 ? AppColors.warning : AppColors.errorText);

    return ListView(
      controller: scrollController,
      children: [
        Card(
          color: AppColors.bgElevated,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Row(
              children: [
                Text(
                  '${report.healthScore}',
                  style: textTheme.headlineMedium?.copyWith(color: scoreColor),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('曲库健康评分', style: textTheme.titleSmall),
                      Text(
                        '总计 ${report.totalTracks} 首 · 可用 ${report.availableTracks} 首 · '
                        '无损占比 ${(report.losslessRatio * 100).toStringAsFixed(1)}%',
                        style: textTheme.bodySmall?.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '重复曲目簇（${report.duplicateClusters.length} 组）',
          style: textTheme.titleSmall,
        ),
        const SizedBox(height: AppSpacing.xs),
        if (report.duplicateClusters.isEmpty)
          Text(
            '未检测到重复音轨。',
            style: textTheme.bodySmall?.copyWith(
              color: AppColors.textSecondary,
            ),
          )
        else
          ...report.duplicateClusters.take(15).map((cluster) {
            final keepName =
                cluster.recommendedKeep.embeddedTitle ??
                cluster.recommendedKeep.sourcePath;
            return ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.copy_all_rounded, color: AppColors.warning),
              title: Text(keepName, style: textTheme.bodyMedium),
              subtitle: Text(
                '${cluster.entries.length} 份副本 · 建议保留 ${cluster.recommendedKeep.format.toUpperCase()}',
                style: textTheme.bodySmall?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _buildAnalyticsTab(
    BuildContext context,
    ScrollController scrollController,
  ) {
    final textTheme = Theme.of(context).textTheme;
    final report = _analyticsReport;
    if (report == null) return const SizedBox.shrink();

    return ListView(
      controller: scrollController,
      children: [
        Card(
          color: AppColors.bgElevated,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '累计聆听 ${report.totalListeningHours.toStringAsFixed(1)} 小时',
                  style: textTheme.titleMedium,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '完整播放 ${report.totalFullPlays} 次 · 连续听歌 ${report.currentStreakDays} 天 · '
                  '艺人探索多样性 ${(report.artistDiversityIndex * 100).round()}%',
                  style: textTheme.bodySmall?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text('常听艺人', style: textTheme.titleSmall),
        const SizedBox(height: AppSpacing.xs),
        if (report.topArtists.isEmpty)
          Text(
            '暂无本地听歌统计记录。',
            style: textTheme.bodySmall?.copyWith(
              color: AppColors.textSecondary,
            ),
          )
        else
          ...report.topArtists.map(
            (a) => ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.person_rounded, color: AppColors.accent),
              title: Text(a.artist, style: textTheme.bodyMedium),
              trailing: Text(
                '${a.playCount} 次',
                style: textTheme.labelMedium?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
