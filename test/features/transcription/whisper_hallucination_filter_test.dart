import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/whisper_hallucination_filter.dart';

void main() {
  const filter = WhisperHallucinationFilter();

  LyricLine line(String text, int startMs, int endMs) => LyricLine(
    text: text,
    startTime: Duration(milliseconds: startMs),
    endTime: Duration(milliseconds: endMs),
    confidence: 65,
  );

  test('removes 29.98s Thank you hallucination while keeping real lyrics', () {
    final res = filter.filter([
      line('Riders on the storm', 0, 4000),
      line('Thank you.', 146860, 176840),
      line('Into this house we are born', 210780, 215460),
    ], audioDuration: const Duration(milliseconds: 244872));

    expect(res.removedCount, 1);
    expect(res.lines.map((l) => l.text).toList(), [
      'Riders on the storm',
      'Into this house we are born',
    ]);
  });

  test('keeps short normal Thank you lyric', () {
    final res = filter.filter([
      line('First line', 0, 3000),
      line('Thank you', 4000, 6000),
    ], audioDuration: const Duration(seconds: 60));

    expect(res.removedCount, 0);
    expect(res.lines, hasLength(2));
  });

  test('removes explicit subtitle boilerplate regardless of duration', () {
    final res = filter.filter([
      line('Teksting av Nicolai Winther', 30000, 35000),
      line('Je ne sais pas ce qui arrive', 90000, 95000),
    ]);

    expect(res.removedCount, 1);
    expect(res.lines.single.text, 'Je ne sais pas ce qui arrive');
  });

  test('removes trailing Thank you past audio end', () {
    final res = filter.filter([
      line('Final chorus line', 170000, 175000),
      line('Thank you.', 184180, 190000),
    ], audioDuration: const Duration(milliseconds: 184787));

    expect(res.removedCount, 1);
    expect(res.lines.single.text, 'Final chorus line');
  });

  test(
    'never empties an all-hallucination transcript so sanity check triggers',
    () {
      final input = [
        line('Thank you.', 0, 29980),
        line('Thank you.', 30000, 59980),
        line('Thank you.', 60000, 89980),
      ];
      final res = filter.filter(input);
      expect(res.removedCount, 0);
      expect(res.lines, hasLength(3));
    },
  );

  test('removes 30s ultra-low-density instrumental solo hallucination', () {
    final res = filter.filter([
      line('Gotta love your man, yeah', 122940, 125380),
      line('Thank you', 146860, 176860),
      line("I'm a man of my word", 176860, 206860),
      line('Riders on the storm', 206860, 210780),
    ], audioDuration: const Duration(milliseconds: 244872));

    expect(res.removedCount, 2);
    expect(res.lines.map((l) => l.text).toList(), [
      'Gotta love your man, yeah',
      'Riders on the storm',
    ]);
  });

  test('preserves normal dense long lyric line', () {
    final res = filter.filter([
      line('First line', 0, 4000),
      line(
        'This is a genuinely sung verse spanning many words across the bridge tonight',
        10000,
        38000,
      ),
    ]);

    expect(res.removedCount, 0);
    expect(res.lines, hasLength(2));
  });
}
