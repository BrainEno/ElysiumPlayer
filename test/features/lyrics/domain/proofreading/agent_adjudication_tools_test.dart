import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_matcher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/agent_mcp_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_proposal.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_manual_edit_marker_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_alignment_restore_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_lyric_text_parser.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';

import '../online/online_lyric_test_support.dart';

void main() {
  late MemoryProjectRepository repository;
  late AgentMcpService service;
  late AgentMcpEndpoint endpoint;
  late String projectId;
  late String manualLineId;
  var session = '';

  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, dynamic>? params,
  ]) async {
    final client = HttpClient();
    try {
      final request = await client.postUrl(endpoint.endpoint);
      request.headers.set('Authorization', 'Bearer ${endpoint.token}');
      request.headers.set('Mcp-Session-Id', session);
      request.headers.contentType = ContentType.json;
      request.write(
        jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': method,
          if (params != null) 'params': params,
        }),
      );
      final response = await request.close();
      final text = await response.transform(utf8.decoder).join();
      return jsonDecode(text) as Map<String, dynamic>;
    } finally {
      client.close(force: true);
    }
  }

  /// Returns the tool's decoded payload; throws when the tool reported an
  /// error so failures read as test failures.
  Future<Map<String, dynamic>> tool(
    String name, [
    Map<String, dynamic>? arguments,
  ]) async {
    final reply = await call('tools/call', <String, dynamic>{
      'name': name,
      if (arguments != null) 'arguments': arguments,
    });
    final result = reply['result'] as Map<String, dynamic>;
    final content = (result['content'] as List).first as Map;
    final payload = jsonDecode(content['text'] as String);
    if (result['isError'] == true) {
      fail('tool $name failed: $payload');
    }
    return payload as Map<String, dynamic>;
  }

  setUp(() async {
    repository = MemoryProjectRepository();
    final created = await repository.createProject(name: '夜航', artist: '林小雨');
    projectId = created.id;
    final withIds = const LyricManualEditMarkerService().assignMissingLineIds(
      greyNightFlightDraft(),
    );
    manualLineId = withIds.lines.first.id!;
    final marked = withIds.copyWith(
      metadata: Map<String, dynamic>.from(withIds.metadata)
        ..[LyricManualEditMarkerService.manuallyEditedLineIdsKey] = [
          manualLineId,
        ],
    );
    await repository.updateProject(created.copyWith(lyricDocument: marked));
    service = AgentMcpService(
      repository: repository,
      search: OnlineLyricSearchService(
        sources: [
          FakeLyricSource(
            OnlineLyricSourceKind.netease,
            results: [candidate()],
          ),
        ],
      ),
      matcher: OnlineLyricMatcher(
        parser: ReferenceLyricTextParser(LocalLyricFileImportService()),
      ),
      clock: () => DateTime.utc(2026, 12, 13),
    );
    endpoint = await service.start();
    final client = HttpClient();
    try {
      final request = await client.postUrl(endpoint.endpoint);
      request.headers.set('Authorization', 'Bearer ${endpoint.token}');
      request.write(
        jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
        }),
      );
      final response = await request.close();
      await response.transform(utf8.decoder).join();
      session = response.headers.value('mcp-session-id')!;
    } finally {
      client.close(force: true);
    }
  });

  tearDown(() async {
    await service.stop();
  });

  test('list_projects 与 get_draft 暴露草稿与手动行', () async {
    final projects = await tool('list_projects');
    final list = projects['projects'] as List;
    expect(list, hasLength(1));
    expect((list.first as Map)['projectId'], projectId);
    expect((list.first as Map)['hasDraft'], isTrue);

    final draft = await tool('get_draft', <String, dynamic>{
      'projectId': projectId,
    });
    final rows = draft['rows'] as List;
    expect(rows, hasLength(9));
    expect((rows.first as Map)['isManual'], isTrue);
    expect((rows.first as Map)['lineId'], manualLineId);
    expect((rows[1] as Map)['isManual'], isFalse);
  });

  test('搜索、评估、行差构成证据面', () async {
    final search = await tool('search_online_lyrics', <String, dynamic>{
      'projectId': projectId,
    });
    final candidates = search['candidates'] as List;
    expect(candidates, hasLength(1));
    expect((candidates.first as Map)['candidateKey'], 'c0');
    expect((candidates.first as Map)['timed'], isTrue);

    final evaluation = await tool('evaluate_candidate', <String, dynamic>{
      'projectId': projectId,
      'candidateKey': 'c0',
    });
    expect(evaluation['accepted'], isTrue);
    final rows = evaluation['rows'] as List;
    expect(rows, isNotEmpty);
    expect((rows.first as Map)['referenceIndex'], 0);

    final diff = await tool('get_row_diff', <String, dynamic>{
      'projectId': projectId,
      'candidateKey': 'c0',
      'referenceIndex': 0,
    });
    expect((diff['similarity'] as double), greaterThan(0.8));
    expect(diff['segments'], isA<List>());
    expect((diff['segments'] as List), isNotEmpty);
    expect((diff['draft'] as Map)['lineId'], manualLineId);
  });

  test('propose 校验手动行，apply 走修订号守护写入', () async {
    final draft = await tool('get_draft', <String, dynamic>{
      'projectId': projectId,
    });
    final rows = draft['rows'] as List;
    final revision = draft['revision'] as int;
    final secondRow = rows[1] as Map;
    final anchorRow = rows[4] as Map;
    final lastRow = rows[8] as Map;

    final proposal = await tool('propose_corrections', <String, dynamic>{
      'projectId': projectId,
      'actor': 'mcp:test-agent',
      'evidence': 'c0',
      'decisions': [
        <String, dynamic>{
          'kind': 'replace',
          'lineId': manualLineId,
          'text': '不该写进去',
          'reason': '手动行测试',
        },
        <String, dynamic>{
          'kind': 'replace',
          'lineId': secondRow['lineId'],
          'text': '我还在等你的回答',
          'reason': '对齐候选第 2 行',
        },
        <String, dynamic>{
          'kind': 'insert',
          'anchorLineId': anchorRow['lineId'],
          'text': '我们说好不再分离',
          'reason': '候选第 5 行缺失',
        },
        <String, dynamic>{
          'kind': 'delete',
          'lineId': lastRow['lineId'],
          'reason': '器乐尾注',
        },
      ],
    });
    final validation = proposal['validation'] as List;
    expect((validation.first as Map)['error'], 'manual-edit');
    expect((validation[1] as Map).containsKey('error'), isFalse);
    final proposalId = proposal['proposalId'] as String;

    final bad = await call('tools/call', <String, dynamic>{
      'name': 'apply_proposal',
      'arguments': <String, dynamic>{
        'projectId': projectId,
        'proposalId': proposalId,
        'expectedRevision': revision + 99,
      },
    });
    final badResult = bad['result'] as Map<String, dynamic>;
    expect(badResult['isError'], isTrue);
    final badText =
        ((badResult['content'] as List).first as Map)['text'] as String;
    expect(badText, contains('revision-conflict'));

    final applied = await tool('apply_proposal', <String, dynamic>{
      'projectId': projectId,
      'proposalId': proposalId,
      'expectedRevision': revision,
    });
    expect(applied['changed'], isTrue);
    expect(applied['newRevision'], revision + 1);
    expect(applied['appliedCount'], 3);
    expect(applied['backupKey'], kReferenceAlignmentBackupKey);
    expect(applied['provenanceKey'], kProofreadProposalProvenanceKey);

    final saved = await repository.getProjectById(projectId);
    final document = saved!.lyricDocument!;
    expect(document.lines, hasLength(9));
    expect(document.lines.first.text, '窗外的雨停了又夏');
    expect(document.lines.any((line) => line.text == '我们说好不再分离'), isTrue);
    expect(document.lines.any((line) => line.text == '谢谢观看'), isFalse);
    expect(
      document.metadata[kProofreadProposalProvenanceKey],
      isA<Map<String, dynamic>>(),
    );
    final probe = const ReferenceAlignmentRestoreService().probeBackup(
      document,
    );
    expect(probe, isA<ReferenceAlignmentBackupAvailable>());
    final restored = const ReferenceAlignmentRestoreService().restore(document);
    expect(restored, isA<ReferenceAlignmentRestoreSuccess>());
  });

  test('提案号不存在就报错', () async {
    final reply = await call('tools/call', <String, dynamic>{
      'name': 'apply_proposal',
      'arguments': <String, dynamic>{
        'projectId': projectId,
        'proposalId': 'ghost',
        'expectedRevision': 0,
      },
    });
    final result = reply['result'] as Map<String, dynamic>;
    expect(result['isError'], isTrue);
    final text = ((result['content'] as List).first as Map)['text'] as String;
    expect(text, contains('unknown proposal'));
  });
}
