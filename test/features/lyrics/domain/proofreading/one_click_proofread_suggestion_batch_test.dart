import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_matcher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/one_click_proofread_suggestions.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/one_click_proofread_use_case.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_proposal.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_suggestion_batch_applier.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_manual_edit_marker_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_alignment_restore_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_lyric_text_parser.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

import '../online/online_lyric_test_support.dart';

void main() {
  const useCase = OneClickProofreadUseCase();
  const batchApplier = ProofreadSuggestionBatchApplier();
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
    Set<int> protectedIndices = const {},
  }) {
    return useCase.build(
      draft: draft,
      reference: matchFor(draft),
      protectedIndices: protectedIndices,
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
    expect(correction.targetLineId, isNotNull);
    final insertion = suggestions.suggestions.firstWhere(
      (row) => row.kind == ProofreadSuggestionKind.insertion,
    );
    expect(insertion.proposedText, '我们说好不再分离');
    expect(insertion.rowNumber, 6);
    expect(insertion.anchorLineId, isNotNull);
    expect(insertion.insertionStart, isNotNull);
    expect(insertion.insertionEnd, isNotNull);
  });

  test('批次收编：接受的建议经共用原语应用，时间轴保持本地', () {
    final draft = greyNightFlightDraft();
    final first = buildPass(draft);
    final keys = {for (final row in first.suggestions!.suggestions) row.key};
    expect(keys, hasLength(2));

    final merged = batchApplier.apply(
      draft: first.document,
      backupBase: draft,
      batch: first.suggestions!,
      acceptedKeys: keys,
      manualLineIds: first.manualLineIds,
      appliedAt: appliedAt,
    );
    final texts = merged.document.lines.map((line) => line.text).toList();
    expect(merged.appliedCount, 2);
    expect(merged.droppedCount, 0);
    expect(texts, contains('城市的灯一盏盏亮起'));
    expect(texts, contains('我们说好不再分离'));
    final inserted = merged.document.lines.firstWhere(
      (line) => line.text == '我们说好不再分离',
    );
    expect(inserted.startTime, const Duration(milliseconds: 30500));
    expect(inserted.endTime, const Duration(milliseconds: 36000));
    // 共用落盘原语的产物：一键可撤销的备份快照 + 来源记录，
    // 第一遍的一键校对来源记录原样保留。
    expect(
      merged.document.metadata,
      containsPair('oneClickProofread', isNotNull),
    );
    expect(
      merged.document.metadata,
      containsPair(kReferenceAlignmentBackupKey, isNotNull),
    );
    expect(
      merged.document.metadata,
      containsPair(kProofreadProposalProvenanceKey, isNotNull),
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

  test('手动编辑行拒绝改词，计入未落定', () {
    final draft = greyNightFlightDraft();
    final first = buildPass(draft);
    final target = first.document.lines[0].id!;
    final batch = ProofreadSuggestionBatch([
      ProofreadSuggestion(
        key: 'r9',
        kind: ProofreadSuggestionKind.correction,
        referenceIndex: 9,
        proposedText: '不该落下的文本',
        similarity: 0.6,
        targetLineId: target,
      ),
    ]);
    final merged = batchApplier.apply(
      draft: first.document,
      backupBase: draft,
      batch: batch,
      acceptedKeys: const {'r9'},
      manualLineIds: {target},
      appliedAt: appliedAt,
    );
    expect(merged.appliedCount, 0);
    expect(merged.droppedCount, 1);
    expect(
      merged.outcomes.single.status,
      ProofreadDecisionStatus.rejectedManualEdit,
    );
    expect(
      merged.document.lines.map((line) => line.text),
      isNot(contains('不该落下的文本')),
    );
  });

  test('补行映射时长与本地时间轴冲突时整批让位', () {
    // 两行之间只留 2 ms 的正区间：补行按映射时长落进来必然撞后行，
    // auto-repair 没有可安置的正区间不动它，时间轴比对报倒退
    // （不可自动修复），补行让位。
    final draft = LyricDocument(
      language: 'zh',
      lines: [
        const LyricLine(
          text: '甲',
          startTime: Duration.zero,
          endTime: Duration(milliseconds: 10000),
        ),
        const LyricLine(
          text: '乙',
          startTime: Duration(milliseconds: 10002),
          endTime: Duration(milliseconds: 20000),
        ),
      ],
    );
    final withIds = const LyricManualEditMarkerService().assignMissingLineIds(
      draft,
    );
    final anchorId = withIds.lines[1].id;
    final batch = ProofreadSuggestionBatch([
      ProofreadSuggestion(
        key: 'm9',
        kind: ProofreadSuggestionKind.insertion,
        referenceIndex: 9,
        proposedText: '冲突补行',
        similarity: 0,
        anchorLineId: anchorId,
        insertionStart: const Duration(milliseconds: 15000),
        insertionEnd: const Duration(milliseconds: 16000),
      ),
    ]);
    final merged = batchApplier.apply(
      draft: withIds,
      backupBase: draft,
      batch: batch,
      acceptedKeys: const {'m9'},
      appliedAt: appliedAt,
    );
    expect(merged.appliedCount, 0);
    expect(merged.droppedCount, 1);
    expect(
      merged.outcomes.single.status,
      ProofreadDecisionStatus.rejectedTimelineConflict,
    );
    expect(
      merged.document.lines.map((line) => line.text),
      isNot(contains('冲突补行')),
    );
  });
}
