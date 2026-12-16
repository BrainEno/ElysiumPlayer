import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../../project/domain/models/audio_asset.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../../project/domain/repositories/project_repository.dart';
import '../../domain/models/remote_project.dart';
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
    // Fetched up front so take bytes count into the progress total; a
    // desktop without the takes endpoints answers 404 and yields none.
    final takes = await client.fetchProjectTakes(projectId);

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
    for (final take in takes) {
      for (final file in take.files) {
        totalBytes += file.byteLength;
      }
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

    await _importTakes(
      projectId: projectId,
      takes: takes,
      destination: destination,
      asset: manifest.audioAsset,
      onProgress: onProgress,
      completedBytes: completedBytes,
      totalBytes: totalBytes,
    );

    return restorer.restoreProject(manifest);
  }

  /// Downloads every KTV recording take into
  /// `<projectDirectory>/recordings/<take>/` and rewrites its `session.json`
  /// onto the local files: take-local paths become `<takeDir>/<file>` and
  /// `backingPath` is rebuilt from the imported audio asset through
  /// `AudioAsset.getPathForSource`. This is exactly the shape
  /// `FileKtvTakeHistoryStore` validates (voice.wav next to session.json,
  /// optional mix.wav), so imported takes appear in the take history.
  Future<void> _importTakes({
    required String projectId,
    required List<RemoteProjectTake> takes,
    required Directory destination,
    required AudioAsset? asset,
    required TransferProgressCallback? onProgress,
    required int completedBytes,
    required int totalBytes,
  }) async {
    if (takes.isEmpty) return;

    final recordings = Directory(
      '${destination.path}${Platform.pathSeparator}recordings',
    );
    await recordings.create(recursive: true);

    var doneBytes = completedBytes;
    for (final take in takes) {
      final takeDir = Directory(
        '${recordings.path}${Platform.pathSeparator}${take.name}',
      );
      await takeDir.create(recursive: true);
      for (final file in take.files) {
        final path = '${takeDir.path}${Platform.pathSeparator}${file.name}';
        final baseBytes = doneBytes;
        await client.downloadProjectTakeFile(
          projectId: projectId,
          takeName: take.name,
          fileName: file.name,
          destinationPath: path,
          onProgress: onProgress == null
              ? null
              : (bytes, total) => onProgress(baseBytes + bytes, totalBytes),
        );
        doneBytes += file.byteLength;
      }
      await _rewriteTakeSession(
        File('${takeDir.path}${Platform.pathSeparator}session.json'),
        takeDir,
        asset,
      );
    }
  }

  Future<void> _rewriteTakeSession(
    File sessionFile,
    Directory takeDir,
    AudioAsset? asset,
  ) async {
    if (!await sessionFile.exists()) return;
    try {
      final decoded = jsonDecode(await sessionFile.readAsString());
      if (decoded is! Map<String, dynamic>) return;
      final json = Map<String, dynamic>.of(decoded);
      for (final key in const [
        'micStemPath',
        'manifestPath',
        'mixedOutputPath',
      ]) {
        final value = json[key];
        if (value is String && value.isNotEmpty) {
          json[key] =
              '${takeDir.path}${Platform.pathSeparator}${_baseName(value)}';
        }
      }
      final sourceName = json['backingSource'];
      final source = sourceName is String
          ? AudioSourceType.values.asNameMap()[sourceName]
          : null;
      final backingPath = source == null
          ? null
          : asset?.getPathForSource(source);
      json['backingPath'] = backingPath ?? '';
      await sessionFile.writeAsString(jsonEncode(json));
    } catch (_) {
      // An unreadable session.json stays as downloaded (already path-free);
      // the take history store skips what it cannot validate.
    }
  }

  String _baseName(String path) {
    return path.substring(path.lastIndexOf(RegExp(r'[\\/]')) + 1);
  }

  Future<Directory> _defaultRoot() async {
    final documents = await getApplicationDocumentsDirectory();
    return Directory(
      '${documents.path}${Platform.pathSeparator}imported_projects',
    );
  }
}
