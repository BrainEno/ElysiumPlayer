import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/workbench/waveform_timeline_model.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  group('WaveformEnvelope & TimelineViewport', () {
    test('downsamples waveform buckets accurately across viewport windows', () {
      final buckets = [
        for (var i = 0; i < 100; i++)
          WaveformBucket(
            minPeak: -0.2 - (i % 5) * 0.1,
            maxPeak: 0.2 + (i % 5) * 0.15,
            rms: 0.1 + (i % 4) * 0.1,
          ),
      ];
      final envelope = WaveformEnvelope(
        totalDuration: const Duration(seconds: 2),
        bucketDuration: const Duration(milliseconds: 20),
        buckets: buckets,
      );

      final sampled = envelope.sampleForViewport(
        visibleStart: Duration.zero,
        visibleEnd: const Duration(seconds: 2),
        targetColumns: 20,
      );
      expect(sampled, hasLength(20));
      expect(sampled.first.maxPeak, closeTo(0.8, 1e-6));
      expect(sampled.first.minPeak, closeTo(-0.6, 1e-6));
    });

    test(
      'projects time<->X, zooms around anchor, pans, and follows playhead',
      () {
        final vp = TimelineViewport.initial(
          const Duration(seconds: 120),
          defaultWindow: const Duration(seconds: 30),
        );

        expect(vp.zoomFactor, closeTo(4.0, 1e-6));
        expect(
          vp.timeToX(const Duration(seconds: 15), 600),
          closeTo(300, 1e-6),
        );
        expect(vp.xToTime(300, 600), const Duration(seconds: 15));

        final zoomed = vp.zoomAt(2.0, anchorFraction: 0.5);
        expect(zoomed.visibleDuration, const Duration(seconds: 15));
        expect(zoomed.xToTime(300, 600).inMilliseconds, closeTo(15000, 20));

        final panned = zoomed.panByPixels(-100, 600);
        expect(panned.visibleStart, greaterThan(zoomed.visibleStart));

        final followed = panned.ensureTimeVisible(const Duration(seconds: 90));
        expect(followed.visibleStart <= const Duration(seconds: 90), isTrue);
        expect(followed.visibleEnd >= const Duration(seconds: 90), isTrue);
      },
    );

    test(
      'hit-tests handles and body and prevents overlaps during magnetic snapping',
      () {
        final vp = TimelineViewport(
          totalDuration: const Duration(seconds: 20),
          visibleStart: Duration.zero,
          visibleDuration: const Duration(seconds: 20),
        );
        const lines = [
          LyricLine(
            text: 'Line 1',
            startTime: Duration(seconds: 2),
            endTime: Duration(seconds: 5),
          ),
          LyricLine(
            text: 'Line 2',
            startTime: Duration(seconds: 6),
            endTime: Duration(seconds: 10),
          ),
          LyricLine(
            text: 'Line 3',
            startTime: Duration(seconds: 12),
            endTime: Duration(seconds: 15),
          ),
        ];

        // width=1000 => 50 px/sec. Line 2 starts at x=300, ends at x=500.
        final startHit = WaveformTimelineGeometry.hitTest(
          dx: 302,
          width: 1000,
          viewport: vp,
          lines: lines,
        );
        expect(startHit.kind, TimelineHitKind.lineStartHandle);
        expect(startHit.lineIndex, 1);

        final endHit = WaveformTimelineGeometry.hitTest(
          dx: 498,
          width: 1000,
          viewport: vp,
          lines: lines,
        );
        expect(endHit.kind, TimelineHitKind.lineEndHandle);
        expect(endHit.lineIndex, 1);

        final bodyHit = WaveformTimelineGeometry.hitTest(
          dx: 400,
          width: 1000,
          viewport: vp,
          lines: lines,
        );
        expect(bodyHit.kind, TimelineHitKind.lineBody);
        expect(bodyHit.lineIndex, 1);

        // Dragging Line 2 start before Line 1 end clamps at 5.0s.
        final clamped = WaveformTimelineGeometry.computeSnappedDrag(
          lines: lines,
          lineIndex: 1,
          dragKind: TimelineHitKind.lineStartHandle,
          targetTime: const Duration(seconds: 4),
          totalDuration: const Duration(seconds: 20),
        );
        expect(clamped.startTime, const Duration(seconds: 5));
        expect(clamped.clampedToNeighbor, isTrue);

        // Dragging near a vocal span boundary snaps magnetically.
        final snapped = WaveformTimelineGeometry.computeSnappedDrag(
          lines: lines,
          lineIndex: 1,
          dragKind: TimelineHitKind.lineStartHandle,
          targetTime: const Duration(milliseconds: 5830),
          totalDuration: const Duration(seconds: 20),
          vocalSpans: const [
            VocalActivitySpan(
              start: Duration(milliseconds: 5800),
              end: Duration(seconds: 10),
            ),
          ],
        );
        expect(snapped.startTime, const Duration(milliseconds: 5800));
        expect(snapped.snappedToVocalBoundary, isTrue);
      },
    );
  });
}
