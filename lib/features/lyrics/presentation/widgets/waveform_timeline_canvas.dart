import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../domain/workbench/waveform_timeline_model.dart';

/// Interactive zoomable PCM waveform + vocal-activity + lyric-segment timeline
/// canvas for the desktop lyric proofreading studio.
class WaveformTimelineCanvas extends StatefulWidget {
  final WaveformEnvelope envelope;
  final List<LyricLine> lines;
  final Duration playhead;
  final int? selectedLineIndex;
  final ({Duration start, Duration end})? auditionLoop;
  final ValueChanged<Duration>? onSeek;
  final ValueChanged<int>? onSelectLine;
  final ValueChanged<int>? onAuditionLine;
  final ValueChanged<SnappedSegmentEdit>? onSegmentChanged;
  final double height;

  const WaveformTimelineCanvas({
    super.key,
    required this.envelope,
    required this.lines,
    required this.playhead,
    this.selectedLineIndex,
    this.auditionLoop,
    this.onSeek,
    this.onSelectLine,
    this.onAuditionLine,
    this.onSegmentChanged,
    this.height = 176,
  });

  static const Key zoomInKey = ValueKey('waveform-timeline:zoom-in');
  static const Key zoomOutKey = ValueKey('waveform-timeline:zoom-out');
  static const Key fitAllKey = ValueKey('waveform-timeline:fit-all');
  static const Key canvasKey = ValueKey('waveform-timeline:canvas');

  @override
  State<WaveformTimelineCanvas> createState() => _WaveformTimelineCanvasState();
}

class _WaveformTimelineCanvasState extends State<WaveformTimelineCanvas> {
  late TimelineViewport _viewport;
  TimelineHitResult _activeDrag = TimelineHitResult.none;
  Duration _bodyDragOffset = Duration.zero;
  SnappedSegmentEdit? _previewEdit;

  Duration get _effectiveTotalDuration {
    if (widget.envelope.totalDuration > Duration.zero) {
      return widget.envelope.totalDuration;
    }
    var maxEnd = const Duration(seconds: 30);
    for (final line in widget.lines) {
      if (line.endTime > maxEnd) maxEnd = line.endTime;
    }
    return maxEnd;
  }

  @override
  void initState() {
    super.initState();
    _viewport = TimelineViewport.initial(_effectiveTotalDuration);
  }

  @override
  void didUpdateWidget(covariant WaveformTimelineCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextTotal = _effectiveTotalDuration;
    if (nextTotal != _viewport.totalDuration) {
      _viewport = TimelineViewport.initial(nextTotal);
    } else if (widget.playhead != oldWidget.playhead &&
        _activeDrag.kind == TimelineHitKind.none) {
      _viewport = _viewport.ensureTimeVisible(widget.playhead);
    }
  }

  void _zoomBy(double scale, {double anchor = 0.5}) {
    setState(() {
      _viewport = _viewport.zoomAt(scale, anchorFraction: anchor);
    });
  }

  void _fitAll() {
    setState(() {
      _viewport = TimelineViewport(
        totalDuration: _effectiveTotalDuration,
        visibleStart: Duration.zero,
        visibleDuration: _effectiveTotalDuration,
      );
    });
  }

  List<LyricLine> get _effectiveLines {
    final edit = _previewEdit;
    if (edit == null ||
        edit.lineIndex < 0 ||
        edit.lineIndex >= widget.lines.length) {
      return widget.lines;
    }
    return [
      for (var i = 0; i < widget.lines.length; i++)
        if (i == edit.lineIndex)
          widget.lines[i].copyWith(
            startTime: edit.startTime,
            endTime: edit.endTime,
          )
        else
          widget.lines[i],
    ];
  }

  void _handlePointerSignal(PointerSignalEvent event, double width) {
    if (event is PointerScrollEvent && width > 0) {
      final anchor = (event.localPosition.dx / width).clamp(0.0, 1.0);
      final scale = event.scrollDelta.dy < 0 ? 1.25 : 0.8;
      _zoomBy(scale, anchor: anchor);
    }
  }

  void _handleTapUp(TapUpDetails details, double width) {
    final dx = details.localPosition.dx;
    final hit = WaveformTimelineGeometry.hitTest(
      dx: dx,
      width: width,
      viewport: _viewport,
      lines: widget.lines,
    );
    if (hit.lineIndex != null) {
      widget.onSelectLine?.call(hit.lineIndex!);
    }
    widget.onSeek?.call(_viewport.xToTime(dx, width));
  }

  void _handleDoubleTapDown(TapDownDetails details, double width) {
    final hit = WaveformTimelineGeometry.hitTest(
      dx: details.localPosition.dx,
      width: width,
      viewport: _viewport,
      lines: widget.lines,
    );
    if (hit.lineIndex != null) {
      widget.onAuditionLine?.call(hit.lineIndex!);
    }
  }

  void _handleDragStart(DragStartDetails details, double width) {
    final dx = details.localPosition.dx;
    final hit = WaveformTimelineGeometry.hitTest(
      dx: dx,
      width: width,
      viewport: _viewport,
      lines: widget.lines,
    );
    setState(() {
      _activeDrag = hit;
      _previewEdit = null;
      if (hit.kind == TimelineHitKind.lineBody && hit.lineIndex != null) {
        final pointerTime = _viewport.xToTime(dx, width);
        _bodyDragOffset = pointerTime - widget.lines[hit.lineIndex!].startTime;
      } else {
        _bodyDragOffset = Duration.zero;
      }
    });
    if (hit.lineIndex != null) {
      widget.onSelectLine?.call(hit.lineIndex!);
    }
  }

  void _handleDragUpdate(DragUpdateDetails details, double width) {
    if (_activeDrag.kind == TimelineHitKind.none) {
      setState(() {
        _viewport = _viewport.panByPixels(details.delta.dx, width);
      });
      return;
    }
    final lineIndex = _activeDrag.lineIndex;
    if (lineIndex == null) return;
    final targetTime = _viewport.xToTime(details.localPosition.dx, width);
    final edit = WaveformTimelineGeometry.computeSnappedDrag(
      lines: widget.lines,
      lineIndex: lineIndex,
      dragKind: _activeDrag.kind,
      targetTime: targetTime,
      totalDuration: _effectiveTotalDuration,
      bodyDragOffset: _bodyDragOffset,
      vocalSpans: widget.envelope.vocalSpans,
    );
    setState(() {
      _previewEdit = edit;
    });
  }

  void _handleDragEnd(DragEndDetails details) {
    final committed = _previewEdit;
    setState(() {
      _activeDrag = TimelineHitResult.none;
      _previewEdit = null;
    });
    if (committed != null) {
      widget.onSegmentChanged?.call(committed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
        border: Border.all(color: AppColors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xs,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.graphic_eq_rounded,
                  size: 16,
                  color: AppColors.accent,
                ),
                const SizedBox(width: AppSpacing.xs),
                Text(
                  '波形时间轴 · ${_viewport.zoomFactor.toStringAsFixed(1)}x',
                  style: textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (_previewEdit?.snappedToVocalBoundary ?? false) ...[
                  const SizedBox(width: AppSpacing.sm),
                  Text(
                    '已吸附人声边界',
                    style: textTheme.labelSmall?.copyWith(
                      color: AppColors.accent,
                    ),
                  ),
                ],
                const Spacer(),
                IconButton(
                  key: WaveformTimelineCanvas.zoomOutKey,
                  tooltip: '缩小时间轴',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _zoomBy(0.7),
                  icon: const Icon(Icons.zoom_out_rounded, size: 18),
                ),
                IconButton(
                  key: WaveformTimelineCanvas.zoomInKey,
                  tooltip: '放大时间轴',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _zoomBy(1.4),
                  icon: const Icon(Icons.zoom_in_rounded, size: 18),
                ),
                IconButton(
                  key: WaveformTimelineCanvas.fitAllKey,
                  tooltip: '查看全曲',
                  visualDensity: VisualDensity.compact,
                  onPressed: _fitAll,
                  icon: const Icon(Icons.fit_screen_rounded, size: 18),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: AppColors.borderSubtle),
          SizedBox(
            height: widget.height,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                return Listener(
                  onPointerSignal: (event) =>
                      _handlePointerSignal(event, width),
                  child: GestureDetector(
                    key: WaveformTimelineCanvas.canvasKey,
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (d) => _handleTapUp(d, width),
                    onDoubleTapDown: (d) => _handleDoubleTapDown(d, width),
                    onDoubleTap: () {},
                    onHorizontalDragStart: (d) => _handleDragStart(d, width),
                    onHorizontalDragUpdate: (d) => _handleDragUpdate(d, width),
                    onHorizontalDragEnd: _handleDragEnd,
                    child: CustomPaint(
                      size: Size(width, widget.height),
                      painter: _WaveformTimelinePainter(
                        envelope: widget.envelope,
                        viewport: _viewport,
                        lines: _effectiveLines,
                        playhead: widget.playhead,
                        selectedLineIndex: widget.selectedLineIndex,
                        auditionLoop: widget.auditionLoop,
                        rulerLabelStyle:
                            (Theme.of(context).textTheme.labelSmall ??
                                    const TextStyle())
                                .copyWith(color: AppColors.textTertiary),
                        segmentLabelStyle:
                            (Theme.of(context).textTheme.labelSmall ??
                                    const TextStyle())
                                .copyWith(color: AppColors.textPrimary),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _WaveformTimelinePainter extends CustomPainter {
  final WaveformEnvelope envelope;
  final TimelineViewport viewport;
  final List<LyricLine> lines;
  final Duration playhead;
  final int? selectedLineIndex;
  final ({Duration start, Duration end})? auditionLoop;
  final TextStyle rulerLabelStyle;
  final TextStyle segmentLabelStyle;

  const _WaveformTimelinePainter({
    required this.envelope,
    required this.viewport,
    required this.lines,
    required this.playhead,
    required this.selectedLineIndex,
    required this.auditionLoop,
    required this.rulerLabelStyle,
    required this.segmentLabelStyle,
  });

  static const double _rulerHeight = 24.0;
  static const double _segmentTrackHeight = 36.0;

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width;
    final height = size.height;
    if (width <= 0 || height <= 0) return;

    final waveTop = _rulerHeight;
    final waveBottom = math.max(
      waveTop + 24.0,
      height - _segmentTrackHeight - 6.0,
    );
    final waveMidY = (waveTop + waveBottom) / 2.0;
    final waveHalfH = (waveBottom - waveTop) / 2.0 - 4.0;

    _paintRuler(canvas, width);
    _paintVocalSpans(canvas, width, waveTop, waveBottom);
    _paintWaveform(canvas, width, waveMidY, waveHalfH);
    _paintAuditionLoop(canvas, width, waveTop, height);
    _paintLyricSegments(
      canvas,
      width,
      waveBottom + 4.0,
      _segmentTrackHeight - 4.0,
    );
    _paintPlayhead(canvas, width, height);
  }

  void _paintRuler(Canvas canvas, double width) {
    final bgPaint = Paint()..color = AppColors.bgElevated;
    canvas.drawRect(Rect.fromLTWH(0, 0, width, _rulerHeight), bgPaint);

    final tickPaint = Paint()
      ..color = AppColors.borderSubtle
      ..strokeWidth = 1.0;
    canvas.drawLine(
      Offset(0, _rulerHeight),
      Offset(width, _rulerHeight),
      tickPaint,
    );

    final interval = WaveformTimelineGeometry.majorTickInterval(
      viewport,
      width,
    );
    final intervalMs = interval.inMilliseconds;
    if (intervalMs <= 0) return;

    final firstTickMs =
        ((viewport.visibleStart.inMilliseconds / intervalMs).ceil()) *
        intervalMs;
    for (
      var ms = firstTickMs;
      ms <= viewport.visibleEnd.inMilliseconds;
      ms += intervalMs
    ) {
      final time = Duration(milliseconds: ms);
      final x = viewport.timeToX(time, width);
      canvas.drawLine(
        Offset(x, _rulerHeight - 7),
        Offset(x, _rulerHeight),
        tickPaint,
      );
      final tp = TextPainter(
        text: TextSpan(text: _formatRulerTime(time), style: rulerLabelStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(x + 3, 5));
    }
  }

  void _paintVocalSpans(
    Canvas canvas,
    double width,
    double top,
    double bottom,
  ) {
    if (envelope.vocalSpans.isEmpty) return;
    final paint = Paint()..color = AppColors.accent.withAlpha(22);
    for (final span in envelope.vocalSpans) {
      if (span.end < viewport.visibleStart ||
          span.start > viewport.visibleEnd) {
        continue;
      }
      final x1 = viewport.timeToX(span.start, width).clamp(0.0, width);
      final x2 = viewport.timeToX(span.end, width).clamp(0.0, width);
      if (x2 <= x1) continue;
      canvas.drawRect(Rect.fromLTRB(x1, top, x2, bottom), paint);
    }
  }

  void _paintWaveform(
    Canvas canvas,
    double width,
    double midY,
    double halfHeight,
  ) {
    final centerPaint = Paint()
      ..color = AppColors.borderSubtle.withAlpha(120)
      ..strokeWidth = 1.0;
    canvas.drawLine(Offset(0, midY), Offset(width, midY), centerPaint);

    if (envelope.isEmpty || halfHeight <= 2) return;
    final columns = math.max(1, (width / 2.5).floor());
    final samples = envelope.sampleForViewport(
      visibleStart: viewport.visibleStart,
      visibleEnd: viewport.visibleEnd,
      targetColumns: columns,
    );
    final peakPaint = Paint()
      ..color = AppColors.textSecondary.withAlpha(150)
      ..strokeWidth = 1.5;
    final rmsPaint = Paint()
      ..color = AppColors.accent.withAlpha(180)
      ..strokeWidth = 1.5;

    final colWidth = width / samples.length;
    for (var i = 0; i < samples.length; i++) {
      final b = samples[i];
      final x = (i + 0.5) * colWidth;
      final topY = midY - b.maxPeak * halfHeight;
      final botY = midY - b.minPeak * halfHeight;
      canvas.drawLine(Offset(x, topY), Offset(x, botY), peakPaint);
      final rmsH = b.rms * halfHeight;
      if (rmsH > 1.0) {
        canvas.drawLine(
          Offset(x, midY - rmsH),
          Offset(x, midY + rmsH),
          rmsPaint,
        );
      }
    }
  }

  void _paintAuditionLoop(
    Canvas canvas,
    double width,
    double top,
    double bottom,
  ) {
    final loop = auditionLoop;
    if (loop == null) return;
    final x1 = viewport.timeToX(loop.start, width).clamp(0.0, width);
    final x2 = viewport.timeToX(loop.end, width).clamp(0.0, width);
    if (x2 <= x1) return;
    canvas.drawRect(
      Rect.fromLTRB(x1, top, x2, bottom),
      Paint()..color = AppColors.warning.withAlpha(28),
    );
  }

  void _paintLyricSegments(
    Canvas canvas,
    double width,
    double top,
    double trackHeight,
  ) {
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.endTime < viewport.visibleStart ||
          line.startTime > viewport.visibleEnd) {
        continue;
      }
      final x1 = viewport.timeToX(line.startTime, width).clamp(0.0, width);
      final x2 = viewport.timeToX(line.endTime, width).clamp(0.0, width);
      final segWidth = math.max(4.0, x2 - x1);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x1, top, segWidth, trackHeight),
        const Radius.circular(AppSpacing.radiusSmall),
      );
      final selected = i == selectedLineIndex;
      canvas.drawRRect(
        rect,
        Paint()
          ..color = selected
              ? AppColors.accent.withAlpha(70)
              : AppColors.bgElevated,
      );
      canvas.drawRRect(
        rect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = selected ? 1.5 : 1.0
          ..color = selected ? AppColors.accent : AppColors.borderSubtle,
      );

      // Draw left/right drag handle accents when segment is wide enough.
      if (segWidth >= 14) {
        final handlePaint = Paint()
          ..color = selected ? AppColors.accent : AppColors.textTertiary
          ..strokeWidth = 2.0;
        canvas.drawLine(
          Offset(x1 + 3, top + 6),
          Offset(x1 + 3, top + trackHeight - 6),
          handlePaint,
        );
        canvas.drawLine(
          Offset(x1 + segWidth - 3, top + 6),
          Offset(x1 + segWidth - 3, top + trackHeight - 6),
          handlePaint,
        );
      }

      if (segWidth >= 32) {
        final tp = TextPainter(
          text: TextSpan(text: line.text, style: segmentLabelStyle),
          maxLines: 1,
          ellipsis: '…',
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: segWidth - 14);
        tp.paint(canvas, Offset(x1 + 7, top + (trackHeight - tp.height) / 2));
      }
    }
  }

  void _paintPlayhead(Canvas canvas, double width, double height) {
    if (playhead < viewport.visibleStart || playhead > viewport.visibleEnd) {
      return;
    }
    final x = viewport.timeToX(playhead, width);
    final paint = Paint()
      ..color = AppColors.errorText
      ..strokeWidth = 1.5;
    canvas.drawLine(Offset(x, 0), Offset(x, height), paint);
  }

  static String _formatRulerTime(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  bool shouldRepaint(covariant _WaveformTimelinePainter oldDelegate) {
    return oldDelegate.envelope != envelope ||
        oldDelegate.viewport != viewport ||
        oldDelegate.lines != lines ||
        oldDelegate.playhead != playhead ||
        oldDelegate.selectedLineIndex != selectedLineIndex ||
        oldDelegate.auditionLoop != auditionLoop ||
        oldDelegate.rulerLabelStyle != rulerLabelStyle ||
        oldDelegate.segmentLabelStyle != segmentLabelStyle;
  }
}
