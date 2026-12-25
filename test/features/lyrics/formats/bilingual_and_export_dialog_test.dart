import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/bilingual_lyric_merger.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/lyric_format_codec.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/multiformat_export_dialog.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  group('BilingualLyricMerger', () {
    const english = LyricDocument(
      language: 'en',
      lines: [
        LyricLine(
          text: 'Keep your eyes on the road',
          startTime: Duration(seconds: 2),
          endTime: Duration(seconds: 5),
        ),
        LyricLine(
          text: 'Your hands upon the wheel',
          startTime: Duration(seconds: 6),
          endTime: Duration(seconds: 9),
        ),
      ],
    );

    const chinese = LyricDocument(
      language: 'zh',
      lines: [
        LyricLine(
          text: '盯紧前方的路',
          startTime: Duration(milliseconds: 2100),
          endTime: Duration(milliseconds: 5100),
        ),
        LyricLine(
          text: '双手握住方向盘',
          startTime: Duration(milliseconds: 6200),
          endTime: Duration(milliseconds: 9000),
        ),
      ],
    );

    test('merges and splits stacked bilingual lyrics cleanly', () {
      const merger = BilingualLyricMerger(
        config: BilingualMergeConfig(style: BilingualMergeStyle.stackedNewline),
      );
      final merged = merger.merge(primary: english, secondary: chinese);
      expect(merged.pairedLineCount, 2);
      expect(merged.matchRate, 1.0);
      expect(
        merged.document.lines[0].text,
        'Keep your eyes on the road\n盯紧前方的路',
      );

      final split = merger.splitStacked(merged.document);
      expect(split.primary.lines[0].text, 'Keep your eyes on the road');
      expect(split.secondary.lines[0].text, '盯紧前方的路');
      expect(split.secondary.language, 'zh');
    });

    test(
      'supports pairedSameTimestampLines and inlineParenthesized styles',
      () {
        final paired = const BilingualLyricMerger(
          config: BilingualMergeConfig(
            style: BilingualMergeStyle.pairedSameTimestampLines,
          ),
        ).merge(primary: english, secondary: chinese);
        expect(paired.document.lines, hasLength(4));
        expect(
          paired.document.lines[0].startTime,
          paired.document.lines[1].startTime,
        );

        final inline = const BilingualLyricMerger(
          config: BilingualMergeConfig(
            style: BilingualMergeStyle.inlineParenthesized,
          ),
        ).merge(primary: english, secondary: chinese);
        expect(
          inline.document.lines[1].text,
          'Your hands upon the wheel (双手握住方向盘)',
        );
      },
    );
  });

  group('MultiformatExportDialog', () {
    testWidgets(
      'switches formats, toggles word polish, and returns export request',
      (tester) async {
        const doc = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'Roadhouse blues tonight',
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 4),
            ),
          ],
        );

        MultiformatExportRequest? result;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    result = await showDialog<MultiformatExportRequest>(
                      context: context,
                      builder: (_) =>
                          const MultiformatExportDialog(document: doc),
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

        await tester.tap(find.byKey(const Key('format_chip_ass')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(MultiformatExportDialog.polishToggleKey));
        await tester.pumpAndSettle();

        expect(find.textContaining('逐字时间轴就绪'), findsOneWidget);

        await tester.tap(find.byKey(MultiformatExportDialog.exportConfirmKey));
        await tester.pumpAndSettle();

        expect(result, isNotNull);
        expect(result!.format, LyricFileFormat.ass);
        expect(result!.polishWordTimings, isTrue);
        expect(result!.serializedPreview, contains(r'{\kf'));
      },
    );
  });
}
