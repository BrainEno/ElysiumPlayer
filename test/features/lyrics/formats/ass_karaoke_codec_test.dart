import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/ass_karaoke_codec.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/lyric_format_codec.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  group('AssKaraokeCodec', () {
    test(
      'round-trips karaoke \\kf tags, chorus styles, and script metadata',
      () {
        const doc = LyricDocument(
          language: 'en',
          metadata: {'title': 'Roadhouse Blues', 'author': 'ElysiumPlayer'},
          lines: [
            LyricLine(
              text: 'Well I woke up',
              startTime: Duration(seconds: 12),
              endTime: Duration(seconds: 14, milliseconds: 500),
              isChorus: false,
              words: [
                LyricWordTiming(
                  text: 'Well',
                  start: Duration(seconds: 12),
                  end: Duration(seconds: 12, milliseconds: 600),
                ),
                LyricWordTiming(
                  text: 'I',
                  start: Duration(seconds: 12, milliseconds: 600),
                  end: Duration(seconds: 13),
                ),
                LyricWordTiming(
                  text: 'woke',
                  start: Duration(seconds: 13),
                  end: Duration(seconds: 13, milliseconds: 800),
                ),
                LyricWordTiming(
                  text: 'up',
                  start: Duration(seconds: 13, milliseconds: 800),
                  end: Duration(seconds: 14, milliseconds: 500),
                ),
              ],
            ),
            LyricLine(
              text: 'Let it roll baby roll',
              startTime: Duration(seconds: 20),
              endTime: Duration(seconds: 23),
              isChorus: true,
            ),
          ],
        );

        const codec = AssKaraokeCodec();
        final ass = codec.serialize(doc);
        expect(ass, contains('[Script Info]'));
        expect(ass, contains('[V4+ Styles]'));
        expect(ass, contains(r'{\kf60}Well'));
        expect(ass, contains(',Chorus,,'));

        final reparsed = codec.parse(ass);
        expect(reparsed.detectedFormat, LyricFileFormat.ass);
        expect(reparsed.metadata.title, 'Roadhouse Blues');
        expect(reparsed.metadata.author, 'ElysiumPlayer');
        expect(reparsed.document.lines, hasLength(2));

        final l0 = reparsed.document.lines[0];
        expect(l0.text, 'Well I woke up');
        expect(l0.isChorus, isFalse);
        expect(l0.words, hasLength(4));
        expect(l0.words[0].start, const Duration(seconds: 12));
        expect(l0.words[0].end, const Duration(seconds: 12, milliseconds: 600));
        expect(l0.words[3].end, const Duration(seconds: 14, milliseconds: 500));

        final l1 = reparsed.document.lines[1];
        expect(l1.isChorus, isTrue);
        expect(l1.text, 'Let it roll baby roll');
      },
    );

    test(
      'strips non-karaoke ASS override tags cleanly and records malformed warnings',
      () {
        const rawAss = '''
[Script Info]
Title: Custom Fansub

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:04.00,Default,,0,0,0,,{\\an8\\fad(200,200)}Hello\\NWorld
Dialogue: 0,bad_time,0:00:05.00,Default,,0,0,0,,Invalid timestamp row
''';

        const codec = AssKaraokeCodec();
        final result = codec.parse(rawAss);
        expect(result.document.lines, hasLength(1));
        expect(result.document.lines.single.text, 'Hello\nWorld');
        expect(result.warningCount, 1);
        expect(result.diagnostics.single.code, 'ASS_INVALID_TIMESTAMP');
      },
    );
  });
}
