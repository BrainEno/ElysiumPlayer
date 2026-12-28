import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/bilingual_lyric_display.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/fullscreen_ktv_lyric_stage.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/ktv_karaoke_line.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/player_lyrics_display_panel.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/player_lyrics_pane.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  group('splitBilingualLyricText & hasBilingualLyricLines', () {
    test('handles monolingual and bilingual lines cleanly', () {
      final mono = splitBilingualLyricText('Hello world');
      expect(mono.primary, 'Hello world');
      expect(mono.secondary, isNull);
      expect(mono.hasSecondary, isFalse);

      final bi = splitBilingualLyricText('夜に駆ける\n奔向夜晚');
      expect(bi.primary, '夜に駆ける');
      expect(bi.secondary, '奔向夜晚');
      expect(bi.hasSecondary, isTrue);

      final crlf = splitBilingualLyricText('First line  \r\n  第二行\r\n\r\n第三行 ');
      expect(crlf.primary, 'First line');
      expect(crlf.secondary, '第二行\n第三行');

      final trailingBlank = splitBilingualLyricText('Only primary\n   \n');
      expect(trailingBlank.primary, 'Only primary');
      expect(trailingBlank.hasSecondary, isFalse);
    });

    test('detects whether any line carries a secondary track', () {
      const monoLines = [
        LyricLine(
          startTime: Duration(seconds: 1),
          endTime: Duration(seconds: 4),
          text: 'Line A',
        ),
      ];
      const biLines = [
        LyricLine(
          startTime: Duration(seconds: 1),
          endTime: Duration(seconds: 4),
          text: 'Line A',
        ),
        LyricLine(
          startTime: Duration(seconds: 5),
          endTime: Duration(seconds: 8),
          text: 'Line B\n第二行译文',
        ),
      ];
      expect(hasBilingualLyricLines(monoLines), isFalse);
      expect(hasBilingualLyricLines(biLines), isTrue);
    });
  });

  group('KtvKaraokeLine & FullscreenKtvLyricStage bilingual rendering', () {
    test('ktvSungUnits only sweeps primary lyric and excludes translation', () {
      const line = LyricLine(
        startTime: Duration(seconds: 10),
        endTime: Duration(seconds: 14),
        text: '夜に駆ける\n奔向夜晚',
      );
      final units = ktvSungUnits(line, const Duration(seconds: 12));
      final combined = units.map((u) => u.text).join();
      expect(combined, '夜に駆ける');
      expect(combined.contains('奔向夜晚'), isFalse);
    });

    testWidgets('KtvKaraokeLine toggles secondary track via showSecondary', (
      tester,
    ) async {
      const line = LyricLine(
        startTime: Duration(seconds: 10),
        endTime: Duration(seconds: 14),
        text: '夜に駆ける\n奔向夜晚',
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: KtvKaraokeLine(
              line: line,
              position: Duration(seconds: 12),
              style: TextStyle(fontSize: 32),
              maxLines: 2,
              showSecondary: true,
            ),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('ktv-karaoke-secondary-line')),
        findsOneWidget,
      );
      expect(find.text('奔向夜晚'), findsOneWidget);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: KtvKaraokeLine(
              line: line,
              position: Duration(seconds: 12),
              style: TextStyle(fontSize: 32),
              maxLines: 2,
              showSecondary: false,
            ),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('ktv-karaoke-secondary-line')),
        findsNothing,
      );
      expect(find.text('奔向夜晚'), findsNothing);
    });

    testWidgets('FullscreenKtvLyricStage splits previous/current/next tracks', (
      tester,
    ) async {
      const doc = LyricDocument(
        language: 'ja',
        lines: [
          LyricLine(
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 4),
            text: '沈むように\n仿佛下沉一般',
          ),
          LyricLine(
            startTime: Duration(seconds: 5),
            endTime: Duration(seconds: 9),
            text: '溶けてゆくように\n仿佛渐渐融化一般',
          ),
          LyricLine(
            startTime: Duration(seconds: 10),
            endTime: Duration(seconds: 14),
            text: '二人だけの空\n只属于两人的天空',
          ),
        ],
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: FullscreenKtvLyricStage(
              document: doc,
              position: Duration(seconds: 6),
              showSecondary: true,
            ),
          ),
        ),
      );
      expect(find.text('仿佛下沉一般'), findsOneWidget);
      expect(find.text('仿佛渐渐融化一般'), findsOneWidget);
      expect(find.text('只属于两人的天空'), findsOneWidget);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: FullscreenKtvLyricStage(
              document: doc,
              position: Duration(seconds: 6),
              showSecondary: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('仿佛下沉一般'), findsNothing);
      expect(find.text('仿佛渐渐融化一般'), findsNothing);
      expect(find.text('只属于两人的天空'), findsNothing);
    });
  });

  group('PlayerLyricsDisplayPanel & PlayerLyricsPane bilingual toggle', () {
    const bilingualLines = [
      LyricLine(
        startTime: Duration(seconds: 1),
        endTime: Duration(seconds: 4),
        text: 'Hello world\n你好世界',
      ),
      LyricLine(
        startTime: Duration(seconds: 5),
        endTime: Duration(seconds: 8),
        text: 'Second line\n第二行译文',
      ),
    ];

    testWidgets(
      'PlayerLyricsDisplayPanel shows bilingual toggle and switches cleanly',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PlayerLyricsDisplayPanel(
                lines: bilingualLines,
                mode: PlayerLyricsDisplayMode.display,
                position: const Duration(seconds: 2),
                onSeek: (_) {},
              ),
            ),
          ),
        );

        final toggle = find.byKey(
          const ValueKey('player-lyrics-bilingual-toggle'),
        );
        expect(toggle, findsOneWidget);
        expect(find.text('双语'), findsOneWidget);
        expect(find.text('Hello world'), findsOneWidget);
        expect(find.text('你好世界'), findsOneWidget);

        await tester.tap(toggle);
        await tester.pumpAndSettle();

        expect(find.text('仅原文'), findsOneWidget);
        expect(find.text('Hello world'), findsOneWidget);
        expect(find.text('你好世界'), findsNothing);
      },
    );

    testWidgets(
      'PlayerLyricsDisplayPanel hides bilingual toggle for monolingual lyrics',
      (tester) async {
        const monoLines = [
          LyricLine(
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 4),
            text: 'Monolingual lyric',
          ),
        ];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PlayerLyricsDisplayPanel(
                lines: monoLines,
                mode: PlayerLyricsDisplayMode.display,
                position: const Duration(seconds: 2),
                onSeek: (_) {},
              ),
            ),
          ),
        );

        expect(
          find.byKey(const ValueKey('player-lyrics-bilingual-toggle')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'PlayerLyricsPane toggles bilingual secondary lines in scrollable and KTV modes',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PlayerLyricsPane(
                lyrics: bilingualLines,
                untimed: false,
                sourceLabel: null,
                ktvMode: false,
                currentIndex: 0,
                onLyricTap: (_) {},
                onOpenFullScreenKtv: null,
                onOpenLyricEditor: null,
                onAddLyrics: null,
                onlineLyricsAvailable: false,
              ),
            ),
          ),
        );

        final toggle = find.byKey(
          const ValueKey('player-lyrics-pane-bilingual-toggle'),
        );
        expect(toggle, findsOneWidget);
        expect(find.text('你好世界'), findsOneWidget);

        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(find.text('仅原文'), findsOneWidget);
        expect(find.text('你好世界'), findsNothing);

        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(find.text('双语'), findsOneWidget);
        expect(find.text('你好世界'), findsOneWidget);
      },
    );
  });
}
