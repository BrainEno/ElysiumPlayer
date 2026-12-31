import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../domain/services/playlist_cover_storage.dart';

/// Persists user-picked playlist cover images inside app storage so moving or
/// deleting the original download never breaks a playlist's custom artwork.
class FilePlaylistCoverStorage extends PlaylistCoverStorage {
  final Directory? rootDirectory;

  static int _importSequence = 0;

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
    final normalized = Uri.file(
      File(path).absolute.path,
      windows: Platform.isWindows,
    ).toFilePath(windows: Platform.isWindows).replaceAll('\\', '/');
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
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

  /// Copies [sourcePath] into managed cover storage atomically and returns the
  /// saved path.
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
    final seq = ++_importSequence;
    final targetPath = _join([
      dir.path,
      '${safeId}_${DateTime.now().microsecondsSinceEpoch}_$seq$safeExt',
    ]);
    final partFile = File('$targetPath.part');
    try {
      await source.copy(partFile.path);
      final targetFile = File(targetPath);
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await partFile.rename(targetPath);
      return targetPath;
    } catch (_) {
      try {
        if (await partFile.exists()) {
          await partFile.delete();
        }
      } catch (_) {
        // Best-effort cleanup of incomplete .part file; preserve the original copy/rename error.
      }
      rethrow;
    }
  }

  /// Deletes a previously imported cover if and only if it lives inside managed
  /// storage (rejecting path traversal and symlinks pointing outside).
  @override
  Future<void> deleteManagedCoverIfOwned(String? coverPath) async {
    final trimmed = coverPath?.trim();
    if (trimmed == null || trimmed.isEmpty) return;
    try {
      final dir = await _coversDirectory();
      if (!await dir.exists()) return;
      final canonicalDir = await dir.resolveSymbolicLinks();
      final dirPrefix = '${_normalizeForPrefix(canonicalDir)}/';
      final file = File(trimmed);
      // Never follow a symlink out of the managed directory.
      if (await FileSystemEntity.isLink(trimmed)) return;
      if (!await file.exists()) return;
      final canonicalFile = await file.resolveSymbolicLinks();
      final fileNorm = _normalizeForPrefix(canonicalFile);
      if (fileNorm.startsWith(dirPrefix)) {
        await file.delete();
      }
    } catch (_) {
      // Best-effort cleanup; never fail a playlist edit over an orphan file.
    }
  }
}
