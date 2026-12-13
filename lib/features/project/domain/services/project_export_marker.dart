import '../models/project_manifest.dart';
import '../repositories/project_repository.dart';

/// Records the production pipeline's 导出 milestone (D-089).
///
/// Before this marker existed, an export was only a save-file dialog and a
/// SnackBar: [ProcessingStage.exported] had no writer anywhere in the app,
/// so the 制作进度 card's last step never left 未开始 and the dashboard's
/// 已导出 label was unreachable.
///
/// The stage only advances from [ProcessingStage.lyricsEdited] or later.
/// The step card reads a later stage as proof of every earlier one, so
/// exporting an untouched draft must not paint the 歌词校对 step as done.
class ProjectExportMarker {
  ProjectExportMarker(this._projects);

  final ProjectRepository _projects;

  /// Marks [project] exported and returns the saved manifest, or null when
  /// the export does not complete the pipeline: the project is still below
  /// [ProcessingStage.lyricsEdited] (a plain draft export) or it already
  /// carries the exported stage (no rewrite needed).
  ///
  /// Throws [ProjectUpdateConflictException] when another write landed
  /// first, and rethrows other repository failures.
  Future<ProjectManifest?> markExported(ProjectManifest project) async {
    if (!qualifiesForExported(project)) return null;
    final fresh = await _projects.getProjectById(project.id) ?? project;
    if (fresh.currentStage == ProcessingStage.exported) return fresh;
    if (!qualifiesForExported(fresh)) return null;
    return _projects.updateProjectIfUnchanged(
      fresh.copyWith(currentStage: ProcessingStage.exported),
      expectedRevision: fresh.revision,
    );
  }

  /// Whether exporting [project] may complete the production pipeline: its
  /// stage already reached 歌词校对.
  static bool qualifiesForExported(ProjectManifest project) =>
      project.currentStage.index >= ProcessingStage.lyricsEdited.index;
}
