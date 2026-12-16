import 'dart:io';

import '../../../project/domain/models/project_manifest.dart';
import '../../../project/domain/repositories/project_repository.dart';
import '../../domain/models/shared_project_package.dart';
import '../../domain/models/shared_project_summary.dart';
import '../../domain/services/project_share_catalog.dart';

/// Serves the desktop's KTV projects over a Media Hub session from the same
/// persistent [ProjectRepository] the rest of the app saves to (Slice F of
/// the Media Hub plan).
///
/// The exported manifest is sanitized: absolute file paths never leave the
/// machine. Path-carrying entries are dropped from `projectDirectory`, the
/// audio asset and `metadata` (any key ending in `path`, plus the take
/// recording keys); the files themselves travel as named components.
class LocalProjectShareCatalog implements ProjectShareCatalog {
  final ProjectRepository projectRepository;

  const LocalProjectShareCatalog({required this.projectRepository});

  @override
  Future<List<SharedProjectSummary>> listProjects() async {
    final projects = await projectRepository.getAllProjects();
    final summaries = <SharedProjectSummary>[];
    for (final project in projects) {
      summaries.add((await _packageFor(project)).summary);
    }
    return summaries;
  }

  @override
  Future<SharedProjectPackage?> packageFor(String id) async {
    final project = await projectRepository.getProjectById(id);
    if (project == null) return null;
    return _packageFor(project);
  }

  Future<SharedProjectPackage> _packageFor(ProjectManifest project) async {
    final asset = project.audioAsset;
    final candidates = <String, String?>{
      ProjectShareComponentKind.original: asset?.originalPath,
      ProjectShareComponentKind.normalized: asset?.normalizedPath,
      ProjectShareComponentKind.instrumental: asset?.instrumentalPath,
      ProjectShareComponentKind.vocals: asset?.vocalPath,
      ProjectShareComponentKind.cover: asset?.thumbnailPath,
    };

    final files = <String, SharedProjectFile>{};
    for (final entry in candidates.entries) {
      final path = entry.value?.trim();
      if (path == null || path.isEmpty) continue;
      final file = File(path);
      if (!await file.exists()) continue;
      files[entry.key] = SharedProjectFile(
        kind: entry.key,
        localPath: path,
        format: _formatOf(path),
        byteLength: await file.length(),
      );
    }

    final summary = SharedProjectSummary(
      id: project.id,
      name: project.name,
      artist: _nonEmpty(project.artist),
      updatedAt: project.updatedAt,
      lyricLineCount: project.lyricDocument?.lines.length ?? 0,
      components: {
        for (final file in files.values)
          file.kind: SharedProjectComponent(
            kind: file.kind,
            format: file.format,
            byteLength: file.byteLength,
          ),
      },
    );

    return SharedProjectPackage(
      summary: summary,
      manifestJson: _sanitizedManifestJson(project),
      lyricsJson: project.lyricDocument?.toJson() ?? <String, dynamic>{},
      files: files,
    );
  }

  Map<String, dynamic> _sanitizedManifestJson(ProjectManifest project) {
    final json = Map<String, dynamic>.of(project.toJson());
    json.remove('projectDirectory');

    final asset = project.audioAsset;
    if (asset == null) {
      json['audioAsset'] = null;
    } else {
      final assetJson = Map<String, dynamic>.of(asset.toJson());
      assetJson
        ..remove('originalPath')
        ..remove('normalizedPath')
        ..remove('vocalPath')
        ..remove('instrumentalPath')
        ..remove('thumbnailPath');
      json['audioAsset'] = assetJson;
    }

    json['metadata'] = _sanitizeMetadata(project.metadata);
    return json;
  }

  /// Deep-copies [metadata], dropping entries that carry local file paths:
  /// any key ending in `path` (case-insensitive) plus the take recording
  /// keys `recording` and `takeDirectory`.
  Map<String, dynamic> _sanitizeMetadata(Map<String, dynamic> metadata) {
    final result = <String, dynamic>{};
    for (final entry in metadata.entries) {
      if (_isPathKey(entry.key)) continue;
      result[entry.key] = _sanitizeValue(entry.value);
    }
    return result;
  }

  Object? _sanitizeValue(Object? value) {
    if (value is Map) {
      final result = <String, dynamic>{};
      for (final entry in value.entries) {
        final key = entry.key.toString();
        if (_isPathKey(key)) continue;
        result[key] = _sanitizeValue(entry.value);
      }
      return result;
    }
    if (value is List) {
      return [for (final element in value) _sanitizeValue(element)];
    }
    return value;
  }

  bool _isPathKey(String key) {
    final lower = key.toLowerCase();
    return lower.endsWith('path') ||
        key == 'recording' ||
        key == 'takeDirectory';
  }

  String _formatOf(String path) {
    final dot = path.lastIndexOf('.');
    final slash = path.lastIndexOf(RegExp(r'[\\/]'));
    if (dot <= slash || dot == path.length - 1) return 'bin';
    return path.substring(dot + 1).toLowerCase();
  }

  String? _nonEmpty(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}
