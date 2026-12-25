import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../domain/workbench/dual_asr_diff_workbench.dart';

/// Filter options for the side-by-side dual-engine ASR diff workbench.
enum DualAsrDiffFilter { all, differencesOnly, timingDriftOnly, singleEngine }

/// Desktop workbench panel for side-by-side comparison and line-by-line
/// adjudication between two ASR engines (e.g. Whisper vs. Qwen3-ASR).
class DualAsrDiffWorkbenchPanel extends StatefulWidget {
  final DualAsrDiffReport initialReport;
  final String language;
  final ValueChanged<LyricDocument>? onApplyAdjudication;
  final ValueChanged<DualAsrDiffRow>? onAuditionRow;

  const DualAsrDiffWorkbenchPanel({
    super.key,
    required this.initialReport,
    required this.language,
    this.onApplyAdjudication,
    this.onAuditionRow,
  });

  static const Key applyButtonKey = ValueKey('dual-asr-diff:apply');
  static const Key filterAllKey = ValueKey('dual-asr-diff:filter-all');
  static const Key filterDiffKey = ValueKey('dual-asr-diff:filter-diff');
  static const Key filterDriftKey = ValueKey('dual-asr-diff:filter-drift');
  static const Key filterSingleKey = ValueKey('dual-asr-diff:filter-single');

  static Key pickPrimaryKey(int rowIndex) =>
      ValueKey('dual-asr-diff:row:$rowIndex:primary');
  static Key pickSecondaryKey(int rowIndex) =>
      ValueKey('dual-asr-diff:row:$rowIndex:secondary');

  @override
  State<DualAsrDiffWorkbenchPanel> createState() =>
      _DualAsrDiffWorkbenchPanelState();
}

class _DualAsrDiffWorkbenchPanelState extends State<DualAsrDiffWorkbenchPanel> {
  late DualAsrDiffReport _report;
  DualAsrDiffFilter _filter = DualAsrDiffFilter.differencesOnly;

  @override
  void initState() {
    super.initState();
    _report = widget.initialReport;
  }

  @override
  void didUpdateWidget(covariant DualAsrDiffWorkbenchPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialReport != widget.initialReport) {
      _report = widget.initialReport;
    }
  }

  List<DualAsrDiffRow> get _visibleRows {
    return switch (_filter) {
      DualAsrDiffFilter.all => _report.rows,
      DualAsrDiffFilter.differencesOnly => [
        for (final r in _report.rows)
          if (r.isDifferent) r,
      ],
      DualAsrDiffFilter.timingDriftOnly => [
        for (final r in _report.rows)
          if (r.status == DualAsrDiffStatus.timingDrift) r,
      ],
      DualAsrDiffFilter.singleEngine => [
        for (final r in _report.rows)
          if (r.status == DualAsrDiffStatus.primaryOnly ||
              r.status == DualAsrDiffStatus.secondaryOnly)
            r,
      ],
    };
  }

  void _pick(int rowIndex, DualAsrPick pick) {
    setState(() {
      _report = _report.withPick(rowIndex, pick);
    });
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final rows = _visibleRows;
    final agreementPct = (_report.agreementRate * 100).round();
    final medianDriftMs = _report.medianAbsStartDrift?.inMilliseconds;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: AppColors.bgSurface,
            borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
            border: Border.all(color: AppColors.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '双引擎对比裁决 · ${_report.primaryLabel} vs ${_report.secondaryLabel}',
                      style: textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  FilledButton.icon(
                    key: DualAsrDiffWorkbenchPanel.applyButtonKey,
                    onPressed: widget.onApplyAdjudication == null
                        ? null
                        : () => widget.onApplyAdjudication!(
                            _report.applyAdjudications(
                              language: widget.language,
                            ),
                          ),
                    icon: const Icon(Icons.check_rounded, size: 18),
                    label: const Text('应用裁决结果'),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                children: [
                  _SummaryChip(label: '一致率 $agreementPct%'),
                  _SummaryChip(label: '差异 ${_report.diffRowsCount} 行'),
                  if (medianDriftMs != null)
                    _SummaryChip(label: '时间漂移中位数 ${medianDriftMs}ms'),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: [
                  ChoiceChip(
                    key: DualAsrDiffWorkbenchPanel.filterDiffKey,
                    label: Text('仅差异 (${_report.diffRowsCount})'),
                    selected: _filter == DualAsrDiffFilter.differencesOnly,
                    onSelected: (_) => setState(
                      () => _filter = DualAsrDiffFilter.differencesOnly,
                    ),
                  ),
                  ChoiceChip(
                    key: DualAsrDiffWorkbenchPanel.filterAllKey,
                    label: Text('全部 (${_report.totalRows})'),
                    selected: _filter == DualAsrDiffFilter.all,
                    onSelected: (_) =>
                        setState(() => _filter = DualAsrDiffFilter.all),
                  ),
                  ChoiceChip(
                    key: DualAsrDiffWorkbenchPanel.filterDriftKey,
                    label: Text('时间漂移 (${_report.timingDriftCount})'),
                    selected: _filter == DualAsrDiffFilter.timingDriftOnly,
                    onSelected: (_) => setState(
                      () => _filter = DualAsrDiffFilter.timingDriftOnly,
                    ),
                  ),
                  ChoiceChip(
                    key: DualAsrDiffWorkbenchPanel.filterSingleKey,
                    label: Text(
                      '单引擎独有 (${_report.primaryOnlyCount + _report.secondaryOnlyCount})',
                    ),
                    selected: _filter == DualAsrDiffFilter.singleEngine,
                    onSelected: (_) => setState(
                      () => _filter = DualAsrDiffFilter.singleEngine,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Expanded(
          child: rows.isEmpty
              ? Center(
                  child: Text(
                    '当前筛选条件下没有差异行。',
                    style: textTheme.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                )
              : ListView.separated(
                  itemCount: rows.length,
                  separatorBuilder: (_, _) =>
                      const SizedBox(height: AppSpacing.xs),
                  itemBuilder: (context, index) {
                    final row = rows[index];
                    return _DiffRowCard(
                      row: row,
                      primaryLabel: _report.primaryLabel,
                      secondaryLabel: _report.secondaryLabel,
                      onPickPrimary: row.primaryLine == null
                          ? null
                          : () => _pick(row.rowIndex, DualAsrPick.primary),
                      onPickSecondary: row.secondaryLine == null
                          ? null
                          : () => _pick(row.rowIndex, DualAsrPick.secondary),
                      onAudition: widget.onAuditionRow == null
                          ? null
                          : () => widget.onAuditionRow!(row),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _SummaryChip extends StatelessWidget {
  final String label;

  const _SummaryChip({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: AppColors.bgElevated,
        borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: AppColors.textSecondary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _DiffRowCard extends StatelessWidget {
  final DualAsrDiffRow row;
  final String primaryLabel;
  final String secondaryLabel;
  final VoidCallback? onPickPrimary;
  final VoidCallback? onPickSecondary;
  final VoidCallback? onAudition;

  const _DiffRowCard({
    required this.row,
    required this.primaryLabel,
    required this.secondaryLabel,
    this.onPickPrimary,
    this.onPickSecondary,
    this.onAudition,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final deltaMs = row.startDelta?.inMilliseconds;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
        border: Border.all(color: AppColors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                '#${row.rowIndex + 1} · ${_statusLabel(row.status)}',
                style: textTheme.labelMedium?.copyWith(
                  color: _statusColor(row.status),
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (deltaMs != null && deltaMs != 0) ...[
                const SizedBox(width: AppSpacing.sm),
                Text(
                  'Δt ${deltaMs > 0 ? '+' : ''}${deltaMs}ms',
                  style: textTheme.labelSmall?.copyWith(
                    color: AppColors.textTertiary,
                  ),
                ),
              ],
              const Spacer(),
              if (onAudition != null)
                IconButton(
                  tooltip: '试听该行',
                  visualDensity: VisualDensity.compact,
                  onPressed: onAudition,
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _SideCell(
                  key: DualAsrDiffWorkbenchPanel.pickPrimaryKey(row.rowIndex),
                  engineLabel: primaryLabel,
                  text: row.primaryLine?.text,
                  selected: row.pick == DualAsrPick.primary,
                  onTap: onPickPrimary,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: _SideCell(
                  key: DualAsrDiffWorkbenchPanel.pickSecondaryKey(row.rowIndex),
                  engineLabel: secondaryLabel,
                  text: row.secondaryLine?.text,
                  selected: row.pick == DualAsrPick.secondary,
                  onTap: onPickSecondary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static String _statusLabel(DualAsrDiffStatus status) => switch (status) {
    DualAsrDiffStatus.identical => '一致',
    DualAsrDiffStatus.minorTextDiff => '细微文本差异',
    DualAsrDiffStatus.majorTextDiff => '较大文本差异',
    DualAsrDiffStatus.timingDrift => '时间轴漂移',
    DualAsrDiffStatus.primaryOnly => '仅主引擎检出',
    DualAsrDiffStatus.secondaryOnly => '仅副引擎检出',
  };

  static Color _statusColor(DualAsrDiffStatus status) => switch (status) {
    DualAsrDiffStatus.identical => AppColors.textTertiary,
    DualAsrDiffStatus.minorTextDiff => AppColors.warning,
    DualAsrDiffStatus.majorTextDiff => AppColors.errorText,
    DualAsrDiffStatus.timingDrift => AppColors.accent,
    DualAsrDiffStatus.primaryOnly ||
    DualAsrDiffStatus.secondaryOnly => AppColors.warning,
  };
}

class _SideCell extends StatelessWidget {
  final String engineLabel;
  final String? text;
  final bool selected;
  final VoidCallback? onTap;

  const _SideCell({
    super.key,
    required this.engineLabel,
    required this.text,
    required this.selected,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.sm),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.accent.withAlpha(24)
              : AppColors.bgElevated,
          borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
          border: Border.all(
            color: selected ? AppColors.accent : AppColors.borderSubtle,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  engineLabel,
                  style: textTheme.labelSmall?.copyWith(
                    color: selected ? AppColors.accent : AppColors.textTertiary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                if (selected)
                  Icon(
                    Icons.check_circle_rounded,
                    size: 14,
                    color: AppColors.accent,
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              text ?? '（无对应行）',
              style: textTheme.bodySmall?.copyWith(
                color: text == null
                    ? AppColors.textTertiary
                    : AppColors.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
