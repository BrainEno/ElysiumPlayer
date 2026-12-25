import 'dart:math' as math;

import '../../../project/domain/models/lyric_document.dart';

/// One time bucket of downsampled PCM waveform amplitude & RMS energy.
class WaveformBucket {
  /// Minimum normalized sample peak in `[-1.0, 0.0]`.
  final double minPeak;

  /// Maximum normalized sample peak in `[0.0, 1.0]`.
  final double maxPeak;

  /// Root-mean-square energy in `[0.0, 1.0]`.
  final double rms;

  const WaveformBucket({
    required this.minPeak,
    required this.maxPeak,
    required this.rms,
  });

  double get peakAmplitude => math.max(minPeak.abs(), maxPeak.abs());
}

/// Detected vocal-activity region on the audio timeline.
class VocalActivitySpan {
  final Duration start;
  final Duration end;

  /// Mean normalized vocal energy inside this span (`0.0–1.0`).
  final double energy;

  const VocalActivitySpan({
    required this.start,
    required this.end,
    this.energy = 0.5,
  });

  Duration get duration => end > start ? end - start : Duration.zero;
}

/// Complete waveform envelope & vocal-activity metadata for one audio file.
class WaveformEnvelope {
  final Duration totalDuration;
  final Duration bucketDuration;
  final List<WaveformBucket> buckets;
  final List<VocalActivitySpan> vocalSpans;

  const WaveformEnvelope({
    required this.totalDuration,
    required this.bucketDuration,
    required this.buckets,
    this.vocalSpans = const [],
  });

  static const WaveformEnvelope empty = WaveformEnvelope(
    totalDuration: Duration.zero,
    bucketDuration: Duration(milliseconds: 20),
    buckets: [],
  );

  bool get isEmpty => buckets.isEmpty || totalDuration <= Duration.zero;

  /// Resamples [buckets] over `[visibleStart, visibleEnd]` into exactly
  /// [targetColumns] columns so the painter renders crisp peaks at any zoom.
  List<WaveformBucket> sampleForViewport({
    required Duration visibleStart,
    required Duration visibleEnd,
    required int targetColumns,
  }) {
    if (isEmpty || targetColumns <= 0 || visibleEnd <= visibleStart) {
      return const [];
    }
    final bucketMs = bucketDuration.inMilliseconds;
    if (bucketMs <= 0) return const [];

    final startMs = visibleStart.inMilliseconds.toDouble();
    final spanMs = (visibleEnd - visibleStart).inMilliseconds.toDouble();
    final msPerColumn = spanMs / targetColumns;
    final result = <WaveformBucket>[];

    for (var col = 0; col < targetColumns; col++) {
      final colStartMs = startMs + col * msPerColumn;
      final colEndMs = colStartMs + msPerColumn;
      final firstIdx = (colStartMs / bucketMs).floor().clamp(
        0,
        buckets.length - 1,
      );
      final lastIdx = (colEndMs / bucketMs).ceil().clamp(
        firstIdx,
        buckets.length - 1,
      );

      var minPeak = 0.0;
      var maxPeak = 0.0;
      var rmsSum = 0.0;
      var count = 0;
      for (var i = firstIdx; i <= lastIdx; i++) {
        final b = buckets[i];
        if (b.minPeak < minPeak) minPeak = b.minPeak;
        if (b.maxPeak > maxPeak) maxPeak = b.maxPeak;
        rmsSum += b.rms;
        count++;
      }
      result.add(
        WaveformBucket(
          minPeak: minPeak,
          maxPeak: maxPeak,
          rms: count == 0 ? 0.0 : rmsSum / count,
        ),
      );
    }
    return List.unmodifiable(result);
  }
}

/// Immutable viewport window over an audio timeline, handling coordinate
/// projection, anchored zoom, panning, and follow-playhead scrolling.
class TimelineViewport {
  final Duration totalDuration;
  final Duration visibleStart;
  final Duration visibleDuration;
  final Duration minVisibleDuration;

  const TimelineViewport({
    required this.totalDuration,
    required this.visibleStart,
    required this.visibleDuration,
    this.minVisibleDuration = const Duration(seconds: 2),
  });

  factory TimelineViewport.initial(
    Duration totalDuration, {
    Duration defaultWindow = const Duration(seconds: 30),
  }) {
    final safeTotal = totalDuration <= Duration.zero
        ? const Duration(seconds: 1)
        : totalDuration;
    final window = safeTotal < defaultWindow ? safeTotal : defaultWindow;
    return TimelineViewport(
      totalDuration: safeTotal,
      visibleStart: Duration.zero,
      visibleDuration: window,
    );
  }

  Duration get visibleEnd => visibleStart + visibleDuration;

  /// Zoom multiplier relative to showing the entire song at once (`>= 1.0`).
  double get zoomFactor {
    if (visibleDuration <= Duration.zero) return 1.0;
    return (totalDuration.inMilliseconds / visibleDuration.inMilliseconds)
        .clamp(1.0, 200.0);
  }

  double pixelsPerSecond(double viewportWidth) {
    if (viewportWidth <= 0 || visibleDuration <= Duration.zero) return 0.0;
    return viewportWidth / (visibleDuration.inMilliseconds / 1000.0);
  }

  /// Projects a [time] on the audio timeline to an X pixel coordinate.
  double timeToX(Duration time, double viewportWidth) {
    if (viewportWidth <= 0 || visibleDuration <= Duration.zero) return 0.0;
    final offsetMs = (time - visibleStart).inMilliseconds;
    return (offsetMs / visibleDuration.inMilliseconds) * viewportWidth;
  }

  /// Inverse projection from X pixel coordinate back to clamped [Duration].
  Duration xToTime(double dx, double viewportWidth) {
    if (viewportWidth <= 0 || visibleDuration <= Duration.zero) {
      return visibleStart;
    }
    final fraction = dx / viewportWidth;
    final ms =
        visibleStart.inMilliseconds +
        (fraction * visibleDuration.inMilliseconds).round();
    final clamped = ms.clamp(0, totalDuration.inMilliseconds);
    return Duration(milliseconds: clamped);
  }

  /// Zooms in (`scale > 1.0`) or out (`scale < 1.0`) while keeping the time at
  /// [anchorFraction] (`0.0–1.0` across viewport width) anchored in place.
  TimelineViewport zoomAt(double scale, {double anchorFraction = 0.5}) {
    if (scale <= 0) return this;
    final clampedAnchor = anchorFraction.clamp(0.0, 1.0);
    final anchorMs =
        visibleStart.inMilliseconds +
        (visibleDuration.inMilliseconds * clampedAnchor).round();
    final minMs = math.min(
      minVisibleDuration.inMilliseconds,
      totalDuration.inMilliseconds,
    );
    final targetDurationMs = (visibleDuration.inMilliseconds / scale)
        .round()
        .clamp(math.max(100, minMs), totalDuration.inMilliseconds)
        .toInt();
    final rawStartMs = anchorMs - (targetDurationMs * clampedAnchor).round();
    final maxStartMs = math.max(
      0,
      totalDuration.inMilliseconds - targetDurationMs,
    );
    return TimelineViewport(
      totalDuration: totalDuration,
      visibleStart: Duration(milliseconds: rawStartMs.clamp(0, maxStartMs)),
      visibleDuration: Duration(milliseconds: targetDurationMs),
      minVisibleDuration: minVisibleDuration,
    );
  }

  /// Pans the viewport horizontally by [deltaPixels] (positive drags timeline
  /// right, moving visibleStart earlier).
  TimelineViewport panByPixels(double deltaPixels, double viewportWidth) {
    if (viewportWidth <= 0) return this;
    final deltaMs =
        -(deltaPixels / viewportWidth * visibleDuration.inMilliseconds).round();
    final maxStartMs = math.max(
      0,
      totalDuration.inMilliseconds - visibleDuration.inMilliseconds,
    );
    final nextStart = (visibleStart.inMilliseconds + deltaMs).clamp(
      0,
      maxStartMs,
    );
    return TimelineViewport(
      totalDuration: totalDuration,
      visibleStart: Duration(milliseconds: nextStart),
      visibleDuration: visibleDuration,
      minVisibleDuration: minVisibleDuration,
    );
  }

  /// Scrolls the viewport only if [time] leaves the inner comfortable margin.
  TimelineViewport ensureTimeVisible(
    Duration time, {
    double marginFraction = 0.12,
  }) {
    final marginMs = (visibleDuration.inMilliseconds * marginFraction).round();
    final innerStart = visibleStart + Duration(milliseconds: marginMs);
    final innerEnd = visibleEnd - Duration(milliseconds: marginMs);
    if (time >= innerStart && time <= innerEnd) return this;
    final maxStartMs = math.max(
      0,
      totalDuration.inMilliseconds - visibleDuration.inMilliseconds,
    );
    final centeredStart =
        (time.inMilliseconds - visibleDuration.inMilliseconds ~/ 3).clamp(
          0,
          maxStartMs,
        );
    return TimelineViewport(
      totalDuration: totalDuration,
      visibleStart: Duration(milliseconds: centeredStart),
      visibleDuration: visibleDuration,
      minVisibleDuration: minVisibleDuration,
    );
  }
}

/// Target hit by a pointer gesture on the waveform timeline canvas.
enum TimelineHitKind { none, lineStartHandle, lineEndHandle, lineBody }

/// Result of hit-testing a pointer X coordinate against lyric segments.
class TimelineHitResult {
  final TimelineHitKind kind;
  final int? lineIndex;

  const TimelineHitResult({required this.kind, this.lineIndex});

  static const TimelineHitResult none = TimelineHitResult(
    kind: TimelineHitKind.none,
  );
}

/// Result of computing a dragged line's new start/end boundaries with
/// anti-overlap and magnetic vocal-activity snapping.
class SnappedSegmentEdit {
  final int lineIndex;
  final Duration startTime;
  final Duration endTime;
  final bool snappedToVocalBoundary;
  final bool clampedToNeighbor;

  const SnappedSegmentEdit({
    required this.lineIndex,
    required this.startTime,
    required this.endTime,
    this.snappedToVocalBoundary = false,
    this.clampedToNeighbor = false,
  });
}

/// Pure-Dart hit-testing, ruler-tick calculation, and magnetic snapping helpers
/// for the waveform timeline canvas.
class WaveformTimelineGeometry {
  static const Duration minimumLineDuration = Duration(milliseconds: 120);

  /// Hit-tests [dx] against [lines] rendered in [viewport] of width [width].
  static TimelineHitResult hitTest({
    required double dx,
    required double width,
    required TimelineViewport viewport,
    required List<LyricLine> lines,
    double handleHitRadiusPx = 10.0,
  }) {
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final x1 = viewport.timeToX(line.startTime, width);
      final x2 = viewport.timeToX(line.endTime, width);
      if (x2 < -handleHitRadiusPx || x1 > width + handleHitRadiusPx) continue;
      if ((dx - x1).abs() <= handleHitRadiusPx) {
        return TimelineHitResult(
          kind: TimelineHitKind.lineStartHandle,
          lineIndex: i,
        );
      }
      if ((dx - x2).abs() <= handleHitRadiusPx) {
        return TimelineHitResult(
          kind: TimelineHitKind.lineEndHandle,
          lineIndex: i,
        );
      }
      if (dx > x1 && dx < x2) {
        return TimelineHitResult(kind: TimelineHitKind.lineBody, lineIndex: i);
      }
    }
    return TimelineHitResult.none;
  }

  /// Computes a safe, non-overlapping segment update when dragging a handle or
  /// body of `lines[lineIndex]`, optionally snapping magnetically to nearby
  /// [vocalSpans] within [snapTolerance].
  static SnappedSegmentEdit computeSnappedDrag({
    required List<LyricLine> lines,
    required int lineIndex,
    required TimelineHitKind dragKind,
    required Duration targetTime,
    required Duration totalDuration,
    Duration bodyDragOffset = Duration.zero,
    List<VocalActivitySpan> vocalSpans = const [],
    Duration snapTolerance = const Duration(milliseconds: 80),
  }) {
    final current = lines[lineIndex];
    final prevEnd = lineIndex > 0
        ? lines[lineIndex - 1].endTime
        : Duration.zero;
    final nextStart = lineIndex + 1 < lines.length
        ? lines[lineIndex + 1].startTime
        : totalDuration;

    var snappedVocal = false;
    Duration trySnap(Duration raw) {
      for (final span in vocalSpans) {
        if ((raw - span.start).abs() <= snapTolerance) {
          snappedVocal = true;
          return span.start;
        }
        if ((raw - span.end).abs() <= snapTolerance) {
          snappedVocal = true;
          return span.end;
        }
      }
      return raw;
    }

    var clampedNeighbor = false;
    if (dragKind == TimelineHitKind.lineStartHandle) {
      var nextStartVal = trySnap(targetTime);
      final maxStart = current.endTime - minimumLineDuration;
      if (nextStartVal < prevEnd) {
        nextStartVal = prevEnd;
        clampedNeighbor = true;
      }
      if (nextStartVal > maxStart) {
        nextStartVal = maxStart < prevEnd ? prevEnd : maxStart;
      }
      return SnappedSegmentEdit(
        lineIndex: lineIndex,
        startTime: nextStartVal,
        endTime: current.endTime,
        snappedToVocalBoundary: snappedVocal,
        clampedToNeighbor: clampedNeighbor,
      );
    }

    if (dragKind == TimelineHitKind.lineEndHandle) {
      var nextEndVal = trySnap(targetTime);
      final minEnd = current.startTime + minimumLineDuration;
      if (nextEndVal > nextStart) {
        nextEndVal = nextStart;
        clampedNeighbor = true;
      }
      if (nextEndVal < minEnd) {
        nextEndVal = minEnd > nextStart ? nextStart : minEnd;
      }
      return SnappedSegmentEdit(
        lineIndex: lineIndex,
        startTime: current.startTime,
        endTime: nextEndVal,
        snappedToVocalBoundary: snappedVocal,
        clampedToNeighbor: clampedNeighbor,
      );
    }

    // Body drag preserves duration while staying between neighbors.
    final segDuration = current.endTime - current.startTime;
    var proposedStart = trySnap(targetTime - bodyDragOffset);
    if (proposedStart < prevEnd) {
      proposedStart = prevEnd;
      clampedNeighbor = true;
    }
    var proposedEnd = proposedStart + segDuration;
    if (proposedEnd > nextStart) {
      proposedEnd = nextStart;
      proposedStart = proposedEnd - segDuration;
      if (proposedStart < prevEnd) proposedStart = prevEnd;
      clampedNeighbor = true;
    }
    return SnappedSegmentEdit(
      lineIndex: lineIndex,
      startTime: proposedStart,
      endTime: proposedEnd,
      snappedToVocalBoundary: snappedVocal,
      clampedToNeighbor: clampedNeighbor,
    );
  }

  /// Chooses a clean major tick interval (1s, 2s, 5s, 10s, 30s, 60s) so ruler
  /// labels stay spaced at least ~80px apart.
  static Duration majorTickInterval(
    TimelineViewport viewport,
    double viewportWidth, {
    double minTickSpacingPx = 80.0,
  }) {
    final pps = viewport.pixelsPerSecond(viewportWidth);
    if (pps <= 0) return const Duration(seconds: 10);
    const candidatesSec = [1, 2, 5, 10, 15, 30, 60, 120];
    for (final sec in candidatesSec) {
      if (sec * pps >= minTickSpacingPx) {
        return Duration(seconds: sec);
      }
    }
    return const Duration(minutes: 2);
  }
}
