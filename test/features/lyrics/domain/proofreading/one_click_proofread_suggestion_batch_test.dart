import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_matcher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/one_click_proofread_suggestions.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/one_click_proofread_use_case.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_lyric_text_parser.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

import '../online/online_lyric_test_support.dart';

void main() {
  const useCase = OneClickProofreadUseCase();
  final appliedAt = DateTime.utc(2026, 12, 17, 9, 30);
  final matcher = OnlineLyricMatcher(
    parser: ReferenceLyricTextParser(LocalLyricFileImportService()),
  );
  const query = OnlineLyricQuery(
    title: '夜航',
    artist: '林小雨',
    duration: Duration(seconds: 56),
  );

  OnlineLyricMatch matchFor(LyricDocument draft) =>
      matcher.rank(draft: draft, candidates: [candidate()], query: query).first;

  OneClickProofreadResult buildPass(
    LyricDocument draft, {
    Set<String> acceptedSuggestionKeys = const {},
    Set<int> protectedIndices = const {},
  }) {
    return useCase.build(
      draft: draft,
      reference: matchFor(draft),
      protectedIndices: protectedIndices,
      acceptedSuggestionKeys: acceptedSuggestionKeys,
      audioDuration: const Duration(seconds: 56),
      appliedAt: appliedAt,
    );
  }

  test('灰区建议含改词与补行，自动只改安全行', () {
    final result = buildPass(greyNightFlightDraft());
    final texts = result.document.lines.map((line) => line.text).toList();
    expect(result.correctedLines, 3);
    expect(texts, contains('窗外的雨停了又下'));
    expect(texts, contains('城池的灯一盏盏亮光'));
    expect(texts, isNot(contains('我们说好不再分离')));

    final suggestions = result.suggestions!;
    expect(suggestions.suggestions, hasLength(2));
    expect(result.uncertainLines, 2);
    final correction = suggestions.suggestions.firstWhere(
      (row) => row.kind == ProofreadSuggestionKind.correction,
    );
    expect(correction.draftText, '城池的灯一盏盏亮光');
    expect(correction.proposedText, '城市的灯一盏盏亮起');
    expect(correction.similarity, inInclusiveRange(0.5, 0.8));
    expect(correction.rowNumber, 3);
    final insertion = suggestions.suggestions.firstWhere(
      (row) => row.kind == ProofreadSuggestionKind.insertion,
    );
    expect(insertion.proposedText, '我们说好不再分离');
    expect(insertion.rowNumber, 6);
  });

  test('批次重放合并应用改词与补行，时间轴保持本地', () {
    final draft = greyNightFlightDraft();
    final first = buildPass(draft);
    final keys = {for (final row in first.suggestions!.suggestions) row.key};
    expect(keys, hasLength(2));

    final merged = buildPass(draft, acceptedSuggestionKeys: keys);
    final texts = merged.document.lines.map((line) => line.text).toList();
    expect(merged.referenceRejected, isFalse);
    expect(merged.correctedLines, 4);
    expect(merged.insertedLines, 1);
    expect(texts, contains('城市的灯一盏盏亮起'));
    expect(texts, contains('我们说好不再分离'));
    final inserted = merged.document.lines.firstWhere(
      (line) => line.text == '我们说好不再分离',
    );
    expect(inserted.startTime, const Duration(milliseconds: 30500));
    expect(inserted.endTime, const Duration(milliseconds: 36000));
    expect(merged.suggestions!.suggestions, isEmpty);
    expect(
      merged.document.metadata,
      containsPair('oneClickProofread', isNotNull),
    );
  });

  test('手动改过的行不进建议', () {
    final result = buildPass(
      greyNightFlightDraft(),
      protectedIndices: const {2},
    );
    final suggestions = result.suggestions!;
    expect(suggestions.suggestions, hasLength(1));
    expect(
      suggestions.suggestions.single.kind,
      ProofreadSuggestionKind.insertion,
    );
  });
}
