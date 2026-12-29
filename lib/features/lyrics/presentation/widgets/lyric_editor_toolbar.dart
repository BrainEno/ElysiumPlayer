import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../player/presentation/widgets/seekable_progress_bar.dart';
import '../../../project/domain/models/audio_asset.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../domain/models/lyric_review_queue.dart';
import '../../domain/models/recognition_review_summary.dart';
import '../lyric_review_strings.dart';
import 'auto_proofread_dialogs.dart';
import 'lyric_editor_actions.dart';
import 'lyric_editor_menu_style.dart';
import 'lyric_editor_review_controls.dart';
import 'lyric_line_jump.dart';
import 'lyric_proofread_menu_button.dart';

/// Which lines the editor list shows.
///
/// Public because [LyricEditorToolbar] renders it; the filter itself is pure
/// view state and never leaves the presentation layer.
///
/// There is one review concept: [suggested] is the queue built by
/// [LyricReviewQueue], most urgent first. It used to come in three spellings
/// — 待复核, 低置信度 (a subset of the same queue) and, before that, 智能复核 —
/// behind a menu; D-068 made it one on/off chip, and a low engine score is
/// now one of the reasons the chip's summary lists.
enum LyricReviewFilter { all, suggested }

/// The editor's control strip.
///
/// It used to offer roughly twenty controls in one band — four read-only
/// metrics, four filter chips, a play button, an insert button, six
/// proofreading buttons, two toggles, a player link, four offset controls and a
/// progress bar — and on narrow widths the whole row turned into a horizontal
/// scroll with no scrollbar, so everything on the right simply did not exist.
///
/// The controls that are used while reviewing a line stay visible (play,
/// filter, follow, offset, and the single proofreading menu on wide layouts).
/// Everything else moved to [LyricEditorOverflowMenu] in the app bar or is
/// derived information shown as text. The strip now uses a [Wrap] at every
/// width, so nothing is ever off-screen.
class LyricEditorToolbar extends StatelessWidget {
  final LyricDocument document;

  /// Play, pause and seek. The strip used to take the state, the "this is
  /// our song" flag and both callbacks as four arguments; it now takes the
  /// same group the editor content does (audit E-04).
  final LyricPlaybackControls player;

  /// The queue counts, the filter and the follow toggle, as one group
  /// instead of five arguments.
  final LyricReviewControls review;
  final ValueChanged<Duration> onUpdateOffset;

  /// The single-row loop toggle, shown while reviewing the queue.
  final LyricAuditionControls audition;

  /// Whole-document tools behind the 校对 menu on wide layouts. The group is
  /// passed through unchanged, so the toolbar no longer repeats the eight
  /// callbacks the editor content already carries (audit E-04).
  final LyricProofreadActions proofread;

  /// Whether the waveform timeline panel is currently visible (#609).
  final bool showWaveformTimeline;

  /// Toggles the waveform timeline panel directly from the toolbar (#609).
  final VoidCallback? onToggleWaveformTimeline;

  static const waveformToggleKey = ValueKey(
    'lyric_editor_toolbar_waveform_toggle',
  );

  const LyricEditorToolbar({
    super.key,
    required this.document,
    required this.player,
    required this.review,
    required this.onUpdateOffset,
    required this.audition,
    this.proofread = LyricProofreadActions.none,
    this.showWaveformTimeline = false,
    this.onToggleWaveformTimeline,
  });

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final offset = document.globalOffset ?? Duration.zero;
    // Narrow layouts carry the proofreading menu in the app bar, so the strip
    // does not repeat it.
    final hasAnyProofreadControl =
        proofread.autoProofreadRunning ||
        proofread.onAutoProofread != null ||
        proofread.onReplaceOnlineLyrics != null ||
        proofread.onAgentWorkbench != null ||
        proofread.onSmartProofread != null ||
        proofread.onReferenceAlignment != null ||
        proofread.onUndoReferenceAlignment != null ||
        proofread.onViewAlignmentComparison != null ||
        proofread.onRestoreAlignment != null ||
        proofread.onBatchTextTool != null;
    final showProofreadMenu =
        !(spec.isCompactOrMedium || spec.isShort) && hasAnyProofreadControl;
    final horizontalPadding = spec.pageGutter.clamp(12, 24).toDouble();

    return Container(
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        AppSpacing.md,
        horizontalPadding,
        AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: AppColors.bgElevated,
        border: Border(bottom: BorderSide(color: AppColors.borderSubtle)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _StatusLine(
            lineCount: document.lines.length,
            language: document.language,
            review: review.queue,
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.md,
            runSpacing: AppSpacing.md,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _controlGroup([
                SizedBox(
                  width: spec.minimumInteractiveExtent,
                  height: spec.minimumInteractiveExtent,
                  child: IconButton(
                    tooltip: player.isPlaying ? '暂停试听' : '继续试听',
                    onPressed: player.onToggle,
                    icon: Icon(
                      player.isPlaying
                          ? Icons.pause_circle_filled_rounded
                          : Icons.play_circle_fill_rounded,
                    ),
                  ),
                ),
                if (!player.belongsToProject)
                  Text(
                    '尚未开始试听',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                if (audition.onAuditionSourceChanged case final onSwitch?)
                  ActionChip(
                    key: const ValueKey('lyric_editor_audition_source_toggle'),
                    avatar: Icon(
                      audition.auditionSource == AudioSourceType.vocals
                          ? Icons.record_voice_over_rounded
                          : Icons.music_note_rounded,
                      size: 16,
                    ),
                    tooltip: audition.auditionSource == AudioSourceType.vocals
                        ? '当前试听人声轨，点击切换为原曲试听'
                        : '当前试听原曲，点击切换为人声轨试听',
                    label: Text(
                      audition.auditionSource == AudioSourceType.vocals
                          ? '人声试听'
                          : '原曲试听',
                    ),
                    onPressed: () => onSwitch(
                      audition.auditionSource == AudioSourceType.vocals
                          ? AudioSourceType.original
                          : AudioSourceType.vocals,
                    ),
                  ),
              ]),
              _controlGroup([
                LyricSuggestedReviewChip(
                  selected: review.filter == LyricReviewFilter.suggested,
                  queue: review.queue,
                  onChanged: review.onFilterChanged,
                ),
                FilterChip(
                  selected: review.followPlayback,
                  onSelected: review.onFollowPlaybackChanged,
                  avatar: Icon(
                    review.followPlayback
                        ? Icons.my_location_rounded
                        : Icons.location_disabled_rounded,
                    size: 16,
                  ),
                  tooltip: LyricListFollowStrings.tooltip,
                  label: const Text('跟随播放'),
                ),
                if (onToggleWaveformTimeline != null)
                  FilterChip(
                    key: waveformToggleKey,
                    selected: showWaveformTimeline,
                    onSelected: (_) => onToggleWaveformTimeline!(),
                    avatar: const Icon(Icons.graphic_eq_rounded, size: 16),
                    tooltip: showWaveformTimeline
                        ? '收起波形时间轴'
                        : '展开波形时间轴，直观对照人声波形与歌词时间边界',
                    label: const Text('波形轴'),
                  ),
                if (review.filter == LyricReviewFilter.suggested)
                  Tooltip(
                    message: LyricReviewStrings.loopCurrentLineHelp,
                    child: FilterChip(
                      selected: audition.loopCurrentLine,
                      onSelected: audition.onLoopCurrentLineChanged,
                      avatar: const Icon(Icons.repeat_rounded, size: 16),
                      label: const Text(
                        LyricReviewStrings.loopCurrentLineLabel,
                      ),
                    ),
                  ),
              ]),
              _OffsetMenu(offset: offset, onChanged: onUpdateOffset),
              // A static label while a pass runs: a spinner here would keep
              // the editor animating behind every proofreading dialog.
              if (showProofreadMenu) ...[
                Container(width: 1, height: 24, color: AppColors.borderSubtle),
                _controlGroup([
                  if (proofread.autoProofreadRunning ||
                      proofread.onAutoProofread != null)
                    Tooltip(
                      message: AutoProofreadStrings.tooltip,
                      child: FilledButton.icon(
                        onPressed: proofread.onAutoProofread,
                        icon: Icon(
                          proofread.autoProofreadRunning
                              ? Icons.hourglass_top_rounded
                              : Icons.bolt_rounded,
                          size: 18,
                        ),
                        label: Text(
                          proofread.autoProofreadRunning
                              ? AutoProofreadStrings.runningLabel
                              : AutoProofreadStrings.actionTitle,
                        ),
                      ),
                    ),
                  if (proofread.onReplaceOnlineLyrics != null)
                    Tooltip(
                      message: '联网替换整首歌词：搜索并预览在线带时间轴歌词，自动保留撤销点',
                      child: OutlinedButton.icon(
                        key: const ValueKey(
                          'lyric_editor_online_replace_action',
                        ),
                        onPressed: proofread.onReplaceOnlineLyrics,
                        icon: const Icon(
                          Icons.travel_explore_rounded,
                          size: 18,
                        ),
                        label: const Text('联网换词'),
                      ),
                    ),
                  if (proofread.onAgentWorkbench != null)
                    Tooltip(
                      message: '连接 OpenCode 等本地 AI 代理全自动校对歌词',
                      child: OutlinedButton.icon(
                        key: const ValueKey('lyric_editor_agent_mcp_action'),
                        onPressed: proofread.onAgentWorkbench,
                        icon: const Icon(Icons.smart_toy_outlined, size: 18),
                        label: const Text('AI 代理校对'),
                      ),
                    ),
                  LyricProofreadMenuButton.forActions(
                    proofread,
                    excludePromotedToolbarActions: true,
                    simplifiedMenu: true,
                  ),
                ]),
              ],
            ],
          ),
          if (player.belongsToProject) ...[
            const SizedBox(height: AppSpacing.md),
            SeekableProgressBar(
              state: player.state,
              onSeek: player.onSeek,
              compact: true,
              showPreciseTime: true,
            ),
          ],
        ],
      ),
    );
  }

  /// Controls that act as one group: `AppSpacing.sm` inside, while the
  /// strip's [Wrap] separates groups by `AppSpacing.md`.
  static Widget _controlGroup(List<Widget> children) => Wrap(
    spacing: AppSpacing.sm,
    runSpacing: AppSpacing.sm,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: children,
  );
}

/// The editor actions that are not used on every line.
///
/// These used to be first-class buttons in the control strip or in the app bar
/// (insert at playback position appeared in two places at once). One menu keeps
/// them reachable without asking the user to scan for them on every screenshot.
class LyricEditorOverflowMenu extends StatelessWidget {
  /// Null when there is nothing to undo/redo; the entry then stays visible but
  /// disabled, so the shortcut is discoverable before it is needed.
  final VoidCallback? onUndo;
  final VoidCallback? onRedo;
  final String? undoLabel;
  final String? redoLabel;
  final bool canExport;
  final VoidCallback onExport;
  final VoidCallback? onMultiformatExport;
  final bool showWaveformTimeline;
  final VoidCallback? onToggleWaveformTimeline;
  final VoidCallback? onDualAsrDiffWorkbench;
  final VoidCallback? onInsertAtPlayback;
  final VoidCallback? onOpenPlayer;

  /// Opens 跳到行 (D-067); null leaves the entry out.
  final VoidCallback? onJumpToLine;

  /// Re-runs full-song local recognition directly from the editor.
  final VoidCallback? onRetranscribe;

  /// Clears every line in the current lyric document (with confirmation).
  final VoidCallback? onClearLyrics;

  const LyricEditorOverflowMenu({
    super.key,
    this.onUndo,
    this.onRedo,
    this.undoLabel,
    this.redoLabel,
    required this.canExport,
    required this.onExport,
    this.onMultiformatExport,
    this.showWaveformTimeline = false,
    this.onToggleWaveformTimeline,
    this.onDualAsrDiffWorkbench,
    required this.onInsertAtPlayback,
    required this.onOpenPlayer,
    this.onJumpToLine,
    this.onRetranscribe,
    this.onClearLyrics,
  });

  static const jumpToLineKey = ValueKey('lyric_editor_jump_to_line');
  static const retranscribeKey = ValueKey('lyric_editor_retranscribe');
  static const clearLyricsKey = ValueKey('lyric_editor_clear_lyrics');
  static const multiformatExportKey = ValueKey(
    'lyric_editor_multiformat_export',
  );
  static const toggleWaveformKey = ValueKey('lyric_editor_toggle_waveform');
  static const dualAsrDiffKey = ValueKey('lyric_editor_dual_asr_diff');

  static const double _kMenuWidth = 336;
  static const double _kContentWidth = _kMenuWidth - 32;

  @override
  Widget build(BuildContext context) {
    final openPlayer = onOpenPlayer;
    final undo = onUndo;
    final redo = onRedo;
    final jumpToLine = onJumpToLine;
    final retranscribe = onRetranscribe;
    final clearLyrics = onClearLyrics;
    final hasProjectSection =
        retranscribe != null || canExport || openPlayer != null;
    final itemStyle = lyricEditorMenuItemStyle(minWidth: _kMenuWidth);

    return MenuAnchor(
      alignmentOffset: const Offset(0, 6),
      style: lyricEditorMenuStyle(width: _kMenuWidth),
      menuChildren: [
        const LyricMenuSectionHeader('导航与编辑'),
        if (onToggleWaveformTimeline != null)
          MenuItemButton(
            key: toggleWaveformKey,
            style: itemStyle,
            onPressed: onToggleWaveformTimeline,
            child: LyricMenuRowContent(
              icon: Icons.graphic_eq_rounded,
              title: showWaveformTimeline ? '收起波形时间轴' : '展开波形时间轴',
              detail: '查看 PCM 波形与人声能量，拖曳调整句边界',
              width: _kContentWidth,
            ),
          ),
        if (onDualAsrDiffWorkbench != null)
          MenuItemButton(
            key: dualAsrDiffKey,
            style: itemStyle,
            onPressed: onDualAsrDiffWorkbench,
            child: LyricMenuRowContent(
              icon: Icons.compare_arrows_rounded,
              title: '双引擎对比工作台',
              detail: '并排比较主/辅 ASR 差异并逐行裁决',
              width: _kContentWidth,
            ),
          ),
        if (jumpToLine != null)
          MenuItemButton(
            key: jumpToLineKey,
            style: itemStyle,
            onPressed: jumpToLine,
            child: LyricMenuRowContent(
              icon: Icons.format_list_numbered_rounded,
              title: LyricJumpStrings.title,
              detail: LyricJumpStrings.menuDetail(),
              width: _kContentWidth,
            ),
          ),
        MenuItemButton(
          style: itemStyle,
          onPressed: undo,
          child: LyricMenuRowContent(
            icon: Icons.undo_rounded,
            title: '撤销',
            detail: undo == null
                ? '没有可撤销的修改'
                : '${undoLabel ?? '上一步修改'}（Ctrl/Cmd+Z）',
            width: _kContentWidth,
            enabled: undo != null,
          ),
        ),
        MenuItemButton(
          style: itemStyle,
          onPressed: redo,
          child: LyricMenuRowContent(
            icon: Icons.redo_rounded,
            title: '重做',
            detail: redo == null
                ? '没有可重做的修改'
                : '${redoLabel ?? '上一步撤销'}（Ctrl/Cmd+Shift+Z）',
            width: _kContentWidth,
            enabled: redo != null,
          ),
        ),
        MenuItemButton(
          style: itemStyle,
          onPressed: onInsertAtPlayback,
          child: LyricMenuRowContent(
            icon: Icons.playlist_add_rounded,
            title: '在播放位置插入',
            detail: onInsertAtPlayback == null ? '先试听本工程' : '在当前试听时间插入一行',
            width: _kContentWidth,
            enabled: onInsertAtPlayback != null,
          ),
        ),
        if (hasProjectSection) ...[
          const LyricMenuDivider(),
          const LyricMenuSectionHeader('工程与导出'),
          if (retranscribe != null)
            MenuItemButton(
              key: retranscribeKey,
              style: itemStyle,
              onPressed: retranscribe,
              child: const LyricMenuRowContent(
                icon: Icons.refresh_rounded,
                title: '重新识别整首歌词',
                detail: '备份当前歌词并重新运行本地识别',
                width: _kContentWidth,
              ),
            ),
          if (canExport)
            MenuItemButton(
              style: itemStyle,
              onPressed: onExport,
              child: const LyricMenuRowContent(
                icon: Icons.download_rounded,
                title: '导出歌词',
                detail: 'LRC、逐字 LRC、ASS 卡拉 OK、SRT、WebVTT 或纯文本',
                width: _kContentWidth,
              ),
            ),
          if (canExport && onMultiformatExport != null)
            MenuItemButton(
              key: multiformatExportKey,
              style: itemStyle,
              onPressed: onMultiformatExport,
              child: const LyricMenuRowContent(
                icon: Icons.file_download_done_rounded,
                title: '多格式卡拉 OK 导出',
                detail: 'LRC / ELRC / ASS / SRT / VTT / TTML（含实时预览与原子写入）',
                width: _kContentWidth,
              ),
            ),
          if (openPlayer != null)
            MenuItemButton(
              style: itemStyle,
              onPressed: openPlayer,
              child: const LyricMenuRowContent(
                icon: Icons.open_in_full_rounded,
                title: '完整播放器',
                detail: '全屏播放并对照歌词',
                width: _kContentWidth,
              ),
            ),
        ],
        if (clearLyrics != null) ...[
          const LyricMenuDivider(),
          MenuItemButton(
            key: clearLyricsKey,
            style: itemStyle,
            onPressed: clearLyrics,
            child: const LyricMenuRowContent(
              icon: Icons.delete_sweep_outlined,
              title: '清空当前歌词',
              detail: '清空全部歌词行，可撤销或重新识别',
              width: _kContentWidth,
              destructive: true,
            ),
          ),
        ],
      ],
      builder: (context, controller, child) {
        void open() {
          if (controller.isOpen) {
            controller.close();
          } else {
            controller.open();
          }
        }

        return IconButton(
          tooltip: '更多',
          onPressed: open,
          icon: const Icon(Icons.more_vert_rounded),
        );
      },
    );
  }
}

/// Read-only line statistics, as one line of text instead of four pills.
///
/// The review count lives on the 建议复核 chip (D-068), so this line only says
/// what the document is. "未评分 N" is information, not a warning: it says the
/// engine returned no probabilities for those lines, instead of a red `0`
/// that reads like "everything was checked and is fine".
class _StatusLine extends StatelessWidget {
  final int lineCount;
  final String language;
  final LyricReviewQueue review;

  const _StatusLine({
    required this.lineCount,
    required this.language,
    required this.review,
  });

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(
      context,
    ).textTheme.labelSmall?.copyWith(color: AppColors.textTertiary);
    Widget item(String text, {String? tooltip}) {
      final label = Text(text, style: style);
      if (tooltip == null) return label;
      return Tooltip(message: tooltip, child: label);
    }

    final items = <Widget>[
      item('$lineCount 行'),
      if (language.trim().isNotEmpty)
        item(
          RecognitionReviewSummary.languageLabel(language.trim().toLowerCase()),
        ),
      if (review.unscoredLines > 0)
        item(
          '未评分 ${review.unscoredLines}',
          tooltip:
              '引擎没有为这些行返回分数，置信度不参与它们的排序；'
              '需要复核时按结构与时间轴证据排队。',
        ),
    ];

    return Wrap(
      spacing: AppSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (var index = 0; index < items.length; index++) ...[
          if (index > 0) Text('·', style: style),
          items[index],
        ],
      ],
    );
  }
}

/// The review filter: one chip, on for the 建议复核 queue and off for every
/// line (D-068).
///
/// It replaced a menu of 全部 / 待复核 / 低置信度 whose entries were all slices
/// of the same [LyricReviewQueue]. The count is on the chip; how the queue
/// splits into 必看 and 留意 and the most common reasons are in its tooltip.
/// An empty queue leaves the chip disabled unless it is already on, so the
/// user can always get back to every line.
class LyricSuggestedReviewChip extends StatelessWidget {
  final bool selected;
  final LyricReviewQueue queue;
  final ValueChanged<LyricReviewFilter> onChanged;

  const LyricSuggestedReviewChip({
    super.key,
    required this.selected,
    required this.queue,
    required this.onChanged,
  });

  static const chipKey = ValueKey('lyric_review_suggested_filter');

  @override
  Widget build(BuildContext context) {
    final mustCheck = queue.mustCheckCount > 0;
    final enabled = selected || !queue.isEmpty;
    return FilterChip(
      key: chipKey,
      selected: selected,
      onSelected: enabled
          ? (value) => onChanged(
              value ? LyricReviewFilter.suggested : LyricReviewFilter.all,
            )
          : null,
      avatar: Icon(
        Icons.fact_check_outlined,
        size: 16,
        // Strong evidence is a caution, not a success state.
        color: mustCheck && !selected ? AppColors.warning : null,
      ),
      tooltip: LyricSuggestedReviewStrings.chipTooltip(
        queue,
        selected: selected,
      ),
      label: Text(LyricSuggestedReviewStrings.chip(queue.needsReviewCount)),
    );
  }
}

/// Global offset nudge, collapsed into one button that shows the current value.
class _OffsetMenu extends StatelessWidget {
  final Duration offset;
  final ValueChanged<Duration> onChanged;

  const _OffsetMenu({required this.offset, required this.onChanged});

  static const double _kMenuWidth = 268;
  static const double _kContentWidth = _kMenuWidth - 32;

  @override
  Widget build(BuildContext context) {
    final itemStyle = lyricEditorMenuItemStyle(minWidth: _kMenuWidth);
    return MenuAnchor(
      alignmentOffset: const Offset(0, 6),
      style: lyricEditorMenuStyle(width: _kMenuWidth),
      menuChildren: [
        MenuItemButton(
          style: itemStyle,
          onPressed: () =>
              onChanged(offset - const Duration(milliseconds: 100)),
          child: const LyricMenuRowContent(
            icon: Icons.remove_rounded,
            title: '提前 100ms',
            detail: '歌词整体早一点出现',
            width: _kContentWidth,
          ),
        ),
        MenuItemButton(
          style: itemStyle,
          onPressed: () =>
              onChanged(offset + const Duration(milliseconds: 100)),
          child: const LyricMenuRowContent(
            icon: Icons.add_rounded,
            title: '延后 100ms',
            detail: '歌词整体晚一点出现',
            width: _kContentWidth,
          ),
        ),
        const LyricMenuDivider(),
        MenuItemButton(
          style: itemStyle,
          onPressed: offset == Duration.zero
              ? null
              : () => onChanged(Duration.zero),
          child: LyricMenuRowContent(
            icon: Icons.restart_alt_rounded,
            title: '归零',
            detail: offset == Duration.zero ? '当前无偏移' : '恢复为不偏移',
            width: _kContentWidth,
            enabled: offset != Duration.zero,
          ),
        ),
      ],
      builder: (context, controller, child) {
        return Tooltip(
          message: '全局偏移：整首歌词统一平移，不影响单行时间',
          child: OutlinedButton.icon(
            onPressed: () =>
                controller.isOpen ? controller.close() : controller.open(),
            icon: const Icon(Icons.tune_rounded, size: 18),
            label: Text(
              '偏移 ${_formatSignedDuration(offset)}',
              style: const TextStyle(
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        );
      },
    );
  }
}

String _formatSignedDuration(Duration duration) {
  if (duration == Duration.zero) return '0ms';
  final sign = duration.isNegative ? '-' : '+';
  final milliseconds = duration.inMilliseconds.abs();
  if (milliseconds >= 1000) {
    return '$sign${(milliseconds / 1000).toStringAsFixed(1)}s';
  }
  return '$sign${milliseconds}ms';
}
