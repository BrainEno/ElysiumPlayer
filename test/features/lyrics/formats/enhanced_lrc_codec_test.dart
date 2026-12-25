import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/enhanced_lrc_codec.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/lyric_format_codec.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  group('EnhancedLrcCodec', () {
    test(
      'parses multi-timestamp chorus lines, headers, offset, and end markers',
      () {
        const sample = '''
\uFEFF[ti:Roadhouse Blues]
[ar:The Doors]
[al:Morrison Hotel]
[la:en]
[offset:150]
[00:10.00][01:02.50]Keep your eyes on the road
[00:14.25]Your hands upon the wheel
[00:18.00]
''';

        const codec = EnhancedLrcCodec();
        final result = codec.parse(sample);

        expect(result.detectedFormat, LyricFileFormat.lrc);
        expect(result.metadata.title, 'Roadhouse Blues');
        expect(result.metadata.artist, 'The Doors');
        expect(result.metadata.album, 'Morrison Hotel');
        expect(result.document.language, 'en');
        expect(result.document.globalOffset, const Duration(milliseconds: 150));
        expect(result.document.lines, hasLength(3));

        expect(result.document.lines[0].startTime, const Duration(seconds: 10));
        expect(
          result.document.lines[0].endTime,
          const Duration(seconds: 14, milliseconds: 250),
        );
        expect(result.document.lines[1].endTime, const Duration(seconds: 18));
        expect(
          result.document.lines[2].startTime,
          const Duration(minutes: 1, seconds: 2, milliseconds: 500),
        );
        expect(result.document.lines[2].text, 'Keep your eyes on the road');
      },
    );

    test(
      'round-trips Enhanced LRC with inline word timestamps and trailing end tags',
      () {
        const doc = LyricDocument(
          language: 'en',
          metadata: {'title': 'Moonlight Drive', 'artist': 'The Doors'},
          lines: [
            LyricLine(
              text: 'Let us swim to the moon',
              startTime: Duration(seconds: 5),
              endTime: Duration(seconds: 8, milliseconds: 200),
              words: [
                LyricWordTiming(
                  text: 'Let',
                  start: Duration(seconds: 5),
                  end: Duration(seconds: 5, milliseconds: 500),
                ),
                LyricWordTiming(
                  text: 'us',
                  start: Duration(seconds: 5, milliseconds: 500),
                  end: Duration(seconds: 6),
                ),
                LyricWordTiming(
                  text: 'swim',
                  start: Duration(seconds: 6),
                  end: Duration(seconds: 6, milliseconds: 800),
                ),
                LyricWordTiming(
                  text: 'to',
                  start: Duration(seconds: 6, milliseconds: 800),
                  end: Duration(seconds: 7, milliseconds: 100),
                ),
                LyricWordTiming(
                  text: 'the',
                  start: Duration(seconds: 7, milliseconds: 100),
                  end: Duration(seconds: 7, milliseconds: 400),
                ),
                LyricWordTiming(
                  text: 'moon',
                  start: Duration(seconds: 7, milliseconds: 400),
                  end: Duration(seconds: 8, milliseconds: 200),
                ),
              ],
            ),
          ],
        );

        const codec = EnhancedLrcCodec(millisecondPrecision: true);
        final encoded = codec.serialize(doc);
        expect(encoded, contains('<00:05.000>Let'));
        expect(encoded, contains('<00:08.200>'));

        final reparsed = codec.parse(encoded);
        expect(reparsed.detectedFormat, LyricFileFormat.enhancedLrc);
        expect(reparsed.hasWordTimings, isTrue);
        final line = reparsed.document.lines.single;
        expect(line.text, 'Let us swim to the moon');
        expect(line.words, hasLength(6));
        expect(line.endTime, const Duration(seconds: 8, milliseconds: 200));
        expect(
          line.words.last.end,
          const Duration(seconds: 8, milliseconds: 200),
        );
      },
    );

    test('handles CJK enhanced LRC without inserting spurious spaces', () {
      const doc = LyricDocument(
        language: 'zh',
        lines: [
          LyricLine(
            text: '夜空中最亮的星',
            startTime: Duration(seconds: 2),
            endTime: Duration(seconds: 5),
            words: [
              LyricWordTiming(
                text: '夜',
                start: Duration(seconds: 2),
                end: Duration(milliseconds: 2500),
              ),
              LyricWordTiming(
                text: '空',
                start: Duration(milliseconds: 2500),
                end: Duration(seconds: 3),
              ),
              LyricWordTiming(
                text: '中',
                start: Duration(seconds: 3),
                end: Duration(seconds: 5),
              ),
            ],
          ),
        ],
      );

      const codec = EnhancedLrcCodec();
      final encoded = codec.serialize(doc);
      expect(encoded, contains('<00:02.00>夜<00:02.50>空<00:03.00>中<00:05.00>'));
      final reparsed = codec.parse(encoded);
      expect(reparsed.document.lines.single.text, '夜空中');
    });
  });
}
