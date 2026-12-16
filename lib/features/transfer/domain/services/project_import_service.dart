import '../../../project/domain/models/project_manifest.dart';
import 'media_hub_client_service.dart';

/// Imports one KTV project offered by a connected Media Hub session into
/// the local project list (Slice F of the Media Hub plan).
abstract class ProjectImportService {
  /// Downloads every transferable component of [projectId] and restores the
  /// project locally. Throws [ProjectRepositoryException]-shaped failures
  /// (via the restoring repository) when the id already exists locally —
  /// imports never overwrite local work.
  Future<ProjectManifest> importProject({
    required String projectId,
    TransferProgressCallback? onProgress,
  });
}
