import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../lyrics/domain/online/mobile_lyrics_batch_matcher.dart';
import '../controllers/mobile_batch_lyrics_controller.dart';

/// Compact mobile card driving automatic batch online-lyrics matching on
/// [MobileLyricsScreen].
class MobileBatchLyricsBanner extends StatelessWidget {
  final MobileBatchLyricsController controller;
  final int missingCount;
  final VoidCallback onStart;

  const MobileBatchLyricsBanner({
    super.key,
    required this.controller,
    required this.missingCount,
    required this.onStart,
  });

  static const Key startButtonKey = ValueKey('mobile-batch-lyrics:start');
  static const Key pauseButtonKey = ValueKey('mobile-batch-lyrics:pause');
  static const Key resumeButtonKey = ValueKey('mobile-batch-lyrics:resume');
  static const Key cancelButtonKey = ValueKey('mobile-batch-lyrics:cancel');
  static const Key retryButtonKey = ValueKey('mobile-batch-lyrics:retry');
  static const Key dismissButtonKey = ValueKey('mobile-batch-lyrics:dismiss');

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final phase = controller.phase;
        final progress = controller.progress;
        if (!controller.isAvailable) return const SizedBox.shrink();
        if (phase == MobileBatchLyricsPhase.idle && missingCount <= 0) {
          return const SizedBox.shrink();
        }

        return Material(
          color: AppColors.bgSurface,
          borderRadius: BorderRadius.circular(AppSpacing.radiusLarge),
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: switch (phase) {
              MobileBatchLyricsPhase.idle => _buildIdle(context),
              MobileBatchLyricsPhase.running ||
              MobileBatchLyricsPhase.paused => _buildRunning(
                context,
                progress!,
                paused: phase == MobileBatchLyricsPhase.paused,
              ),
              MobileBatchLyricsPhase.completed => _buildCompleted(
                context,
                progress!,
              ),
            },
          ),
        );
      },
    );
  }

  Widget _buildIdle(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.accentContainer,
                borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
              ),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.sm),
                child: Icon(
                  Icons.auto_awesome_rounded,
                  color: AppColors.onAccentContainer,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '自动联网匹配歌词',
                    style: textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    '为 $missingCount 首未配歌词的本地歌曲自动搜索高置信度带时间轴歌词，不确定的会留给你手动确认。',
                    style: textTheme.bodySmall?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        FilledButton.icon(
          key: startButtonKey,
          onPressed: onStart,
          icon: const Icon(Icons.cloud_download_outlined),
          label: Text('一键自动匹配全部（$missingCount 首）'),
        ),
      ],
    );
  }

  Widget _buildRunning(
    BuildContext context,
    MobileBatchMatchProgress progress, {
    required bool paused,
  }) {
    final textTheme = Theme.of(context).textTheme;
    final currentTitle = progress.currentTrackTitle;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                paused
                    ? '自动匹配已暂停（${progress.completed}/${progress.total}）'
                    : '正在自动匹配歌词（${progress.completed}/${progress.total}）',
                style: textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Text(
              '${(progress.fraction * 100).round()}%',
              style: textTheme.labelMedium?.copyWith(
                color: AppColors.accent,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        if (currentTitle != null && currentTitle.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            '当前：$currentTitle',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.bodySmall?.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
          child: LinearProgressIndicator(
            value: progress.fraction,
            minHeight: 6,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        _StatsRow(progress: progress),
        const SizedBox(height: AppSpacing.sm),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            if (paused)
              FilledButton.tonalIcon(
                key: resumeButtonKey,
                onPressed: controller.resume,
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('继续'),
              )
            else
              OutlinedButton.icon(
                key: pauseButtonKey,
                onPressed: controller.pause,
                icon: const Icon(Icons.pause_rounded),
                label: const Text('暂停'),
              ),
            const SizedBox(width: AppSpacing.sm),
            TextButton(
              key: cancelButtonKey,
              onPressed: controller.cancel,
              child: const Text('取消'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildCompleted(
    BuildContext context,
    MobileBatchMatchProgress progress,
  ) {
    final textTheme = Theme.of(context).textTheme;
    final headline = progress.isCancelled
        ? '已取消自动匹配（已处理 ${progress.completed}/${progress.total} 首）'
        : '自动匹配完成（共处理 ${progress.completed} 首）';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          headline,
          style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: AppSpacing.sm),
        _StatsRow(progress: progress),
        const SizedBox(height: AppSpacing.sm),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            if (progress.failed > 0) ...[
              FilledButton.tonalIcon(
                key: retryButtonKey,
                onPressed: controller.retryFailed,
                icon: const Icon(Icons.refresh_rounded),
                label: Text('重试失败项（${progress.failed}）'),
              ),
              const SizedBox(width: AppSpacing.sm),
            ],
            TextButton(
              key: dismissButtonKey,
              onPressed: controller.dismissSummary,
              child: const Text('收起'),
            ),
          ],
        ),
      ],
    );
  }
}

class _StatsRow extends StatelessWidget {
  final MobileBatchMatchProgress progress;

  const _StatsRow({required this.progress});

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xs,
      children: [
        _StatPill(
          label: '已自动配对 ${progress.autoApplied}',
          color: AppColors.accent,
        ),
        if (progress.needsReview > 0)
          _StatPill(
            label: '待确认 ${progress.needsReview}',
            color: AppColors.warning,
          ),
        if (progress.notFound + progress.skipped > 0)
          _StatPill(
            label: '未找到 ${progress.notFound + progress.skipped}',
            color: AppColors.textSecondary,
          ),
        if (progress.failed > 0)
          _StatPill(label: '失败 ${progress.failed}', color: AppColors.errorText),
      ],
    );
  }
}

class _StatPill extends StatelessWidget {
  final String label;
  final Color color;

  const _StatPill({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: color.withAlpha(24),
        borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Short status badge shown on a song row after a batch run.
String? mobileBatchDecisionBadge(MobileBatchMatchDecision? decision) {
  return switch (decision) {
    MobileBatchMatchDecision.autoApplied => '已自动配对',
    MobileBatchMatchDecision.needsReview => '待确认',
    MobileBatchMatchDecision.notFound ||
    MobileBatchMatchDecision.skippedCachedMiss => '未找到',
    MobileBatchMatchDecision.failed => '匹配失败',
    MobileBatchMatchDecision.cancelled || null => null,
  };
}
