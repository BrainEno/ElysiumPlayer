import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../lyrics/domain/online/lyric_timing_offset_adjuster.dart';
import '../../../project/domain/models/lyric_document.dart';

/// Opens a mobile modal sheet for fine-tuning lyric timing offset in
/// milliseconds with live preview of shifted timestamps.
///
/// Returns the chosen [Duration] offset when confirmed, or null on cancel.
Future<Duration?> showMobileLyricOffsetSheet(
  BuildContext context, {
  required LyricDocument document,
  Duration initialOffset = Duration.zero,
  String? songTitle,
  LyricTimingOffsetBounds bounds = const LyricTimingOffsetBounds(),
}) {
  return showModalBottomSheet<Duration>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.bgElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(AppSpacing.radiusLarge),
      ),
    ),
    builder: (_) => MobileLyricOffsetSheet(
      document: document,
      initialOffset: initialOffset,
      songTitle: songTitle,
      bounds: bounds,
    ),
  );
}

/// Interactive millisecond offset tuner for mobile lyrics.
class MobileLyricOffsetSheet extends StatefulWidget {
  final LyricDocument document;
  final Duration initialOffset;
  final String? songTitle;
  final LyricTimingOffsetBounds bounds;

  const MobileLyricOffsetSheet({
    super.key,
    required this.document,
    this.initialOffset = Duration.zero,
    this.songTitle,
    this.bounds = const LyricTimingOffsetBounds(),
  });

  static const Key offsetDisplayKey = ValueKey('mobile-offset:display');
  static const Key minusCoarseKey = ValueKey('mobile-offset:minus-coarse');
  static const Key minusFineKey = ValueKey('mobile-offset:minus-fine');
  static const Key resetKey = ValueKey('mobile-offset:reset');
  static const Key plusFineKey = ValueKey('mobile-offset:plus-fine');
  static const Key plusCoarseKey = ValueKey('mobile-offset:plus-coarse');
  static const Key undoKey = ValueKey('mobile-offset:undo');
  static const Key redoKey = ValueKey('mobile-offset:redo');
  static const Key sliderKey = ValueKey('mobile-offset:slider');
  static const Key confirmKey = ValueKey('mobile-offset:confirm');
  static const Key cancelKey = ValueKey('mobile-offset:cancel');

  @override
  State<MobileLyricOffsetSheet> createState() => _MobileLyricOffsetSheetState();
}

class _MobileLyricOffsetSheetState extends State<MobileLyricOffsetSheet> {
  late final LyricTimingOffsetAdjuster _adjuster;

  @override
  void initState() {
    super.initState();
    _adjuster = LyricTimingOffsetAdjuster(
      baseDocument: widget.document,
      initialOffset: widget.initialOffset,
      bounds: widget.bounds,
    );
  }

  void _update(VoidCallback action) {
    setState(action);
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final preview = _adjuster.buildPreview();
    final previewLines = preview.document.lines.take(8).toList(growable: false);
    final minMs = widget.bounds.minOffset.inMilliseconds.toDouble();
    final maxMs = widget.bounds.maxOffset.inMilliseconds.toDouble();
    final currentMs = _adjuster.currentOffset.inMilliseconds.toDouble().clamp(
      minMs,
      maxMs,
    );

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.md,
          AppSpacing.md,
          AppSpacing.md + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '微调歌词时间偏移',
                        style: textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (widget.songTitle != null &&
                          widget.songTitle!.trim().isNotEmpty)
                        Text(
                          widget.songTitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall?.copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  key: MobileLyricOffsetSheet.undoKey,
                  tooltip: '撤销',
                  onPressed: _adjuster.canUndo
                      ? () => _update(_adjuster.undo)
                      : null,
                  icon: const Icon(Icons.undo_rounded),
                ),
                IconButton(
                  key: MobileLyricOffsetSheet.redoKey,
                  tooltip: '重做',
                  onPressed: _adjuster.canRedo
                      ? () => _update(_adjuster.redo)
                      : null,
                  icon: const Icon(Icons.redo_rounded),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            Center(
              child: Text(
                LyricTimingOffsetAdjuster.formatOffset(_adjuster.currentOffset),
                key: MobileLyricOffsetSheet.offsetDisplayKey,
                style: textTheme.headlineSmall?.copyWith(
                  color: AppColors.accent,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '负值让歌词提前显示，正值让歌词延后显示。',
              textAlign: TextAlign.center,
              style: textTheme.bodySmall?.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            Slider(
              key: MobileLyricOffsetSheet.sliderKey,
              value: currentMs,
              min: minMs,
              max: maxMs,
              divisions: ((maxMs - minMs) / 100).round(),
              onChanged: (value) => _update(() {
                final snapped = (value / 100).round() * 100;
                _adjuster.setOffset(Duration(milliseconds: snapped));
              }),
            ),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              children: [
                OutlinedButton(
                  key: MobileLyricOffsetSheet.minusCoarseKey,
                  onPressed: () => _update(_adjuster.nudgeEarlierCoarse),
                  child: const Text('-500ms'),
                ),
                OutlinedButton(
                  key: MobileLyricOffsetSheet.minusFineKey,
                  onPressed: () => _update(_adjuster.nudgeEarlierFine),
                  child: const Text('-100ms'),
                ),
                TextButton(
                  key: MobileLyricOffsetSheet.resetKey,
                  onPressed: _adjuster.hasChange
                      ? () => _update(_adjuster.reset)
                      : null,
                  child: const Text('重置'),
                ),
                OutlinedButton(
                  key: MobileLyricOffsetSheet.plusFineKey,
                  onPressed: () => _update(_adjuster.nudgeLaterFine),
                  child: const Text('+100ms'),
                ),
                OutlinedButton(
                  key: MobileLyricOffsetSheet.plusCoarseKey,
                  onPressed: () => _update(_adjuster.nudgeLaterCoarse),
                  child: const Text('+500ms'),
                ),
              ],
            ),
            if (preview.clampedLineCount > 0) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                '有 ${preview.clampedLineCount} 行开头已自动对齐到 00:00.00，避免出现负时间戳。',
                style: textTheme.bodySmall?.copyWith(color: AppColors.warning),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            Container(
              constraints: const BoxConstraints(maxHeight: 200),
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: AppColors.bgSurface,
                borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
              ),
              child: previewLines.isEmpty
                  ? Text(
                      '暂无可预览的歌词行',
                      style: textTheme.bodySmall?.copyWith(
                        color: AppColors.textTertiary,
                      ),
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      itemCount: previewLines.length,
                      separatorBuilder: (_, _) =>
                          const SizedBox(height: AppSpacing.xs),
                      itemBuilder: (_, index) {
                        final line = previewLines[index];
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              LyricTimingOffsetAdjuster.formatTimestamp(
                                line.startTime,
                              ),
                              style: textTheme.labelSmall?.copyWith(
                                color: AppColors.textTertiary,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Expanded(
                              child: Text(
                                line.text,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: textTheme.bodySmall,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
            ),
            const SizedBox(height: AppSpacing.md),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  key: MobileLyricOffsetSheet.cancelKey,
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                const SizedBox(width: AppSpacing.sm),
                FilledButton(
                  key: MobileLyricOffsetSheet.confirmKey,
                  onPressed: () =>
                      Navigator.pop(context, _adjuster.currentOffset),
                  child: const Text('应用偏移'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
