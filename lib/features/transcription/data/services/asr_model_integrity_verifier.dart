import 'dart:convert';
import 'dart:io';

import 'hugging_face_file_metadata.dart';
import 'resumable_file_download.dart';
import 'runtime_sha256.dart';

/// Granular integrity outcome for one local model file so callers never
/// conflate file existence or size matching with cryptographic SHA-256 proof.
enum ModelFileVerificationStatus {
  missing,
  sizeMismatch,
  sha256Mismatch,
  sizeOnlyVerified,
  sha256Verified,
}

class ModelFileVerificationResult {
  final ModelFileVerificationStatus status;
  final int? actualSizeBytes;
  final int expectedSizeBytes;
  final String? expectedSha256;

  const ModelFileVerificationResult({
    required this.status,
    required this.expectedSizeBytes,
    this.actualSizeBytes,
    this.expectedSha256,
  });

  bool get exists => status != ModelFileVerificationStatus.missing;
  bool get sizeMatched =>
      status == ModelFileVerificationStatus.sizeOnlyVerified ||
      status == ModelFileVerificationStatus.sha256Verified ||
      status == ModelFileVerificationStatus.sha256Mismatch;
  bool get sha256Verified =>
      status == ModelFileVerificationStatus.sha256Verified;
  bool get isReusable =>
      status == ModelFileVerificationStatus.sha256Verified ||
      status == ModelFileVerificationStatus.sizeOnlyVerified;
  bool get hasTrustedSha256 => expectedSha256 != null;
}

class ModelMarkerVerificationResult {
  final bool hasIntegrityMarker;
  final String? failedFile;
  final int sha256VerifiedCount;
  final int sizeOnlyCount;
  final List<String> missingSha256Files;

  const ModelMarkerVerificationResult({
    required this.hasIntegrityMarker,
    required this.failedFile,
    this.sha256VerifiedCount = 0,
    this.sizeOnlyCount = 0,
    this.missingSha256Files = const [],
  });

  bool get allFilesSha256Verified =>
      hasIntegrityMarker &&
      failedFile == null &&
      sizeOnlyCount == 0 &&
      sha256VerifiedCount > 0;

  bool get hasUnverifiedSha256Files => sizeOnlyCount > 0;
}

/// Verifies managed model files and integrity markers on disk, and manages
/// per-source partial download files and cross-mirror byte carry-over.
class AsrModelIntegrityVerifier {
  static final RegExp _sha256Pattern = RegExp(r'^[0-9a-fA-F]{64}$');

  final Map<String, List<String>> modelFiles;
  final AsrTransferCancellation transfer;

  const AsrModelIntegrityVerifier({
    required this.modelFiles,
    required this.transfer,
  });

  static bool isTrustedSha256(String? value) {
    if (value == null) return false;
    return _sha256Pattern.hasMatch(value.trim());
  }

  static bool sameDigest(HuggingFaceFileMetadata a, HuggingFaceFileMetadata b) {
    final digestA = a.sha256?.trim();
    final digestB = b.sha256?.trim();
    return a.sizeBytes == b.sizeBytes &&
        isTrustedSha256(digestA) &&
        isTrustedSha256(digestB) &&
        digestA!.toLowerCase() == digestB!.toLowerCase();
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
  /// trustworthy SHA-256 digest and size; the final SHA-256 check still guards
  /// the promoted file. Uses backup-and-rollback so a Windows rename failure
  /// never destroys existing partial data. Returns the bytes carried over, or 0.
  Future<int> carryPartialAcrossSources({
    required File target,
    required HuggingFaceFileMetadata from,
    required HuggingFaceFileMetadata to,
  }) async {
    if (from.source == to.source || !sameDigest(from, to)) return 0;
    final source = File(partialDownloadPath(target, from.source));
    final destination = File(partialDownloadPath(target, to.source));
    final backup = File('${destination.path}.carry-backup');
    var backedUp = false;
    try {
      if (!await source.exists()) return 0;
      final carried = await source.length();
      if (carried <= 0 || carried > to.sizeBytes) return 0;
      final existing = await destination.exists()
          ? await destination.length()
          : 0;
      if (existing >= carried) return 0;
      if (await destination.exists()) {
        if (await backup.exists()) await backup.delete();
        await destination.rename(backup.path);
        backedUp = true;
      }
      await source.rename(destination.path);
      if (backedUp && await backup.exists()) {
        try {
          await backup.delete();
        } on FileSystemException {
          // Best-effort cleanup after destination is already safely in place.
        }
      }
      return carried;
    } on FileSystemException {
      if (backedUp && await backup.exists() && !await destination.exists()) {
        try {
          await backup.rename(destination.path);
        } on FileSystemException {
          // Preserve backup on disk if restore also fails.
        }
      }
      return 0;
    }
  }

  Future<ModelFileVerificationResult> inspectLocalModelFile(
    File file,
    HuggingFaceFileMetadata metadata,
  ) async {
    transfer.throwIfRequested();
    final expectedSha256 = isTrustedSha256(metadata.sha256)
        ? metadata.sha256!.trim().toLowerCase()
        : null;
    if (!await file.exists()) {
      return ModelFileVerificationResult(
        status: ModelFileVerificationStatus.missing,
        expectedSizeBytes: metadata.sizeBytes,
        expectedSha256: expectedSha256,
      );
    }

    final actualSize = await file.length();
    if (actualSize != metadata.sizeBytes) {
      return ModelFileVerificationResult(
        status: ModelFileVerificationStatus.sizeMismatch,
        actualSizeBytes: actualSize,
        expectedSizeBytes: metadata.sizeBytes,
        expectedSha256: expectedSha256,
      );
    }

    if (expectedSha256 == null) {
      return ModelFileVerificationResult(
        status: ModelFileVerificationStatus.sizeOnlyVerified,
        actualSizeBytes: actualSize,
        expectedSizeBytes: metadata.sizeBytes,
      );
    }

    final valid = await verifyFileSha256(
      file,
      expectedSha256,
      checkCancelled: transfer.throwIfRequested,
    );
    return ModelFileVerificationResult(
      status: valid
          ? ModelFileVerificationStatus.sha256Verified
          : ModelFileVerificationStatus.sha256Mismatch,
      actualSizeBytes: actualSize,
      expectedSizeBytes: metadata.sizeBytes,
      expectedSha256: expectedSha256,
    );
  }

  Future<bool> verifyLocalModelFile(
    File file,
    HuggingFaceFileMetadata metadata, {
    bool requireSha256 = false,
  }) async {
    final result = await inspectLocalModelFile(file, metadata);
    return requireSha256 ? result.sha256Verified : result.isReusable;
  }

  Future<ModelMarkerVerificationResult> verifyModelMarkerHashes({
    required String path,
    required String modelId,
    void Function(int index, int total, String fileName)? onCheckingFile,
  }) async {
    final files = modelFiles[modelId];
    if (files == null || path.trim().isEmpty) {
      return const ModelMarkerVerificationResult(
        hasIntegrityMarker: false,
        failedFile: '模型文件清单',
      );
    }

    final directory = Directory(path);
    final marker = File(_join(directory.path, ['.lyricforge-model.json']));
    if (!await marker.exists()) {
      return const ModelMarkerVerificationResult(
        hasIntegrityMarker: false,
        failedFile: null,
      );
    }

    try {
      final decoded = jsonDecode(await marker.readAsString());
      if (decoded is! Map<String, dynamic> ||
          decoded['schemaVersion'] != 2 ||
          decoded['modelId'] != modelId ||
          decoded['files'] is! List) {
        return const ModelMarkerVerificationResult(
          hasIntegrityMarker: true,
          failedFile: '完整性记录',
        );
      }

      final entries = (decoded['files'] as List)
          .whereType<Map>()
          .map((entry) => entry.cast<String, Object?>())
          .toList();

      var sha256VerifiedCount = 0;
      var sizeOnlyCount = 0;
      final missingSha256Files = <String>[];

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
          return ModelMarkerVerificationResult(
            hasIntegrityMarker: true,
            failedFile: fileName,
            sha256VerifiedCount: sha256VerifiedCount,
            sizeOnlyCount: sizeOnlyCount,
            missingSha256Files: List.unmodifiable(missingSha256Files),
          );
        }

        final metadata = HuggingFaceFileMetadata.fromJson(entry);
        final file = File(_join(directory.path, [fileName]));
        if (!await file.exists() || await file.length() != metadata.sizeBytes) {
          return ModelMarkerVerificationResult(
            hasIntegrityMarker: true,
            failedFile: fileName,
            sha256VerifiedCount: sha256VerifiedCount,
            sizeOnlyCount: sizeOnlyCount,
            missingSha256Files: List.unmodifiable(missingSha256Files),
          );
        }

        final expectedSha256 = metadata.sha256;
        if (expectedSha256 == null) {
          sizeOnlyCount++;
          missingSha256Files.add(fileName);
          continue;
        }
        onCheckingFile?.call(index, files.length, fileName);
        if (!await verifyFileSha256(
          file,
          expectedSha256,
          checkCancelled: transfer.throwIfRequested,
        )) {
          return ModelMarkerVerificationResult(
            hasIntegrityMarker: true,
            failedFile: fileName,
            sha256VerifiedCount: sha256VerifiedCount,
            sizeOnlyCount: sizeOnlyCount,
            missingSha256Files: List.unmodifiable(missingSha256Files),
          );
        }
        sha256VerifiedCount++;
      }
      return ModelMarkerVerificationResult(
        hasIntegrityMarker: true,
        failedFile: null,
        sha256VerifiedCount: sha256VerifiedCount,
        sizeOnlyCount: sizeOnlyCount,
        missingSha256Files: List.unmodifiable(missingSha256Files),
      );
    } catch (_) {
      if (transfer.isRequested) rethrow;
      return const ModelMarkerVerificationResult(
        hasIntegrityMarker: true,
        failedFile: '完整性记录',
      );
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
