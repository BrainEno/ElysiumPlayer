import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_proposal.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_manual_edit_marker_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_alignment_restore_service.dart';

import '../online/online_lyric_test_support.dart';

void main() {
  const applier = ProofreadProposalApplier();
  final appliedAt = DateTime.utc(2026, 12, 13);

  (LyricDocument, List<String>) draftWithIds() {
    final document = nightFlightDraft();
    final withIds = const LyricManualEditMarkerService().assignMissingLineIds(
      document,
    );
    return (withIds, [for (final line in withIds.lines) line.id!]);
  }

  test('replace 只改文本，时间保持录音本地', () {
    final (document, ids) = draftWithIds();
    final before = document.lines.first;
    final result = applier.apply(
      draft: document,
      backupBase: null,
      proposal: ProofreadProposal(
        actor: 'test',
        decisions: [
          ProofreadRowDecision(
            kind: ProofreadDecisionKind.replace,
            lineId: ids.first,
            text: '窗外的雨停了又下',
            reason: '对齐候选第 1 行',
          ),
        ],
      ),
      appliedAt: appliedAt,
    );
    expect(result.changed, isTrue);
    expect(result.appliedCount, 1);
    expect(result.document.lines.first.text, '窗外的雨停了又下');
    expect(result.document.lines.first.startTime, before.startTime);
    expect(result.document.lines.first.endTime, before.endTime);
  });

  test('insert 插在锚行前，时间在缝内均分', () {
    final (document, ids) = draftWithIds();
    final result = applier.apply(
      draft: document,
      backupBase: null,
      proposal: ProofreadProposal(
        actor: 'test',
        decisions: [
          ProofreadRowDecision(
            kind: ProofreadDecisionKind.insert,
            anchorLineId: ids[4],
            text: '我们说好不再分离',
            reason: '候选第 5 行缺失',
          ),
        ],
      ),
      appliedAt: appliedAt,
    );
    final lines = result.document.lines;
    expect(lines, hasLength(9));
    final inserted = lines[4];
    expect(inserted.text, '我们说好不再分离');
    expect(inserted.id, isNotNull);
    // 上一行 25000-29000，下一行 36000 起：插行落在缝内。
    expect(inserted.startTime, const Duration(milliseconds: 29000));
    expect(inserted.endTime, const Duration(milliseconds: 36000));
    expect(inserted.startTime, lessThan(inserted.endTime));
  });

  test('delete 删行，keep 全保时不写备份与来源', () {
    final (document, ids) = draftWithIds();
    final deleted = applier.apply(
      draft: document,
      backupBase: null,
      proposal: ProofreadProposal(
        actor: 'test',
        decisions: [
          ProofreadRowDecision(
            kind: ProofreadDecisionKind.delete,
            lineId: ids.last,
            reason: '器乐尾注，不是歌词',
          ),
        ],
      ),
      appliedAt: appliedAt,
    );
    expect(deleted.document.lines, hasLength(7));

    final kept = applier.apply(
      draft: document,
      backupBase: null,
      proposal: ProofreadProposal(
        actor: 'test',
        decisions: [
          ProofreadRowDecision(
            kind: ProofreadDecisionKind.keep,
            lineId: ids[0],
          ),
          ProofreadRowDecision(
            kind: ProofreadDecisionKind.keep,
            lineId: ids[1],
          ),
        ],
      ),
      appliedAt: appliedAt,
    );
    expect(kept.changed, isFalse);
    expect(
      kept.document.metadata.containsKey(kReferenceAlignmentBackupKey),
      isFalse,
    );
    expect(
      kept.document.metadata.containsKey(kProofreadProposalProvenanceKey),
      isFalse,
    );
  });

  test('手动编辑行永不改，缺失行拒收', () {
    final (document, ids) = draftWithIds();
    final result = applier.apply(
      draft: document,
      backupBase: null,
      proposal: ProofreadProposal(
        actor: 'test',
        decisions: [
          ProofreadRowDecision(
            kind: ProofreadDecisionKind.replace,
            lineId: ids.first,
            text: '不该写进去',
          ),
          ProofreadRowDecision(
            kind: ProofreadDecisionKind.delete,
            lineId: ids[1],
          ),
          ProofreadRowDecision(
            kind: ProofreadDecisionKind.replace,
            lineId: 'ghost',
            text: '幽灵行',
          ),
        ],
      ),
      appliedAt: appliedAt,
      manualLineIds: {ids.first, ids[1]},
    );
    expect(result.changed, isFalse);
    expect(result.document.lines.first.text, document.lines.first.text);
    expect(result.document.lines[1].text, document.lines[1].text);
    expect(result.rejected.map((outcome) => outcome.status), [
      ProofreadDecisionStatus.rejectedManualEdit,
      ProofreadDecisionStatus.rejectedManualEdit,
      ProofreadDecisionStatus.rejectedMissingRow,
    ]);
  });

  test('每 apply 一个撤销点：备份可被既有还原面回滚，来源含裁决者与理由', () {
    final (document, ids) = draftWithIds();
    final result = applier.apply(
      draft: document,
      backupBase: null,
      proposal: ProofreadProposal(
        actor: 'mcp:test-agent',
        evidence: 'c0',
        decisions: [
          ProofreadRowDecision(
            kind: ProofreadDecisionKind.replace,
            lineId: ids.first,
            text: '窗外的雨停了又下',
            reason: '对齐候选第 1 行',
          ),
        ],
      ),
      appliedAt: appliedAt,
    );
    expect(result.changed, isTrue);
    final provenance =
        result.document.metadata[kProofreadProposalProvenanceKey]
            as Map<String, dynamic>;
    expect(provenance['actor'], 'mcp:test-agent');
    expect(provenance['evidence'], 'c0');
    final decisions = provenance['decisions'] as List;
    expect((decisions.first as Map)['reason'], '对齐候选第 1 行');
    expect((decisions.first as Map)['status'], 'applied');

    final probe = const ReferenceAlignmentRestoreService().probeBackup(
      result.document,
    );
    expect(probe, isA<ReferenceAlignmentBackupAvailable>());
    final restored = const ReferenceAlignmentRestoreService().restore(
      result.document,
    );
    expect(restored, isA<ReferenceAlignmentRestoreSuccess>());
    final success = restored as ReferenceAlignmentRestoreSuccess;
    expect(success.document.lines.first.text, document.lines.first.text);
  });

  test('insert 带注入时长时按映射时长落行，不走缝内均分', () {
    final (document, ids) = draftWithIds();
    final anchor = document.lines[4];
    final result = applier.apply(
      draft: document,
      backupBase: null,
      proposal: ProofreadProposal(
        actor: 'user:batch',
        decisions: [
          ProofreadRowDecision(
            kind: ProofreadDecisionKind.insert,
            anchorLineId: ids[4],
            text: '我们说好不再分离',
            reason: 'batch-suggestion:m9',
          ),
        ],
      ),
      appliedAt: appliedAt,
      insertionSpans: {
        0: (
          start: const Duration(milliseconds: 30500),
          end: const Duration(milliseconds: 36000),
        ),
      },
    );
    expect(result.changed, isTrue);
    final inserted = result.document.lines.firstWhere(
      (line) => line.text == '我们说好不再分离',
    );
    expect(inserted.startTime, const Duration(milliseconds: 30500));
    expect(inserted.endTime, const Duration(milliseconds: 36000));
    // 注入时长与锚行共存：锚行时间不动。
    expect(anchor.startTime, document.lines[4].startTime);
    expect(
      result.document.lines.firstWhere((line) => line.id == ids[4]).startTime,
      anchor.startTime,
    );
  });
}
