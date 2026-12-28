import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../domain/models/playback_state.dart';

/// 可交互的播放进度条，供所有播放界面与底部固定播放条共用。
///
/// 交互约定：
/// - 鼠标悬停：在轨道上方显示光标处的 `mm:ss` 气泡；
/// - 点击或拖动：均只在松手时落一次最终位置，点击触发一次 seek、
///   拖动触发一次最终 seek，短距离拖动同样按落点跳转；
/// - 时长未知或 [enabled] 为 false 时只显示进度，不响应交互；
/// - 若传入 [loopStart]（及可选 [loopEnd]），会在轨道上直观标出 A-B 复读起点、
///   终点与区间高亮带。
///
/// [SeekableProgressBar.mini] 用于主界面底部固定播放条：细轨道、无滑块、
/// 无时间文本行，但保留悬停气泡、A-B 区间标记与点击/拖动跳转。
class SeekableProgressBar extends StatefulWidget {
  final PlaybackState state;
  final ValueChanged<Duration> onSeek;
  final bool compact;
  final bool enabled;
  final bool mini;
  final bool showPreciseTime;
  final double? hitHeight;
  final Color? activeColor;
  final Color? inactiveColor;
  final Color? thumbColor;
  final Duration? loopStart;
  final Duration? loopEnd;
  final Color? loopColor;

  const SeekableProgressBar({
    super.key,
    required this.state,
    required this.onSeek,
    this.compact = false,
    this.enabled = true,
    this.showPreciseTime = false,
    this.hitHeight,
    this.activeColor,
    this.inactiveColor,
    this.thumbColor,
    this.loopStart,
    this.loopEnd,
    this.loopColor,
  }) : mini = false;

  const SeekableProgressBar.mini({
    super.key,
    required this.state,
    required this.onSeek,
    this.enabled = true,
    this.hitHeight,
    this.activeColor,
    this.inactiveColor,
    this.loopStart,
    this.loopEnd,
    this.loopColor,
  }) : mini = true,
       compact = true,
       showPreciseTime = false,
       thumbColor = null;

  @override
  State<SeekableProgressBar> createState() => _SeekableProgressBarState();
}

class _SeekableProgressBarState extends State<SeekableProgressBar> {
  /// 拖动中的目标位置（0..1），非拖动时为 null。
  double? _dragFraction;

  /// 鼠标悬停位置（0..1），离开后为 null。
  double? _hoverFraction;

  bool get _canSeek {
    final durationMs = widget.state.duration?.inMilliseconds ?? 0;
    return widget.enabled && durationMs > 0;
  }

  @override
  Widget build(BuildContext context) {
    final duration = widget.state.duration;
    final durationMs = duration?.inMilliseconds ?? 0;
    final baseFraction = durationMs > 0
        ? (widget.state.position.inMilliseconds / durationMs).clamp(0.0, 1.0)
        : 0.0;
    final displayFraction = _dragFraction ?? baseFraction;
    final displayPosition = duration != null
        ? Duration(milliseconds: (displayFraction * durationMs).round())
        : widget.state.position;
    final hintFraction = _dragFraction ?? _hoverFraction;
    final hintPosition = hintFraction != null && duration != null
        ? Duration(milliseconds: (hintFraction * durationMs).round())
        : null;
    final hitHeight = widget.hitHeight ?? (widget.mini ? 16.0 : 32.0);
    final trackHeight = widget.mini
        ? 3.0
        : widget.showPreciseTime
        ? 4.0
        : (widget.compact ? 3.0 : 4.0);
    final activeColor = widget.activeColor ?? AppColors.accent;
    final inactiveColor = widget.inactiveColor ?? AppColors.bgHighlight;
    final thumbRadius = widget.mini
        ? 0.0
        : widget.showPreciseTime
        ? 6.0
        : (widget.compact ? 5.0 : 7.0);
    final thumbColor = widget.thumbColor ?? activeColor;
    final hintWidth = widget.showPreciseTime ? 68.0 : 52.0;

    final loopStart = widget.loopStart;
    final loopEnd = widget.loopEnd;
    final double? loopStartFraction = durationMs > 0 && loopStart != null
        ? (loopStart.inMilliseconds / durationMs).clamp(0.0, 1.0).toDouble()
        : null;
    final bool hasLoopRange =
        loopStartFraction != null && loopEnd != null && loopEnd > loopStart!;
    final double? loopEndFraction = hasLoopRange
        ? (loopEnd.inMilliseconds / durationMs).clamp(0.0, 1.0).toDouble()
        : null;
    final loopColor = widget.loopColor ?? AppColors.accent;
    final markerHeight = widget.mini ? 8.0 : 14.0;

    final bar = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return MouseRegion(
          cursor: _canSeek ? SystemMouseCursors.click : MouseCursor.defer,
          onHover: _canSeek
              ? (event) => _updateHover(event.localPosition.dx, width)
              : null,
          onExit: _canSeek
              ? (_) => setState(() => _hoverFraction = null)
              : null,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: !_canSeek
                ? null
                : (event) => _handlePointerDown(
                    event.localPosition.dx,
                    width,
                    durationMs,
                  ),
            onPointerMove: !_canSeek
                ? null
                : (event) => _updateDrag(event.localPosition.dx, width),
            onPointerUp: !_canSeek
                ? null
                : (event) => _handlePointerUp(
                    event.localPosition.dx,
                    width,
                    durationMs,
                  ),
            onPointerCancel: !_canSeek
                ? null
                : (_) => setState(() {
                    _dragFraction = null;
                  }),
            child: SizedBox(
              height: hitHeight,
              width: double.infinity,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Align(
                    alignment: Alignment.center,
                    child: Container(
                      height: trackHeight,
                      decoration: BoxDecoration(
                        color: inactiveColor,
                        borderRadius: BorderRadius.circular(trackHeight),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: displayFraction,
                      child: Container(
                        height: trackHeight,
                        decoration: BoxDecoration(
                          color: activeColor,
                          borderRadius: BorderRadius.circular(trackHeight),
                        ),
                      ),
                    ),
                  ),
                  if (hasLoopRange &&
                      loopEndFraction != null &&
                      loopEndFraction > loopStartFraction)
                    Positioned(
                      left: loopStartFraction * width,
                      width: math.max(
                        2.0,
                        (loopEndFraction - loopStartFraction) * width,
                      ),
                      top: (hitHeight - trackHeight - 4) / 2,
                      height: trackHeight + 4,
                      child: IgnorePointer(
                        child: Container(
                          key: const ValueKey('seekable-progress:ab-range'),
                          decoration: BoxDecoration(
                            color: loopColor.withAlpha(72),
                            borderRadius: BorderRadius.circular(trackHeight),
                            border: Border.all(
                              color: loopColor.withAlpha(180),
                              width: 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (loopStartFraction != null)
                    Positioned(
                      left: (loopStartFraction * width - 1.5).clamp(
                        0.0,
                        math.max(0.0, width - 3.0),
                      ),
                      top: (hitHeight - markerHeight) / 2,
                      child: IgnorePointer(
                        child: Container(
                          key: const ValueKey('seekable-progress:ab-marker-a'),
                          width: 3,
                          height: markerHeight,
                          decoration: BoxDecoration(
                            color: loopColor,
                            borderRadius: BorderRadius.circular(
                              AppSpacing.radiusSmall,
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (hasLoopRange && loopEndFraction != null)
                    Positioned(
                      left: (loopEndFraction * width - 1.5).clamp(
                        0.0,
                        math.max(0.0, width - 3.0),
                      ),
                      top: (hitHeight - markerHeight) / 2,
                      child: IgnorePointer(
                        child: Container(
                          key: const ValueKey('seekable-progress:ab-marker-b'),
                          width: 3,
                          height: markerHeight,
                          decoration: BoxDecoration(
                            color: loopColor,
                            borderRadius: BorderRadius.circular(
                              AppSpacing.radiusSmall,
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (thumbRadius > 0)
                    Positioned(
                      left: _thumbLeft(width, displayFraction, thumbRadius),
                      top: (hitHeight - thumbRadius * 2) / 2,
                      child: IgnorePointer(
                        child: Container(
                          width: thumbRadius * 2,
                          height: thumbRadius * 2,
                          decoration: BoxDecoration(
                            color: thumbColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ),
                  if (_canSeek && hintFraction != null)
                    _TimeHint(
                      left: _hintLeft(width, hintFraction, hintWidth),
                      top: -(AppSpacing.xs + 18),
                      width: hintWidth,
                      label: _formatTime(hintPosition ?? Duration.zero),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          slider: true,
          enabled: _canSeek,
          label: '播放进度',
          value: _formatTime(displayPosition),
          increasedValue: _formatTime(
            _clampToDuration(
              widget.state.position + const Duration(seconds: 5),
            ),
          ),
          decreasedValue: _formatTime(
            _clampToDuration(
              widget.state.position - const Duration(seconds: 5),
            ),
          ),
          onIncrease: _canSeek ? () => _seekRelative(1) : null,
          onDecrease: _canSeek ? () => _seekRelative(-1) : null,
          child: bar,
        ),
        if (!widget.mini)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            child: Row(
              children: [
                if (widget.showPreciseTime)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.bgSurface,
                      borderRadius: BorderRadius.circular(
                        AppSpacing.radiusSmall,
                      ),
                      border: Border.all(color: AppColors.borderSubtle),
                    ),
                    child: Text(
                      _formatTime(displayPosition),
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  )
                else
                  Text(
                    _formatTime(displayPosition),
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: AppColors.textTertiary,
                    ),
                  ),
                const Spacer(),
                Text(
                  widget.state.duration != null
                      ? _formatTime(widget.state.duration!)
                      : (widget.showPreciseTime ? '--:--.--' : '--:--'),
                  style:
                      (widget.showPreciseTime
                              ? Theme.of(context).textTheme.labelMedium
                              : Theme.of(context).textTheme.labelSmall)
                          ?.copyWith(
                            color: widget.showPreciseTime
                                ? AppColors.textSecondary
                                : AppColors.textTertiary,
                            fontWeight: widget.showPreciseTime
                                ? FontWeight.w600
                                : null,
                            fontFeatures: widget.showPreciseTime
                                ? const [FontFeature.tabularFigures()]
                                : null,
                          ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  double _thumbLeft(double width, double fraction, double radius) {
    return (fraction * width - radius).clamp(
      0.0,
      math.max(0.0, width - radius * 2),
    );
  }

  double _hintLeft(double width, double fraction, double hintWidth) {
    return (fraction * width - hintWidth / 2).clamp(
      0.0,
      math.max(0.0, width - hintWidth),
    );
  }

  void _updateHover(double dx, double width) {
    if (width <= 0) return;
    setState(() => _hoverFraction = (dx / width).clamp(0.0, 1.0));
  }

  void _updateDrag(double dx, double width) {
    if (width <= 0 || _dragFraction == null) return;
    setState(() => _dragFraction = (dx / width).clamp(0.0, 1.0));
  }

  void _handlePointerDown(double dx, double width, int durationMs) {
    if (width <= 0 || durationMs <= 0) return;
    final fraction = (dx / width).clamp(0.0, 1.0);
    setState(() {
      _dragFraction = fraction;
      _hoverFraction = fraction;
    });
    // 不按下即求：点击与拖动统一在松手时只落一次最终位置，避免拖动
    // 产生“按下一次 + 松手一次”两次 seek。
  }

  void _handlePointerUp(double dx, double width, int durationMs) {
    final wasDragging = _dragFraction != null;
    if (!wasDragging || width <= 0 || durationMs <= 0) return;
    final fraction = (dx / width).clamp(0.0, 1.0);
    final target = Duration(milliseconds: (fraction * durationMs).round());
    setState(() {
      _dragFraction = null;
    });
    // 松手时只执行一次最终跳转；短距离拖动也按落点 seek，不再按移动
    // 距离阈值过滤，保证轻微拖动也能准确落点。
    widget.onSeek(target);
  }

  void _seekRelative(int direction) {
    final duration = widget.state.duration;
    if (duration == null) return;
    widget.onSeek(
      _clampToDuration(
        widget.state.position + Duration(seconds: 5 * direction),
      ),
    );
  }

  Duration _clampToDuration(Duration target) {
    final duration = widget.state.duration;
    if (duration == null) return target;
    if (target < Duration.zero) return Duration.zero;
    if (target > duration) return duration;
    return target;
  }

  String _formatTime(Duration d) =>
      widget.showPreciseTime ? _formatPreciseDuration(d) : _formatDuration(d);

  static String _formatDuration(Duration d) {
    final minutes = d.inMinutes.toString().padLeft(2, '0');
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  static String _formatPreciseDuration(Duration d) {
    final minutes = d.inMinutes.toString().padLeft(2, '0');
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    final centiseconds = (d.inMilliseconds.remainder(1000) ~/ 10)
        .toString()
        .padLeft(2, '0');
    return '$minutes:$seconds.$centiseconds';
  }
}

class _TimeHint extends StatelessWidget {
  final double left;
  final double top;
  final double width;
  final String label;

  const _TimeHint({
    required this.left,
    required this.top,
    required this.width,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: left,
      top: top,
      child: IgnorePointer(
        child: Container(
          width: width,
          padding: const EdgeInsets.symmetric(vertical: 2),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.bgElevated,
            borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
            border: Border.all(color: AppColors.bgHighlight),
            boxShadow: [
              BoxShadow(
                color: AppColors.shadowNear,
                blurRadius: 8,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: AppColors.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}
