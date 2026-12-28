import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../domain/models/transcription_models.dart';
import '../../domain/services/asr_runtime_manager.dart';
import '../../domain/services/transcription_profile_resolver.dart';
import 'asr_download_http_client_factory.dart';
import 'asr_endpoints.dart';
import 'asr_model_integrity_verifier.dart';
import 'asr_model_metadata_client.dart';
import 'hugging_face_file_metadata.dart';
import 'resumable_file_download.dart';

export 'asr_model_metadata_client.dart' show AsrModelDownloadEndpoints;

/// Adds Elysium Player-managed Qwen model downloads in front of the existing
/// runtime installer so normal users never need to locate a Hugging Face cache.
class ManagedModelAsrRuntimeManager implements AsrRuntimeManager {
  static const Duration _downloadTimeout = Duration(seconds: 60);
  static const String _qwen17 = 'Qwen/Qwen3-ASR-1.7B';
  static const String _qwen06 = 'Qwen/Qwen3-ASR-0.6B';
  static const String _aligner06 = 'Qwen/Qwen3-ForcedAligner-0.6B';
  static const String _runtimeReleaseTag = 'asr-runtime-v1';

  static const Map<String, List<String>> _modelFiles = {
    _qwen17: [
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
    _qwen06: [
      'chat_template.json',
      'config.json',
      'generation_config.json',
      'merges.txt',
      'model.safetensors',
      'preprocessor_config.json',
      'tokenizer_config.json',
      'vocab.json',
    ],
    _aligner06: [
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

  final AsrRuntimeManager delegate;
  final TranscriptionProfileResolver profileResolver;
  final Future<Directory> Function()? managedRootResolver;
  final AsrDownloadHttpClientFactory httpClientFactory;
  final AsrModelDownloadEndpoints downloadEndpoints;

  final StreamController<AsrRuntimeInstallProgress> _progressController =
      StreamController<AsrRuntimeInstallProgress>.broadcast();

  bool _installingModels = false;
  double _delegateProgressBase = 0;
  final AsrTransferCancellation _transfer = AsrTransferCancellation();
  late final AsrModelMetadataClient _metadataClient = AsrModelMetadataClient(
    httpClientFactory: httpClientFactory,
    downloadEndpoints: downloadEndpoints,
    transfer: _transfer,
    timeout: _downloadTimeout,
    modelLabel: _modelLabel,
  );
  late final AsrModelIntegrityVerifier _integrityVerifier =
      AsrModelIntegrityVerifier(modelFiles: _modelFiles, transfer: _transfer);
  late final ResumableFileDownload _downloader = ResumableFileDownload(
    clientFactory: httpClientFactory,
    timeout: _downloadTimeout,
    transientRetries: 3,
    retryDelay: downloadRetryDelay,
  );

  /// Base wait before a dropped model transfer reconnects from its part
  /// file; tests shorten it.
  final Duration downloadRetryDelay;

  ManagedModelAsrRuntimeManager({
    required this.delegate,
    required this.profileResolver,
    this.managedRootResolver,
    AsrDownloadHttpClientFactory? httpClientFactory,
    AsrModelDownloadEndpoints? downloadEndpoints,
    this.downloadRetryDelay = const Duration(seconds: 2),
  }) : httpClientFactory = httpClientFactory ?? AsrDownloadHttpClientFactory(),
       downloadEndpoints =
           downloadEndpoints ?? AsrModelDownloadEndpoints.official {
    delegate.progressStream.listen(_forwardDelegateProgress);
  }

  @override
  Stream<AsrRuntimeInstallProgress> get progressStream =>
      _progressController.stream;

  @override
  bool get isInstalling => _installingModels || delegate.isInstalling;

  @override
  Future<AsrRuntimeStatus> inspect(TranscriptionConfig config) async {
    final repaired = await repair(config);
    return delegate.inspect(repaired);
  }

  @override
  Future<TranscriptionConfig> repair(TranscriptionConfig config) async {
    final repaired = await delegate.repair(config);
    if (repaired.mode != TranscriptionMode.highestQuality) return repaired;

    final resolved = await profileResolver.resolve(repaired);
    final expectedModel = _qwenModelForProfile(resolved.profile);
    final expectedAligner = _alignerForProfile(resolved.profile);
    if (expectedModel == null || expectedAligner == null) return repaired;

    final root = await _managedRoot();
    final qwenPath = await _resolvePreparedModel(
      configured: resolved.config.qwenModelPath,
      root: root,
      modelId: expectedModel,
    );
    final alignerPath = await _resolvePreparedModel(
      configured: resolved.config.qwenAlignerModelPath,
      root: root,
      modelId: expectedAligner,
    );

    return repaired.copyWith(
      qwenModelPath: qwenPath ?? expectedModel,
      qwenAlignerModelPath: alignerPath ?? expectedAligner,
    );
  }

  @override
  Future<TranscriptionConfig> installRecommended(
    TranscriptionConfig config,
  ) async {
    if (isInstalling) {
      throw const TranscriptionException('识别环境正在安装，请稍候');
    }

    _installingModels = true;
    _transfer.reset();
    _delegateProgressBase = 0;
    // The manifest cache is intentionally scoped to one installation attempt:
    // model revisions may move, so a later retry must re-read official metadata.
    _metadataClient.clearManifestCache();

    try {
      final resolved = await profileResolver.resolve(config);
      var prepared = resolved.config;

      final expectedModel = _qwenModelForProfile(resolved.profile);
      final expectedAligner = _alignerForProfile(resolved.profile);
      final shouldManageModels =
          prepared.mode == TranscriptionMode.highestQuality &&
          expectedModel != null &&
          expectedAligner != null;

      if (shouldManageModels) {
        await _preflightRuntimeBundle(prepared, resolved.profile);
        _throwIfCancelled();

        _delegateProgressBase = 0.62;
        final root = await _managedRoot();

        _emit(
          AsrRuntimeComponent.qwenModel,
          0.01,
          '正在检查本机已有的 Qwen 模型；校验通过的文件不会下载',
          phase: AsrRuntimeInstallPhase.checkingExisting,
        );

        final qwenPath = await _useOrInstallModel(
          configured: prepared.qwenModelPath,
          root: root,
          modelId: expectedModel,
          component: AsrRuntimeComponent.qwenModel,
          startProgress: 0.02,
          endProgress: 0.43,
          proxyOverride: prepared.downloadProxy,
        );
        _throwIfCancelled();

        final alignerPath = await _useOrInstallModel(
          configured: prepared.qwenAlignerModelPath,
          root: root,
          modelId: expectedAligner,
          component: AsrRuntimeComponent.qwenAligner,
          startProgress: 0.43,
          endProgress: 0.61,
          proxyOverride: prepared.downloadProxy,
        );
        _throwIfCancelled();

        prepared = prepared.copyWith(
          qwenModelPath: qwenPath,
          qwenAlignerModelPath: alignerPath,
        );
      }

      final installed = await delegate.installRecommended(prepared);
      return await repair(installed);
    } finally {
      _installingModels = false;
      _transfer.reset();
      _delegateProgressBase = 0;
    }
  }

  Future<void> _preflightRuntimeBundle(
    TranscriptionConfig config,
    TranscriptionProfilePreference profile,
  ) async {
    final status = await delegate.inspect(config);
    final whisperReady = _componentReady(
      status,
      AsrRuntimeComponent.whisperRuntime,
    );
    final qwenReady =
        config.mode != TranscriptionMode.highestQuality ||
        _componentReady(status, AsrRuntimeComponent.qwenRuntime);
    if (whisperReady && qwenReady) return;

    final asset = switch (profile) {
      TranscriptionProfilePreference.rtx5080HighQuality =>
        'lyricforge-asr-runtime-windows-x64-cuda.zip',
      TranscriptionProfilePreference.intelMacHighQuality =>
        'lyricforge-asr-runtime-macos-x64.zip',
      _ => null,
    };
    if (asset == null) return;

    final uri = AsrEndpoints.runtimeReleaseAsset(_runtimeReleaseTag, asset);
    final client = await httpClientFactory.create(
      manualProxy: config.downloadProxy,
    );
    client.userAgent = 'LyricForge/1.0';
    _transfer.track(client);

    try {
      _emit(
        AsrRuntimeComponent.qwenRuntime,
        0.005,
        '正在检查识别引擎安装包是否可用（尚未下载大型模型）',
        phase: AsrRuntimeInstallPhase.checkingExisting,
      );
      final request = await client.headUrl(uri);
      _transfer.track(client, request);
      final response = await request.close().timeout(_downloadTimeout);
      _transfer.requestDone();
      await response.drain<void>().timeout(_downloadTimeout);

      if (response.statusCode < 200 || response.statusCode >= 400) {
        throw TranscriptionException(
          'Elysium Player 识别引擎安装包暂不可用，因此尚未开始下载大型模型。',
          details: '$asset: HTTP ${response.statusCode}',
        );
      }
    } on TranscriptionException {
      rethrow;
    } catch (error) {
      _transfer.throwIfRequested();
      throw TranscriptionException(
        '无法确认 Elysium Player 识别引擎安装包，因此尚未开始下载大型模型。',
        details: error.toString(),
      );
    } finally {
      _transfer.release(client);
      client.close(force: true);
    }
  }

  bool _componentReady(AsrRuntimeStatus status, AsrRuntimeComponent component) {
    for (final item in status.components) {
      if (item.component == component) {
        return item.state == AsrRuntimeComponentState.ready;
      }
    }
    return false;
  }

  Future<String> _useOrInstallModel({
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
        '${_modelLabel(modelId)} 的已有文件 ${verification.failedFile} '
        '未通过 SHA-256 校验；将只重新下载不匹配的文件',
        phase: AsrRuntimeInstallPhase.checkingExisting,
      );
    }

    final managed = _modelDirectory(root, modelId);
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
        '${_modelLabel(modelId)} 的已有文件 ${verification.failedFile} '
        '未通过 SHA-256 校验；将只重新下载不匹配的文件',
        phase: AsrRuntimeInstallPhase.checkingExisting,
      );
    }

    return _installModel(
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

  Future<String?> _resolvePreparedModel({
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

    final managed = _modelDirectory(root, modelId);
    if (await _integrityVerifier.modelDirectoryComplete(
      managed.path,
      modelId,
      requireIntegrityMarker: true,
    )) {
      return managed.path;
    }
    return null;
  }

  Future<String> _installModel({
    required Directory root,
    required String modelId,
    required AsrRuntimeComponent component,
    required double startProgress,
    required double endProgress,
    required String proxyOverride,
    String? localSourcePath,
  }) async {
    final files = _modelFiles[modelId];
    if (files == null) {
      throw TranscriptionException('Elysium Player 尚未定义 $modelId 的自动下载清单');
    }

    final directory = _modelDirectory(root, modelId);
    await directory.create(recursive: true);
    final verifiedFiles = <Map<String, Object?>>[];
    final missingSha256Files = <String>[];
    var downloadedAnyFile = false;

    for (var index = 0; index < files.length; index++) {
      _throwIfCancelled();
      final fileName = files[index];
      final target = File(_join(directory.path, [fileName]));
      final fileStart = index / files.length;
      final fileEnd = (index + 1) / files.length;
      final targetExists = await target.exists();
      if (targetExists) {
        _emit(
          component,
          _mapProgress(fileStart, startProgress, endProgress),
          '正在校验已有 ${_modelLabel(modelId)} 文件：$fileName（不会下载）',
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
            '已有 ${_modelLabel(modelId)} 文件 $fileName 的大小或 SHA-256 '
            '不匹配，将只重新下载该文件',
            phase: AsrRuntimeInstallPhase.checkingExisting,
          );
          await target.delete();
        }
      }

      if (!reusable && localSourcePath != null) {
        final source = File(_join(localSourcePath, [fileName]));
        if (source.absolute.path != target.absolute.path &&
            await source.exists()) {
          _emit(
            component,
            _mapProgress(fileStart, startProgress, endProgress),
            '正在校验已配置目录中的 ${_modelLabel(modelId)} 文件：'
            '$fileName（不会下载）',
            phase: AsrRuntimeInstallPhase.checkingExisting,
          );
          if (await _integrityVerifier.verifyLocalModelFile(source, metadata)) {
            _emit(
              component,
              _mapProgress(fileStart, startProgress, endProgress),
              '已从本机已有目录校验通过 ${_modelLabel(modelId)} 文件：'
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
                '从本机已有目录复用的 ${_modelLabel(modelId)} 文件 '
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
              ? '已校验并复用 ${_modelLabel(modelId)} · ${index + 1}/${files.length}（未下载）'
              : '已按文件大小复用 ${_modelLabel(modelId)} · ${index + 1}/${files.length}（远端缺少可信 SHA-256，未下载）',
          phase: AsrRuntimeInstallPhase.checkingExisting,
        );
      } else {
        downloadedAnyFile = true;
        metadata = await _preferSourceWithLongerPartial(
          target: target,
          modelId: modelId,
          fileName: fileName,
          metadata: metadata,
          proxyOverride: proxyOverride,
          component: component,
          progress: _mapProgress(fileStart, startProgress, endProgress),
        );
        Future<void> downloadWithMetadata(
          HuggingFaceFileMetadata fileMetadata,
        ) {
          return _downloadModelFile(
            modelId: modelId,
            fileName: fileName,
            target: target,
            metadata: fileMetadata,
            proxyOverride: proxyOverride,
            onRetry: (retry) => _emit(
              component,
              _mapProgress(fileStart, startProgress, endProgress),
              describeDownloadRetry(
                '${_modelLabel(modelId)} · $fileName',
                retry,
              ),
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
                '正在下载 ${_modelLabel(modelId)} · ${index + 1}/${files.length} · ${_percent(modelFraction)}',
                phase: AsrRuntimeInstallPhase.downloading,
                downloadedBytes: progress.receivedBytes,
                totalBytes: progress.totalBytes,
                bytesPerSecond: progress.bytesPerSecond,
                estimatedRemaining: progress.estimatedRemaining,
              );
            },
          );
        }

        try {
          await downloadWithMetadata(metadata);
        } catch (downloadError) {
          _throwIfCancelled();
          if (metadata.source != AsrModelDownloadSource.huggingFace) {
            throw TranscriptionException(
              'ModelScope 官方备用源下载 ${_modelLabel(modelId)} 失败',
              details: '$fileName: $downloadError',
            );
          }

          try {
            _emit(
              component,
              _mapProgress(fileStart, startProgress, endProgress),
              'Hugging Face 下载失败，正在查询官方 ModelScope 备用源：$downloadError',
            );
            final fallbackMetadata = await _metadataClient
                .fetchModelScopeFileMetadata(
                  modelId: modelId,
                  fileName: fileName,
                  proxyOverride: proxyOverride,
                );
            final contentCompatible = metadata.isContentCompatibleWith(
              fallbackMetadata,
            );
            final huggingFacePartial = File(
              _integrityVerifier.partialDownloadPath(
                target,
                AsrModelDownloadSource.huggingFace,
              ),
            );
            String message;
            if (!contentCompatible) {
              // Different content: the Hugging Face bytes can never finish
              // the ModelScope file, and they are stale for Hugging Face too.
              if (await huggingFacePartial.exists()) {
                await huggingFacePartial.delete();
              }
              message =
                  'Hugging Face 与 ModelScope 的 $fileName 元数据不同；已清理 Hugging Face 临时分片，将从 ModelScope 完整下载并按 SHA-256 校验';
            } else {
              final carried = await _integrityVerifier
                  .carryPartialAcrossSources(
                    target: target,
                    from: metadata,
                    to: fallbackMetadata,
                  );
              message = carried > 0
                  ? 'Hugging Face 下载中断，已保留 ${formatDownloadBytes(carried)}，'
                        '将通过官方 ModelScope 备用源从断点继续：$downloadError'
                  : 'Hugging Face 下载失败，已保留其断点文件，正在通过官方 ModelScope 备用源重试：$downloadError';
            }
            _emit(
              component,
              _mapProgress(fileStart, startProgress, endProgress),
              message,
            );
            await downloadWithMetadata(fallbackMetadata);
            metadata = fallbackMetadata;
          } catch (fallbackError) {
            _throwIfCancelled();
            throw TranscriptionException(
              'Hugging Face 下载失败，ModelScope 官方备用源也未能完成 ${_modelLabel(modelId)} 下载',
              details:
                  'Hugging Face: $downloadError\nModelScope: $fallbackError',
            );
          }
        }
      }

      if (metadata.sha256 == null) {
        missingSha256Files.add(fileName);
      }
      verifiedFiles.add({'name': fileName, ...metadata.toJson()});
    }

    final marker = File(_join(directory.path, ['.lyricforge-model.json']));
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
      throw TranscriptionException('${_modelLabel(modelId)} 完整性记录写入后检查失败');
    }

    final sha256Note = missingSha256Files.isEmpty
        ? ''
        : '（${missingSha256Files.join('、')} 缺少可信 SHA-256，仅完成文件大小校验）';
    _emit(
      component,
      endProgress,
      downloadedAnyFile
          ? '${_modelLabel(modelId)} 已补齐缺失/不匹配文件并通过完整性校验$sha256Note'
          : '${_modelLabel(modelId)} 已校验并复用本地文件，未下载模型文件$sha256Note',
      phase: downloadedAnyFile
          ? AsrRuntimeInstallPhase.verifying
          : AsrRuntimeInstallPhase.checkingExisting,
    );
    return directory.path;
  }

  Future<void> _downloadModelFile({
    required String modelId,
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
      _integrityVerifier.partialDownloadPath(target, metadata.source),
    );
    // A part file that already holds every byte is checked, not fetched
    // again: a range request past the end would only get a 416.
    if (await part.exists() && await part.length() == size && size > 0) {
      if (await _integrityVerifier.verifyLocalModelFile(part, metadata)) {
        await ResumableFileDownload.promote(part, target);
        onProgress(done);
        return;
      }
      await part.delete();
    }

    final uri = metadata.source == AsrModelDownloadSource.modelScope
        ? downloadEndpoints.modelScopeFileUri(modelId, fileName)
        : downloadEndpoints.huggingFaceFileUri(modelId, fileName);
    final label = _modelLabel(modelId);
    try {
      await _downloader.fetch(
        uri,
        part,
        cancellation: _transfer,
        proxy: proxyOverride,
        expectedBytes: size,
        onProgress: onProgress,
        onRetry: onRetry,
      );
    } on ResumableDownloadException catch (error) {
      final diagnostics = _metadataClient.downloadResponseDiagnostics(
        uri,
        error.response,
      );
      throw switch (error.failure) {
        DownloadFailure.httpStatus => TranscriptionException(
          '无法下载 $label',
          details: '$fileName: $diagnostics',
        ),
        DownloadFailure.inconsistentResume => TranscriptionException(
          '$label 断点续传响应不一致，已清理临时文件',
          details:
              '$fileName: content-range=${error.contentRange}; $diagnostics',
        ),
        DownloadFailure.incomplete => TranscriptionException(
          '$label 下载未完成，下次将从断点继续',
          details: '$fileName: ${error.sizeDetails}; $diagnostics',
        ),
        DownloadFailure.oversized => TranscriptionException(
          '$label 文件大小异常，已清理损坏的临时文件',
          details: '$fileName: ${error.sizeDetails}; $diagnostics',
        ),
      };
    } on TranscriptionException {
      rethrow;
    } catch (error) {
      throw TranscriptionException(
        '下载 $label 失败',
        details:
            '$fileName: requested=${_metadataClient.redactDownloadUri(uri)}; $error',
      );
    }

    if (!await _integrityVerifier.verifyLocalModelFile(part, metadata)) {
      await part.delete();
      if (await target.exists()) await target.delete();
      throw TranscriptionException(
        '$label 完整性校验失败，已删除损坏文件',
        details:
            '$fileName: etag=${metadata.etag}; ${_metadataClient.redactDownloadUri(uri)}',
      );
    }
    await ResumableFileDownload.promote(part, target);
    onProgress(done);
  }

  /// Starts on the mirror that already holds the longer part file.
  ///
  /// Every attempt reads Hugging Face metadata first, so after a fall back
  /// to ModelScope the next attempt used to begin again on Hugging Face and
  /// ignore the ModelScope bytes. When ModelScope's part file is longer and
  /// both mirrors publish the same digest, those bytes are continued.
  Future<HuggingFaceFileMetadata> _preferSourceWithLongerPartial({
    required File target,
    required String modelId,
    required String fileName,
    required HuggingFaceFileMetadata metadata,
    required String proxyOverride,
    required AsrRuntimeComponent component,
    required double progress,
  }) async {
    if (metadata.source != AsrModelDownloadSource.huggingFace ||
        metadata.sha256 == null) {
      return metadata;
    }
    final own = await AsrModelIntegrityVerifier.partLength(
      File(_integrityVerifier.partialDownloadPath(target, metadata.source)),
    );
    final other = await AsrModelIntegrityVerifier.partLength(
      File(
        _integrityVerifier.partialDownloadPath(
          target,
          AsrModelDownloadSource.modelScope,
        ),
      ),
    );
    if (other <= own || other > metadata.sizeBytes) return metadata;
    try {
      final mirror = await _metadataClient.fetchModelScopeFileMetadata(
        modelId: modelId,
        fileName: fileName,
        proxyOverride: proxyOverride,
      );
      if (!AsrModelIntegrityVerifier.sameDigest(metadata, mirror)) {
        return metadata;
      }
      _emit(
        component,
        progress,
        '发现 ModelScope 备用源的 $fileName 断点（${formatDownloadBytes(other)}），'
        '将从断点继续下载',
        phase: AsrRuntimeInstallPhase.downloading,
        downloadedBytes: other,
        totalBytes: metadata.sizeBytes,
      );
      return mirror;
    } catch (_) {
      _throwIfCancelled();
      return metadata;
    }
  }

  String _describeVerifiedReuse(
    String modelId,
    ModelMarkerVerificationResult verification,
  ) {
    final label = _modelLabel(modelId);
    if (verification.allFilesSha256Verified) {
      return '$label 已通过本地 SHA-256 校验，将直接复用，不会下载';
    }
    if (verification.hasIntegrityMarker) {
      final missing = verification.missingSha256Files.join('、');
      return '$label 已通过文件大小校验（$missing 缺少可信 SHA-256，未宣称 SHA-256 通过），将复用本地文件';
    }
    return '$label 已在本机找到（无完整性标记，未执行 SHA-256 校验），无需重复下载';
  }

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
          '正在校验已有 ${_modelLabel(modelId)} SHA-256：'
          '$fileName（${index + 1}/$total，不会下载）',
          phase: AsrRuntimeInstallPhase.checkingExisting,
        );
      },
    );
  }

  Future<Directory> _managedRoot() async {
    final injected = managedRootResolver;
    final root = injected == null
        ? Directory(
            _join((await getApplicationSupportDirectory()).path, [
              'LyricForge',
              'ASRRuntime',
            ]),
          )
        : await injected();
    await Directory(
      _join(root.path, ['models', 'qwen']),
    ).create(recursive: true);
    return root;
  }

  Directory _modelDirectory(Directory root, String modelId) {
    final directoryName = modelId.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '--');
    return Directory(_join(root.path, ['models', 'qwen', directoryName]));
  }

  String? _qwenModelForProfile(TranscriptionProfilePreference profile) {
    return switch (profile) {
      TranscriptionProfilePreference.rtx5080HighQuality => _qwen17,
      TranscriptionProfilePreference.intelMacHighQuality => _qwen06,
      _ => null,
    };
  }

  String? _alignerForProfile(TranscriptionProfilePreference profile) {
    if (profile == TranscriptionProfilePreference.rtx5080HighQuality ||
        profile == TranscriptionProfilePreference.intelMacHighQuality) {
      return _aligner06;
    }
    return null;
  }

  String _modelLabel(String modelId) {
    return switch (modelId) {
      _qwen17 => 'Qwen3-ASR 1.7B',
      _qwen06 => 'Qwen3-ASR 0.6B',
      _aligner06 => 'Qwen ForcedAligner 0.6B',
      _ => modelId,
    };
  }

  void _forwardDelegateProgress(AsrRuntimeInstallProgress progress) {
    final base = _delegateProgressBase;
    final mapped = base <= 0
        ? progress.progress
        : base + (1 - base) * progress.progress;
    _emit(
      progress.component,
      mapped,
      progress.message,
      phase: progress.phase,
      downloadedBytes: progress.downloadedBytes,
      totalBytes: progress.totalBytes,
      bytesPerSecond: progress.bytesPerSecond,
      estimatedRemaining: progress.estimatedRemaining,
    );
  }

  void _emit(
    AsrRuntimeComponent? component,
    double progress,
    String message, {
    AsrRuntimeInstallPhase phase = AsrRuntimeInstallPhase.preparing,
    int? downloadedBytes,
    int? totalBytes,
    double? bytesPerSecond,
    Duration? estimatedRemaining,
  }) {
    if (_progressController.isClosed) return;
    _progressController.add(
      AsrRuntimeInstallProgress(
        component: component,
        progress: progress.clamp(0.0, 1.0).toDouble(),
        message: message,
        phase: phase,
        downloadedBytes: downloadedBytes,
        totalBytes: totalBytes,
        bytesPerSecond: bytesPerSecond,
        estimatedRemaining: estimatedRemaining,
      ),
    );
  }

  double _mapProgress(double fraction, double start, double end) {
    final normalized = fraction.clamp(0.0, 1.0).toDouble();
    return start + (end - start) * normalized;
  }

  String _percent(double fraction) {
    return '${(fraction * 100).clamp(0, 100).toStringAsFixed(0)}%';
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

  void _throwIfCancelled() => _transfer.throwIfRequested();

  @override
  Future<void> cancel() async {
    _transfer.cancel();
    await delegate.cancel();
  }
}
