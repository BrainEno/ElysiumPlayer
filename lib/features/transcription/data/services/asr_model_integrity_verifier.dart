import 'dart:convert';
import 'dart:io';

import 'hugging_face_file_metadata.dart';
import 'resumable_file_download.dart';
import 'runtime_sha256.dart';

/// Verifies managed model files and integrity markers on disk, and manages
/// per-source partial download files and cross-mirror byte carry-over.
class AsrModelIntegrityVerifier {
  final Map<String, List<String>> modelFiles;
  final AsrTransferCancellation transfer;

  const AsrModelIntegrityVerifier({
    required this.modelFiles,
    required this.transfer,
  });

  static bool sameDigest(HuggingFaceFileMetadata a, HuggingFaceFileMetadata b) {
    final digestA = a.sha256;
    final digestB = b.sha256;
    return a.sizeBytes == b.sizeBytes &&
        digestA != null &&
        digestB != null &&
        digestA.toLowerCase() == digestB.toLowerCase();
  }

  static Future<int> partLength(File part) async {
    try {
      return await part.exists() ? await part.length() : 0;
    } on FileSystemException {
      return 0;
    }
  }

  String partialDownloadPath(File target, AsrModelDownloadSource source) {
    // Keep fallback partials separate so a retry cannot resume ModelScope
    // bytes as though they came from Hugging Face, or the reverse.
    return source == AsrModelDownloadSource.modelScope
        ? '${target.path}.modelscope.part'
        : '${target.path}.part';
  }

  /// Moves partial bytes between mirrors when both publish the exact same
  /// SHA-256 digest and size; the final SHA-256 check still guards the
  /// promoted file. Returns the bytes carried over, or 0.
  Future<int> carryPartialAcrossSources({
    required File target,
    required HuggingFaceFileMetadata from,
    required HuggingFaceFileMetadata to,
  }) async {
    if (from.source == to.source || !sameDigest(from, to)) return 0;
    final source = File(partialDownloadPath(target, from.source));
    final destination = File(partialDownloadPath(target, to.source));
    try {
      if (!await source.exists()) return 0;
      final carried = await source.length();
      if (carried <= 0 || carried > to.sizeBytes) return 0;
      final existing = await destination.exists()
          ? await destination.length()
          : 0;
      if (existing >= carried) return 0;
      if (await destination.exists()) await destination.delete();
      await source.rename(destination.path);
      return carried;
    } on FileSystemException {
      return 0;
    }
  }

  Future<bool> verifyLocalModelFile(
    File file,
    HuggingFaceFileMetadata metadata,
  ) async {
    if (!await file.exists()) return false;
    if (await file.length() != metadata.sizeBytes) return false;

    final expectedSha256 = metadata.sha256;
    if (expectedSha256 == null) return true;
    return verifyFileSha256(file, expectedSha256);
  }

  Future<({bool hasIntegrityMarker, String? failedFile})>
  verifyModelMarkerHashes({
    required String path,
    required String modelId,
    void Function(int index, int total, String fileName)? onCheckingFile,
  }) async {
    final files = modelFiles[modelId];
    if (files == null || path.trim().isEmpty) {
      return (hasIntegrityMarker: false, failedFile: '模型文件清单');
    }

    final directory = Directory(path);
    final marker = File(_join(directory.path, ['.lyricforge-model.json']));
    if (!await marker.exists()) {
      return (hasIntegrityMarker: false, failedFile: null);
    }

    try {
      final decoded = jsonDecode(await marker.readAsString());
      if (decoded is! Map<String, dynamic> ||
          decoded['schemaVersion'] != 2 ||
          decoded['modelId'] != modelId ||
          decoded['files'] is! List) {
        return (hasIntegrityMarker: true, failedFile: '完整性记录');
      }

      final entries = (decoded['files'] as List)
          .whereType<Map>()
          .map((entry) => entry.cast<String, Object?>())
          .toList();

      for (var index = 0; index < files.length; index++) {
        transfer.throwIfRequested();
        final fileName = files[index];
        Map<String, Object?>? entry;
        for (final candidate in entries) {
          if (candidate['name'] == fileName) {
            entry = candidate;
            break;
          }
        }
        if (entry == null) {
          return (hasIntegrityMarker: true, failedFile: fileName);
        }

        final metadata = HuggingFaceFileMetadata.fromJson(entry);
        final file = File(_join(directory.path, [fileName]));
        if (!await file.exists() || await file.length() != metadata.sizeBytes) {
          return (hasIntegrityMarker: true, failedFile: fileName);
        }

        final expectedSha256 = metadata.sha256;
        if (expectedSha256 == null) continue;
        onCheckingFile?.call(index, files.length, fileName);
        if (!await verifyFileSha256(file, expectedSha256)) {
          return (hasIntegrityMarker: true, failedFile: fileName);
        }
      }
      return (hasIntegrityMarker: true, failedFile: null);
    } catch (_) {
      if (transfer.isRequested) rethrow;
      return (hasIntegrityMarker: true, failedFile: '完整性记录');
    }
  }

  Future<bool> modelDirectoryComplete(
    String path,
    String modelId, {
    bool requireIntegrityMarker = false,
  }) async {
    if (path.isEmpty) return false;
    final files = modelFiles[modelId];
    if (files == null) return false;

    final directory = Directory(path);
    if (!await directory.exists()) return false;

    for (final fileName in files) {
      final file = File(_join(directory.path, [fileName]));
      if (!await file.exists() || await file.length() == 0) return false;
    }

    final marker = File(_join(directory.path, ['.lyricforge-model.json']));
    if (!await marker.exists()) return !requireIntegrityMarker;

    try {
      final decoded = jsonDecode(await marker.readAsString());
      if (decoded is! Map<String, dynamic> ||
          decoded['schemaVersion'] != 2 ||
          decoded['modelId'] != modelId ||
          decoded['files'] is! List) {
        return false;
      }

      final entries = (decoded['files'] as List)
          .whereType<Map>()
          .map((entry) => entry.cast<String, Object?>())
          .toList();

      for (final fileName in files) {
        Map<String, Object?>? entry;
        for (final candidate in entries) {
          if (candidate['name'] == fileName) {
            entry = candidate;
            break;
          }
        }
        if (entry == null) return false;

        final metadata = HuggingFaceFileMetadata.fromJson(entry);
        final file = File(_join(directory.path, [fileName]));
        if (await file.length() != metadata.sizeBytes) return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  String _join(String base, List<String> parts) {
    var current = base;
    for (final part in parts) {
      if (current.endsWith(Platform.pathSeparator)) {
        current += part;
      } else {
        current += Platform.pathSeparator + part;
      }
    }
    return current;
  }
}
