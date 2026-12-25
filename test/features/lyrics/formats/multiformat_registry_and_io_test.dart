import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/multiformat_lyric_file_io.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/karaoke_word_timing_polisher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/lyric_format_codec.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  group('KaraokeWordTimingPolisher', () {
    test(
      'synthesizes weighted CJK & Latin word timings, repairs overlaps, and smooths micro-gaps',
      () {
        const doc = LyricDocument(
          language: 'en',
          lines: [
            // Line without words -> synthesized with syllable weights.
            LyricLine(
              text: 'California dreaming tonight',
              startTime: Duration(seconds: 2),
              endTime: Duration(seconds: 6),
            ),
            // CJK line without words -> character-level synthesis.
            LyricLine(
              text: '星辰大海',
              startTime: Duration(seconds: 7),
              endTime: Duration(seconds: 9),
            ),
            // Line with broken overlapping/zero-duration words + 50ms micro-gap.
            LyricLine(
              text: 'one two three',
              startTime: Duration(seconds: 10),
              endTime: Duration(seconds: 13),
              words: [
                LyricWordTiming(
                  text: 'one',
                  start: Duration(milliseconds: 9800),
                  end: Duration(milliseconds: 11200),
                ),
                LyricWordTiming(
                  text: 'two',
                  start: Duration(milliseconds: 11000),
                  end: Duration(milliseconds: 11000),
                ),
                LyricWordTiming(
                  text: 'three',
                  start: Duration(milliseconds: 12050),
                  end: Duration(milliseconds: 13500),
                ),
              ],
            ),
          ],
        );

        const polisher = KaraokeWordTimingPolisher();
        final result = polisher.polish(doc);

        expect(result.before.isKaraokeReady, isFalse);
        expect(result.after.isKaraokeReady, isTrue);
        expect(result.synthesizedLineCount, 2);
        expect(result.repairedLineCount, 1);

        // 'California' (4 syllables) should get more time than 'tonight' (2 syllables).
        final l0Words = result.document.lines[0].words;
        expect(l0Words, hasLength(3));
        expect(
          l0Words[0].end - l0Words[0].start,
          greaterThan(l0Words[2].end - l0Words[2].start),
        );

        // CJK line synthesized into 4 character units.
        expect(result.document.lines[1].words, hasLength(4));
        expect(
          result.document.lines[1].words.map((w) => w.text).join(),
          '星辰大海',
        );

        // Repaired line has 0 overlaps, 0 out-of-bounds, 0 zero-duration words.
        expect(result.after.overlappingWordPairs, 0);
        expect(result.after.outOfBoundsWords, 0);
        expect(result.after.zeroDurationWords, 0);
      },
    );
  });

  group('LyricFormatRegistry & MultiformatLyricFileIo', () {
    test(
      'converts seamlessly across Enhanced LRC -> ASS -> TTML -> WebVTT -> SRT',
      () {
        const initialElrc = '''
[ti:Test Song]
[ar:Test Artist]
[la:en]
[00:01.00]<00:01.00>Hello <00:01.50>world<00:02.50>
[00:03.00]<00:03.00>Second <00:03.60>line<00:04.50>
''';

        const registry = LyricFormatRegistry();
        expect(
          registry.detectFormat(content: initialElrc),
          LyricFileFormat.enhancedLrc,
        );

        final toAss = registry.convert(
          content: initialElrc,
          targetFormat: LyricFileFormat.ass,
        );
        expect(
          registry.detectFormat(content: toAss.serialized),
          LyricFileFormat.ass,
        );

        final toTtml = registry.convert(
          content: toAss.serialized,
          targetFormat: LyricFileFormat.ttml,
        );
        expect(
          registry.detectFormat(content: toTtml.serialized),
          LyricFileFormat.ttml,
        );

        final toVtt = registry.convert(
          content: toTtml.serialized,
          targetFormat: LyricFileFormat.vtt,
        );
        expect(
          registry.detectFormat(content: toVtt.serialized),
          LyricFileFormat.vtt,
        );

        final toSrt = registry.convert(
          content: toVtt.serialized,
          targetFormat: LyricFileFormat.srt,
        );
        expect(
          registry.detectFormat(content: toSrt.serialized),
          LyricFileFormat.srt,
        );

        final finalParsed = registry.parseAuto(toSrt.serialized);
        expect(finalParsed.document.lines, hasLength(2));
        expect(finalParsed.document.lines[0].text, 'Hello world');
        expect(finalParsed.document.lines[1].text, 'Second line');
      },
    );

    test(
      'MultiformatLyricFileIo reads, polishes, writes atomically, and converts files on disk',
      () async {
        final dir = await Directory.systemTemp.createTemp('multiformat_io_');
        addTearDown(() => dir.delete(recursive: true));

        final srcPath = '${dir.path}${Platform.pathSeparator}song.srt';
        final dstPath = '${dir.path}${Platform.pathSeparator}song.ass';
        await File(srcPath).writeAsString('''
1
00:00:02,000 --> 00:00:05,000
Keep your eyes on the road
''');

        const io = MultiformatLyricFileIo();
        await io.convertFile(
          sourcePath: srcPath,
          destinationPath: dstPath,
          targetFormat: LyricFileFormat.ass,
          polishKaraokeWords: true,
        );

        final parsedAss = await io.readFile(dstPath);
        expect(parsedAss.detectedFormat, LyricFileFormat.ass);
        expect(parsedAss.hasWordTimings, isTrue);
        expect(parsedAss.document.lines.single.words, hasLength(6));
      },
    );

    test(
      'handles malformed/garbage inputs without throwing across all codecs',
      () {
        const registry = LyricFormatRegistry();
        const garbageInputs = [
          '',
          '   \n\r\n  ',
          'not a lyric file at all',
          '[99:99.99999]broken',
          'Dialogue: broken,row',
          '<tt><p>no begin</p></tt>',
          'WEBVTT\n\nbroken cue',
        ];

        for (final format in LyricFileFormat.values) {
          final codec = registry.codecFor(format);
          for (final input in garbageInputs) {
            expect(() => codec.parse(input), returnsNormally);
          }
        }
      },
    );
  });
}
