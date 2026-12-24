import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/one_click_proofread_use_case.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_text_cleanup_service.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  const sample = LyricDocument(
    language: 'en',
    lines: [
      LyricLine(
        id: 'l1',
        text: 'Gotta love your man, yeah',
        startTime: Duration(minutes: 2, seconds: 2, milliseconds: 940),
        endTime: Duration(minutes: 2, seconds: 5, milliseconds: 380),
      ),
      LyricLine(
        id: 'h1',
        text: 'Thank you',
        startTime: Duration(minutes: 2, seconds: 26, milliseconds: 860),
        endTime: Duration(minutes: 2, seconds: 56, milliseconds: 860),
      ),
      LyricLine(
        id: 'h2',
        text: "I'm a man of my word",
        startTime: Duration(minutes: 2, seconds: 56, milliseconds: 860),
        endTime: Duration(minutes: 3, seconds: 26, milliseconds: 860),
      ),
      LyricLine(
        id: 'l2',
        text: 'Riders on the storm',
        startTime: Duration(minutes: 3, seconds: 26, milliseconds: 860),
        endTime: Duration(minutes: 3, seconds: 30, milliseconds: 780),
      ),
    ],
  );

  test('LyricTextCleanupService removes 30s instrumental hallucinations', () {
    final plan = const LyricTextCleanupService().plan(sample);
    expect(plan.removals.map((r) => r.lineId), ['h1', 'h2']);
    final cleaned = plan.applyTo(sample);
    expect(cleaned.lines.map((l) => l.id), ['l1', 'l2']);
    // Original sung timestamps are preserved verbatim.
    expect(cleaned.lines.first.endTime, sample.lines.first.endTime);
    expect(cleaned.lines.last.startTime, sample.lines.last.startTime);
  });

  test(
    'OneClickProofreadUseCase drops 30s solo hallucinations automatically',
    () {
      final result = const OneClickProofreadUseCase().build(
        draft: sample,
        appliedAt: DateTime.utc(2026, 12, 22, 21, 40),
      );
      expect(result.removedLines, 2);
      expect(result.document.lines.map((l) => l.id), ['l1', 'l2']);
    },
  );
}
