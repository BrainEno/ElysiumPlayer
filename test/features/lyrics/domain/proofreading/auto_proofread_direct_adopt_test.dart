import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_matcher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/auto_proofread_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/one_click_proofread_use_case.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_alignment_restore_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_lyric_text_parser.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  final service = AutoProofreadService(
    search: null,
    matcher: OnlineLyricMatcher(
      parser: ReferenceLyricTextParser(LocalLyricFileImportService()),
    ),
  );

  final brokenDraft = LyricDocument(
    language: 'en',
    lines: [
      for (var i = 0; i < 8; i++)
        LyricLine(
          id: 'bad-$i',
          text: 'Thank you.',
          startTime: Duration(seconds: i * 30),
          endTime: Duration(seconds: i * 30 + 29),
          confidence: 70,
        ),
    ],
  );

  test(
    'buildDirectOnlineDocument replaces broken draft with timed LRC and saves backup',
    () {
      const candidate = OnlineLyricCandidate(
        source: OnlineLyricSourceKind.lrclib,
        sourceId: 'rh-1',
        title: 'Roadhouse Blues',
        artist: 'The Doors',
        lyricText:
            '[00:10.00]Keep your eyes on the road\n'
            '[00:14.50]Your hand upon the wheel\n'
            '[00:18.00]Keep your eyes on the road\n',
      );
      final adopted = service.buildDirectOnlineDocument(
        draft: brokenDraft,
        candidate: candidate,
        appliedAt: DateTime.utc(2026, 12, 22, 18, 25),
        audioDuration: const Duration(seconds: 221),
      );

      expect(adopted, isNotNull);
      expect(adopted!.lines, hasLength(3));
      expect(adopted.lines[0].text, 'Keep your eyes on the road');
      expect(adopted.lines[0].startTime, const Duration(seconds: 10));
      expect(adopted.lines[0].endTime, const Duration(milliseconds: 14500));
      expect(adopted.lines[2].endTime, greaterThan(adopted.lines[2].startTime));
      expect(
        adopted.metadata.containsKey(kReferenceAlignmentBackupKey),
        isTrue,
      );
      final prov =
          adopted.metadata[kOneClickProofreadMetadataKey]
              as Map<String, dynamic>;
      expect(prov['directAdopted'], isTrue);
      expect(prov['timed'], isTrue);
    },
  );

  test('buildDirectOnlineDocument returns null for untimed plain text', () {
    const candidate = OnlineLyricCandidate(
      source: OnlineLyricSourceKind.netease,
      sourceId: 'rh-plain',
      title: 'Roadhouse Blues',
      artist: 'The Doors',
      lyricText: 'Keep your eyes on the road\nYour hand upon the wheel\n',
    );
    expect(
      service.buildDirectOnlineDocument(
        draft: brokenDraft,
        candidate: candidate,
        appliedAt: DateTime.utc(2026, 12, 22, 18, 25),
      ),
      isNull,
    );
  });
}
