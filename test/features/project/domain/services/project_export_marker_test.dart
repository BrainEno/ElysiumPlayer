import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';
import 'package:lyric_forge_ktv/features/project/domain/repositories/project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/services/project_export_marker.dart';

ProjectManifest _manifest({required ProcessingStage stage}) => ProjectManifest(
  id: 'project',
  name: '夜航',
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
  currentStage: stage,
  lyricDocument: const LyricDocument(
    language: 'zh',
    lines: [
      LyricLine(
        text: '夜航',
        startTime: Duration.zero,
        endTime: Duration(seconds: 2),
      ),
    ],
  ),
);

/// A repository whose first read lets another write land before the
/// marker's guarded write, so the marker meets a revision conflict.
class _RacingRepository extends MemoryProjectRepository {
  bool raced = false;

  @override
  Future<ProjectManifest?> getProjectById(String id) async {
    final project = await super.getProjectById(id);
    if (project != null && !raced) {
      raced = true;
      await updateProject(project.copyWith(name: '并发改动'));
    }
    return project;
  }
}

void main() {
  group('ProjectExportMarker (D-089)', () {
    test('a proofread project advances to exported', () async {
      final repository = MemoryProjectRepository();
      await repository.restoreProject(
        _manifest(stage: ProcessingStage.lyricsEdited),
      );
      final marker = ProjectExportMarker(repository);

      final updated = await marker.markExported(
        _manifest(stage: ProcessingStage.lyricsEdited),
      );

      expect(updated, isNotNull);
      expect(updated!.currentStage, ProcessingStage.exported);
      expect(updated.revision, 1);
      final saved = await repository.getProjectById('project');
      expect(saved!.currentStage, ProcessingStage.exported);
    });

    test('a draft export leaves the pipeline untouched', () async {
      final repository = MemoryProjectRepository();
      await repository.restoreProject(
        _manifest(stage: ProcessingStage.transcriptionComplete),
      );
      final marker = ProjectExportMarker(repository);

      final updated = await marker.markExported(
        _manifest(stage: ProcessingStage.transcriptionComplete),
      );

      expect(updated, isNull);
      final saved = await repository.getProjectById('project');
      expect(saved!.currentStage, ProcessingStage.transcriptionComplete);
      expect(saved.revision, 0);
    });

    test('an already exported project is not rewritten', () async {
      final repository = MemoryProjectRepository();
      await repository.restoreProject(
        _manifest(stage: ProcessingStage.exported),
      );
      final marker = ProjectExportMarker(repository);

      final updated = await marker.markExported(
        _manifest(stage: ProcessingStage.exported),
      );

      expect(updated, isNotNull);
      expect(updated!.currentStage, ProcessingStage.exported);
      expect(updated.revision, 0);
    });

    test('a concurrent write surfaces as a conflict', () async {
      final repository = _RacingRepository();
      await repository.restoreProject(
        _manifest(stage: ProcessingStage.lyricsEdited),
      );
      final marker = ProjectExportMarker(repository);

      await expectLater(
        marker.markExported(_manifest(stage: ProcessingStage.lyricsEdited)),
        throwsA(isA<ProjectUpdateConflictException>()),
      );
    });

    test('qualification: only a proofread project completes the step', () {
      expect(
        ProjectExportMarker.qualifiesForExported(
          _manifest(stage: ProcessingStage.lyricsEdited),
        ),
        isTrue,
      );
      expect(
        ProjectExportMarker.qualifiesForExported(
          _manifest(stage: ProcessingStage.transcriptionComplete),
        ),
        isFalse,
      );
    });
  });
}
