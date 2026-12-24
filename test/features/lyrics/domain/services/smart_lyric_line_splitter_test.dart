import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_timeline_validator.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/smart_lyric_line_splitter.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

/// Builds a [LyricLine] from `(text, startMs, endMs)` word tuples with spaces
/// between English tokens (or custom [joiner]).
LyricLine _lineFromWordTuples(
  List<(String, int, int)> tuples, {
  int? lineStartMs,
  int? lineEndMs,
  String joiner = ' ',
  bool isChorus = false,
  int confidence = 90,
  String? id,
}) {
  final words = [
    for (final (token, s, e) in tuples)
      LyricWordTiming(
        text: token,
        start: Duration(milliseconds: s),
        end: Duration(milliseconds: e),
      ),
  ];
  return LyricLine(
    text: tuples.map((t) => t.$1).join(joiner),
    startTime: Duration(milliseconds: lineStartMs ?? tuples.first.$2),
    endTime: Duration(milliseconds: lineEndMs ?? tuples.last.$3),
    isChorus: isChorus,
    confidence: confidence,
    id: id,
    words: words,
  );
}

void _expectTimelineValidAndComplete(
  LyricLine original,
  List<LyricLine> result, {
  bool checkWords = true,
}) {
  // 1. Validate with production LyricTimelineValidator (no overlaps, no reversals).
  final validation = const LyricTimelineValidator().validate(lines: result);
  final seriousIssues = validation.issues.where(
    (issue) =>
        issue.type == TimelineIssueType.negativeStart ||
        issue.type == TimelineIssueType.zeroOrNegativeDuration ||
        issue.type == TimelineIssueType.nonMonotonicStart ||
        issue.type == TimelineIssueType.duplicateStart ||
        issue.type == TimelineIssueType.overlapsPrevious ||
        issue.type == TimelineIssueType.overlapsNext,
  );
  expect(seriousIssues, isEmpty, reason: 'timeline must have zero conflicts');

  // 2. Exact boundary envelope.
  expect(result.first.startTime, original.startTime);
  expect(result.last.endTime, original.endTime);

  // 3. No dropped or duplicated text.
  final origCompact = original.text.replaceAll(RegExp(r'\s+'), '');
  final joinedCompact = result
      .map((l) => l.text)
      .join('')
      .replaceAll(RegExp(r'\s+'), '');
  expect(joinedCompact, origCompact);

  // 4. Exact word sequence & ownership preservation.
  if (checkWords && original.words.isNotEmpty) {
    final flatWords = [for (final line in result) ...line.words];
    expect(flatWords.length, original.words.length);
    for (var i = 0; i < flatWords.length; i++) {
      expect(flatWords[i].text, original.words[i].text);
      expect(flatWords[i].start, original.words[i].start);
      expect(flatWords[i].end, original.words[i].end);
    }
  }
}

void main() {
  const splitter = SmartLyricLineSplitter();

  group('SmartLyricLineSplitter', () {
    test('splits five merged clauses in a 20s line [02:24-02:44] cleanly', () {
      // Mirrors the real Whisper Roadhouse Blues merged-line case.
      final tuples = <(String, int, int)>[
        // Clause 1: 144000 - 147200
        ('Well,', 144000, 144400),
        ('I', 144450, 144650),
        ('woke', 144700, 145100),
        ('up', 145150, 145400),
        ('this', 145450, 145800),
        ('morning', 145850, 146500),
        ('early.', 146550, 147200),
        // 800ms pause -> Clause 2: 148000 - 151100
        ('And', 148000, 148300),
        ('I', 148350, 148550),
        ('got', 148600, 149000),
        ('myself', 149050, 149700),
        ('a', 149750, 149950),
        ('cold', 150000, 150450),
        ('beer.', 150500, 151100),
        // 900ms pause -> Clause 3: 152000 - 155100
        ('The', 152000, 152300),
        ('future', 152350, 153000),
        ('is', 153050, 153350),
        ('uncertain', 153400, 154300),
        ('now.', 154350, 155100),
        // 900ms pause -> Clause 4: 156000 - 159200
        ('And', 156000, 156300),
        ('the', 156350, 156600),
        ('end', 156650, 157100),
        ('is', 157150, 157400),
        ('always', 157450, 158300),
        ('near.', 158350, 159200),
        // 800ms pause -> Clause 5: 160000 - 164000
        ('Let', 160000, 160400),
        ('it', 160450, 160750),
        ('roll,', 160800, 161400),
        ('baby,', 161500, 162100),
        ('roll', 162200, 162700),
        ('all', 162800, 163100),
        ('night', 163150, 163550),
        ('long.', 163600, 164000),
      ];
      final line = _lineFromWordTuples(
        tuples,
        lineStartMs: 144000,
        lineEndMs: 164000,
        id: 'line-0',
      );
      final doc = LyricDocument(language: 'en', lines: [line]);

      final result = splitter.splitDocument(doc);
      expect(result.changed, isTrue);
      expect(result.document.lines.map((l) => l.text).toList(), [
        'Well, I woke up this morning early.',
        'And I got myself a cold beer.',
        'The future is uncertain now.',
        'And the end is always near.',
        'Let it roll, baby, roll all night long.',
      ]);
      expect(
        result.document.lines.map((l) => l.startTime.inMilliseconds).toList(),
        [144000, 148000, 152000, 156000, 160000],
      );
      expect(
        result.document.lines.map((l) => l.endTime.inMilliseconds).toList(),
        [147200, 151100, 155100, 159200, 164000],
      );
      _expectTimelineValidAndComplete(line, result.document.lines);
      // Original document is not mutated; metadata records traceable event.
      expect(doc.lines, hasLength(1));
      expect(
        result.document.metadata[SmartLyricLineSplitter.metadataKey],
        isNotNull,
      );
    });

    test('does not mechanically split continuous singing without pauses', () {
      // 11 seconds of continuous rapid singing with <= 40ms inter-word gaps
      // and no punctuation or chorus repetition.
      final words = <String>[
        'running',
        'down',
        'the',
        'highway',
        'faster',
        'than',
        'the',
        'wind',
        'blowing',
        'through',
        'every',
        'single',
        'shadow',
        'under',
        'midnight',
        'skies',
        'never',
        'looking',
        'back',
        'again',
        'tonight',
      ];
      final tuples = <(String, int, int)>[];
      var t = 10000;
      for (final w in words) {
        tuples.add((w, t, t + 480));
        t += 510; // only 30ms gap between words
      }
      final line = _lineFromWordTuples(
        tuples,
        lineStartMs: 10000,
        lineEndMs: 21000,
      );

      final result = splitter.splitLine(line);
      expect(result, hasLength(1));
      expect(result.single.text, line.text);
      expect(result.single.startTime, line.startTime);
      expect(result.single.endTime, line.endTime);
    });

    test('splits English rock lyrics at natural vocal pauses', () {
      final tuples = <(String, int, int)>[
        ('Keep', 1000, 1350),
        ('your', 1400, 1700),
        ('eyes', 1750, 2150),
        ('on', 2200, 2400),
        ('the', 2450, 2650),
        ('road', 2700, 3200),
        // 750ms vocal pause
        ('Your', 3950, 4250),
        ('hands', 4300, 4700),
        ('upon', 4750, 5200),
        ('the', 5250, 5450),
        ('wheel', 5500, 6200),
      ];
      final line = _lineFromWordTuples(tuples);

      final result = splitter.splitLine(line);
      expect(result.map((l) => l.text).toList(), [
        'Keep your eyes on the road',
        'Your hands upon the wheel',
      ]);
      expect(result[0].endTime, const Duration(milliseconds: 3200));
      expect(result[1].startTime, const Duration(milliseconds: 3950));
      _expectTimelineValidAndComplete(line, result);
    });

    test('splits Chinese-English mixed lyrics cleanly', () {
      final tuples = <(String, int, int)>[
        ('今晚', 0, 500),
        ('我们', 520, 980),
        ('一起', 1000, 1450),
        ('去', 1480, 1700),
        ('party，', 1750, 2400),
        // 650ms pause + comma
        ('不要', 3050, 3550),
        ('再', 3600, 3850),
        ('worry', 3900, 4450),
        ('明天的事', 4500, 5400),
      ];
      final line = _lineFromWordTuples(tuples, joiner: ' ');

      final result = splitter.splitLine(line);
      expect(result, hasLength(2));
      expect(result[0].text, contains('party'));
      expect(result[1].text, contains('worry'));
      expect(result[0].endTime, const Duration(milliseconds: 2400));
      expect(result[1].startTime, const Duration(milliseconds: 3050));
      _expectTimelineValidAndComplete(line, result);
    });

    test('splits Japanese lyrics at natural pauses and punctuation', () {
      final tuples = <(String, int, int)>[
        ('夜空を', 0, 700),
        ('見上げて', 750, 1500),
        ('君の', 1550, 2100),
        ('名前を', 2150, 2900),
        ('呼ぶよ。', 2950, 3800),
        // 700ms pause + sentence punctuation
        ('届かない', 4500, 5400),
        ('声が', 5450, 6000),
        ('風に', 6050, 6600),
        ('溶けてゆく', 6650, 7800),
      ];
      final line = _lineFromWordTuples(tuples, joiner: '');

      final result = splitter.splitLine(line);
      expect(result.map((l) => l.text).toList(), [
        '夜空を見上げて君の名前を呼ぶよ。',
        '届かない声が風に溶けてゆく',
      ]);
      expect(result[0].endTime, const Duration(milliseconds: 3800));
      expect(result[1].startTime, const Duration(milliseconds: 4500));
      _expectTimelineValidAndComplete(line, result);
    });

    test(
      'splits repeated chorus phrases even with short gaps and no punctuation',
      () {
        final tuples = <(String, int, int)>[
          ('Let', 1000, 1300),
          ('it', 1330, 1550),
          ('roll', 1580, 2000),
          ('baby', 2030, 2450),
          ('roll', 2480, 2950),
          // 220ms breath before repeated chorus phrase
          ('Let', 3170, 3470),
          ('it', 3500, 3720),
          ('roll', 3750, 4170),
          ('baby', 4200, 4620),
          ('roll', 4650, 5120),
          // 220ms breath before third repetition
          ('Let', 5340, 5640),
          ('it', 5670, 5890),
          ('roll', 5920, 6340),
          ('all', 6370, 6650),
          ('night', 6680, 7100),
          ('long', 7130, 7800),
        ];
        final line = _lineFromWordTuples(tuples, isChorus: true);

        final result = splitter.splitLine(line);
        expect(result.map((l) => l.text).toList(), [
          'Let it roll baby roll',
          'Let it roll baby roll',
          'Let it roll all night long',
        ]);
        expect(result.every((l) => l.isChorus), isTrue);
        _expectTimelineValidAndComplete(line, result);
      },
    );

    test('never splits a long sustained note with few words', () {
      final tuples = <(String, int, int)>[
        ('Ohhh', 5000, 9500),
        ('yeahhhhh', 10200, 15000),
      ];
      final line = _lineFromWordTuples(tuples);

      final result = splitter.splitLine(line);
      expect(result, hasLength(1));
      expect(result.single.text, 'Ohhh yeahhhhh');
    });

    test('never splits short punchy lyrics', () {
      final tuples = <(String, int, int)>[
        ('Yeah!', 1000, 1400),
        ('Alright!', 2100, 2600),
      ];
      final line = _lineFromWordTuples(tuples);

      final result = splitter.splitLine(line);
      expect(result, hasLength(1));
      expect(result.single.text, line.text);
    });

    test('handles legacy cache lines without word timestamps safely', () {
      // Multi-sentence legacy line with explicit punctuation -> conservative split.
      const punctuatedLegacy = LyricLine(
        text:
            'Keep your eyes on the road tonight. Your hands upon the wheel right now. We are going to the roadhouse.',
        startTime: Duration(seconds: 10),
        endTime: Duration(seconds: 22),
      );
      final splitPunctuated = splitter.splitLine(punctuatedLegacy);
      expect(splitPunctuated.map((l) => l.text).toList(), [
        'Keep your eyes on the road tonight.',
        'Your hands upon the wheel right now.',
        'We are going to the roadhouse.',
      ]);
      _expectTimelineValidAndComplete(
        punctuatedLegacy,
        splitPunctuated,
        checkWords: false,
      );

      // Unpunctuated legacy line without word timestamps -> left untouched.
      const plainLegacy = LyricLine(
        text: 'Keep your eyes on the road your hands upon the wheel tonight',
        startTime: Duration(seconds: 10),
        endTime: Duration(seconds: 20),
      );
      final splitPlain = splitter.splitLine(plainLegacy);
      expect(splitPlain, hasLength(1));
      expect(splitPlain.single.text, plainLegacy.text);
    });

    test(
      'rejects out-of-order or anomalous word timestamps without corrupting timeline',
      () {
        // Word 5 starts BEFORE word 4 (reversed timestamp).
        final anomalous = _lineFromWordTuples(
          const [
            ('Keep', 1000, 1400),
            ('your', 1450, 1800),
            ('eyes', 1850, 2200),
            ('on', 2250, 2500),
            ('road', 2100, 2600), // reversed!
            ('your', 3500, 3900),
            ('hands', 3950, 4400),
            ('upon', 4450, 4900),
            ('the', 4950, 5200),
            ('wheel', 5250, 5900),
          ],
          lineStartMs: 1000,
          lineEndMs: 5900,
        );

        final result = splitter.splitLine(anomalous);
        // Must not produce reversed/overlapping sub-lines; safely leaves intact.
        expect(result, hasLength(1));
        expect(result.single.startTime, anomalous.startTime);
        expect(result.single.endTime, anomalous.endTime);
      },
    );

    test('is strictly idempotent across repeated executions', () {
      final tuples = <(String, int, int)>[
        ('I', 0, 300),
        ('woke', 350, 750),
        ('up', 800, 1050),
        ('this', 1100, 1450),
        ('morning.', 1500, 2200),
        // 800ms pause
        ('And', 3000, 3300),
        ('got', 3350, 3750),
        ('myself', 3800, 4450),
        ('a', 4500, 4700),
        ('beer.', 4750, 5400),
        // 800ms pause
        ('The', 6200, 6500),
        ('future', 6550, 7150),
        ('is', 7200, 7450),
        ('uncertain.', 7500, 8400),
      ];
      final originalDoc = LyricDocument(
        language: 'en',
        lines: [_lineFromWordTuples(tuples)],
      );

      final firstRun = splitter.splitDocument(originalDoc);
      expect(firstRun.changed, isTrue);
      expect(firstRun.document.lines, hasLength(3));

      final secondRun = splitter.splitDocument(firstRun.document);
      expect(secondRun.changed, isFalse);
      expect(
        secondRun.document.lines.map((l) => l.text).toList(),
        firstRun.document.lines.map((l) => l.text).toList(),
      );
      expect(
        secondRun.document.lines.map((l) => l.startTime).toList(),
        firstRun.document.lines.map((l) => l.startTime).toList(),
      );
      expect(
        secondRun.document.lines.map((l) => l.endTime).toList(),
        firstRun.document.lines.map((l) => l.endTime).toList(),
      );
      for (var i = 0; i < firstRun.document.lines.length; i++) {
        expect(
          secondRun.document.lines[i].words.map((w) => w.text).toList(),
          firstRun.document.lines[i].words.map((w) => w.text).toList(),
        );
      }
    });
  });
}
