import 'dart:convert';
import 'dart:io';

import '../../domain/models/transcription_models.dart';
import '../../domain/services/asr_runtime_manager.dart';
import 'asr_model_file_downloader.dart';
import 'asr_model_integrity_verifier.dart';
import 'asr_model_metadata_client.dart';
import 'resumable_file_download.dart';

typedef ManagedQwenModelProgressEmitter =
    void Function(
      AsrRuntimeComponent? component,
      double progress,
      String message, {
      AsrRuntimeInstallPhase phase,
      int? downloadedBytes,
      int? totalBytes,
      double? bytesPerSecond,
      Duration? estimatedRemaining,
    });

/// Resolves, verifies, reuses, and installs Elysium Player-managed Qwen3-ASR
/// and ForcedAligner model directories under `<root>/models/qwen/`.
class ManagedQwenModelInstaller {
  static const String qwen17 = 'Qwen/Qwen3-ASR-1.7B';
  static const String qwen06 = 'Qwen/Qwen3-ASR-0.6B';
  static const String aligner06 = 'Qwen/Qwen3-ForcedAligner-0.6B';

  static const Map<String, List<String>> modelFiles = {
    qwen17: [
      'chat_template.json',
      'config.json',
      'generation_config.json',
      'merges.txt',
      'model-00001-of-00002.safetensors',
      'model-00002-of-00002.safetensors',
      'model.safetensors.index.json',
      'preprocessor_config.json',
      'tokenizer_config.json',
      'vocab.json',
    ],
    qwen06: [
      'chat_template.json',
      'config.json',
      'generation_config.json',
      'merges.txt',
      'model.safetensors',
      'preprocessor_config.json',
      'tokenizer_config.json',
      'vocab.json',
    ],
    aligner06: [
      'chat_template.json',
      'config.json',
      'generation_config.json',
      'merges.txt',
      'model.safetensors',
      'preprocessor_config.json',
      'tokenizer_config.json',
      'vocab.json',
    ],
  };

  final AsrModelMetadataClient _metadataClient;
  final AsrModelIntegrityVerifier _integrityVerifier;
  final AsrModelFileDownloader _fileDownloader;
  final ManagedQwenModelProgressEmitter _emit;
  final void Function() _throwIfCancelled;

  ManagedQwenModelInstaller({
    required AsrModelMetadataClient metadataClient,
    required AsrModelIntegrityVerifier integrityVerifier,
    required AsrModelFileDownloader fileDownloader,
    required ManagedQwenModelProgressEmitter emitProgress,
    required void Function() throwIfCancelled,
  }) : _metadataClient = metadataClient,
       _integrityVerifier = integrityVerifier,
       _fileDownloader = fileDownloader,
       _emit = emitProgress,
       _throwIfCancelled = throwIfCancelled;

  static String? qwenModelForProfile(TranscriptionProfilePreference profile) {
    return switch (profile) {
      TranscriptionProfilePreference.rtx5080HighQuality => qwen17,
      TranscriptionProfilePreference.intelMacHighQuality => qwen06,
      _ => null,
    };
  }

  static String? alignerForProfile(TranscriptionProfilePreference profile) {
    if (profile == TranscriptionProfilePreference.rtx5080HighQuality ||
        profile == TranscriptionProfilePreference.intelMacHighQuality) {
      return aligner06;
    }
    return null;
  }

  static String modelLabel(String modelId) {
    return switch (modelId) {
      qwen17 => 'Qwen3-ASR 1.7B',
      qwen06 => 'Qwen3-ASR 0.6B',
      aligner06 => 'Qwen ForcedAligner 0.6B',
      _ => modelId,
    };
  }

  static Directory modelDirectory(Directory root, String modelId) {
    final directoryName = modelId.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '--');
    return Directory(joinPath(root.path, ['models', 'qwen', directoryName]));
  }

  static String joinPath(String base, List<String> parts) {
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

  Future<String?> resolvePreparedModel({
    required String configured,
    required Directory root,
    required String modelId,
  }) async {
    final configuredPath = configured.trim();
    if (configuredPath.isNotEmpty &&
        await _integrityVerifier.modelDirectoryComplete(
          configuredPath,
          modelId,
        )) {
      return configuredPath;
    }

    final managed = modelDirectory(root, modelId);
    if (await _integrityVerifier.modelDirectoryComplete(
      managed.path,
      modelId,
      requireIntegrityMarker: true,
    )) {
      return managed.path;
    }
    return null;
  }

  Future<String> useOrInstallModel({
    required String configured,
    required Directory root,
    required String modelId,
    required AsrRuntimeComponent component,
    required double startProgress,
    required double endProgress,
    required String proxyOverride,
  }) async {
    final configuredPath = configured.trim();
    String? configuredHashFailure;
    if (configuredPath.isNotEmpty &&
        await _integrityVerifier.modelDirectoryComplete(
          configuredPath,
          modelId,
        )) {
      final verification = await _verifyModelMarkerHashes(
        path: configuredPath,
        modelId: modelId,
        component: component,
        startProgress: startProgress,
        endProgress: endProgress,
      );
      if (verification.failedFile == null) {
        _emit(
          component,
          endProgress,
          _describeVerifiedReuse(modelId, verification),
          phase: AsrRuntimeInstallPhase.checkingExisting,
        );
        return configuredPath;
      }
      configuredHashFailure = verification.failedFile;
      _emit(
        component,
        startProgress,
        '${modelLabel(modelId)} 的已有文件 ${verification.failedFile} '
        '未通过 SHA-256 校验；将只重新下载不匹配的文件',
        phase: AsrRuntimeInstallPhase.checkingExisting,
      );
    }

    final managed = modelDirectory(root, modelId);
    final configuredIsManaged =
        configuredPath.isNotEmpty &&
        Directory(configuredPath).absolute.path == managed.absolute.path;
    if ((!configuredIsManaged || configuredHashFailure == null) &&
        await _integrityVerifier.modelDirectoryComplete(
          managed.path,
          modelId,
          requireIntegrityMarker: true,
        )) {
      final verification = await _verifyModelMarkerHashes(
        path: managed.path,
        modelId: modelId,
        component: component,
        startProgress: startProgress,
        endProgress: endProgress,
      );
      if (verification.failedFile == null) {
        _emit(
          component,
          endProgress,
          _describeVerifiedReuse(modelId, verification),
          phase: AsrRuntimeInstallPhase.checkingExisting,
        );
        return managed.path;
      }
      _emit(
        component,
        startProgress,
        '${modelLabel(modelId)} 的已有文件 ${verification.failedFile} '
        '未通过 SHA-256 校验；将只重新下载不匹配的文件',
        phase: AsrRuntimeInstallPhase.checkingExisting,
      );
    }

    return installModel(
      root: root,
      modelId: modelId,
      component: component,
      startProgress: startProgress,
      endProgress: endProgress,
      proxyOverride: proxyOverride,
      localSourcePath: configuredIsManaged || configuredPath.isEmpty
          ? null
          : configuredPath,
    );
  }

  Future<String> installModel({
    required Directory root,
    required String modelId,
    required AsrRuntimeComponent component,
    required double startProgress,
    required double endProgress,
    required String proxyOverride,
    String? localSourcePath,
  }) async {
    final files = modelFiles[modelId];
    if (files == null) {
      throw TranscriptionException('Elysium Player 尚未定义 $modelId 的自动下载清单');
    }

    final directory = modelDirectory(root, modelId);
    await directory.create(recursive: true);
    final verifiedFiles = <Map<String, Object?>>[];
    final missingSha256Files = <String>[];
    var downloadedAnyFile = false;

    for (var index = 0; index < files.length; index++) {
      _throwIfCancelled();
      final fileName = files[index];
      final target = File(joinPath(directory.path, [fileName]));
      final fileStart = index / files.length;
      final fileEnd = (index + 1) / files.length;
      final targetExists = await target.exists();
      if (targetExists) {
        _emit(
          component,
          _mapProgress(fileStart, startProgress, endProgress),
          '正在校验已有 ${modelLabel(modelId)} 文件：$fileName（不会下载）',
          phase: AsrRuntimeInstallPhase.checkingExisting,
        );
      }
      var metadata = await _metadataClient.fetchModelFileMetadata(
        modelId: modelId,
        fileName: fileName,
        proxyOverride: proxyOverride,
        onFallbackToModelScope: () => _emit(
          component,
          _mapProgress(fileStart, startProgress, endProgress),
          'Hugging Face 无法读取模型元数据，正在尝试官方 ModelScope 备用源',
        ),
      );

      var reusable = false;
      if (targetExists) {
        reusable = await _integrityVerifier.verifyLocalModelFile(
          target,
          metadata,
        );
        if (!reusable) {
          _emit(
            component,
            _mapProgress(fileStart, startProgress, endProgress),
            '已有 ${modelLabel(modelId)} 文件 $fileName 的大小或 SHA-256 '
            '不匹配，将只重新下载该文件',
            phase: AsrRuntimeInstallPhase.checkingExisting,
          );
          await target.delete();
        }
      }

      if (!reusable && localSourcePath != null) {
        final source = File(joinPath(localSourcePath, [fileName]));
        if (source.absolute.path != target.absolute.path &&
            await source.exists()) {
          _emit(
            component,
            _mapProgress(fileStart, startProgress, endProgress),
            '正在校验已配置目录中的 ${modelLabel(modelId)} 文件：'
            '$fileName（不会下载）',
            phase: AsrRuntimeInstallPhase.checkingExisting,
          );
          if (await _integrityVerifier.verifyLocalModelFile(source, metadata)) {
            _emit(
              component,
              _mapProgress(fileStart, startProgress, endProgress),
              '已从本机已有目录校验通过 ${modelLabel(modelId)} 文件：'
              '$fileName，将直接复用，不会下载',
              phase: AsrRuntimeInstallPhase.checkingExisting,
            );
            await source.copy(target.path);
            reusable = await _integrityVerifier.verifyLocalModelFile(
              target,
              metadata,
            );
            if (!reusable) {
              _emit(
                component,
                _mapProgress(fileStart, startProgress, endProgress),
                '从本机已有目录复用的 ${modelLabel(modelId)} 文件 '
                '$fileName 再次校验未通过，将只重新下载该文件',
                phase: AsrRuntimeInstallPhase.checkingExisting,
              );
              await target.delete();
            }
          }
        }
      }

      if (reusable) {
        final progress = _mapProgress(fileEnd, startProgress, endProgress);
        _emit(
          component,
          progress,
          metadata.sha256 != null
              ? '已校验并复用 ${modelLabel(modelId)} · ${index + 1}/${files.length}（未下载）'
              : '已按文件大小复用 ${modelLabel(modelId)} · ${index + 1}/${files.length}（远端缺少可信 SHA-256，未下载）',
          phase: AsrRuntimeInstallPhase.checkingExisting,
        );
      } else {
        downloadedAnyFile = true;
        metadata = await _fileDownloader.preferSourceWithLongerPartial(
          target: target,
          modelId: modelId,
          fileName: fileName,
          metadata: metadata,
          proxyOverride: proxyOverride,
          onMessage:
              (
                message, {
                phase,
                downloadedBytes,
                totalBytes,
                bytesPerSecond,
                estimatedRemaining,
              }) => _emit(
                component,
                _mapProgress(fileStart, startProgress, endProgress),
                message,
                phase: phase ?? AsrRuntimeInstallPhase.downloading,
                downloadedBytes: downloadedBytes,
                totalBytes: totalBytes,
                bytesPerSecond: bytesPerSecond,
                estimatedRemaining: estimatedRemaining,
              ),
        );
        metadata = await _fileDownloader.downloadWithMirrorFallback(
          modelId: modelId,
          modelLabel: modelLabel(modelId),
          fileName: fileName,
          target: target,
          initialMetadata: metadata,
          proxyOverride: proxyOverride,
          onRetry: (retry) => _emit(
            component,
            _mapProgress(fileStart, startProgress, endProgress),
            describeDownloadRetry('${modelLabel(modelId)} · $fileName', retry),
            phase: AsrRuntimeInstallPhase.downloading,
            downloadedBytes: retry.keptBytes,
            totalBytes: retry.totalBytes,
          ),
          onProgress: (progress) {
            final modelFraction =
                fileStart + (fileEnd - fileStart) * (progress.fraction ?? 0);
            _emit(
              component,
              _mapProgress(modelFraction, startProgress, endProgress),
              '正在下载 ${modelLabel(modelId)} · ${index + 1}/${files.length} · ${_percent(modelFraction)}',
              phase: AsrRuntimeInstallPhase.downloading,
              downloadedBytes: progress.receivedBytes,
              totalBytes: progress.totalBytes,
              bytesPerSecond: progress.bytesPerSecond,
              estimatedRemaining: progress.estimatedRemaining,
            );
          },
          onMessage:
              (
                message, {
                phase,
                downloadedBytes,
                totalBytes,
                bytesPerSecond,
                estimatedRemaining,
              }) => _emit(
                component,
                _mapProgress(fileStart, startProgress, endProgress),
                message,
                phase: phase ?? AsrRuntimeInstallPhase.downloading,
                downloadedBytes: downloadedBytes,
                totalBytes: totalBytes,
                bytesPerSecond: bytesPerSecond,
                estimatedRemaining: estimatedRemaining,
              ),
        );
      }
      if (metadata.sha256 == null) {
        missingSha256Files.add(fileName);
      }
      verifiedFiles.add({'name': fileName, ...metadata.toJson()});
    }

    final marker = File(joinPath(directory.path, ['.lyricforge-model.json']));
    await marker.writeAsString(
      jsonEncode({
        'schemaVersion': 2,
        'modelId': modelId,
        'verifiedAt': DateTime.now().toUtc().toIso8601String(),
        'files': verifiedFiles,
      }),
      flush: true,
    );

    if (!await _integrityVerifier.modelDirectoryComplete(
      directory.path,
      modelId,
      requireIntegrityMarker: true,
    )) {
      throw TranscriptionException('${modelLabel(modelId)} 完整性记录写入后检查失败');
    }

    final sha256Note = missingSha256Files.isEmpty
        ? ''
        : '（${missingSha256Files.join('、')} 缺少可信 SHA-256，仅完成文件大小校验）';
    _emit(
      component,
      endProgress,
      downloadedAnyFile
          ? '${modelLabel(modelId)} 已补齐缺失/不匹配文件并通过完整性校验$sha256Note'
          : '${modelLabel(modelId)} 已校验并复用本地文件，未下载模型文件$sha256Note',
      phase: downloadedAnyFile
          ? AsrRuntimeInstallPhase.verifying
          : AsrRuntimeInstallPhase.checkingExisting,
    );
    return directory.path;
  }

  String _describeVerifiedReuse(
    String modelId,
    ModelMarkerVerificationResult verification,
  ) => AsrModelFileDownloader.describeVerifiedReuse(
    modelLabel(modelId),
    verification,
  );

  Future<ModelMarkerVerificationResult> _verifyModelMarkerHashes({
    required String path,
    required String modelId,
    required AsrRuntimeComponent component,
    required double startProgress,
    required double endProgress,
  }) {
    return _integrityVerifier.verifyModelMarkerHashes(
      path: path,
      modelId: modelId,
      onCheckingFile: (index, total, fileName) {
        final progress = _mapProgress(
          index / total,
          startProgress,
          endProgress,
        );
        _emit(
          component,
          progress,
          '正在校验已有 ${modelLabel(modelId)} SHA-256：'
          '$fileName（${index + 1}/$total，不会下载）',
          phase: AsrRuntimeInstallPhase.checkingExisting,
        );
      },
    );
  }

  double _mapProgress(double fraction, double start, double end) {
    final normalized = fraction.clamp(0.0, 1.0).toDouble();
    return start + (end - start) * normalized;
  }

  String _percent(double fraction) {
    return '${(fraction * 100).clamp(0, 100).toStringAsFixed(0)}%';
  }
}
