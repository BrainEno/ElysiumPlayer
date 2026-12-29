import 'dart:io';

import '../../domain/models/transcription_models.dart';
import '../../domain/services/asr_runtime_manager.dart';
import 'asr_model_integrity_verifier.dart';
import 'asr_model_metadata_client.dart';
import 'resumable_file_download.dart';
import 'hugging_face_file_metadata.dart';

typedef AsrModelDownloadMessageCallback =
    void Function(
      String message, {
      AsrRuntimeInstallPhase? phase,
      int? downloadedBytes,
      int? totalBytes,
      double? bytesPerSecond,
      Duration? estimatedRemaining,
    });

/// Handles single-file resumable downloads, cross-mirror partial selection,
/// and Hugging Face -> ModelScope fallback with strict SHA-256 verification
/// for managed ASR models (#462 Batch 2).
class AsrModelFileDownloader {
  final AsrModelMetadataClient metadataClient;
  final AsrModelIntegrityVerifier integrityVerifier;
  final ResumableFileDownload downloader;
  final AsrTransferCancellation transfer;
  final AsrModelDownloadEndpoints downloadEndpoints;

  const AsrModelFileDownloader({
    required this.metadataClient,
    required this.integrityVerifier,
    required this.downloader,
    required this.transfer,
    required this.downloadEndpoints,
  });

  /// Starts on the mirror that already holds the longer verified part file.
  Future<HuggingFaceFileMetadata> preferSourceWithLongerPartial({
    required File target,
    required String modelId,
    required String fileName,
    required HuggingFaceFileMetadata metadata,
    required String proxyOverride,
    required AsrModelDownloadMessageCallback onMessage,
  }) async {
    if (metadata.source != AsrModelDownloadSource.huggingFace ||
        metadata.sha256 == null) {
      return metadata;
    }
    final own = await AsrModelIntegrityVerifier.partLength(
      File(integrityVerifier.partialDownloadPath(target, metadata.source)),
    );
    final other = await AsrModelIntegrityVerifier.partLength(
      File(
        integrityVerifier.partialDownloadPath(
          target,
          AsrModelDownloadSource.modelScope,
        ),
      ),
    );
    if (other <= own || other > metadata.sizeBytes) return metadata;
    try {
      final mirror = await metadataClient.fetchModelScopeFileMetadata(
        modelId: modelId,
        fileName: fileName,
        proxyOverride: proxyOverride,
      );
      if (!AsrModelIntegrityVerifier.sameDigest(metadata, mirror)) {
        return metadata;
      }
      onMessage(
        '发现 ModelScope 备用源的 $fileName 断点（${formatDownloadBytes(other)}），'
        '将从断点继续下载',
        phase: AsrRuntimeInstallPhase.downloading,
        downloadedBytes: other,
        totalBytes: metadata.sizeBytes,
      );
      return mirror;
    } catch (_) {
      transfer.throwIfRequested();
      return metadata;
    }
  }

  /// Downloads [fileName] using [initialMetadata], automatically falling back
  /// from Hugging Face to ModelScope while preserving compatible partial bytes.
  /// Returns the metadata actually used to verify and promote the file.
  Future<HuggingFaceFileMetadata> downloadWithMirrorFallback({
    required String modelId,
    required String modelLabel,
    required String fileName,
    required File target,
    required HuggingFaceFileMetadata initialMetadata,
    required String proxyOverride,
    required void Function(DownloadProgress progress) onProgress,
    required void Function(DownloadRetry retry) onRetry,
    required AsrModelDownloadMessageCallback onMessage,
  }) async {
    try {
      await downloadModelFile(
        modelId: modelId,
        modelLabel: modelLabel,
        fileName: fileName,
        target: target,
        metadata: initialMetadata,
        proxyOverride: proxyOverride,
        onProgress: onProgress,
        onRetry: onRetry,
      );
      return initialMetadata;
    } catch (downloadError) {
      transfer.throwIfRequested();
      if (initialMetadata.source != AsrModelDownloadSource.huggingFace) {
        throw TranscriptionException(
          'ModelScope 官方备用源下载 $modelLabel 失败',
          details: '$fileName: $downloadError',
        );
      }

      try {
        onMessage('Hugging Face 下载失败，正在查询官方 ModelScope 备用源：$downloadError');
        final fallbackMetadata = await metadataClient
            .fetchModelScopeFileMetadata(
              modelId: modelId,
              fileName: fileName,
              proxyOverride: proxyOverride,
            );
        final contentCompatible = initialMetadata.isContentCompatibleWith(
          fallbackMetadata,
        );
        final huggingFacePartial = File(
          integrityVerifier.partialDownloadPath(
            target,
            AsrModelDownloadSource.huggingFace,
          ),
        );
        String message;
        if (!contentCompatible) {
          if (await huggingFacePartial.exists()) {
            await huggingFacePartial.delete();
          }
          message =
              'Hugging Face 与 ModelScope 的 $fileName 元数据不同；已清理 Hugging Face 临时分片，将从 ModelScope 完整下载并按 SHA-256 校验';
        } else {
          final carried = await integrityVerifier.carryPartialAcrossSources(
            target: target,
            from: initialMetadata,
            to: fallbackMetadata,
          );
          message = carried > 0
              ? 'Hugging Face 下载中断，已保留 ${formatDownloadBytes(carried)}，'
                    '将通过官方 ModelScope 备用源从断点继续：$downloadError'
              : 'Hugging Face 下载失败，已保留其断点文件，正在通过官方 ModelScope 备用源重试：$downloadError';
        }
        onMessage(message);
        await downloadModelFile(
          modelId: modelId,
          modelLabel: modelLabel,
          fileName: fileName,
          target: target,
          metadata: fallbackMetadata,
          proxyOverride: proxyOverride,
          onProgress: onProgress,
          onRetry: onRetry,
        );
        return fallbackMetadata;
      } catch (fallbackError) {
        transfer.throwIfRequested();
        throw TranscriptionException(
          'Hugging Face 下载失败，ModelScope 官方备用源也未能完成 $modelLabel 下载',
          details: 'Hugging Face: $downloadError\nModelScope: $fallbackError',
        );
      }
    }
  }

  /// Fetches and verifies a single model file into [target].
  Future<void> downloadModelFile({
    required String modelId,
    required String modelLabel,
    required String fileName,
    required File target,
    required HuggingFaceFileMetadata metadata,
    required String proxyOverride,
    required void Function(DownloadProgress progress) onProgress,
    void Function(DownloadRetry retry)? onRetry,
  }) async {
    final size = metadata.sizeBytes;
    final done = DownloadProgress(
      receivedBytes: size,
      totalBytes: size,
      estimatedRemaining: Duration.zero,
    );
    final part = File(
      integrityVerifier.partialDownloadPath(target, metadata.source),
    );
    // A part file that already holds every byte is checked, not fetched
    // again: a range request past the end would only get a 416.
    if (await part.exists() && await part.length() == size && size > 0) {
      if (await integrityVerifier.verifyLocalModelFile(part, metadata)) {
        await ResumableFileDownload.promote(part, target);
        onProgress(done);
        return;
      }
      await part.delete();
    }

    final uri = metadata.source == AsrModelDownloadSource.modelScope
        ? downloadEndpoints.modelScopeFileUri(modelId, fileName)
        : downloadEndpoints.huggingFaceFileUri(modelId, fileName);
    try {
      await downloader.fetch(
        uri,
        part,
        cancellation: transfer,
        proxy: proxyOverride,
        expectedBytes: size,
        onProgress: onProgress,
        onRetry: onRetry,
      );
    } on ResumableDownloadException catch (error) {
      final diagnostics = metadataClient.downloadResponseDiagnostics(
        uri,
        error.response,
      );
      throw switch (error.failure) {
        DownloadFailure.httpStatus => TranscriptionException(
          '无法下载 $modelLabel',
          details: '$fileName: $diagnostics',
        ),
        DownloadFailure.inconsistentResume => TranscriptionException(
          '$modelLabel 断点续传响应不一致，已清理临时文件',
          details:
              '$fileName: content-range=${error.contentRange}; $diagnostics',
        ),
        DownloadFailure.incomplete => TranscriptionException(
          '$modelLabel 下载未完成，下次将从断点继续',
          details: '$fileName: ${error.sizeDetails}; $diagnostics',
        ),
        DownloadFailure.oversized => TranscriptionException(
          '$modelLabel 文件大小异常，已清理损坏的临时文件',
          details: '$fileName: ${error.sizeDetails}; $diagnostics',
        ),
      };
    } on TranscriptionException {
      rethrow;
    } catch (error) {
      throw TranscriptionException(
        '下载 $modelLabel 失败',
        details:
            '$fileName: requested=${metadataClient.redactDownloadUri(uri)}; $error',
      );
    }

    if (!await integrityVerifier.verifyLocalModelFile(part, metadata)) {
      await part.delete();
      if (await target.exists()) await target.delete();
      throw TranscriptionException(
        '$modelLabel 完整性校验失败，已删除损坏文件',
        details:
            '$fileName: etag=${metadata.etag}; ${metadataClient.redactDownloadUri(uri)}',
      );
    }
    await ResumableFileDownload.promote(part, target);
    onProgress(done);
  }

  /// Formats an honest human-readable reuse status message matching the exact
  /// verification level achieved (SHA-256 vs size-only vs legacy unmarked).
  static String describeVerifiedReuse(
    String modelLabel,
    ModelMarkerVerificationResult verification,
  ) {
    if (verification.allFilesSha256Verified) {
      return '$modelLabel 已通过本地 SHA-256 校验，将直接复用，不会下载';
    }
    if (verification.hasIntegrityMarker) {
      final missing = verification.missingSha256Files.join('、');
      return '$modelLabel 已通过文件大小校验（$missing 缺少可信 SHA-256，未宣称 SHA-256 通过），将复用本地文件';
    }
    return '$modelLabel 已在本机找到（无完整性标记，未执行 SHA-256 校验），无需重复下载';
  }
}
