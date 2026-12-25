import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/karaoke_word_timing_polisher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/lyric_format_capabilities.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/lyric_format_codec.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:xml/xml.dart';

void main() {
  const registry = LyricFormatRegistry();
  const polisher = KaraokeWordTimingPolisher();

  LyricDocument buildRichMultilingualDoc() => const LyricDocument(
    language: 'ja',
    metadata: {'title': 'Starlight & 夜空 (Live)'},
    lines: [
      LyricLine(
        text: 'Keep your eyes on the road',
        startTime: Duration(seconds: 2),
        endTime: Duration(seconds: 6),
        isChorus: false,
        words: [
          LyricWordTiming(
            text: 'Keep',
            start: Duration(seconds: 2),
            end: Duration(seconds: 3),
          ),
          LyricWordTiming(
            text: 'your',
            start: Duration(seconds: 3),
            end: Duration(seconds: 4),
          ),
          LyricWordTiming(
            text: 'eyes',
            start: Duration(seconds: 4),
            end: Duration(seconds: 6),
          ),
        ],
      ),
      LyricLine(
        text: '夜空中最亮的星',
        startTime: Duration(seconds: 7),
        endTime: Duration(seconds: 11),
        isChorus: true,
        words: [
          LyricWordTiming(
            text: '夜',
            start: Duration(seconds: 7),
            end: Duration(milliseconds: 8000),
          ),
          LyricWordTiming(
            text: '空',
            start: Duration(milliseconds: 8000),
            end: Duration(milliseconds: 9000),
          ),
          LyricWordTiming(
            text: '中',
            start: Duration(milliseconds: 9000),
            end: Duration(milliseconds: 11000),
          ),
        ],
      ),
      LyricLine(
        text: 'スターライト',
        startTime: Duration(seconds: 12),
        endTime: Duration(seconds: 16),
        isChorus: true,
      ),
    ],
  );

  group('6-format cross-conversion benchmark matrix & loss detection', () {
    test(
      'exercises all 36 bidirectional pairs (6x6) and verifies capability-aligned fidelity + explicit loss reporting',
      () {
        final doc = buildRichMultilingualDoc();
        var totalPairsChecked = 0;

        for (final src in LyricFileFormat.values) {
          final srcText = registry.codecFor(src).serialize(doc);
          if (src == LyricFileFormat.ttml) {
            expect(() => XmlDocument.parse(srcText), returnsNormally);
          }

          for (final dst in LyricFileFormat.values) {
            totalPairsChecked++;
            final report = registry.convertWithReport(
              content: srcText,
              sourceFormat: src,
              targetFormat: dst,
            );
            expect(report.parsed.hasErrors, isFalse, reason: '$src -> $dst');
            if (dst == LyricFileFormat.ttml) {
              expect(
                () => XmlDocument.parse(report.serialized),
                returnsNormally,
                reason: '$src -> TTML must produce valid XML',
              );
            }

            final reparsed = registry.codecFor(dst).parse(report.serialized);
            expect(reparsed.hasErrors, isFalse, reason: 'reparse $src -> $dst');
            expect(
              reparsed.document.lines.length,
              doc.lines.length,
              reason: 'line count preserved for $src -> $dst',
            );

            // Timeline start precision within 20ms (ASS uses 10ms centiseconds).
            for (var i = 0; i < doc.lines.length; i++) {
              final deltaMs =
                  (reparsed.document.lines[i].startTime -
                          report.parsed.document.lines[i].startTime)
                      .inMilliseconds
                      .abs();
              expect(
                deltaMs,
                lessThanOrEqualTo(20),
                reason: 'startTime drift for $src -> $dst line $i',
              );
            }

            // Verify capability-predicted fidelity vs explicit loss reporting.
            final srcCap = LyricFormatCapabilities.of(src);
            final dstCap = LyricFormatCapabilities.of(dst);

            if (srcCap.supportsWordTiming && !dstCap.supportsWordTiming) {
              expect(
                report.losses.any((l) => l.code == 'LOSS_WORD_TIMING'),
                isTrue,
                reason: '$src -> $dst must report LOSS_WORD_TIMING',
              );
            }
            if (srcCap.supportsChorusMarker && !dstCap.supportsChorusMarker) {
              expect(
                report.losses.any((l) => l.code == 'LOSS_CHORUS_MARKER'),
                isTrue,
                reason: '$src -> $dst must report LOSS_CHORUS_MARKER',
              );
            }
            if (srcCap.supportsChorusMarker && dstCap.supportsChorusMarker) {
              expect(
                reparsed.document.lines.where((l) => l.isChorus).length,
                doc.lines.where((l) => l.isChorus).length,
                reason: 'chorus marker preserved for $src -> $dst',
              );
            }
            if (srcCap.supportsLanguage && dstCap.supportsLanguage) {
              expect(
                reparsed.document.language,
                doc.language,
                reason: 'language preserved for $src -> $dst',
              );
            }
            if (srcCap.supportsSongMetadata && dstCap.supportsSongMetadata) {
              expect(
                reparsed.metadata.title,
                doc.metadata['title'],
                reason: 'title preserved for $src -> $dst',
              );
            }
          }
        }

        expect(totalPairsChecked, 36);
      },
    );

    test(
      'executes full 6-format chained cycle (LRC -> eLRC -> ASS -> TTML -> VTT -> SRT -> LRC) over 3 rounds without drift explosion',
      () {
        final doc = buildRichMultilingualDoc();
        const chain = [
          LyricFileFormat.lrc,
          LyricFileFormat.enhancedLrc,
          LyricFileFormat.ass,
          LyricFileFormat.ttml,
          LyricFileFormat.vtt,
          LyricFileFormat.srt,
          LyricFileFormat.lrc,
        ];

        var currentText = registry.codecFor(chain.first).serialize(doc);
        var currentFormat = chain.first;

        for (var round = 0; round < 3; round++) {
          for (var step = 1; step < chain.length; step++) {
            final nextFormat = chain[step];
            final res = registry.convertWithReport(
              content: currentText,
              sourceFormat: currentFormat,
              targetFormat: nextFormat,
            );
            expect(res.parsed.hasErrors, isFalse);
            currentText = res.serialized;
            currentFormat = nextFormat;
          }
        }

        final finalParsed = registry.codecFor(currentFormat).parse(currentText);
        expect(finalParsed.document.lines.length, doc.lines.length);
        for (var i = 0; i < doc.lines.length; i++) {
          expect(
            (finalParsed.document.lines[i].startTime - doc.lines[i].startTime)
                .inMilliseconds
                .abs(),
            lessThanOrEqualTo(30),
          );
        }
      },
    );

    test(
      'detects multi-line loss explicitly when converting multi-line docs to LRC/eLRC',
      () {
        const multilineDoc = LyricDocument(
          language: 'zh',
          lines: [
            LyricLine(
              text: '第一行主歌词\n第二行翻译歌词',
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 5),
            ),
          ],
        );

        final lossesToLrc = LyricFormatCapabilities.detectDataLosses(
          document: multilineDoc,
          targetFormat: LyricFileFormat.lrc,
        );
        expect(lossesToLrc.any((l) => l.code == 'LOSS_MULTILINE_TEXT'), isTrue);

        final lossesToAss = LyricFormatCapabilities.detectDataLosses(
          document: multilineDoc,
          targetFormat: LyricFileFormat.ass,
        );
        expect(
          lossesToAss.any((l) => l.code == 'LOSS_MULTILINE_TEXT'),
          isFalse,
        );
      },
    );
  });

  group('Deterministic seeded property-based tests', () {
    test(
      'round-trips 30 seeded random multilingual documents across all 6 formats preserving timeline invariants',
      () {
        const seed = 20261225;
        final rng = math.Random(seed);
        const wordPools = [
          ['hello', 'moonlight', 'rock&roll', 'road(way)', 'star,light'],
          ['夜空', '最亮', '星光', '大海', '微风'],
          ['スター', 'ひかり', 'ずっと', '夜明け', '夢'],
          ['Tokyo', 'の夜', 'dancing', '未来', '100%'],
        ];
        const langs = ['en', 'zh', 'ja', 'en'];

        for (var trial = 0; trial < 30; trial++) {
          final poolIdx = rng.nextInt(wordPools.length);
          final pool = wordPools[poolIdx];
          final lineCount = 1 + rng.nextInt(6);
          final lines = <LyricLine>[];
          var cursorMs = 500 + rng.nextInt(1500);

          for (var l = 0; l < lineCount; l++) {
            final durMs = 1200 + rng.nextInt(3500);
            final wc = 2 + rng.nextInt(4);
            final picked = [
              for (var k = 0; k < wc; k++) pool[rng.nextInt(pool.length)],
            ];
            final text = picked.join(poolIdx == 0 ? ' ' : '');
            final start = Duration(milliseconds: cursorMs);
            final end = Duration(milliseconds: cursorMs + durMs);
            final words = polisher.synthesizeWordTimings(
              text: text,
              start: start,
              end: end,
            );
            lines.add(
              LyricLine(
                text: text,
                startTime: start,
                endTime: end,
                isChorus: rng.nextBool(),
                words: words,
              ),
            );
            cursorMs += durMs + 200 + rng.nextInt(800);
          }

          final doc = LyricDocument(
            language: langs[poolIdx],
            metadata: {'title': 'Seed $seed Trial #$trial & <Test>'},
            lines: lines,
          );

          for (final format in LyricFileFormat.values) {
            final serialized = registry.codecFor(format).serialize(doc);
            if (format == LyricFileFormat.ttml) {
              expect(
                () => XmlDocument.parse(serialized),
                returnsNormally,
                reason: 'seed=$seed trial=$trial TTML must be well-formed XML',
              );
            }

            final parsed = registry.codecFor(format).parse(serialized);
            expect(
              parsed.hasErrors,
              isFalse,
              reason: 'seed=$seed trial=$trial format=$format',
            );
            expect(
              parsed.document.lines.length,
              doc.lines.length,
              reason: 'seed=$seed trial=$trial format=$format line count',
            );

            // Timeline invariants: non-negative, end > start, monotonic starts.
            for (var i = 0; i < parsed.document.lines.length; i++) {
              final line = parsed.document.lines[i];
              expect(
                line.startTime >= Duration.zero,
                isTrue,
                reason: 'seed=$seed trial=$trial format=$format line=$i start',
              );
              expect(
                line.endTime > line.startTime,
                isTrue,
                reason:
                    'seed=$seed trial=$trial format=$format line=$i end>start (${line.startTime}..${line.endTime})',
              );
              if (i > 0) {
                expect(
                  line.startTime >= parsed.document.lines[i - 1].startTime,
                  isTrue,
                  reason:
                      'seed=$seed trial=$trial format=$format line=$i monotonic',
                );
              }
              for (var w = 0; w < line.words.length; w++) {
                expect(
                  line.words[w].end >= line.words[w].start,
                  isTrue,
                  reason:
                      'seed=$seed trial=$trial format=$format line=$i word=$w end>=start (${line.words[w].start}..${line.words[w].end}) text=${line.words[w].text}',
                );
                if (w > 0) {
                  expect(
                    line.words[w].start >= line.words[w - 1].start,
                    isTrue,
                    reason:
                        'seed=$seed trial=$trial format=$format line=$i word=$w monotonic (${line.words[w - 1].start} -> ${line.words[w].start})',
                  );
                }
              }
            }
          }
        }
      },
    );

    test(
      'never crashes on seeded random malformed/garbage inputs across all 6 codecs',
      () {
        const seed = 9912345;
        final rng = math.Random(seed);
        const alphabet =
            'abcXYZ0123456789[]{}<>:\\/\n\r\t,&;"\'!@#\$%^*()日本語中文';

        for (var trial = 0; trial < 25; trial++) {
          final len = rng.nextInt(240);
          final garbage = String.fromCharCodes([
            for (var i = 0; i < len; i++)
              alphabet.codeUnitAt(rng.nextInt(alphabet.length)),
          ]);

          for (final format in LyricFileFormat.values) {
            expect(
              () => registry.codecFor(format).parse(garbage),
              returnsNormally,
              reason: 'seed=$seed trial=$trial format=$format',
            );
          }
        }
      },
    );
  });
}
