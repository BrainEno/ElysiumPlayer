import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/fullscreen_ktv_lyric_stage.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  const document = LyricDocument(
    language: 'en',
    globalOffset: Duration(milliseconds: 500),
    lines: [
      LyricLine(
        text: 'First line',
        startTime: Duration.zero,
        endTime: Duration(seconds: 2),
      ),
      LyricLine(
        text: 'Second line',
        startTime: Duration(seconds: 2),
        endTime: Duration(seconds: 4),
      ),
      LyricLine(
        text: 'Third line',
        startTime: Duration(seconds: 4),
        endTime: Duration(seconds: 6),
      ),
    ],
  );

  test('current lyric index respects global offset', () {
    expect(
      fullscreenKtvCurrentLyricIndex(
        document,
        const Duration(milliseconds: 2499),
      ),
      0,
    );
    expect(
      fullscreenKtvCurrentLyricIndex(
        document,
        const Duration(milliseconds: 2500),
      ),
      1,
    );
  });

  testWidgets('stage focuses current line and keeps neighbours visible', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: FullscreenKtvLyricStage(
            document: document,
            position: Duration(seconds: 3),
          ),
        ),
      ),
    );

    expect(find.text('First line'), findsOneWidget);
    expect(find.text('Second line'), findsOneWidget);
    expect(find.text('Third line'), findsOneWidget);

    final current = tester.widget<Text>(
      find.byKey(const ValueKey('current:2000')),
    );
    final previous = tester.widget<Text>(
      find.byKey(const ValueKey('previous:0')),
    );
    expect(current.style?.fontWeight, FontWeight.w900);
    expect(current.style?.color, Colors.white);
    expect(previous.style?.fontWeight, FontWeight.w500);
  });

  testWidgets('extra-large view keeps lyric measure bounded', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: FullscreenKtvLyricStage(
            document: document,
            position: Duration(seconds: 3),
          ),
        ),
      ),
    );

    final frame = tester.widget<ConstrainedBox>(
      find.byKey(const ValueKey('fullscreen-ktv-lyric-stage-frame')),
    );
    expect(frame.constraints.maxWidth, 1480);
  });

  testWidgets('empty document exposes a readable empty state', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: FullscreenKtvLyricStage(
            document: LyricDocument(language: 'en', lines: []),
            position: Duration.zero,
          ),
        ),
      ),
    );

    expect(
      find.byKey(const ValueKey('fullscreen-ktv-empty-lyrics')),
      findsOneWidget,
    );
    expect(find.text('当前歌曲没有可用歌词'), findsOneWidget);
  });

  group('ktvLeadInCountdownDots', () {
    const introAndInterludeDoc = LyricDocument(
      language: 'zh',
      lines: [
        LyricLine(
          text: '开唱第一句',
          startTime: Duration(seconds: 6),
          endTime: Duration(seconds: 10),
        ),
        LyricLine(
          text: '间奏后开唱',
          startTime: Duration(seconds: 18),
          endTime: Duration(seconds: 22),
        ),
      ],
    );

    test(
      'counts down 3-2-1 in the final 3 seconds before intro and interlude',
      () {
        expect(
          ktvLeadInCountdownDots(
            introAndInterludeDoc,
            const Duration(milliseconds: 2500),
          ),
          0,
        );
        expect(
          ktvLeadInCountdownDots(
            introAndInterludeDoc,
            const Duration(milliseconds: 3200),
          ),
          3,
        );
        expect(
          ktvLeadInCountdownDots(
            introAndInterludeDoc,
            const Duration(milliseconds: 4500),
          ),
          2,
        );
        expect(
          ktvLeadInCountdownDots(
            introAndInterludeDoc,
            const Duration(milliseconds: 5600),
          ),
          1,
        );
        expect(
          ktvLeadInCountdownDots(
            introAndInterludeDoc,
            const Duration(seconds: 6),
          ),
          0,
        );
        // Long interlude (10s -> 18s = 8s gap >= 4s): countdown starts at 15s
        expect(
          ktvLeadInCountdownDots(
            introAndInterludeDoc,
            const Duration(seconds: 14),
          ),
          0,
        );
        expect(
          ktvLeadInCountdownDots(
            introAndInterludeDoc,
            const Duration(milliseconds: 15200),
          ),
          3,
        );
        expect(
          ktvLeadInCountdownDots(
            introAndInterludeDoc,
            const Duration(milliseconds: 16500),
          ),
          2,
        );
        expect(
          ktvLeadInCountdownDots(
            introAndInterludeDoc,
            const Duration(milliseconds: 17400),
          ),
          1,
        );
      },
    );

    testWidgets('renders 3-dot lead-in indicator during pre-vocal countdown', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: FullscreenKtvLyricStage(
              document: introAndInterludeDoc,
              position: Duration(milliseconds: 3500),
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('ktv-lead-in-dots')), findsOneWidget);
    });
  });
}
