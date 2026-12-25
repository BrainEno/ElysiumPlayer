import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/workbench/lyric_edit_command_history.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  LyricDocument baseDoc() => const LyricDocument(
    language: 'en',
    lines: [
      LyricLine(
        text: 'Keep your eyes on the road',
        startTime: Duration(seconds: 10),
        endTime: Duration(seconds: 14),
        words: [
          LyricWordTiming(
            text: 'Keep',
            start: Duration(seconds: 10),
            end: Duration(seconds: 11),
          ),
          LyricWordTiming(
            text: 'road',
            start: Duration(seconds: 13),
            end: Duration(seconds: 14),
          ),
        ],
      ),
      LyricLine(
        text: 'Your hands upon the wheel',
        startTime: Duration(seconds: 14),
        endTime: Duration(seconds: 18),
      ),
    ],
  );

  group('LyricEditCommandHistory', () {
    test(
      'executes text, timing, split, merge, insert, delete, and batch offset with full undo/redo',
      () {
        var now = DateTime.utc(2026, 12, 25, 10, 0, 0);
        final history = LyricEditCommandHistory(
          initialDocument: baseDoc(),
          clock: () => now,
        );

        expect(history.canUndo, isFalse);
        expect(history.isDirty, isFalse);

        // 1. Edit text
        now = now.add(const Duration(seconds: 2));
        history.execute(
          EditLineTextCommand(
            lineIndex: 0,
            newText: 'Keep your eyes on the road!',
          ),
        );
        expect(
          history.currentDocument.lines[0].text,
          'Keep your eyes on the road!',
        );
        expect(history.isDirty, isTrue);

        // 2. Adjust timing with proportional word rescaling
        now = now.add(const Duration(seconds: 2));
        history.execute(
          AdjustLineTimingCommand(
            lineIndex: 0,
            newStartTime: const Duration(seconds: 10),
            newEndTime: const Duration(seconds: 12),
          ),
        );
        expect(
          history.currentDocument.lines[0].endTime,
          const Duration(seconds: 12),
        );

        // 3. Split line 1
        now = now.add(const Duration(seconds: 2));
        history.execute(
          SplitLineCommand(
            lineIndex: 1,
            splitCharOffset: 10,
            splitTime: const Duration(seconds: 16),
          ),
        );
        expect(history.currentDocument.lines, hasLength(3));
        expect(history.currentDocument.lines[1].text, 'Your hands');
        expect(history.currentDocument.lines[2].text, 'upon the wheel');

        // 4. Merge lines back
        now = now.add(const Duration(seconds: 2));
        history.execute(MergeLinesCommand(firstIndex: 1));
        expect(history.currentDocument.lines, hasLength(2));
        expect(
          history.currentDocument.lines[1].text,
          'Your hands upon the wheel',
        );

        // 5. Insert + Delete
        now = now.add(const Duration(seconds: 2));
        history.execute(
          InsertLineCommand(
            insertIndex: 2,
            line: const LyricLine(
              text: 'Yeah we are going to the roadhouse',
              startTime: Duration(seconds: 19),
              endTime: Duration(seconds: 22),
            ),
          ),
        );
        expect(history.currentDocument.lines, hasLength(3));

        now = now.add(const Duration(seconds: 2));
        history.execute(DeleteLinesCommand({2}));
        expect(history.currentDocument.lines, hasLength(2));

        // 6. Batch offset
        now = now.add(const Duration(seconds: 2));
        history.execute(
          BatchOffsetLinesCommand(delta: const Duration(milliseconds: 500)),
        );
        expect(
          history.currentDocument.lines[0].startTime,
          const Duration(milliseconds: 10500),
        );

        // Undo all the way back to saved initial revision -> isDirty becomes false!
        while (history.canUndo) {
          history.undo();
        }
        expect(history.isDirty, isFalse);
        expect(
          history.currentDocument.lines[0].text,
          'Keep your eyes on the road',
        );

        // Redo forward
        history.redo();
        expect(
          history.currentDocument.lines[0].text,
          'Keep your eyes on the road!',
        );
      },
    );

    test(
      'coalesces rapid consecutive timing drag updates into one undo step',
      () {
        var now = DateTime.utc(2026, 12, 25, 10, 0, 0);
        final history = LyricEditCommandHistory(
          initialDocument: baseDoc(),
          coalesceWindow: const Duration(milliseconds: 500),
          clock: () => now,
        );

        history.execute(
          AdjustLineTimingCommand(
            lineIndex: 0,
            newStartTime: const Duration(milliseconds: 10100),
            newEndTime: const Duration(seconds: 14),
          ),
        );
        now = now.add(const Duration(milliseconds: 100));
        history.execute(
          AdjustLineTimingCommand(
            lineIndex: 0,
            newStartTime: const Duration(milliseconds: 10250),
            newEndTime: const Duration(seconds: 14),
          ),
        );
        now = now.add(const Duration(milliseconds: 100));
        history.execute(
          AdjustLineTimingCommand(
            lineIndex: 0,
            newStartTime: const Duration(milliseconds: 10400),
            newEndTime: const Duration(seconds: 14),
          ),
        );

        expect(history.length, 2); // Base + 1 coalesced step
        expect(
          history.currentDocument.lines[0].startTime,
          const Duration(milliseconds: 10400),
        );

        history.undo();
        expect(
          history.currentDocument.lines[0].startTime,
          const Duration(seconds: 10),
        );
      },
    );

    test('supports compound atomic commands, markSaved, and jumpToIndex', () {
      final history = LyricEditCommandHistory(initialDocument: baseDoc());
      history.execute(
        CompoundLyricEditCommand(
          description: '一键修正两行',
          commands: [
            EditLineTextCommand(lineIndex: 0, newText: 'Line A'),
            EditLineTextCommand(lineIndex: 1, newText: 'Line B'),
          ],
        ),
      );
      expect(history.length, 2);
      expect(history.undoLabel, '一键修正两行');

      history.markSaved();
      expect(history.isDirty, isFalse);

      history.jumpToIndex(0);
      expect(history.isDirty, isTrue);
      expect(
        history.currentDocument.lines[0].text,
        'Keep your eyes on the road',
      );

      history.jumpToIndex(1);
      expect(history.isDirty, isFalse);
      expect(history.currentDocument.lines[0].text, 'Line A');
    });
  });
}
