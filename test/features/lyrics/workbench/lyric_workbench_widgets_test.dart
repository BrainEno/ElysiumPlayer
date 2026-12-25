import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/workbench/dual_asr_diff_workbench.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/workbench/lyric_edit_command_history.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/workbench/waveform_timeline_model.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/dual_asr_diff_workbench_panel.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_workbench_history_bar.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/waveform_timeline_canvas.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  group('LyricWorkbenchHistoryBar', () {
    testWidgets('reflects undo/redo/dirty state and fires callbacks', (
      tester,
    ) async {
      const initial = LyricDocument(
        language: 'en',
        lines: [
          LyricLine(
            text: 'Line 1',
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 3),
          ),
        ],
      );
      final history = LyricEditCommandHistory(initialDocument: initial);
      history.execute(EditLineTextCommand(lineIndex: 0, newText: 'Edited 1'));

      var undoTapped = false;
      var saveTapped = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LyricWorkbenchHistoryBar(
              history: history,
              onUndo: () => undoTapped = true,
              onRedo: () {},
              onJumpToIndex: (_) {},
              onSave: () => saveTapped = true,
            ),
          ),
        ),
      );

      expect(
        find.byKey(LyricWorkbenchHistoryBar.dirtyBadgeKey),
        findsOneWidget,
      );
      await tester.tap(find.byKey(LyricWorkbenchHistoryBar.undoKey));
      await tester.tap(find.byKey(LyricWorkbenchHistoryBar.saveKey));
      expect(undoTapped, isTrue);
      expect(saveTapped, isTrue);
    });
  });

  group('WaveformTimelineCanvas', () {
    testWidgets(
      'renders waveform canvas and supports zoom controls and tap seek',
      (tester) async {
        Duration? soughtTo;
        final envelope = WaveformEnvelope(
          totalDuration: const Duration(seconds: 60),
          bucketDuration: const Duration(milliseconds: 100),
          buckets: [
            for (var i = 0; i < 600; i++)
              const WaveformBucket(minPeak: -0.5, maxPeak: 0.5, rms: 0.3),
          ],
          vocalSpans: const [
            VocalActivitySpan(
              start: Duration(seconds: 2),
              end: Duration(seconds: 10),
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800,
                child: WaveformTimelineCanvas(
                  envelope: envelope,
                  lines: const [
                    LyricLine(
                      text: 'Roadhouse Blues',
                      startTime: Duration(seconds: 2),
                      endTime: Duration(seconds: 8),
                    ),
                  ],
                  playhead: const Duration(seconds: 4),
                  selectedLineIndex: 0,
                  onSeek: (t) => soughtTo = t,
                ),
              ),
            ),
          ),
        );

        expect(find.textContaining('波形时间轴'), findsOneWidget);
        await tester.tap(find.byKey(WaveformTimelineCanvas.zoomInKey));
        await tester.pump();
        await tester.tap(find.byKey(WaveformTimelineCanvas.fitAllKey));
        await tester.pump();
        expect(find.textContaining('1.0x'), findsOneWidget);

        await tester.tap(find.byKey(WaveformTimelineCanvas.canvasKey));
        await tester.pump(const Duration(milliseconds: 400));
        expect(soughtTo, isNotNull);
      },
    );
  });

  group('DualAsrDiffWorkbenchPanel', () {
    testWidgets(
      'filters rows, picks secondary engine, and emits adjudicated document',
      (tester) async {
        const whisper = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'Same line',
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 3),
            ),
            LyricLine(
              text: 'Wrong word here',
              startTime: Duration(seconds: 4),
              endTime: Duration(seconds: 7),
            ),
          ],
        );
        const qwen = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'Same line',
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 3),
            ),
            LyricLine(
              text: 'Right word here',
              startTime: Duration(seconds: 4),
              endTime: Duration(seconds: 7),
            ),
          ],
        );

        final report = const DualAsrDiffWorkbench().compare(
          primary: whisper,
          secondary: qwen,
        );

        LyricDocument? applied;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 900,
                height: 600,
                child: DualAsrDiffWorkbenchPanel(
                  initialReport: report,
                  language: 'en',
                  onApplyAdjudication: (doc) => applied = doc,
                ),
              ),
            ),
          ),
        );

        expect(find.textContaining('一致率 50%'), findsOneWidget);
        await tester.tap(
          find.byKey(DualAsrDiffWorkbenchPanel.pickSecondaryKey(1)),
        );
        await tester.pump();

        await tester.tap(find.byKey(DualAsrDiffWorkbenchPanel.applyButtonKey));
        await tester.pump();

        expect(applied, isNotNull);
        expect(applied!.lines[1].text, 'Right word here');
      },
    );
  });
}
