import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../domain/workbench/lyric_edit_command_history.dart';

/// Compact desktop toolbar displaying multi-step Undo/Redo controls, revision
/// history menu, and unsaved-state badge backed by [LyricEditCommandHistory].
class LyricWorkbenchHistoryBar extends StatelessWidget {
  final LyricEditCommandHistory history;
  final VoidCallback onUndo;
  final VoidCallback onRedo;
  final ValueChanged<int>? onJumpToIndex;
  final VoidCallback? onSave;

  const LyricWorkbenchHistoryBar({
    super.key,
    required this.history,
    required this.onUndo,
    required this.onRedo,
    this.onJumpToIndex,
    this.onSave,
  });

  static const Key undoKey = ValueKey('workbench-history:undo');
  static const Key redoKey = ValueKey('workbench-history:redo');
  static const Key menuKey = ValueKey('workbench-history:menu');
  static const Key saveKey = ValueKey('workbench-history:save');
  static const Key dirtyBadgeKey = ValueKey('workbench-history:dirty');

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
        border: Border.all(color: AppColors.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: undoKey,
            tooltip: history.undoLabel == null
                ? '无可撤销操作 (Ctrl+Z)'
                : '撤销：${history.undoLabel} (Ctrl+Z)',
            visualDensity: VisualDensity.compact,
            onPressed: history.canUndo ? onUndo : null,
            icon: const Icon(Icons.undo_rounded, size: 18),
          ),
          IconButton(
            key: redoKey,
            tooltip: history.redoLabel == null
                ? '无可重做操作 (Ctrl+Y)'
                : '重做：${history.redoLabel} (Ctrl+Y)',
            visualDensity: VisualDensity.compact,
            onPressed: history.canRedo ? onRedo : null,
            icon: const Icon(Icons.redo_rounded, size: 18),
          ),
          if (onJumpToIndex != null)
            PopupMenuButton<int>(
              key: menuKey,
              tooltip: '编辑历史记录',
              onSelected: onJumpToIndex,
              itemBuilder: (context) => [
                for (var i = history.entries.length - 1; i >= 0; i--)
                  PopupMenuItem<int>(
                    value: i,
                    child: Row(
                      children: [
                        Icon(
                          i == history.currentIndex
                              ? Icons.radio_button_checked_rounded
                              : Icons.history_rounded,
                          size: 16,
                          color: i == history.currentIndex
                              ? AppColors.accent
                              : AppColors.textTertiary,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            history.entries[i].label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodySmall?.copyWith(
                              fontWeight: i == history.currentIndex
                                  ? FontWeight.w700
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.history_rounded,
                      size: 16,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '${history.currentIndex}/${history.length - 1}',
                      style: textTheme.labelSmall?.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (history.isDirty) ...[
            const SizedBox(width: AppSpacing.sm),
            Container(
              key: dirtyBadgeKey,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: AppColors.warning.withAlpha(28),
                borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
              ),
              child: Text(
                '未保存',
                style: textTheme.labelSmall?.copyWith(
                  color: AppColors.warning,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
          if (onSave != null) ...[
            const SizedBox(width: AppSpacing.sm),
            FilledButton.tonalIcon(
              key: saveKey,
              onPressed: history.isDirty ? onSave : null,
              icon: const Icon(Icons.save_outlined, size: 16),
              label: const Text('保存'),
            ),
          ],
        ],
      ),
    );
  }
}
