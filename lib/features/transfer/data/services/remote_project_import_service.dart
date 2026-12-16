import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../../project/domain/models/project_manifest.dart';
import '../../../project/domain/repositories/project_repository.dart';
import '../../domain/models/shared_project_summary.dart';
import '../../domain/services/media_hub_client_service.dart';
import '../../domain/services/project_import_service.dart';

/// Downloads one remote KTV project offered by a Media Hub session into
/// local storage and restores it through [ProjectRecordRestorer] (Slice F
/// of the Media Hub plan).
///
/// The project keeps its id, dates and lyrics exactly as the desktop had
/// them; binary components land in `imported_projects/<id>/`. A project
/// whose original audio was not transferable is imported as a lyrics-only
/// project (its audio asset is dropped). Restoring a project whose id
/// already exists throws [ProjectRepositoryException] — imports never
/// overwrite local work.
class RemoteProjectImportService implements ProjectImportService {
  final MediaHubClientService client;
  final ProjectRecordRestorer restorer;

  /// Where imported project directories are created; defaults to
  /// `<app documents>/imported_projects`.
  final Directory? destinationRoot;

  const RemoteProjectImportService({
    required this.client,
    required this.restorer,
    this.destinationRoot,
  });

  static const Map<String, String> _assetPathKeys = {
    ProjectShareComponentKind.original: 'originalPath',
    ProjectShareComponentKind.normalized: 'normalizedPath',
    ProjectShareComponentKind.instrumental: 'instrumentalPath',
    ProjectShareComponentKind.vocals: 'vocalPath',
    ProjectShareComponentKind.cover: 'thumbnailPath',
  };

  @override
  Future<ProjectManifest> importProject({
    required String projectId,
    TransferProgressCallback? onProgress,
  }) async {
    final detail = await client.fetchProject(projectId);
    final components = detail.project.components;

    final root = destinationRoot ?? await _defaultRoot();
    final destination = Directory(
      '${root.path}${Platform.pathSeparator}$projectId',
    );
    if (await destination.exists()) {
      await destination.delete(recursive: true);
    }
    await destination.create(recursive: true);

    var totalBytes = 0;
    for (final component in components.values) {
      totalBytes += component.byteLength;
    }

    final writtenPaths = <String, String>{};
    var completedBytes = 0;
    for (final kind in ProjectShareComponentKind.all) {
      final component = components[kind];
      if (component == null) continue;
      final format = component.format.trim().isEmpty
          ? 'bin'
          : component.format.trim();
      final path = '${destination.path}${Platform.pathSeparator}$kind.$format';
      final baseBytes = completedBytes;
      await client.downloadProjectComponent(
        projectId: projectId,
        kind: kind,
        destinationPath: path,
        onProgress: onProgress == null
            ? null
            : (bytes, total) => onProgress(baseBytes + bytes, totalBytes),
      );
      completedBytes += component.byteLength;
      writtenPaths[kind] = path;
    }

    final manifestJson = Map<String, dynamic>.of(detail.manifestJson);
    final rawAsset = manifestJson['audioAsset'];
    if (rawAsset is Map &&
        writtenPaths.containsKey(ProjectShareComponentKind.original)) {
      final assetJson = Map<String, dynamic>.of(
        rawAsset.cast<String, dynamic>(),
      );
      _assetPathKeys.forEach((kind, key) {
        final path = writtenPaths[kind];
        if (path != null) {
          assetJson[key] = path;
        }
      });
      manifestJson['audioAsset'] = assetJson;
    } else {
      // Without its original audio the project cannot play; import what
      // still transfers (lyrics) as a lyrics-only project.
      manifestJson['audioAsset'] = null;
    }
    manifestJson['projectDirectory'] = destination.path;

    final manifest = ProjectManifest.fromJson(manifestJson);
    return restorer.restoreProject(manifest);
  }

  Future<Directory> _defaultRoot() async {
    final documents = await getApplicationDocumentsDirectory();
    return Directory(
      '${documents.path}${Platform.pathSeparator}imported_projects',
    );
  }
}
