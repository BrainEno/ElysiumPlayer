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
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';

void main() {
  test(
    'get_active_project and list_projects prioritize active project and lock prompt',
    () async {
      final repo = MemoryProjectRepository();
      final first = ProjectManifest(
        id: 'p1',
        name: 'Previous Song',
        artist: 'Old Band',
        createdAt: DateTime.utc(2026, 4, 1),
        updatedAt: DateTime.utc(2026, 4, 1),
        revision: 1,
        status: ProjectStatus.editing,
        currentStage: ProcessingStage.lyricsEdited,
        audioAsset: const AudioAsset(
          originalPath: r'E:\Music\01_Previous_Song.mp3',
          format: 'mp3',
        ),
      );
      final second = ProjectManifest(
        id: 'p2',
        name: 'Moonlight Sonata',
        artist: 'Beethoven',
        createdAt: DateTime.utc(2026, 4, 2),
        updatedAt: DateTime.utc(2026, 4, 2),
        revision: 3,
        status: ProjectStatus.editing,
        currentStage: ProcessingStage.lyricsEdited,
        audioAsset: const AudioAsset(
          originalPath: r'E:\Music\02_Moonlight_Sonata.flac',
          format: 'flac',
        ),
        projectDirectory: r'D:\Projects\moonlight_proj',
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
      expect(emptyActive['project'], isNull);

      // Lock active project to p2.
      currentActive = ActiveMcpProjectContext.fromManifest(second);
      final activeRes = await callScoped('get_active_project');
      expect(activeRes['hasActiveProject'], isTrue);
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
