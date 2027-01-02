import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../domain/models/transcription_models.dart';
import '../../domain/services/asr_runtime_manager.dart';
import '../../domain/services/transcription_profile_resolver.dart';
import 'asr_download_http_client_factory.dart';
import 'asr_endpoints.dart';
import 'asr_model_file_downloader.dart';
import 'asr_model_integrity_verifier.dart';
import 'asr_model_metadata_client.dart';
import 'managed_qwen_model_installer.dart';
import 'resumable_file_download.dart';

export 'asr_model_metadata_client.dart' show AsrModelDownloadEndpoints;

/// Adds Elysium Player-managed Qwen model downloads in front of the existing
/// runtime installer so normal users never need to locate a Hugging Face cache.
class ManagedModelAsrRuntimeManager implements AsrRuntimeManager {
  static const Duration _downloadTimeout = Duration(seconds: 60);
  static const String _runtimeReleaseTag = 'asr-runtime-v1';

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
    modelLabel: ManagedQwenModelInstaller.modelLabel,
  );
  late final AsrModelIntegrityVerifier _integrityVerifier =
      AsrModelIntegrityVerifier(
        modelFiles: ManagedQwenModelInstaller.modelFiles,
        transfer: _transfer,
      );
  late final ResumableFileDownload _downloader = ResumableFileDownload(
    clientFactory: httpClientFactory,
    timeout: _downloadTimeout,
    transientRetries: 3,
    retryDelay: downloadRetryDelay,
  );
  late final AsrModelFileDownloader _fileDownloader = AsrModelFileDownloader(
    metadataClient: _metadataClient,
    integrityVerifier: _integrityVerifier,
    downloader: _downloader,
    transfer: _transfer,
    downloadEndpoints: downloadEndpoints,
  );
  late final ManagedQwenModelInstaller _modelInstaller =
      ManagedQwenModelInstaller(
        metadataClient: _metadataClient,
        integrityVerifier: _integrityVerifier,
        fileDownloader: _fileDownloader,
        emitProgress: _emit,
        throwIfCancelled: _throwIfCancelled,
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
    final expectedModel = ManagedQwenModelInstaller.qwenModelForProfile(
      resolved.profile,
    );
    final expectedAligner = ManagedQwenModelInstaller.alignerForProfile(
      resolved.profile,
    );
    if (expectedModel == null || expectedAligner == null) return repaired;

    final root = await _managedRoot();
    final qwenPath = await _modelInstaller.resolvePreparedModel(
      configured: resolved.config.qwenModelPath,
      root: root,
      modelId: expectedModel,
    );
    final alignerPath = await _modelInstaller.resolvePreparedModel(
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

      final expectedModel = ManagedQwenModelInstaller.qwenModelForProfile(
        resolved.profile,
      );
      final expectedAligner = ManagedQwenModelInstaller.alignerForProfile(
        resolved.profile,
      );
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

        final qwenPath = await _modelInstaller.useOrInstallModel(
          configured: prepared.qwenModelPath,
          root: root,
          modelId: expectedModel,
          component: AsrRuntimeComponent.qwenModel,
          startProgress: 0.02,
          endProgress: 0.43,
          proxyOverride: prepared.downloadProxy,
        );
        _throwIfCancelled();

        final alignerPath = await _modelInstaller.useOrInstallModel(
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

  Future<Directory> _managedRoot() async {
    final injected = managedRootResolver;
    final root = injected == null
        ? Directory(
            ManagedQwenModelInstaller.joinPath(
              (await getApplicationSupportDirectory()).path,
              ['LyricForge', 'ASRRuntime'],
            ),
          )
        : await injected();
    await Directory(
      ManagedQwenModelInstaller.joinPath(root.path, ['models', 'qwen']),
    ).create(recursive: true);
    return root;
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

  void _throwIfCancelled() => _transfer.throwIfRequested();

  @override
  Future<void> cancel() async {
    _transfer.cancel();
    await delegate.cancel();
  }
}
