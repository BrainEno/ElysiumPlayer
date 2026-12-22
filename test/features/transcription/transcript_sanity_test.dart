import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcript_sanity.dart';

void main() {
  const sanity = TranscriptSanity();

  LyricLine line(String text, int second) => LyricLine(
    text: text,
    startTime: Duration(seconds: second),
    endTime: Duration(seconds: second + 3),
    confidence: 80,
  );

  const fourMinutes = Duration(minutes: 4);

  group('TranscriptSanity.assess', () {
    test('a normal song draft is not suspect', () {
      final assessment = sanity.assess(
        lines: [
          for (var i = 0; i < 30; i++) line('verse line number $i', i * 8),
        ],
        audioDuration: fourMinutes,
      );
      expect(assessment.suspect, isFalse);
      expect(assessment.sparseLines, isFalse);
      expect(assessment.creditLikeOnly, isFalse);
    });

    test('a one-line draft for a full song is flagged as sparse', () {
      // The Roadhouse Blues failure: one credit-looking row for minutes of
      // music, presented as a finished draft.
      final assessment = sanity.assess(
        lines: [line('keep on rockin', 10)],
        audioDuration: const Duration(seconds: 245),
      );
      expect(assessment.sparseLines, isTrue);
      expect(assessment.suspect, isTrue);
    });

    test('a credit stamp standing in for lyrics is flagged', () {
      final assessment = sanity.assess(
        lines: [line('Subtitles by Example 2024 (C)', 5)],
        audioDuration: fourMinutes,
      );
      expect(assessment.creditLikeOnly, isTrue);
      expect(assessment.suspect, isTrue);
    });

    test('one real lyric line is never called a credit', () {
      final assessment = sanity.assess(
        lines: [line('the future is uncertain and the end is always near', 5)],
        audioDuration: fourMinutes,
      );
      expect(assessment.creditLikeOnly, isFalse);
    });

    test('a short clip is not judged for sparseness', () {
      final assessment = sanity.assess(
        lines: [line('hello', 1)],
        audioDuration: const Duration(seconds: 30),
      );
      expect(assessment.sparseLines, isFalse);
      expect(assessment.suspect, isFalse);
    });

    test('an unknown duration is never judged', () {
      final assessment = sanity.assess(
        lines: [line('hello', 1)],
        audioDuration: null,
      );
      expect(assessment.suspect, isFalse);
    });

    test('two credit lines still count as credit-like only', () {
      final assessment = sanity.assess(
        lines: [
          line('www.example-lyrics.example', 0),
          line('lyrics by nobody', 5),
        ],
        audioDuration: fourMinutes,
      );
      expect(assessment.creditLikeOnly, isTrue);
    });

    test('three lines defeat the credit-only rule', () {
      final assessment = sanity.assess(
        lines: [
          line('lyrics by nobody', 0),
          line('www.example-lyrics.example', 5),
          line('then the song began', 10),
        ],
        audioDuration: fourMinutes,
      );
      expect(assessment.creditLikeOnly, isFalse);
    });

    test('the assessment is machine-readable and self-describing', () {
      final assessment = sanity.assess(
        lines: [line('keep on rockin', 10)],
        audioDuration: const Duration(seconds: 245),
      );
      final json = assessment.toJson();
      expect(json['lineCount'], 1);
      expect(json['sparseLines'], isTrue);
      expect(json['suspect'], isTrue);
      expect(json['audioDurationMs'], 245000);
      expect(TranscriptSanity.metadataKey, 'transcriptSanity');
    });

    test('Roadhouse Blues 8x Thank you draft is flagged loopDominated', () {
      final lines = [
        for (var i = 0; i < 8; i++)
          LyricLine(
            text: 'Thank you.',
            startTime: Duration(seconds: i * 30),
            endTime: Duration(seconds: i * 30 + 29),
            confidence: 70,
          ),
        line('Oh', 120),
        line('Oh', 153),
      ];
      final assessment = sanity.assess(
        lines: lines,
        audioDuration: const Duration(seconds: 221),
      );
      expect(assessment.loopDominated, isTrue);
      expect(assessment.suspect, isTrue);
      expect(assessment.toJson()['loopDominated'], isTrue);
    });
  });
}
