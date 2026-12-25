import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/mobile_lyrics_batch_matcher.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/mobile_batch_lyrics_banner.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/mobile_lyric_offset_sheet.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  group('MobileLyricOffsetSheet', () {
    LyricDocument buildDoc() => const LyricDocument(
      language: 'en',
      lines: [
        LyricLine(
          text: 'Keep your eyes on the road',
          startTime: Duration(seconds: 1),
          endTime: Duration(seconds: 4),
        ),
        LyricLine(
          text: 'Your hands upon the wheel',
          startTime: Duration(seconds: 5),
          endTime: Duration(seconds: 8),
        ),
      ],
    );

    testWidgets(
      'adjusts offset with nudge buttons, undo/redo, and returns confirmed duration',
      (tester) async {
        Duration? confirmed;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    confirmed = await showMobileLyricOffsetSheet(
                      context,
                      document: buildDoc(),
                      songTitle: 'Roadhouse Blues',
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        expect(find.text('0 ms'), findsOneWidget);
        expect(find.text('[00:01.00]'), findsOneWidget);

        await tester.tap(find.byKey(MobileLyricOffsetSheet.plusCoarseKey));
        await tester.pump();
        expect(find.text('+500 ms'), findsOneWidget);
        expect(find.text('[00:01.50]'), findsOneWidget);

        await tester.tap(find.byKey(MobileLyricOffsetSheet.minusFineKey));
        await tester.pump();
        expect(find.text('+400 ms'), findsOneWidget);

        await tester.tap(find.byKey(MobileLyricOffsetSheet.undoKey));
        await tester.pump();
        expect(find.text('+500 ms'), findsOneWidget);

        await tester.tap(find.byKey(MobileLyricOffsetSheet.redoKey));
        await tester.pump();
        expect(find.text('+400 ms'), findsOneWidget);

        await tester.tap(find.byKey(MobileLyricOffsetSheet.confirmKey));
        await tester.pumpAndSettle();

        expect(confirmed, const Duration(milliseconds: 400));
      },
    );

    testWidgets('shows clamp warning when shifting earlier than 00:00.00', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MobileLyricOffsetSheet(
              document: buildDoc(),
              initialOffset: const Duration(milliseconds: -1500),
            ),
          ),
        ),
      );

      expect(find.text('-1.5 s'), findsOneWidget);
      expect(find.textContaining('已自动对齐到 00:00.00'), findsOneWidget);
      expect(find.text('[00:00.00]'), findsOneWidget);
    });
  });

  group('mobileBatchDecisionBadge', () {
    test('maps every batch decision to expected Chinese badge', () {
      expect(
        mobileBatchDecisionBadge(MobileBatchMatchDecision.autoApplied),
        '已自动配对',
      );
      expect(
        mobileBatchDecisionBadge(MobileBatchMatchDecision.needsReview),
        '待确认',
      );
      expect(
        mobileBatchDecisionBadge(MobileBatchMatchDecision.notFound),
        '未找到',
      );
      expect(
        mobileBatchDecisionBadge(MobileBatchMatchDecision.skippedCachedMiss),
        '未找到',
      );
      expect(mobileBatchDecisionBadge(MobileBatchMatchDecision.failed), '匹配失败');
      expect(
        mobileBatchDecisionBadge(MobileBatchMatchDecision.cancelled),
        isNull,
      );
      expect(mobileBatchDecisionBadge(null), isNull);
    });
  });
}
