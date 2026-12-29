import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_matcher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/agent_adjudication_tools.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/agent_mcp_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_proposal.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_manual_edit_marker_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_lyric_text_parser.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';

class _SwitchingSearchSource implements OnlineLyricSource {
  _SwitchingSearchSource({required this.onSearch});

  final void Function() onSearch;

  @override
  OnlineLyricSourceKind get kind => OnlineLyricSourceKind.lrclib;

  @override
  Future<List<OnlineLyricCandidate>> search(OnlineLyricQuery query) async {
    onSearch();
    return [
      OnlineLyricCandidate(
        source: OnlineLyricSourceKind.lrclib,
        sourceId: 'switch-test',
        title: query.title,
        artist: query.artist,
        lyricText: 'Hello world\nSecond line',
      ),
    ];
  }
}

ProjectManifest _manifest({
  required String id,
  required String name,
  String? artist,
  String? audioPath,
  String? projectDirectory,
  int revision = 1,
  LyricDocument? doc,
}) {
  return ProjectManifest(
    id: id,
    name: name,
    artist: artist,
    createdAt: DateTime.utc(2026, 4, 1),
    updatedAt: DateTime.utc(2026, 4, 2),
    revision: revision,
    status: ProjectStatus.editing,
    currentStage: ProcessingStage.lyricsEdited,
    audioAsset: audioPath == null
        ? null
        : AudioAsset(
            originalPath: audioPath,
            format: 'flac',
            duration: const Duration(seconds: 60),
          ),
    projectDirectory: projectDirectory,
    lyricDocument: doc,
  );
}

LyricDocument _sampleDoc(String text1, String text2) {
  return LyricDocument(
    language: 'en',
    lines: [
      LyricLine(
        id: 'l1',
        text: text1,
        startTime: const Duration(seconds: 1),
        endTime: const Duration(seconds: 4),
        confidence: 70,
      ),
      LyricLine(
        id: 'l2',
        text: text2,
        startTime: const Duration(seconds: 5),
        endTime: const Duration(seconds: 8),
        confidence: 90,
      ),
    ],
  );
}

void main() {
  test(
    'get_active_project and list_projects prioritize active project and lock prompt',
    () async {
      final repo = MemoryProjectRepository();
      final first = _manifest(
        id: 'p1',
        name: 'Previous Song',
        artist: 'Old Band',
        audioPath: r'E:\Music\01_Previous_Song.mp3',
        revision: 1,
      );
      final second = _manifest(
        id: 'p2',
        name: 'Moonlight Sonata',
        artist: 'Beethoven',
        audioPath: r'E:\Music\02_Moonlight_Sonata.flac',
        projectDirectory: r'D:\Projects\moonlight_proj',
        revision: 3,
      );
      await repo.restoreProject(first);
      await repo.restoreProject(second);

      ActiveMcpProjectContext? currentActive;
      final scopedTools = AgentAdjudicationTools(
        repository: repo,
        search: OnlineLyricSearchService(sources: const []),
        matcher: OnlineLyricMatcher(
          parser: ReferenceLyricTextParser(LocalLyricFileImportService()),
        ),
        proofreadApplier: const ProofreadProposalApplier(),
        activeProjectProvider: () => currentActive,
      );

      Future<Map<String, dynamic>> callScoped(
        String name, [
        Map<String, dynamic> args = const {},
      ]) => scopedTools.tools().firstWhere((t) => t.name == name).handler(args);

      // Before any project is active.
      final emptyActive = await callScoped('get_active_project');
      expect(emptyActive['hasActiveProject'], isFalse);
      expect(emptyActive['locked'], isFalse);
      expect(emptyActive['project'], isNull);

      // Lock active project to p2.
      currentActive = ActiveMcpProjectContext.fromManifest(second);
      final activeRes = await callScoped('get_active_project');
      expect(activeRes['hasActiveProject'], isTrue);
      expect(activeRes['locked'], isTrue);
      final activeProj = activeRes['project'] as Map<String, dynamic>;
      expect(activeProj['projectId'], 'p2');
      expect(activeProj['name'], 'Moonlight Sonata');
      expect(activeProj['artist'], 'Beethoven');
      expect(activeProj['audioFileName'], '02_Moonlight_Sonata.flac');
      expect(activeProj['projectFolderName'], 'moonlight_proj');
      expect(activeProj['revision'], 3);
      expect(activeProj['isActive'], isTrue);

      // list_projects sorts active project first and flags isActive.
      final listed = await callScoped('list_projects');
      expect(listed['activeProjectId'], 'p2');
      final projects = (listed['projects'] as List)
          .cast<Map<String, dynamic>>();
      expect(projects.first['projectId'], 'p2');
      expect(projects.first['isActive'], isTrue);
      expect(projects.last['projectId'], 'p1');
      expect(projects.last['isActive'], isFalse);

      // Built-in prompt defaults to active project when projectId is omitted.
      final promptRes = await scopedTools.prompts().first.handler(const {});
      final promptText =
          ((promptRes['messages'] as List).first as Map)['content']['text']
              as String;
      expect(promptText, contains('p2'));
      expect(promptText, contains('Moonlight Sonata'));
      expect(promptText, contains('02_Moonlight_Sonata.flac'));
      expect(promptText, contains('严禁读取或修改其他历史工程'));
    },
  );

  test(
    'enforces server-side active project scope isolation across read/write tools and prompt',
    () async {
      final repo = MemoryProjectRepository();
      final p1 = _manifest(
        id: 'proj-a',
        name: 'Song A',
        revision: 1,
        doc: _sampleDoc('Heelo A', 'Line two A'),
      );
      final p2 = _manifest(
        id: 'proj-b',
        name: 'Song B',
        revision: 2,
        doc: _sampleDoc('Heelo B', 'Line two B'),
      );
      await repo.restoreProject(p1);
      await repo.restoreProject(p2);

      var currentActive = ActiveMcpProjectContext.fromManifest(p1);
      final tools = AgentAdjudicationTools(
        repository: repo,
        search: OnlineLyricSearchService(sources: const []),
        matcher: OnlineLyricMatcher(
          parser: ReferenceLyricTextParser(LocalLyricFileImportService()),
        ),
        proofreadApplier: const ProofreadProposalApplier(),
        activeProjectProvider: () => currentActive,
      );

      Future<Map<String, dynamic>> call(
        String name, [
        Map<String, dynamic> args = const {},
      ]) => tools.tools().firstWhere((t) => t.name == name).handler(args);

      // Reading or writing B while locked to A is rejected.
      await expectLater(
        () => call('get_draft', {'projectId': 'proj-b'}),
        throwsA(predicate((e) => e.toString().contains('scope-violation'))),
      );
      await expectLater(
        () => call('get_review_queue', {'projectId': 'proj-b'}),
        throwsA(predicate((e) => e.toString().contains('scope-violation'))),
      );
      await expectLater(
        () => call('search_online_lyrics', {'projectId': 'proj-b'}),
        throwsA(predicate((e) => e.toString().contains('scope-violation'))),
      );
      await expectLater(
        () => call('evaluate_reference_lyrics', {
          'projectId': 'proj-b',
          'referenceText': 'Hello B',
        }),
        throwsA(predicate((e) => e.toString().contains('scope-violation'))),
      );
      await expectLater(
        () => call('propose_corrections', {
          'projectId': 'proj-b',
          'actor': 'agent',
          'decisions': [
            {'kind': 'replace', 'lineId': 'l1', 'text': 'Fixed B'},
          ],
        }),
        throwsA(predicate((e) => e.toString().contains('scope-violation'))),
      );
      await expectLater(
        () => call('auto_proofread_project', {
          'projectId': 'proj-b',
          'actor': 'agent',
          'expectedRevision': 2,
        }),
        throwsA(predicate((e) => e.toString().contains('scope-violation'))),
      );
      await expectLater(
        () => call('undo_last_proofread', {
          'projectId': 'proj-b',
          'expectedRevision': 2,
        }),
        throwsA(predicate((e) => e.toString().contains('scope-violation'))),
      );

      // Omitted/empty/whitespace projectId cannot bypass scope lock.
      await expectLater(
        () => call('get_draft', {}),
        throwsA(predicate((e) => e.toString().contains('scope-violation'))),
      );
      await expectLater(
        () => call('search_online_lyrics', {'title': 'Song B'}),
        throwsA(predicate((e) => e.toString().contains('scope-violation'))),
      );
      await expectLater(
        () => call('get_draft', {'projectId': '   '}),
        throwsA(predicate((e) => e.toString().contains('scope-violation'))),
      );

      // Prompt targeting B while locked to A is rejected.
      await expectLater(
        () => tools.prompts().first.handler({'projectId': 'proj-b'}),
        throwsA(predicate((e) => e.toString().contains('scope-violation'))),
      );

      // Deleted active project reports stale state and refuses draft read.
      await repo.deleteProject('proj-a');
      final stale = await call('get_active_project');
      expect(stale['hasActiveProject'], isFalse);
      expect(stale['locked'], isFalse);
      expect(stale['staleProjectId'], 'proj-a');
      await expectLater(
        () => call('get_draft', {'projectId': 'proj-a'}),
        throwsA(
          predicate((e) => e.toString().contains('active-project-missing')),
        ),
      );
    },
  );

  test(
    'rejects in-flight auto_proofread_project write if active project switches mid-request',
    () async {
      final repo = MemoryProjectRepository();
      final p1 = _manifest(
        id: 'proj-a',
        name: 'Song A',
        revision: 1,
        doc: _sampleDoc('Heelo world', 'Second lne'),
      );
      final p2 = _manifest(
        id: 'proj-b',
        name: 'Song B',
        revision: 1,
        doc: _sampleDoc('Other song', 'Line two'),
      );
      await repo.restoreProject(p1);
      await repo.restoreProject(p2);

      var currentActive = ActiveMcpProjectContext.fromManifest(p1);
      final tools = AgentAdjudicationTools(
        repository: repo,
        search: OnlineLyricSearchService(
          sources: [
            _SwitchingSearchSource(
              onSearch: () {
                currentActive = ActiveMcpProjectContext.fromManifest(p2);
              },
            ),
          ],
        ),
        matcher: OnlineLyricMatcher(
          parser: ReferenceLyricTextParser(LocalLyricFileImportService()),
        ),
        proofreadApplier: const ProofreadProposalApplier(),
        activeProjectProvider: () => currentActive,
      );

      Future<Map<String, dynamic>> call(
        String name, [
        Map<String, dynamic> args = const {},
      ]) => tools.tools().firstWhere((t) => t.name == name).handler(args);

      await expectLater(
        () => call('auto_proofread_project', {
          'projectId': 'proj-a',
          'actor': 'agent',
          'expectedRevision': 1,
          'searchOnline': true,
          'apply': true,
        }),
        throwsA(predicate((e) => e.toString().contains('scope-violation'))),
      );

      final persistedA = await repo.getProjectById('proj-a');
      expect(persistedA!.revision, 1);
      expect(persistedA.lyricDocument!.lines.first.text, 'Heelo world');
    },
  );

  test(
    'protects manual edits, enforces revision conflict, and supports undo restore',
    () async {
      final repo = MemoryProjectRepository();
      final baseDoc = _sampleDoc('Manual text', 'Auto wrong text');
      final docWithManual = baseDoc.copyWith(
        metadata: const LyricManualEditMarkerService().persist(baseDoc, const {
          'l1',
        }),
      );
      final project = _manifest(
        id: 'proj-safe',
        name: 'Safe Song',
        revision: 5,
        doc: docWithManual,
      );
      await repo.restoreProject(project);

      final tools = AgentAdjudicationTools(
        repository: repo,
        search: OnlineLyricSearchService(sources: const []),
        matcher: OnlineLyricMatcher(
          parser: ReferenceLyricTextParser(LocalLyricFileImportService()),
        ),
        proofreadApplier: const ProofreadProposalApplier(),
        activeProjectProvider: () =>
            ActiveMcpProjectContext.fromManifest(project),
      );

      Future<Map<String, dynamic>> call(
        String name, [
        Map<String, dynamic> args = const {},
      ]) => tools.tools().firstWhere((t) => t.name == name).handler(args);

      // Propose changes touching both manual row l1 and normal row l2.
      final prop = await call('propose_corrections', {
        'projectId': 'proj-safe',
        'actor': 'agent',
        'decisions': [
          {'kind': 'replace', 'lineId': 'l1', 'text': 'Should not overwrite'},
          {'kind': 'replace', 'lineId': 'l2', 'text': 'Fixed line two'},
        ],
      });
      final proposalId = prop['proposalId'] as String;

      // Wrong expectedRevision is rejected.
      await expectLater(
        () => call('apply_proposal', {
          'projectId': 'proj-safe',
          'proposalId': proposalId,
          'expectedRevision': 4,
        }),
        throwsA(predicate((e) => e.toString().contains('revision-conflict'))),
      );

      // Apply with live expectedRevision succeeds, preserves manual row l1, updates l2.
      final applied = await call('apply_proposal', {
        'projectId': 'proj-safe',
        'proposalId': proposalId,
        'expectedRevision': 5,
      });
      expect(applied['changed'], isTrue);
      final newRev = applied['newRevision'] as int;
      final afterApply = await repo.getProjectById('proj-safe');
      expect(afterApply!.lyricDocument!.lines[0].text, 'Manual text');
      expect(afterApply.lyricDocument!.lines[1].text, 'Fixed line two');

      // Undo with stale revision is rejected.
      await expectLater(
        () => call('undo_last_proofread', {
          'projectId': 'proj-safe',
          'expectedRevision': 5,
        }),
        throwsA(predicate((e) => e.toString().contains('revision-conflict'))),
      );

      // Undo with live revision restores original document.
      final undone = await call('undo_last_proofread', {
        'projectId': 'proj-safe',
        'expectedRevision': newRev,
      });
      expect(undone['restored'], isTrue);
      final afterUndo = await repo.getProjectById('proj-safe');
      expect(afterUndo!.lyricDocument!.lines[0].text, 'Manual text');
      expect(afterUndo.lyricDocument!.lines[1].text, 'Auto wrong text');
    },
  );

  test(
    'AgentMcpService.clearActiveProject guards against clobbering newer project',
    () {
      final service = AgentMcpService(
        repository: MemoryProjectRepository(),
        search: OnlineLyricSearchService(sources: const []),
        matcher: OnlineLyricMatcher(
          parser: ReferenceLyricTextParser(LocalLyricFileImportService()),
        ),
        preferredPort: 0,
      );
      service.setActiveProject(
        const ActiveMcpProjectContext(projectId: 'p2', name: 'New Song'),
      );
      // Late dispose from previous editor p1 must not clear p2.
      service.clearActiveProject('p1');
      expect(service.activeProject?.projectId, 'p2');
      // Matching dispose clears it.
      service.clearActiveProject('p2');
      expect(service.activeProject, isNull);
    },
  );
}
