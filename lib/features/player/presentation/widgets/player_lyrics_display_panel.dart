import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../project/domain/models/lyric_document.dart';
import 'bilingual_lyric_display.dart';

/// How the main player screen shows the lyrics of the playing song
/// (round 68, 图1): one icon button on the player card cycles through these.
///
/// * [hidden] — no panel; the first press turns the lyrics on.
/// * [display] — 默认显示: every line laid out, the playing line marked but
///   the list never moves on its own.
/// * [follow] — 滚动歌词界面: the list follows playback and keeps the
///   playing line in view, like the karaoke surfaces.
enum PlayerLyricsDisplayMode { hidden, display, follow }

/// Labels and button copy for [PlayerLyricsDisplayMode].
abstract final class PlayerLyricsDisplayStrings {
  static const String panelTitle = '歌词';
  static const String displayLabel = '默认显示';
  static const String followLabel = '滚动歌词';

  static String modeName(PlayerLyricsDisplayMode mode) => switch (mode) {
    PlayerLyricsDisplayMode.hidden => '关闭',
    PlayerLyricsDisplayMode.display => displayLabel,
    PlayerLyricsDisplayMode.follow => followLabel,
  };

  /// What the toggle button does when pressed in [mode].
  static String cycleHint(PlayerLyricsDisplayMode mode) => switch (mode) {
    PlayerLyricsDisplayMode.hidden => '显示歌词（默认显示）',
    PlayerLyricsDisplayMode.display => '切换到滚动歌词（跟随播放），或收起歌词',
    PlayerLyricsDisplayMode.follow => '收起歌词',
  };

  /// What the button icon means in [mode].
  static IconData modeIcon(PlayerLyricsDisplayMode mode) => switch (mode) {
    PlayerLyricsDisplayMode.hidden => Icons.lyrics_outlined,
    PlayerLyricsDisplayMode.display => Icons.subject_rounded,
    PlayerLyricsDisplayMode.follow => Icons.vertical_align_center_rounded,
  };

  static String emptyLines = '这首歌还没有歌词。';
  static String emptyTimedLines = '这首歌的歌词还没有时间轴，默认显示全部文本。';
}

/// The index of the line playing at [position], or null before the first
/// line. Between two lines the earlier one still counts as current, which is
/// what a singer expects while a line's tail rings out.
int? currentLyricLineIndex(List<LyricLine> lines, Duration position) {
  var low = 0;
  var high = lines.length - 1;
  int? result;
  while (low <= high) {
    final mid = (low + high) >> 1;
    if (lines[mid].startTime <= position) {
      result = mid;
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  return result;
}

/// The icon button on the player card that cycles the lyric display
/// (hidden → 默认显示 → 滚动歌词 → hidden). Disabled until the song has
/// lyrics to show.
class PlayerLyricsModeButton extends StatelessWidget {
  const PlayerLyricsModeButton({
    super.key,
    required this.mode,
    required this.hasLyrics,
    required this.onCycle,
  });

  final PlayerLyricsDisplayMode mode;
  final bool hasLyrics;
  final VoidCallback onCycle;

  @override
  Widget build(BuildContext context) {
    final enabled = hasLyrics || mode != PlayerLyricsDisplayMode.hidden;
    return IconButton(
      onPressed: enabled ? onCycle : null,
      tooltip: hasLyrics
          ? '歌词显示：${PlayerLyricsDisplayStrings.modeName(mode)}'
          : '这首歌还没有歌词',
      icon: Icon(PlayerLyricsDisplayStrings.modeIcon(mode)),
      style: IconButton.styleFrom(
        foregroundColor: mode == PlayerLyricsDisplayMode.hidden
            ? AppColors.textSecondary
            : AppColors.accent,
      ),
    );
  }
}

/// The lyric panel of the main player screen: [PlayerLyricsDisplayMode.display]
/// shows every line without moving; [PlayerLyricsDisplayMode.follow] keeps the
/// playing line centred. Tapping a line seeks to it in both modes.
class PlayerLyricsDisplayPanel extends StatefulWidget {
  const PlayerLyricsDisplayPanel({
    super.key,
    required this.lines,
    required this.mode,
    required this.position,
    required this.onSeek,
    this.height = 280,
  });

  final List<LyricLine> lines;

  /// [PlayerLyricsDisplayMode.display] or [PlayerLyricsDisplayMode.follow];
  /// [PlayerLyricsDisplayMode.hidden] renders nothing.
  final PlayerLyricsDisplayMode mode;
  final Duration position;
  final ValueChanged<Duration> onSeek;
  final double height;

  @override
  State<PlayerLyricsDisplayPanel> createState() =>
      _PlayerLyricsDisplayPanelState();
}

class _PlayerLyricsDisplayPanelState extends State<PlayerLyricsDisplayPanel> {
  final ScrollController _scroll = ScrollController();
  bool _showSecondary = true;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant PlayerLyricsDisplayPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.mode == PlayerLyricsDisplayMode.follow &&
        widget.position != oldWidget.position) {
      _scheduleFollow();
    }
    if (widget.mode == PlayerLyricsDisplayMode.follow &&
        oldWidget.mode != PlayerLyricsDisplayMode.follow) {
      _scheduleFollow();
    }
  }

  /// Scrolls the playing line toward the middle of the panel. Best effort:
  /// a user drag wins until the next line change.
  void _scheduleFollow() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final index = currentLyricLineIndex(widget.lines, widget.position);
      if (index == null) return;
      final viewport = _scroll.position.viewportDimension;
      final extent = _showSecondary && hasBilingualLyricLines(widget.lines)
          ? _bilingualLineExtent
          : _lineExtent;
      final target = (index * extent - viewport * 0.38)
          .clamp(0.0, _scroll.position.maxScrollExtent)
          .toDouble();
      if ((_scroll.offset - target).abs() < 12) return;
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    });
  }

  /// Estimated pitch of a single-language row vs. bilingual row.
  static const double _lineExtent = 52;
  static const double _bilingualLineExtent = 68;

  @override
  Widget build(BuildContext context) {
    if (widget.mode == PlayerLyricsDisplayMode.hidden) {
      return const SizedBox.shrink();
    }
    final lines = widget.lines;
    final theme = Theme.of(context);
    if (lines.isEmpty) {
      return _PanelFrame(
        height: 96,
        child: Center(
          child: Text(
            PlayerLyricsDisplayStrings.emptyLines,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: AppColors.textTertiary,
            ),
          ),
        ),
      );
    }
    final current = currentLyricLineIndex(lines, widget.position);
    final hasBilingual = hasBilingualLyricLines(lines);
    return _PanelFrame(
      height: widget.height,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.sm,
              AppSpacing.sm,
              AppSpacing.xs,
            ),
            child: Row(
              children: [
                const Icon(Icons.lyrics_rounded, size: 16),
                const SizedBox(width: AppSpacing.xs),
                Text(
                  '${PlayerLyricsDisplayStrings.panelTitle} · '
                  '${PlayerLyricsDisplayStrings.modeName(widget.mode)}',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: AppColors.textSecondary,
                  ),
                ),
                if (current != null) ...[
                  const SizedBox(width: AppSpacing.sm),
                  Text(
                    '第 ${current + 1} / ${lines.length} 行',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: AppColors.textTertiary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
                const Spacer(),
                if (hasBilingual) ...[
                  _BilingualTogglePill(
                    key: const ValueKey('player-lyrics-bilingual-toggle'),
                    showSecondary: _showSecondary,
                    onTap: () =>
                        setState(() => _showSecondary = !_showSecondary),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                ],
                if (widget.mode == PlayerLyricsDisplayMode.follow)
                  Text(
                    '跟随播放',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: AppColors.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  )
                else
                  Text(
                    '不自动滚动',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: AppColors.textTertiary,
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm,
                0,
                AppSpacing.sm,
                AppSpacing.sm,
              ),
              itemCount: lines.length,
              itemBuilder: (context, index) {
                final line = lines[index];
                final isCurrent = index == current;
                return _LyricPanelLine(
                  line: line,
                  isCurrent: isCurrent,
                  showSecondary: _showSecondary,
                  onTap: () => widget.onSeek(line.startTime),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _BilingualTogglePill extends StatelessWidget {
  const _BilingualTogglePill({
    super.key,
    required this.showSecondary,
    required this.onTap,
  });

  final bool showSecondary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xs + 2,
          vertical: 2,
        ),
        decoration: BoxDecoration(
          color: showSecondary
              ? AppColors.accent.withAlpha(24)
              : AppColors.bgElevated,
          borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
          border: Border.all(
            color: showSecondary
                ? AppColors.accent.withAlpha(110)
                : AppColors.borderMuted,
          ),
        ),
        child: Text(
          showSecondary ? '双语' : '仅原文',
          style: theme.textTheme.labelSmall?.copyWith(
            color: showSecondary ? AppColors.accent : AppColors.textSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _PanelFrame extends StatelessWidget {
  const _PanelFrame({required this.height, required this.child});

  final double height;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 860),
        child: Container(
          height: height,
          width: double.infinity,
          decoration: BoxDecoration(
            color: AppColors.bgSurface,
            borderRadius: BorderRadius.circular(AppSpacing.radiusXLarge),
            border: Border.all(color: AppColors.borderMuted),
          ),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      ),
    );
  }
}

class _LyricPanelLine extends StatelessWidget {
  const _LyricPanelLine({
    required this.line,
    required this.isCurrent,
    required this.showSecondary,
    required this.onTap,
  });

  final LyricLine line;
  final bool isCurrent;
  final bool showSecondary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final empty = line.text.trim().isEmpty;
    final parts = splitBilingualLyricText(line.text);
    final showTranslation = !empty && showSecondary && parts.hasSecondary;
    return Semantics(
      button: true,
      selected: isCurrent,
      label: empty ? '（无歌词的间奏行）' : line.text,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.xs,
          ),
          decoration: BoxDecoration(
            color: isCurrent ? AppColors.accent.withAlpha(24) : null,
            borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 4,
                height: 22,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: isCurrent ? AppColors.accent : Colors.transparent,
                    // Clamped to half the 4 px width, so radiusSmall renders
                    // the same capsule as radius 2 without a raw literal.
                    borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      empty ? '……' : parts.primary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: empty
                            ? AppColors.textTertiary
                            : isCurrent
                            ? AppColors.textPrimary
                            : AppColors.textSecondary,
                        fontWeight: isCurrent
                            ? FontWeight.w700
                            : FontWeight.w400,
                      ),
                    ),
                    if (showTranslation) ...[
                      const SizedBox(height: 2),
                      Text(
                        parts.secondary!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: isCurrent
                              ? AppColors.textSecondary
                              : AppColors.textTertiary,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                _formatTime(line.startTime),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: isCurrent ? AppColors.accent : AppColors.textTertiary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _formatTime(Duration time) {
    final minutes = time.inMinutes;
    final seconds = time.inSeconds % 60;
    final tenths = (time.inMilliseconds % 1000) ~/ 100;
    return '$minutes:${seconds.toString().padLeft(2, '0')}.$tenths';
  }
}
