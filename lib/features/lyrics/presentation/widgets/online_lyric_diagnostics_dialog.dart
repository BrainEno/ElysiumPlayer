import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../domain/online/source_health.dart';
import '../../domain/proofreading/auto_proofread_service.dart';
import '../../domain/proofreading/proofread_outcome_journal.dart';
import '../../domain/proofreading/proofread_outcome_report.dart';

/// Copy for the 联网歌词源自检与校对落点 dialog (round 69).
abstract final class OnlineLyricDiagnosticsStrings {
  static const String title = '联网歌词源自检与校对落点';
  static const String probeSection = '联网歌词源自检';
  static const String probeHint = '用同一首公开歌曲探测三个来源的可达性与响应速度；不发送你的工程与歌词。';
  static const String runProbe = '重新自检';
  static const String probing = '自检中…';
  static const String neverChecked = '还没有自检过。点「重新自检」跑一轮。';
  static const String outcomesSection = '一键校对落点';
  static const String outcomesHint =
      '每跑完一轮一键校对记一条：落到哪、改了多少行。只记数量与状态，不含歌曲与歌词内容。';
  static const String noOutcomes = '还没有一键校对的记录。';
  static const String recentSection = '最近记录';
  static const String copySummary = '复制摘要';
  static const String clearHistory = '清空记录';
  static const String cleared = '自检与落点记录已清空';
  static const String copied = '摘要已复制到剪贴板';
  static const String availability = '可用率';
  static const String medianLatency = '中位延迟';

  static String landingLabel(ProofreadRunLanding landing) =>
      ProofreadOutcomeReport.landingLabel(landing);

  static String statusLabel(AutoProofreadLyricStatus status) =>
      ProofreadOutcomeReport.statusLabel(status);
}

/// Opens the diagnostics dialog: source self-check + proofread landing
/// distribution. Content-free by construction — counts, states and
/// latency only.
Future<void> showOnlineLyricDiagnosticsDialog(
  BuildContext context, {
  required OnlineLyricDiagnostics diagnostics,
  bool autoProbe = true,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) => OnlineLyricDiagnosticsDialog(
      diagnostics: diagnostics,
      autoProbe: autoProbe,
    ),
  );
}

/// The content-free summary the copy button puts on the clipboard. Shared
/// with tests so the export stays exactly what the dialog promises.
String onlineLyricDiagnosticsSummaryText({
  required SourceHealthSnapshot? snapshot,
  required List<SourceHealthSnapshot> snapshots,
  required ProofreadOutcomeStats stats,
}) => ProofreadOutcomeReport.summary(
  snapshot: snapshot,
  snapshots: snapshots,
  stats: stats,
);

TextStyle _hintStyle(BuildContext context) => Theme.of(
  context,
).textTheme.bodySmall!.copyWith(color: AppColors.textTertiary);
TextStyle _tinyStyle(BuildContext context) => Theme.of(
  context,
).textTheme.labelSmall!.copyWith(color: AppColors.textTertiary);
TextStyle _detailStyle(BuildContext context, {required Color color}) =>
    Theme.of(context).textTheme.bodySmall!.copyWith(color: color);

class OnlineLyricDiagnosticsDialog extends StatefulWidget {
  const OnlineLyricDiagnosticsDialog({
    super.key,
    required this.diagnostics,
    this.autoProbe = true,
  });

  final OnlineLyricDiagnostics diagnostics;

  /// Re-probe quietly when the newest self-check is over a day old — the
  /// dialog refreshes itself without nagging anyone.
  final bool autoProbe;

  @override
  State<OnlineLyricDiagnosticsDialog> createState() =>
      _OnlineLyricDiagnosticsDialogState();
}

class _OnlineLyricDiagnosticsDialogState
    extends State<OnlineLyricDiagnosticsDialog> {
  SourceHealthSnapshot? _latest;
  List<SourceHealthSnapshot> _snapshots = const [];
  List<ProofreadRunRecord> _records = const [];
  ProofreadOutcomeStats _stats = ProofreadOutcomeStats.fromRecords(const []);
  bool _loading = true;
  bool _probing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      if (widget.autoProbe) {
        await widget.diagnostics.probeIfStale();
      }
      final snapshots = await widget.diagnostics.loadSnapshots();
      final records = await widget.diagnostics.loadOutcomes();
      if (!mounted) return;
      setState(() {
        _snapshots = snapshots;
        _latest = snapshots.isEmpty ? null : snapshots.first;
        _records = records;
        _stats = ProofreadOutcomeStats.fromRecords(records);
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  Future<void> _probe() async {
    setState(() => _probing = true);
    try {
      final snapshot = await widget.diagnostics.runProbe();
      final snapshots = await widget.diagnostics.loadSnapshots();
      if (!mounted) return;
      setState(() {
        _latest = snapshot;
        _snapshots = snapshots;
        _probing = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _probing = false;
      });
    }
  }

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.bgSurface,
        title: const Text('清空自检与落点记录？'),
        content: const Text('只删除这台电脑上的探针结果与落点计数；工程、歌词与音频不受影响。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await widget.diagnostics.clearHistory();
    if (!mounted) return;
    setState(() {
      _latest = null;
      _snapshots = const [];
      _records = const [];
      _stats = ProofreadOutcomeStats.fromRecords(const []);
    });
  }

  Future<void> _copySummary() async {
    final text = onlineLyricDiagnosticsSummaryText(
      snapshot: _latest,
      snapshots: _snapshots,
      stats: _stats,
    );
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text(OnlineLyricDiagnosticsStrings.copied)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      backgroundColor: AppColors.bgSurface,
      title: const Text(OnlineLyricDiagnosticsStrings.title),
      content: SizedBox(
        width: 620,
        height: 560,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                children: [
                  if (_error != null)
                    _ErrorBanner(
                      message: _error!,
                      onRetry: () {
                        setState(() {
                          _error = null;
                          _loading = true;
                        });
                        unawaited(_load());
                      },
                    ),
                  _SectionHeader(
                    title: OnlineLyricDiagnosticsStrings.probeSection,
                    action: TextButton(
                      onPressed: _probing ? null : _probe,
                      child: Text(
                        _probing
                            ? OnlineLyricDiagnosticsStrings.probing
                            : OnlineLyricDiagnosticsStrings.runProbe,
                      ),
                    ),
                  ),
                  Text(
                    OnlineLyricDiagnosticsStrings.probeHint,
                    style: _hintStyle(context),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  if (_latest == null)
                    const _EmptyLine(
                      text: OnlineLyricDiagnosticsStrings.neverChecked,
                    )
                  else
                    for (final result in _latest!.results)
                      _ProbeRow(
                        result: result,
                        trend: SourceHealthTrend.fromSnapshots(
                          result.kind,
                          _snapshots,
                        ),
                        marks: ProofreadOutcomeReport.historyMarks(
                          result.kind,
                          _snapshots,
                        ),
                      ),
                  const SizedBox(height: AppSpacing.md),
                  const _SectionHeader(
                    title: OnlineLyricDiagnosticsStrings.outcomesSection,
                  ),
                  Text(
                    OnlineLyricDiagnosticsStrings.outcomesHint,
                    style: _hintStyle(context),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  if (_stats.totalRuns == 0)
                    const _EmptyLine(
                      text: OnlineLyricDiagnosticsStrings.noOutcomes,
                    )
                  else ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                      child: Text(_stats.headline, style: _hintStyle(context)),
                    ),
                    for (final landing in ProofreadRunLanding.values)
                      if ((_stats.landings[landing] ?? 0) > 0)
                        _CountBar(
                          label: OnlineLyricDiagnosticsStrings.landingLabel(
                            landing,
                          ),
                          count: _stats.landings[landing]!,
                          total: _stats.totalRuns,
                          theme: theme,
                        ),
                    const SizedBox(height: AppSpacing.sm),
                    _TotalsLine(stats: _stats),
                    if (_stats.sourceFailureCounts().isNotEmpty)
                      _SourceFailureRow(counts: _stats.sourceFailureCounts()),
                    const SizedBox(height: AppSpacing.sm),
                    for (final status in AutoProofreadLyricStatus.values)
                      if ((_stats.statuses[status] ?? 0) > 0)
                        _StatusRow(
                          label: OnlineLyricDiagnosticsStrings.statusLabel(
                            status,
                          ),
                          count: _stats.statuses[status]!,
                        ),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  const _SectionHeader(
                    title: OnlineLyricDiagnosticsStrings.recentSection,
                  ),
                  for (final record in _records.take(8))
                    _RecordRow(record: record),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: _stats.totalRuns == 0 && _latest == null ? null : _clear,
          child: const Text(OnlineLyricDiagnosticsStrings.clearHistory),
        ),
        TextButton(
          onPressed: _stats.totalRuns == 0 && _latest == null
              ? null
              : _copySummary,
          child: const Text(OnlineLyricDiagnosticsStrings.copySummary),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: AppColors.warning.withAlpha(24),
        borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              message,
              style: const TextStyle(color: AppColors.warning),
            ),
          ),
          TextButton(onPressed: onRetry, child: const Text('重试')),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.action});

  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: const TextStyle(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (action != null) action!,
      ],
    );
  }
}

class _EmptyLine extends StatelessWidget {
  const _EmptyLine({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Text(text, style: const TextStyle(color: AppColors.textTertiary)),
    );
  }
}

class _ProbeRow extends StatelessWidget {
  const _ProbeRow({
    required this.result,
    required this.trend,
    required this.marks,
  });

  final SourceProbeResult result;
  final SourceHealthTrend trend;
  final String marks;

  @override
  Widget build(BuildContext context) {
    final availability = trend.availability;
    final detail = result.ok
        ? '${result.latency.inMilliseconds} ms · ${result.candidateCount} 份候选'
        : (result.failure ?? '未知原因');
    final trendText = availability == null
        ? ''
        : '${OnlineLyricDiagnosticsStrings.availability} '
              '${(availability * 100).toStringAsFixed(0)}%'
              '${trend.medianLatency == null ? '' : ' · ${OnlineLyricDiagnosticsStrings.medianLatency} ${trend.medianLatency!.inMilliseconds} ms'}';
    final history = marks.isEmpty ? '' : '最近 $marks';
    final streak = trend.consecutiveFailures;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            result.ok ? Icons.check_circle_rounded : Icons.error_rounded,
            size: 16,
            color: result.ok ? AppColors.success : AppColors.warning,
          ),
          const SizedBox(width: AppSpacing.sm),
          SizedBox(
            width: 96,
            child: Text(
              result.kind.label,
              style: const TextStyle(color: AppColors.textPrimary),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  detail,
                  style: _detailStyle(
                    context,
                    color: result.ok
                        ? AppColors.textSecondary
                        : AppColors.warning,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                if (trendText.isNotEmpty || history.isNotEmpty)
                  Text(
                    [
                      trendText,
                      history,
                    ].where((line) => line.isNotEmpty).join(' · '),
                    style: _tinyStyle(context),
                  ),
                if (streak >= 2)
                  Text(
                    '已连续 $streak 次失败',
                    style: Theme.of(
                      context,
                    ).textTheme.labelSmall!.copyWith(color: AppColors.warning),
                  ),
                if (streak == 0 && trend.latencyRegressing)
                  Text(
                    '响应明显变慢',
                    style: Theme.of(
                      context,
                    ).textTheme.labelSmall!.copyWith(color: AppColors.warning),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CountBar extends StatelessWidget {
  const _CountBar({
    required this.label,
    required this.count,
    required this.total,
    required this.theme,
  });

  final String label;
  final int count;
  final int total;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    final ratio = total == 0 ? 0.0 : count / total;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: const TextStyle(color: AppColors.textSecondary),
            ),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
              child: LinearProgressIndicator(
                value: ratio,
                minHeight: 8,
                backgroundColor: AppColors.bgElevated,
                color: AppColors.accent,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          SizedBox(
            width: 44,
            child: Text(
              '$count',
              textAlign: TextAlign.right,
              style: const TextStyle(color: AppColors.textPrimary),
            ),
          ),
        ],
      ),
    );
  }
}

class _TotalsLine extends StatelessWidget {
  const _TotalsLine({required this.stats});

  final ProofreadOutcomeStats stats;

  @override
  Widget build(BuildContext context) {
    return Text(
      '合计：改正 ${stats.correctedLines} 行 · 补全 ${stats.insertedLines} 行 · '
      '置信确认 ${stats.verifiedLines} 行 · 清理 ${stats.cleanedLines} 行 · '
      '灰区接受 ${stats.greyAccepted} / 未决 ${stats.uncertainLines}',
      style: _detailStyle(context, color: AppColors.textSecondary),
    );
  }
}

class _SourceFailureRow extends StatelessWidget {
  const _SourceFailureRow({required this.counts});

  final Map<String, int> counts;

  @override
  Widget build(BuildContext context) {
    final weakest = counts.entries
        .map((entry) => '${entry.key} ${entry.value} 次')
        .join('，');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Text(
        '失败排行：$weakest',
        style: _tinyStyle(context),
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

class _StatusRow extends StatelessWidget {
  const _StatusRow({required this.label, required this.count});

  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        children: [
          Expanded(child: Text(label, style: _hintStyle(context))),
          Text(
            '$count',
            style: _detailStyle(context, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _RecordRow extends StatelessWidget {
  const _RecordRow({required this.record});

  final ProofreadRunRecord record;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Text(
        ProofreadOutcomeReport.recordLine(record),
        style: _tinyStyle(context),
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}
