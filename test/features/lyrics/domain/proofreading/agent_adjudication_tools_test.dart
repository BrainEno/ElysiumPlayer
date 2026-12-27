import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_matcher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/agent_adjudication_tools.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/agent_mcp_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_proposal.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_lyric_text_parser.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';

void main() {
  late MemoryProjectRepository repo;
  late List<String> updatedProjects;
  late AgentAdjudicationTools tools;
  final now = DateTime.utc(2026, 12, 22, 10, 0);

  setUp(() async {
    repo = MemoryProjectRepository();
    updatedProjects = <String>[];
    final matcher = OnlineLyricMatcher(
      parser: ReferenceLyricTextParser(LocalLyricFileImportService()),
    );
    tools = AgentAdjudicationTools(
      repository: repo,
      search: OnlineLyricSearchService(sources: const []),
      matcher: matcher,
      proofreadApplier: const ProofreadProposalApplier(),
      onProjectUpdated: updatedProjects.add,
      clock: () => now,
    );

    await repo.restoreProject(
      ProjectManifest(
        id: 'p1',
        name: 'Test Song',
        artist: 'Test Artist',
        createdAt: now,
        updatedAt: now,
        audioAsset: const AudioAsset(
          originalPath: '/tmp/test.mp3',
          format: 'mp3',
          duration: Duration(seconds: 30),
        ),
        lyricDocument: const LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              id: 'l1',
              text: 'My wild love went riding she rode all the day',
              startTime: Duration(seconds: 0),
              endTime: Duration(seconds: 8),
              confidence: 65,
            ),
            LyricLine(
              id: 'l2',
              text: 'She rode to the devil and asked him to pay',
              startTime: Duration(seconds: 9),
              endTime: Duration(seconds: 16),
              confidence: 80,
            ),
          ],
        ),
      ),
    );
  });

  Future<Map<String, dynamic>> callTool(
    String name,
    Map<String, dynamic> args,
  ) async {
    final tool = tools.tools().firstWhere((t) => t.name == name);
    return tool.handler(args);
  }

  test('get_draft includes health and metadata fields', () async {
    final draft = await callTool('get_draft', {'projectId': 'p1'});
    expect(draft['name'], 'Test Song');
    expect(draft['artist'], 'Test Artist');
    expect(draft['audioDurationMs'], 30000);
    expect(draft['health'], isA<Map>());
    expect(draft['rows'], hasLength(2));
  });

  test('evaluate_reference_lyrics detects splitReplace slot action', () async {
    final eval = await callTool('evaluate_reference_lyrics', {
      'projectId': 'p1',
      'referenceText':
          '[00:00.00]My wild love went riding\n'
          '[00:04.00]she rode all the day\n'
          '[00:09.00]She rode to the devil and asked him to pay',
      'source': 'web-search',
    });
    expect(eval['candidateKey'], 'c0');
    final actions = eval['slotActions'] as List;
    expect(actions, hasLength(1));
    expect((actions.first as Map)['kind'], 'splitReplace');
    expect((actions.first as Map)['safeForAutoApply'], isTrue);
  });

  test(
    'auto_proofread_project applies splitReplace, repairs timeline, and notifies',
    () async {
      final before = await repo.getProjectById('p1');
      final res = await callTool('auto_proofread_project', {
        'projectId': 'p1',
        'actor': 'mcp:opencode',
        'expectedRevision': before!.revision,
        'allowLowCoverageReplace': true,
        'referenceText':
            '[00:00.00]My wild love went riding\n'
            '[00:04.00]she rode all the day\n'
            '[00:09.00]She rode to the devil and asked him to pay',
      });
      expect(res['changed'], isTrue);
      expect(res['applied'], isTrue);
      expect(res['timelineIssueCount'], 0);
      expect(updatedProjects, ['p1']);

      final after = await repo.getProjectById('p1');
      expect(after!.lyricDocument!.lines, hasLength(3));
      expect(after.lyricDocument!.lines[0].text, 'My wild love went riding');
      expect(after.lyricDocument!.lines[1].text, 'she rode all the day');
      expect(
        after.lyricDocument!.lines[0].endTime,
        after.lyricDocument!.lines[1].startTime,
      );
    },
  );

  test(
    'propose_corrections and apply_proposal support split_replace and merge_replace',
    () async {
      final before = await repo.getProjectById('p1');
      final proposal = await callTool('propose_corrections', {
        'projectId': 'p1',
        'actor': 'mcp:opencode',
        'decisions': [
          {
            'kind': 'split_replace',
            'lineId': 'l1',
            'texts': ['My wild love went riding', 'she rode all the day'],
            'reason': 'ASR merged two lines',
          },
        ],
      });
      final applied = await callTool('apply_proposal', {
        'projectId': 'p1',
        'proposalId': proposal['proposalId'],
        'expectedRevision': before!.revision,
      });
      expect(applied['changed'], isTrue);
      expect(applied['appliedCount'], 1);
      expect(applied['timelineIssueCount'], 0);

      final afterSplit = await repo.getProjectById('p1');
      final lines = afterSplit!.lyricDocument!.lines;
      expect(lines, hasLength(3));

      final mergeProposal = await callTool('propose_corrections', {
        'projectId': 'p1',
        'actor': 'mcp:opencode',
        'decisions': [
          {
            'kind': 'merge_replace',
            'lineIds': [lines[0].id, lines[1].id],
            'text': 'My wild love went riding, she rode all the day',
            'reason': 'merge back',
          },
        ],
      });
      final merged = await callTool('apply_proposal', {
        'projectId': 'p1',
        'proposalId': mergeProposal['proposalId'],
        'expectedRevision': afterSplit.revision,
      });
      expect(merged['changed'], isTrue);
      expect(merged['appliedCount'], 1);
      expect(
        (await repo.getProjectById('p1'))!.lyricDocument!.lines,
        hasLength(2),
      );
    },
  );

  test(
    'get_draft emits deterministic lineIds when project lines lack ids',
    () async {
      final now = DateTime.utc(2026, 12, 22);
      await repo.restoreProject(
        ProjectManifest(
          id: 'no-ids',
          name: 'Test',
          createdAt: now,
          updatedAt: now,
          lyricDocument: const LyricDocument(
            language: 'en',
            lines: [
              LyricLine(
                text: 'First line',
                startTime: Duration.zero,
                endTime: Duration(seconds: 3),
              ),
              LyricLine(
                text: 'Second line',
                startTime: Duration(seconds: 3),
                endTime: Duration(seconds: 6),
              ),
            ],
          ),
        ),
      );

      final first = await callTool('get_draft', {'projectId': 'no-ids'});
      final second = await callTool('get_draft', {'projectId': 'no-ids'});
      final firstIds = (first['rows'] as List).map((r) => r['lineId']).toList();
      final secondIds = (second['rows'] as List)
          .map((r) => r['lineId'])
          .toList();
      expect(firstIds, ['mcp-no-ids-0', 'mcp-no-ids-1']);
      expect(secondIds, firstIds);

      final list = await callTool('list_projects', {});
      final updatedAt = (list['projects'] as List).first['updatedAt'] as String;
      expect(updatedAt, endsWith('Z'));
    },
  );

  test(
    'auto_proofread_project dry-run exposes changes preview and preserves custom referenceSource',
    () async {
      final evalRes = await callTool('evaluate_reference_lyrics', {
        'projectId': 'p1',
        'referenceText':
            'My wild love went riding\nshe rode all the day\nShe rode to the devil',
        'source': 'official-liner-notes-web',
      });
      final preview = await callTool('auto_proofread_project', {
        'projectId': 'p1',
        'actor': 'mcp:reviewer',
        'expectedRevision': 0,
        'candidateKey': evalRes['candidateKey'],
        'apply': false,
        'allowLowCoverageReplace': true,
      });

      expect(preview['applied'], isFalse);
      expect(preview['changed'], isTrue);
      expect(preview['referenceSource'], 'official-liner-notes-web');
      final changes = preview['changes'] as List;
      expect(changes, isNotEmpty);
      expect(
        changes.any((c) => c['afterText'] == 'she rode all the day'),
        isTrue,
      );
    },
  );

  test('propose_corrections rejects forbidden timing fields', () async {
    final res = await callTool('propose_corrections', {
      'projectId': 'p1',
      'actor': 'mcp:reviewer',
      'decisions': [
        {
          'kind': 'replace',
          'lineId': 'l1',
          'text': 'Updated line',
          'startTimeMs': 1000,
          'reason': 'should reject timing',
        },
      ],
    });
    expect(res['rejected'], hasLength(1));
    expect(
      (res['rejected'] as List).first['error'],
      contains('must not carry timing fields'),
    );
  });

  test('get_review_queue ranks low-confidence rows first', () async {
    final res = await callTool('get_review_queue', {
      'projectId': 'p1',
      'maxItems': 10,
    });
    expect(res['projectId'], 'p1');
    expect(res['totalLines'], 2);
    expect(res['queueCount'], 1);
    final items = res['items'] as List;
    expect(items, hasLength(1));
    expect((items.first as Map)['lineId'], 'l1');
    expect((items.first as Map)['reasons'], isNotEmpty);
  });

  test(
    'undo_last_proofread restores snapshot after apply_proposal and enforces single-slot & revision',
    () async {
      final before = (await repo.getProjectById('p1'))!;
      final proposal = await callTool('propose_corrections', {
        'projectId': 'p1',
        'actor': 'mcp:reviewer',
        'decisions': [
          {
            'kind': 'replace',
            'lineId': 'l1',
            'text': 'Modified text for undo test',
            'reason': 'test undo flow',
          },
        ],
      });
      final applied = await callTool('apply_proposal', {
        'projectId': 'p1',
        'proposalId': proposal['proposalId'],
        'expectedRevision': before.revision,
      });
      expect(applied['changed'], isTrue);
      final afterApply = (await repo.getProjectById('p1'))!;
      expect(
        afterApply.lyricDocument!.lines.first.text,
        'Modified text for undo test',
      );

      // Stale revision is rejected.
      await expectLater(
        () => callTool('undo_last_proofread', {
          'projectId': 'p1',
          'expectedRevision': before.revision,
        }),
        throwsA(isA<StateError>()),
      );

      // Valid revision restores original snapshot.
      final undone = await callTool('undo_last_proofread', {
        'projectId': 'p1',
        'expectedRevision': afterApply.revision,
      });
      expect(undone['restored'], isTrue);
      expect(undone['lineCount'], 2);
      final afterUndo = (await repo.getProjectById('p1'))!;
      expect(
        afterUndo.lyricDocument!.lines.first.text,
        'My wild love went riding she rode all the day',
      );

      // Second undo fails because single-slot backup was consumed.
      await expectLater(
        () => callTool('undo_last_proofread', {
          'projectId': 'p1',
          'expectedRevision': afterUndo.revision,
        }),
        throwsA(
          predicate<Object>(
            (e) => e is StateError && e.message.contains('backup-unavailable'),
          ),
        ),
      );
    },
  );

  test(
    'prompts exposes proofread_project_lyrics and service formats client configs',
    () async {
      final prompts = tools.prompts();
      expect(prompts.map((p) => p.name), contains('proofread_project_lyrics'));
      final promptResult = await prompts.first.handler({'projectId': 'p1'});
      final messages = promptResult['messages'] as List;
      expect(messages.first['content']['text'], contains('p1'));

      final stdJson =
          jsonDecode(
                AgentMcpService.standardMcpConfigJson(
                  'http://127.0.0.1:38471/mcp',
                  'secret-token',
                ),
              )
              as Map<String, dynamic>;
      expect(
        stdJson['mcpServers']['lyricforge-ktv']['url'],
        'http://127.0.0.1:38471/mcp',
      );
      expect(
        stdJson['mcpServers']['lyricforge-ktv']['headers']['Authorization'],
        'Bearer secret-token',
      );

      final cli = AgentMcpService.claudeCodeCliCommand(
        'http://127.0.0.1:38471/mcp',
        'secret-token',
      );
      expect(cli, contains('claude mcp add --transport http lyricforge-ktv'));
      expect(cli, contains('Bearer secret-token'));
    },
  );
}
