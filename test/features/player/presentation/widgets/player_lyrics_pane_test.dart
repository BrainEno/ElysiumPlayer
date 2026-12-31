import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/core/theme/app_theme.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/lyrics_source_sheet.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/player_lyrics_pane.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/reference_lyrics_view.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  testWidgets(
    'no-lyrics state shows online fetch, local AI recognition, and paste/file actions on desktop',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        LyricsSourceChoice? pickedChoice;
        var localAsrTapped = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme,
            home: Scaffold(
              body: PlayerLyricsPane(
                lyrics: const [],
                untimed: false,
                sourceLabel: null,
                ktvMode: false,
                currentIndex: null,
                onLyricTap: (_) {},
                onOpenFullScreenKtv: null,
                onOpenLyricEditor: null,
                onRecognizeLocally: () async {
                  localAsrTapped++;
                },
                onAddLyrics: (choice) => pickedChoice = choice,
                onlineLyricsAvailable: true,
              ),
            ),
          ),
        );

        expect(
          find.byKey(const ValueKey('player-fetch-lyrics')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('player-local-asr-lyrics')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('player-paste-lyrics')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('player-import-lyrics-file')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('player-fetch-lyrics')));
        await tester.pump();
        expect(pickedChoice, LyricsSourceChoice.online);

        await tester.tap(find.byKey(const ValueKey('player-local-asr-lyrics')));
        await tester.pump();
        expect(localAsrTapped, 1);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets('no-lyrics state hides local AI button when callback is null', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: PlayerLyricsPane(
            lyrics: const [],
            untimed: false,
            sourceLabel: null,
            ktvMode: false,
            currentIndex: null,
            onLyricTap: (_) {},
            onOpenFullScreenKtv: null,
            onOpenLyricEditor: null,
            onAddLyrics: (_) {},
            onlineLyricsAvailable: true,
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('player-fetch-lyrics')), findsOneWidget);
    expect(find.byKey(const ValueKey('player-local-asr-lyrics')), findsNothing);
  });

  testWidgets('untimed lyrics render static ReferenceLyricsView', (
    tester,
  ) async {
    final line = LyricLine(
      id: 'line-1',
      text: '没有时间轴的纯文本歌词',
      startTime: Duration.zero,
      endTime: Duration.zero,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: PlayerLyricsPane(
            lyrics: [line],
            untimed: true,
            sourceLabel: '在线搜索',
            ktvMode: false,
            currentIndex: null,
            onLyricTap: (_) {},
            onOpenFullScreenKtv: null,
            onOpenLyricEditor: null,
            onAddLyrics: (_) {},
            onlineLyricsAvailable: true,
          ),
        ),
      ),
    );

    expect(find.byType(ReferenceLyricsView), findsOneWidget);
    expect(find.text('没有时间轴的纯文本歌词'), findsOneWidget);
  });
}
