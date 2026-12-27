import 'package:lyric_forge_ktv/features/lyrics/domain/models/lyric_review_queue.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_review_priority_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_edit_shortcuts.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_editor_actions.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_editor_review_controls.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_editor_toolbar.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

LyricReviewPriority _priority(int lineIndex, {int score = 10}) =>
    LyricReviewPriority(
      lineIndex: lineIndex,
      score: score,
      reasons: const [
        LyricReviewPriorityReason(LyricReviewPriorityReasonCode.confidenceLow),
      ],
    );

LyricReviewControls _buildReviewControls(List<int> queuedIndices) {
  final items = [for (final i in queuedIndices) _priority(i)];
  return LyricReviewControls(
    queue: LyricReviewQueue(
      items: items,
      lowConfidenceIndices: queuedIndices.toSet(),
      totalLines: 20,
      scoredLines: 20,
      reviewedLines: 0,
      confidenceThreshold: kLyricReviewConfidenceThreshold,
    ),
    priorityByIndex: {for (final p in items) p.lineIndex: p},
    filter: LyricReviewFilter.all,
    selectedLineIndex: null,
    followPlayback: true,
    onFilterChanged: (_) {},
    onFollowPlaybackChanged: (_) {},
    onSelectLine: (_) {},
    onDecision: (_, _) {},
  );
}

void main() {
  group('LyricEditShortcuts proofreading & instant-audition bindings', () {
    testWidgets('fires all proofreading and audition callbacks', (
      tester,
    ) async {
      var auditionCount = 0;
      var loopToggleCount = 0;
      var nextReviewCount = 0;
      var prevReviewCount = 0;
      var nudgeEarlierCount = 0;
      var nudgeLaterCount = 0;
      var nudgeEndEarlierCount = 0;
      var nudgeEndLaterCount = 0;
      var confirmAndNextCount = 0;
      var toggleVocalCount = 0;
      var autoAuditionToggleCount = 0;
      var helpCount = 0;

      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LyricEditShortcuts(
              onUndo: () {},
              onRedo: () {},
              onAuditionCurrentLine: () => auditionCount++,
              onToggleLoopAudition: () => loopToggleCount++,
              onNextReviewLine: () => nextReviewCount++,
              onPreviousReviewLine: () => prevReviewCount++,
              onNudgeStartEarlier: () => nudgeEarlierCount++,
              onNudgeStartLater: () => nudgeLaterCount++,
              onNudgeEndEarlier: () => nudgeEndEarlierCount++,
              onNudgeEndLater: () => nudgeEndLaterCount++,
              onConfirmAndNextReview: () => confirmAndNextCount++,
              onToggleVocalAudition: () => toggleVocalCount++,
              onToggleAutoAuditionOnEdit: () => autoAuditionToggleCount++,
              onShowShortcutHelp: () => helpCount++,
              child: Focus(
                focusNode: focusNode,
                autofocus: true,
                child: const SizedBox(width: 100, height: 100),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // F5 & Alt+Space -> audition current line
      await tester.sendKeyEvent(LogicalKeyboardKey.f5);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      expect(auditionCount, 2);

      // Alt+L -> toggle loop audition
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      expect(loopToggleCount, 1);

      // F8 & Alt+N -> next review line
      await tester.sendKeyEvent(LogicalKeyboardKey.f8);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      expect(nextReviewCount, 2);

      // Shift+F8 & Alt+P -> previous review line
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f8);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      expect(prevReviewCount, 2);

      // Alt+Left / Alt+Right -> nudge start earlier/later
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      expect(nudgeEarlierCount, 1);
      expect(nudgeLaterCount, 1);

      // Alt+Shift+Left / Alt+Shift+Right -> nudge end earlier/later
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      expect(nudgeEndEarlierCount, 1);
      expect(nudgeEndLaterCount, 1);

      // Alt+Enter & F9 -> confirm and advance to next review line
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f9);
      expect(confirmAndNextCount, 2);

      // Alt+V -> toggle original / vocal stem audition
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      expect(toggleVocalCount, 1);

      // Alt+A -> toggle auto-audition on edit
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      expect(autoAuditionToggleCount, 1);

      // Ctrl+/ -> shortcut help
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.slash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(helpCount, 1);
    });

    testWidgets('showLyricShortcutHelpDialog renders and dismisses cleanly', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => showLyricShortcutHelpDialog(context),
                child: const Text('打开帮助'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开帮助'));
      await tester.pumpAndSettle();

      expect(find.text('歌词校对快捷键'), findsOneWidget);
      expect(find.text('Alt + Space / F5'), findsOneWidget);
      expect(find.text('Alt + A'), findsOneWidget);
      expect(find.text('Alt+V'), findsOneWidget);
      expect(find.text('Alt+Enter / F9'), findsOneWidget);
      expect(find.text('Alt+Shift+←/→'), findsOneWidget);

      await tester.tap(find.text('知道了'));
      await tester.pumpAndSettle();
      expect(find.text('歌词校对快捷键'), findsNothing);
    });
  });

  group('LyricReviewControls nextQueuedLine / previousQueuedLine', () {
    test('returns null when review queue is empty', () {
      final controls = _buildReviewControls(const []);
      expect(controls.nextQueuedLine(null), isNull);
      expect(controls.nextQueuedLine(0), isNull);
      expect(controls.previousQueuedLine(null), isNull);
      expect(controls.previousQueuedLine(0), isNull);
    });

    test('steps in document order and wraps around cleanly', () {
      // Queue intentionally unsorted by document order (e.g. priority order).
      final controls = _buildReviewControls(const [7, 2, 12]);

      expect(controls.nextQueuedLine(null), 2);
      expect(controls.nextQueuedLine(0), 2);
      expect(controls.nextQueuedLine(2), 7);
      expect(controls.nextQueuedLine(7), 12);
      expect(controls.nextQueuedLine(12), 2); // wraps to start

      expect(controls.previousQueuedLine(null), 12);
      expect(controls.previousQueuedLine(15), 12);
      expect(controls.previousQueuedLine(12), 7);
      expect(controls.previousQueuedLine(7), 2);
      expect(controls.previousQueuedLine(2), 12); // wraps to end
    });

    test('firstQueuedLineExcluding returns highest-priority remaining row', () {
      final controls = _buildReviewControls(const [7, 2, 12]);
      expect(controls.firstQueuedLineExcluding(7), 2);
      expect(controls.firstQueuedLineExcluding(2), 7);
      expect(controls.firstQueuedLineExcluding(99), 7);

      final single = _buildReviewControls(const [7]);
      expect(single.firstQueuedLineExcluding(7), isNull);
    });
  });

  group('LyricLineEditActions timing nudge & withTiming', () {
    test('nudgedStartLine and nudgedEndLine clamp to 50ms minimum gap', () {
      const line = LyricLine(
        id: 'l1',
        text: '测试歌词',
        startTime: Duration(milliseconds: 1000),
        endTime: Duration(milliseconds: 1100),
      );

      // Start cannot get closer than 50ms to end.
      final startLater = LyricLineEditActions.nudgedStartLine(
        line,
        const Duration(milliseconds: 100),
      );
      expect(startLater?.startTime, const Duration(milliseconds: 1050));

      // Nudging again from clamped boundary returns null (no-op).
      expect(
        LyricLineEditActions.nudgedStartLine(
          startLater!,
          const Duration(milliseconds: 100),
        ),
        isNull,
      );

      // End cannot get closer than 50ms to start.
      final endEarlier = LyricLineEditActions.nudgedEndLine(
        line,
        const Duration(milliseconds: -100),
      );
      expect(endEarlier?.endTime, const Duration(milliseconds: 1050));

      // Nudging end earlier again at boundary returns null.
      expect(
        LyricLineEditActions.nudgedEndLine(
          endEarlier!,
          const Duration(milliseconds: -100),
        ),
        isNull,
      );

      // Nudging end later succeeds cleanly.
      final endLater = LyricLineEditActions.nudgedEndLine(
        line,
        const Duration(milliseconds: 100),
      );
      expect(endLater?.endTime, const Duration(milliseconds: 1200));
    });

    test('withTiming commits nudges and triggers instant audition', () {
      final rows = <LyricLine>[
        const LyricLine(
          id: 'l0',
          text: '第一行',
          startTime: Duration(milliseconds: 1000),
          endTime: Duration(milliseconds: 2000),
        ),
      ];
      final auditioned = <int>[];
      final actions = LyricLineEditActions.withTiming(
        onAddLine: () {},
        onInsertAtPlayback: () {},
        onUpdateLine: (i, line) => rows[i] = line,
        onDeleteLine: (_) {},
        onUpdateOffset: (_) {},
        lines: () => rows,
        playhead: () => const Duration(milliseconds: 1500),
        onNudgeAudition: auditioned.add,
      );

      actions.onNudgeLineStart!(0, const Duration(milliseconds: -100));
      expect(rows[0].startTime, const Duration(milliseconds: 900));
      expect(auditioned, [0]);

      actions.onNudgeLineEnd!(0, const Duration(milliseconds: 100));
      expect(rows[0].endTime, const Duration(milliseconds: 2100));
      expect(auditioned, [0, 0]);
    });
  });
}
