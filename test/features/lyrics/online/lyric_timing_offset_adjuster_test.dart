import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/lyric_timing_offset_adjuster.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  LyricDocument sampleDoc() => LyricDocument(
    language: 'en',
    lines: const [
      LyricLine(
        text: 'Keep your eyes on the road',
        startTime: Duration(milliseconds: 500),
        endTime: Duration(milliseconds: 3000),
        words: [
          LyricWordTiming(
            text: 'Keep',
            start: Duration(milliseconds: 500),
            end: Duration(milliseconds: 1000),
          ),
          LyricWordTiming(
            text: 'your',
            start: Duration(milliseconds: 1000),
            end: Duration(milliseconds: 1500),
          ),
        ],
      ),
      LyricLine(
        text: 'Your hands upon the wheel',
        startTime: Duration(milliseconds: 3500),
        endTime: Duration(milliseconds: 6000),
      ),
    ],
  );

  group('LyricTimingOffsetAdjuster', () {
    test('nudges offset with bounds clamping and full undo/redo stack', () {
      final adjuster = LyricTimingOffsetAdjuster(
        baseDocument: sampleDoc(),
        bounds: const LyricTimingOffsetBounds(
          minOffset: Duration(seconds: -2),
          maxOffset: Duration(seconds: 2),
        ),
      );

      expect(adjuster.currentOffset, Duration.zero);
      expect(adjuster.canUndo, isFalse);
      expect(adjuster.canRedo, isFalse);

      adjuster.nudgeLaterFine();
      expect(adjuster.currentOffset, const Duration(milliseconds: 100));
      adjuster.nudgeLaterCoarse();
      expect(adjuster.currentOffset, const Duration(milliseconds: 600));
      adjuster.nudgeEarlierFine();
      expect(adjuster.currentOffset, const Duration(milliseconds: 500));

      expect(adjuster.undo(), const Duration(milliseconds: 600));
      expect(adjuster.undo(), const Duration(milliseconds: 100));
      expect(adjuster.canRedo, isTrue);
      expect(adjuster.redo(), const Duration(milliseconds: 600));

      // Clamps to maxOffset
      adjuster.setOffset(const Duration(seconds: 9));
      expect(adjuster.currentOffset, const Duration(seconds: 2));

      // Reset is undoable
      adjuster.reset();
      expect(adjuster.currentOffset, Duration.zero);
      expect(adjuster.undo(), const Duration(seconds: 2));
    });

    test(
      'shifts line and word timestamps and clamps negative starts safely',
      () {
        final adjuster = LyricTimingOffsetAdjuster(baseDocument: sampleDoc());
        adjuster.setOffset(const Duration(milliseconds: -1000));

        final preview = adjuster.buildPreview();
        expect(preview.clampedLineCount, 1);

        final first = preview.document.lines[0];
        expect(first.startTime, Duration.zero);
        expect(first.endTime, const Duration(milliseconds: 2000));
        expect(first.words[0].start, Duration.zero);
        expect(first.words[0].end, Duration.zero);
        expect(first.words[1].start, Duration.zero);
        expect(first.words[1].end, const Duration(milliseconds: 500));

        final second = preview.document.lines[1];
        expect(second.startTime, const Duration(milliseconds: 2500));
        expect(second.endTime, const Duration(milliseconds: 5000));
      },
    );

    test('applies materialized or globalOffset shift to LyricImportResult', () {
      final doc = sampleDoc();
      final importResult = LyricImportResult(
        document: doc,
        format: LyricImportFormat.lrc,
        sourcePath: 'online',
        detectedEncoding: 'utf-8',
      );
      final adjuster = LyricTimingOffsetAdjuster(baseDocument: doc)
        ..setOffset(const Duration(milliseconds: 400));

      final materialized = adjuster.applyToImportResult(
        importResult,
        materializeLineTimestamps: true,
      );
      expect(
        materialized.document.lines[0].startTime,
        const Duration(milliseconds: 900),
      );
      expect(materialized.document.metadata['manualOffsetMs'], 400);

      final globalOnly = adjuster.applyToImportResult(
        importResult,
        materializeLineTimestamps: false,
      );
      expect(
        globalOnly.document.globalOffset,
        const Duration(milliseconds: 400),
      );
      expect(
        globalOnly.document.lines[0].startTime,
        const Duration(milliseconds: 500),
      );
    });

    test('formats offsets and timestamps cleanly', () {
      expect(LyricTimingOffsetAdjuster.formatOffset(Duration.zero), '0 ms');
      expect(
        LyricTimingOffsetAdjuster.formatOffset(
          const Duration(milliseconds: 250),
        ),
        '+250 ms',
      );
      expect(
        LyricTimingOffsetAdjuster.formatOffset(
          const Duration(milliseconds: -1500),
        ),
        '-1.5 s',
      );
      expect(
        LyricTimingOffsetAdjuster.formatOffset(const Duration(seconds: 2)),
        '+2 s',
      );
      expect(
        LyricTimingOffsetAdjuster.formatTimestamp(
          const Duration(minutes: 2, seconds: 4, milliseconds: 560),
        ),
        '[02:04.56]',
      );
      expect(
        LyricTimingOffsetAdjuster.formatTimestamp(const Duration(seconds: -3)),
        '[00:00.00]',
      );
    });
  });
}
