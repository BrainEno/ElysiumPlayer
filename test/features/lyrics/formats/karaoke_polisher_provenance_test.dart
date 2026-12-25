import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/karaoke_word_timing_polisher.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  group('KaraokeWordTimingPolisher provenance & non-destructive repair (P1-4)', () {
    test(
      'distinguishes Measured, Estimated, Repaired, and Unscored lines without disguising estimates as measured',
      () {
        const polisher = KaraokeWordTimingPolisher(
          config: KaraokePolishConfig(
            smoothMicroGapThreshold: Duration.zero,
            synthesizeMissingWords: true,
          ),
        );

        const measuredWords = [
          LyricWordTiming(
            text: 'Hello',
            start: Duration(milliseconds: 1000),
            end: Duration(milliseconds: 1800),
          ),
          LyricWordTiming(
            text: 'world',
            start: Duration(milliseconds: 2000),
            end: Duration(milliseconds: 2900),
          ),
        ];

        const doc = LyricDocument(
          language: 'en',
          lines: [
            // Line 0: clean measured words -> must stay untouched & Measured.
            LyricLine(
              text: 'Hello world',
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 3),
              words: measuredWords,
            ),
            // Line 1: missing words -> synthesized & explicitly marked Estimated.
            LyricLine(
              text: 'Synthesized line here',
              startTime: Duration(seconds: 4),
              endTime: Duration(seconds: 8),
            ),
            // Line 2: broken words (reversed, negative duration, out-of-bounds) -> Repaired.
            LyricLine(
              text: 'Broken timing words',
              startTime: Duration(seconds: 10),
              endTime: Duration(seconds: 14),
              words: [
                LyricWordTiming(
                  text: 'timing',
                  start: Duration(seconds: 12),
                  end: Duration(seconds: 11), // negative duration!
                ),
                LyricWordTiming(
                  text: 'Broken',
                  start: Duration(seconds: 9), // before lineStart & reversed!
                  end: Duration(seconds: 9), // zero duration!
                ),
                LyricWordTiming(
                  text: 'words',
                  start: Duration(seconds: 13),
                  end: Duration(seconds: 16), // exceeds lineEnd!
                ),
              ],
            ),
            // Line 3: invalid line span -> stays Unscored.
            LyricLine(
              text: 'Invalid zero span',
              startTime: Duration(seconds: 15),
              endTime: Duration(seconds: 15),
            ),
          ],
        );

        final before = polisher.validate(doc);
        expect(before.negativeDurationWords, 1);
        expect(before.zeroDurationWords, 1);
        expect(before.reversedWordPairs, 1);
        expect(before.outOfBoundsWords, 2);

        final result = polisher.polish(doc);
        expect(result.preservedMeasuredLineCount, 1);
        expect(result.synthesizedLineCount, 1);
        expect(result.repairedLineCount, 1);

        // Line 0 measured timings MUST remain byte-for-byte identical.
        expect(
          result.document.lines[0].words[0].start,
          const Duration(milliseconds: 1000),
        );
        expect(
          result.document.lines[0].words[0].end,
          const Duration(milliseconds: 1800),
        );
        expect(
          result.document.lines[0].words[1].start,
          const Duration(milliseconds: 2000),
        );
        expect(
          result.document.lines[0].words[1].end,
          const Duration(milliseconds: 2900),
        );

        // Provenance breakdown is accurately reported.
        expect(result.after.lineProvenances, [
          WordTimingProvenance.measured,
          WordTimingProvenance.estimated,
          WordTimingProvenance.repaired,
          WordTimingProvenance.unscored,
        ]);
        expect(result.after.measuredLineCount, 1);
        expect(result.after.estimatedLineCount, 1);
        expect(result.after.repairedLineCount, 1);
        expect(result.after.unscoredLineCount, 1);
        expect(result.after.measuredCoverageRatio, greaterThan(0));
        expect(result.after.estimatedCoverageRatio, greaterThan(0));
        expect(result.after.overlappingWordPairs, 0);
        expect(result.after.reversedWordPairs, 0);
        expect(result.after.zeroDurationWords, 0);
        expect(result.after.negativeDurationWords, 0);
        expect(result.after.outOfBoundsWords, 0);
      },
    );

    test(
      'does not classify estimated-only document as measured karaoke quality',
      () {
        const polisher = KaraokeWordTimingPolisher();
        const doc = LyricDocument(
          language: 'zh',
          lines: [
            LyricLine(
              text: '夜空中最亮的星',
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 5),
            ),
          ],
        );

        final result = polisher.polish(doc);
        expect(result.after.hasCleanWordTimeline, isTrue);
        expect(result.after.isEstimatedOnly, isTrue);
        expect(result.after.hasMeasuredKaraokeQuality, isFalse);
        expect(result.after.measuredCoverageRatio, 0.0);
        expect(result.after.estimatedCoverageRatio, greaterThan(0.9));
      },
    );

    test(
      'synthesizes clean word units across Chinese, Japanese (with prolonged/small kana), English, and mixed text',
      () {
        const polisher = KaraokeWordTimingPolisher();
        final samples = <String, String>{
          'zh': '夜空中最亮的星，请指引我。',
          'ja': 'スターライト、ずっとしゃべっている',
          'en': 'Communication, extraordinary!',
          'mixed': 'Tokyoの夜にDancing tonight!',
        };

        for (final entry in samples.entries) {
          final words = polisher.synthesizeWordTimings(
            text: entry.value,
            start: const Duration(seconds: 2),
            end: const Duration(seconds: 7),
          );
          expect(words, isNotEmpty, reason: 'lang=${entry.key}');
          expect(words.first.start, const Duration(seconds: 2));
          expect(words.last.end, const Duration(seconds: 7));
          for (var i = 0; i < words.length; i++) {
            expect(words[i].end > words[i].start, isTrue);
            if (i > 0) {
              expect(words[i].start >= words[i - 1].end, isTrue);
            }
          }
        }

        // Japanese prolonged sound mark (ー) and small kana (っ/ゃ) stay attached.
        final jaWords = polisher.synthesizeWordTimings(
          text: 'スターずっとしゃ',
          start: Duration.zero,
          end: const Duration(seconds: 4),
        );
        expect(jaWords.map((w) => w.text).toList(), [
          'ス',
          'ター',
          'ずっ',
          'と',
          'しゃ',
        ]);
      },
    );
  });
}
