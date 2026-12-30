import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../domain/services/playlist_cover_storage.dart';

/// Persists user-picked playlist cover images inside app storage so moving or
/// deleting the original download never breaks a playlist's custom artwork.
class FilePlaylistCoverStorage extends PlaylistCoverStorage {
  final Directory? rootDirectory;

  const FilePlaylistCoverStorage({this.rootDirectory});

  static String _join(List<String> parts) {
    final sep = Platform.pathSeparator;
    final cleaned = <String>[];
    for (var i = 0; i < parts.length; i++) {
      var part = parts[i];
      if (part.isEmpty) continue;
      if (i > 0) {
        part = part.replaceFirst(RegExp(r'^[/\\]+'), '');
      }
      if (i < parts.length - 1) {
        part = part.replaceFirst(RegExp(r'[/\\]+$'), '');
      }
      cleaned.add(part);
    }
    return cleaned.join(sep);
  }

  static String _extension(String filePath) {
    final slash = filePath.lastIndexOf(RegExp(r'[/\\]'));
    final name = slash >= 0 ? filePath.substring(slash + 1) : filePath;
    final dot = name.lastIndexOf('.');
    if (dot <= 0) return '';
    return name.substring(dot).toLowerCase();
  }

  static String _normalizeForPrefix(String path) {
    final abs = File(path).absolute.path.replaceAll('\\', '/');
    return Platform.isWindows ? abs.toLowerCase() : abs;
  }

  Future<Directory> _coversDirectory() async {
    final base = rootDirectory ?? await getApplicationSupportDirectory();
    final dir = rootDirectory != null
        ? Directory(_join([base.path, 'playlist_covers']))
        : Directory(
            _join([base.path, 'LyricForge', 'Data', 'playlist_covers']),
          );
    await dir.create(recursive: true);
    return dir;
  }

  /// Copies [sourcePath] into managed cover storage and returns the saved path.
  @override
  Future<String> importCover({
    required String playlistId,
    required String sourcePath,
  }) async {
    final source = File(sourcePath);
    if (!await source.exists()) {
      throw FileSystemException('Cover image does not exist', sourcePath);
    }
    final dir = await _coversDirectory();
    final ext = _extension(sourcePath);
    final safeExt =
        const {'.jpg', '.jpeg', '.png', '.webp', '.bmp', '.gif'}.contains(ext)
        ? ext
        : '.png';
    final safeId = playlistId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final targetPath = _join([
      dir.path,
      '${safeId}_${DateTime.now().microsecondsSinceEpoch}$safeExt',
    ]);
    await source.copy(targetPath);
    return targetPath;
  }

  /// Deletes a previously imported cover if it lives inside managed storage.
  @override
  Future<void> deleteManagedCoverIfOwned(String? coverPath) async {
    final trimmed = coverPath?.trim();
    if (trimmed == null || trimmed.isEmpty) return;
    try {
      final dir = await _coversDirectory();
      final dirPrefix = '${_normalizeForPrefix(dir.path)}/';
      final fileNorm = _normalizeForPrefix(trimmed);
      if (fileNorm.startsWith(dirPrefix)) {
        final file = File(trimmed);
        if (await file.exists()) {
          await file.delete();
        }
      }
    } catch (_) {
      // Best-effort cleanup; never fail a playlist edit over an orphan file.
    }
  }
}
