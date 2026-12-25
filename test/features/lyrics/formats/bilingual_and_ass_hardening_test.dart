import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/ass_karaoke_codec.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/bilingual_lyric_merger.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  group('BilingualLyricMerger lossless round-trip & global DP alignment (P1-1)', () {
    test(
      'strictly round-trips spaces, multi-line primary/secondary, and repeated merge/split',
      () {
        const merger = BilingualLyricMerger();
        const primary = LyricDocument(
          language: 'en',
          metadata: {'title': 'Moonlight Drive', 'source': 'asr_dual'},
          lines: [
            LyricLine(
              id: 'line-1',
              text: '  Let us swim to the moon  ',
              startTime: Duration(seconds: 2),
              endTime: Duration(seconds: 6),
              isChorus: true,
              confidence: 94,
              words: [
                LyricWordTiming(
                  text: 'Let',
                  start: Duration(seconds: 2),
                  end: Duration(seconds: 3),
                ),
                LyricWordTiming(
                  text: 'swim',
                  start: Duration(seconds: 3),
                  end: Duration(seconds: 6),
                ),
              ],
            ),
            LyricLine(
              id: 'line-2',
              text: 'Line A part 1\nLine A part 2',
              startTime: Duration(seconds: 7),
              endTime: Duration(seconds: 12),
            ),
          ],
        );
        const secondary = LyricDocument(
          language: 'zh',
          lines: [
            LyricLine(
              text: '  让我们游向月亮\n  在潮汐中穿行  ',
              startTime: Duration(milliseconds: 2100),
              endTime: Duration(milliseconds: 5900),
            ),
            LyricLine(
              text: '第二句中文翻译第一行\n第二句中文翻译第二行',
              startTime: Duration(seconds: 7),
              endTime: Duration(seconds: 12),
            ),
          ],
        );

        final merged1 = merger.merge(primary: primary, secondary: secondary);
        expect(merged1.isLosslessReversible, isTrue);
        expect(merged1.lossReasons, isEmpty);

        final split1 = merger.splitStacked(merged1.document);
        expect(split1.isLossless, isTrue);
        expect(split1.lossReasons, isEmpty);
        expect(split1.primary.lines[0].text, '  Let us swim to the moon  ');
        expect(split1.primary.lines[0].id, 'line-1');
        expect(split1.primary.lines[0].words.length, 2);
        expect(split1.primary.lines[0].isChorus, isTrue);
        expect(split1.primary.metadata['source'], 'asr_dual');
        expect(split1.primary.lines[1].text, 'Line A part 1\nLine A part 2');

        expect(split1.secondary.language, 'zh');
        expect(split1.secondary.lines[0].text, '  让我们游向月亮\n  在潮汐中穿行  ');
        expect(split1.secondary.lines[1].text, '第二句中文翻译第一行\n第二句中文翻译第二行');

        // Second merge -> split cycle must remain structurally identical.
        final merged2 = merger.merge(
          primary: split1.primary,
          secondary: split1.secondary,
        );
        final split2 = merger.splitStacked(merged2.document);
        expect(split2.isLossless, isTrue);
        expect(
          split2.primary.lines.map((l) => l.text).toList(),
          primary.lines.map((l) => l.text).toList(),
        );
        expect(
          split2.secondary.lines.map((l) => l.text).toList(),
          secondary.lines.map((l) => l.text).toList(),
        );
      },
    );

    test(
      'flags non-lossless split explicitly when external stacked doc lacks layout metadata',
      () {
        const merger = BilingualLyricMerger();
        const externalStacked = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: '  Primary  \nSecondary line 1\nSecondary line 2',
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 5),
            ),
          ],
        );

        final split = merger.splitStacked(externalStacked);
        expect(split.isLossless, isFalse);
        expect(split.lossReasons, isNotEmpty);
        // Preserves whitespace and secondary newline rather than trimming/flattening.
        expect(split.primary.lines.single.text, '  Primary  ');
        expect(
          split.secondary.lines.single.text,
          'Secondary line 1\nSecondary line 2',
        );
      },
    );

    test(
      'uses global DP alignment so repeated choruses and overlapping lines pair optimally without forced mismatches',
      () {
        const merger = BilingualLyricMerger(
          config: BilingualMergeConfig(
            maxStartDelta: Duration(milliseconds: 500),
          ),
        );

        // Line 0 (0..4s) overlaps slightly with secondary[0] (3.6..7.6s),
        // while Line 1 (3.7..7.7s) is the true match for secondary[0].
        // A greedy matcher would wrongly let Line 0 steal secondary[0]!
        const primary = LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'Intro ad-lib (untranslated)',
              startTime: Duration(seconds: 0),
              endTime: Duration(seconds: 4),
            ),
            LyricLine(
              text: 'Chorus repeat 1',
              startTime: Duration(milliseconds: 3700),
              endTime: Duration(milliseconds: 7700),
              isChorus: true,
            ),
            LyricLine(
              text: 'Bridge far away',
              startTime: Duration(seconds: 20),
              endTime: Duration(seconds: 24),
            ),
            LyricLine(
              text: 'Chorus repeat 2',
              startTime: Duration(seconds: 40),
              endTime: Duration(seconds: 44),
              isChorus: true,
            ),
          ],
        );
        const secondary = LyricDocument(
          language: 'zh',
          lines: [
            LyricLine(
              text: '副歌第一次',
              startTime: Duration(milliseconds: 3600),
              endTime: Duration(milliseconds: 7600),
            ),
            LyricLine(
              text: '副歌第二次',
              startTime: Duration(seconds: 40),
              endTime: Duration(seconds: 44),
            ),
          ],
        );

        final merged = merger.merge(primary: primary, secondary: secondary);
        expect(merged.pairedLineCount, 2);
        expect(merged.unmatchedPrimaryCount, 2);
        expect(merged.unmatchedSecondaryCount, 0);

        // Line 0 stays unmatched; Line 1 gets 副歌第一次; Line 2 stays unmatched; Line 3 gets 副歌第二次.
        expect(merged.document.lines[0].text, 'Intro ad-lib (untranslated)');
        expect(merged.document.lines[1].text, 'Chorus repeat 1\n副歌第一次');
        expect(merged.document.lines[2].text, 'Bridge far away');
        expect(merged.document.lines[3].text, 'Chorus repeat 2\n副歌第二次');
      },
    );

    test('marks inlineParenthesized as non-lossless', () {
      const merger = BilingualLyricMerger(
        config: BilingualMergeConfig(
          style: BilingualMergeStyle.inlineParenthesized,
        ),
      );
      const primary = LyricDocument(
        language: 'en',
        lines: [
          LyricLine(
            text: 'Hello (echo)',
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 3),
          ),
        ],
      );
      const secondary = LyricDocument(
        language: 'zh',
        lines: [
          LyricLine(
            text: '你好',
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 3),
          ),
        ],
      );

      final result = merger.merge(primary: primary, secondary: secondary);
      expect(result.isLosslessReversible, isFalse);
      expect(result.lossReasons, isNotEmpty);
    });
  });

  group('AssKaraokeCodec hardening & FFmpeg/libass compatibility (P1-2)', () {
    const codec = AssKaraokeCodec();

    test(
      'escapes and round-trips literal braces {}, commas, parentheses, hard breaks \\N, hard space \\h, and CJK/Japanese',
      () {
        const doc = LyricDocument(
          language: 'ja',
          metadata: {'title': '星屑, (Live) {2026}'},
          lines: [
            LyricLine(
              text: 'Hello {world}, (yeah)!\n第二行\u00A0日本語',
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 6),
            ),
          ],
        );

        final ass = codec.serialize(doc);
        // Literal braces must be escaped so libass does not treat them as override tags.
        expect(ass, contains(r'\{world\}'));
        expect(ass, contains(r'\N'));
        expect(ass, contains(r'\h'));

        final parsed = codec.parse(ass);
        expect(parsed.hasErrors, isFalse);
        expect(parsed.document.lines.length, 1);
        final line = parsed.document.lines.single;
        expect(line.text, 'Hello {world}, (yeah)!\n第二行\u00A0日本語');
        // Plain subtitle line must NOT fabricate karaoke words.
        expect(line.words, isEmpty);
      },
    );

    test(
      'distinguishes plain styled subtitles from karaoke, handles combined tags, blank gaps, and overflow clamping',
      () {
        const realSample = '''
[Script Info]
ScriptType: v4.00+
Title: Real ASS Sample
Language: en

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:04.00,Default,,0,0,0,,{\\an8\\i1}Plain subtitle, with (commas) & {not-a-tag}\\NLine 2
Dialogue: 0,0:00:05.00,0:00:08.00,Chorus,,0,0,0,,{\\k50}{\\kf100\\c&H00FF00&}Road{\\k50\\kf50}house {\\ko100}Blues
Dialogue: 0,0:00:10.00,0:00:12.00,Default,,0,0,0,,{\\kf150}Over{\\kf200}flow
''';

        final parsed = codec.parse(realSample);
        expect(parsed.document.lines.length, 3);

        // Line 0: plain styled subtitle -> words empty, \N preserved as \n.
        final plain = parsed.document.lines[0];
        expect(plain.words, isEmpty);
        expect(
          plain.text,
          'Plain subtitle, with (commas) & {not-a-tag}\nLine 2',
        );

        // Line 1: leading blank {\k50} advances cursor by 500ms; combined tags summed.
        final karaoke = parsed.document.lines[1];
        expect(karaoke.isChorus, isTrue);
        expect(karaoke.words.length, 3);
        expect(karaoke.words[0].text, 'Road');
        expect(karaoke.words[0].start, const Duration(milliseconds: 5500));
        expect(karaoke.words[0].end, const Duration(milliseconds: 6500));
        expect(karaoke.words[1].text, 'house');
        expect(karaoke.words[1].start, const Duration(milliseconds: 6500));
        expect(karaoke.words[1].end, const Duration(milliseconds: 7500));
        expect(karaoke.words[2].text, 'Blues');
        expect(karaoke.words[2].start, const Duration(milliseconds: 7500));
        expect(karaoke.words[2].end, const Duration(milliseconds: 8000));

        // Line 2: karaoke exceeds 12.00s -> clamped to lineEnd & emits ASS_KARAOKE_OVERFLOW.
        final overflow = parsed.document.lines[2];
        expect(
          parsed.diagnostics.any((d) => d.code == 'ASS_KARAOKE_OVERFLOW'),
          isTrue,
        );
        for (final w in overflow.words) {
          expect(w.start <= w.end, isTrue);
          expect(w.end <= overflow.endTime, isTrue);
        }
      },
    );

    test('strips unsafe ASCII control characters on serialize', () {
      const doc = LyricDocument(
        language: 'en',
        lines: [
          LyricLine(
            text: 'Clean\x00\x07 text',
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 3),
          ),
        ],
      );

      final ass = codec.serialize(doc);
      expect(ass.contains('\x00'), isFalse);
      expect(ass.contains('\x07'), isFalse);
      final parsed = codec.parse(ass);
      expect(parsed.document.lines.single.text, 'Clean text');
    });
  });
}
