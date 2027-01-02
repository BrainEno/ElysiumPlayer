import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../../core/media/bundled_ffmpeg_resolver.dart';
import '../../domain/models/transcription_models.dart';
import '../../domain/services/asr_runtime_manager.dart';
import '../../domain/services/transcription_profile_resolver.dart';
import 'asr_download_http_client_factory.dart';
import 'asr_endpoints.dart';
import 'local_asr_storage_preflight_service.dart';
import 'managed_asr_archive_verifier.dart';
import 'managed_asr_binary_installer.dart';
import 'managed_asr_runtime_paths.dart';
import 'qwen_runtime_session.dart';
import 'resumable_file_download.dart';
import 'zip_bundle_extractor.dart';

class ManagedAsrRuntimeManager implements AsrRuntimeManager {
  static const Duration _downloadTimeout = Duration(seconds: 60);

  /// First launch may download several GB of Qwen weights before the runtime
  /// binds its listener, so the budget matches the previous 2700-poll loop.
  static const Duration _qwenPreparationTimeout = Duration(seconds: 2700);
  static const String _runtimeReleaseTag = 'asr-runtime-v3';
  static const String _managedRuntimeBuildRevision =
      'qwen-eager-attention-contiguous-v1+forced-align-http-v1+session-auth-v1';
  static const String _whisperModelName = 'ggml-large-v3.bin';
  static const String _whisperModelSha256 =
      '64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2';

  static final Uri _whisperModelUri = AsrEndpoints.whisperGgmlModel(
    _whisperModelName,
  );

  final TranscriptionProfileResolver profileResolver;
  final Future<Directory> Function()? managedRootResolver;
  final AsrDownloadHttpClientFactory httpClientFactory;
  final QwenRuntimeLauncher _qwenRuntimeLauncher;

  final StreamController<AsrRuntimeInstallProgress> _progressController =
      StreamController<AsrRuntimeInstallProgress>.broadcast();

  bool _installing = false;
  final AsrTransferCancellation _transfer = AsrTransferCancellation();
  late final ResumableFileDownload _downloader = ResumableFileDownload(
    clientFactory: httpClientFactory,
    timeout: _downloadTimeout,
    transientRetries: 3,
  );
  final ZipBundleExtractor _zipExtractor;
  late final ManagedAsrRuntimePaths _paths = ManagedAsrRuntimePaths(
    managedRootResolver: managedRootResolver,
    managedRuntimeBuildRevision: _managedRuntimeBuildRevision,
  );
  late final ManagedAsrArchiveVerifier _archiveVerifier =
      ManagedAsrArchiveVerifier(
        httpClientFactory: httpClientFactory,
        transfer: _transfer,
        zipExtractor: _zipExtractor,
        downloadTimeout: _downloadTimeout,
        runtimeReleaseTag: _runtimeReleaseTag,
        whisperModelSha256: _whisperModelSha256,
      );
  late final ManagedAsrBinaryInstaller _binaryInstaller =
      ManagedAsrBinaryInstaller(
        paths: _paths,
        archiveVerifier: _archiveVerifier,
        managedRuntimeBuildRevision: _managedRuntimeBuildRevision,
        download: _download,
        emitProgress: _emit,
        throwIfCancelled: _throwIfCancelled,
      );
  Process? _activeProcess;

  ManagedAsrRuntimeManager({
    required this.profileResolver,
    this.managedRootResolver,
    AsrDownloadHttpClientFactory? httpClientFactory,
    QwenRuntimeLauncher? qwenRuntimeLauncher,
    ZipBundleExtractor? zipExtractor,
  }) : httpClientFactory = httpClientFactory ?? AsrDownloadHttpClientFactory(),
       _qwenRuntimeLauncher = qwenRuntimeLauncher ?? QwenRuntimeLauncher(),
       _zipExtractor =
           zipExtractor ??
           ZipBundleExtractor(
             freeSpaceReader:
                 LocalAsrStoragePreflightService.readAvailableBytes,
           );

  @override
  Stream<AsrRuntimeInstallProgress> get progressStream =>
      _progressController.stream;

  @override
  bool get isInstalling => _installing;

  List<String> _ffmpegManagedCandidates(Directory root) {
    final bundled = BundledFfmpegResolver.resolveBundledExecutable('ffmpeg');
    return <String>[
      ?bundled,
      _paths.join(root.path, ['ffmpeg', 'bin', _paths.ffmpegName]),
    ];
  }

  @override
  Future<AsrRuntimeStatus> inspect(TranscriptionConfig config) async {
    final profile = await profileResolver.resolve(config);
    final root = await _paths.managedRoot();
    final repaired = await _repairPaths(profile.config, root);

    final ffmpeg = await _paths.resolveExecutable(
      repaired.ffmpegExecutable,
      managedCandidates: _ffmpegManagedCandidates(root),
      commandName: _paths.ffmpegName,
    );
    final whisper = await _paths.resolveExecutable(
      repaired.whisperExecutable,
      managedCandidates: [
        _paths.join(root.path, ['bundle', 'bin', _paths.whisperName]),
      ],
      commandName: _paths.whisperName,
    );
    final qwen = await _paths.resolveExecutable(
      repaired.qwenExecutable,
      managedCandidates: [
        _paths.join(root.path, ['bundle', 'bin', _paths.qwenName]),
      ],
      commandName: _paths.qwenName,
    );

    final qwenUsesManagedBundle = _paths.isManagedRuntimeExecutable(
      qwen,
      root,
      _paths.qwenName,
    );
    final managedRuntimeCurrent = await _paths.managedRuntimeBuildIsCurrent(
      root,
    );
    final qwenRuntimeReady =
        qwen != null && (!qwenUsesManagedBundle || managedRuntimeCurrent);

    final managedWhisperModel = _paths.join(root.path, [
      'models',
      'whisper',
      _whisperModelName,
    ]);
    final whisperModel = await _paths.resolveFile(
      repaired.modelPath,
      managedWhisperModel,
    );
    final whisperModelReady =
        whisperModel != null &&
        await _archiveVerifier.validWhisperModel(whisperModel);

    final qwenMarker = _paths.qwenReadyMarker(root, profile.profile);
    final markerReady = await _paths.qwenMarkerMatches(qwenMarker, repaired);
    final qwenModelLocal = await _paths.modelReferenceExists(
      repaired.qwenModelPath,
    );
    final alignerLocal = await _paths.modelReferenceExists(
      repaired.qwenAlignerModelPath,
    );
    final requiresManagedModelHealth = _archiveVerifier
        .profileSupportsManagedRuntime(profile.profile);
    final qwenModelReady =
        markerReady || (qwenModelLocal && !requiresManagedModelHealth);
    final alignerReady =
        markerReady || (alignerLocal && !requiresManagedModelHealth);

    final components = <AsrRuntimeComponentStatus>[
      _component(
        AsrRuntimeComponent.ffmpeg,
        'FFmpeg 音频处理',
        ffmpeg != null,
        readyDetail: '已自动找到音频处理组件',
        missingDetail: '尚未安装；可由 Elysium Player 自动安装',
        path: ffmpeg,
      ),
      _component(
        AsrRuntimeComponent.whisperRuntime,
        'Whisper 识别引擎',
        whisper != null,
        readyDetail: 'Whisper runtime 已就绪',
        missingDetail: '尚未安装；可由 Elysium Player 自动安装',
        path: whisper,
      ),
      _component(
        AsrRuntimeComponent.whisperModel,
        'Whisper large-v3 模型',
        whisperModelReady,
        readyDetail: '已找到 large-v3 模型；校验/修复时会核对 SHA-256',
        missingDetail: '需要下载约 3.1 GB 模型',
        path: whisperModelReady ? whisperModel : null,
      ),
      if (repaired.mode == TranscriptionMode.highestQuality) ...[
        _component(
          AsrRuntimeComponent.qwenRuntime,
          'Qwen3-ASR 识别引擎',
          qwenRuntimeReady,
          readyDetail: 'Qwen native runtime 已就绪',
          missingDetail:
              !_archiveVerifier.profileSupportsManagedRuntime(profile.profile)
              ? '当前自定义 Profile 需要在高级设置中指定 runtime'
              : qwenUsesManagedBundle && !managedRuntimeCurrent
              ? '检测到旧版 runtime；一键准备会自动下载修复版'
              : '尚未安装；可由 Elysium Player 自动安装',
          path: qwen,
          unavailable: !_archiveVerifier.profileSupportsManagedRuntime(
            profile.profile,
          ),
        ),
        _component(
          AsrRuntimeComponent.qwenModel,
          _paths.qwenModelLabel(repaired.qwenModelPath),
          qwenModelReady,
          readyDetail: markerReady ? 'Qwen 模型已下载并通过启动检查' : '已找到本地 Qwen 模型',
          missingDetail: qwenModelLocal
              ? '模型路径已存在，但还没有通过当前 runtime 启动检查'
              : '首次安装时会自动下载并缓存',
        ),
        _component(
          AsrRuntimeComponent.qwenAligner,
          'Qwen ForcedAligner 0.6B',
          alignerReady,
          readyDetail: markerReady
              ? 'ForcedAligner 已下载并通过启动检查'
              : '已找到本地 ForcedAligner',
          missingDetail: alignerLocal
              ? '模型路径已存在，但还没有通过当前 runtime 启动检查'
              : '首次安装时会自动下载并缓存',
        ),
      ],
    ];

    return AsrRuntimeStatus(
      profile: profile,
      components: components,
      managedRoot: root.path,
    );
  }

  @override
  Future<TranscriptionConfig> repair(TranscriptionConfig config) async {
    final profile = await profileResolver.resolve(config);
    final root = await _paths.managedRoot();
    return _repairPaths(profile.config, root);
  }

  Future<TranscriptionConfig> _repairPaths(
    TranscriptionConfig config,
    Directory root,
  ) async {
    final ffmpeg = await _paths.resolveExecutable(
      config.ffmpegExecutable,
      managedCandidates: _ffmpegManagedCandidates(root),
      commandName: _paths.ffmpegName,
    );
    final whisper = await _paths.resolveExecutable(
      config.whisperExecutable,
      managedCandidates: [
        _paths.join(root.path, ['bundle', 'bin', _paths.whisperName]),
      ],
      commandName: _paths.whisperName,
    );
    final qwen = await _paths.resolveExecutable(
      config.qwenExecutable,
      managedCandidates: [
        _paths.join(root.path, ['bundle', 'bin', _paths.qwenName]),
      ],
      commandName: _paths.qwenName,
    );

    final managedWhisperModel = _paths.join(root.path, [
      'models',
      'whisper',
      _whisperModelName,
    ]);
    final whisperModel = await _paths.resolveFile(
      config.modelPath,
      managedWhisperModel,
    );

    return config.copyWith(
      ffmpegExecutable: ffmpeg ?? config.ffmpegExecutable,
      whisperExecutable: whisper ?? config.whisperExecutable,
      qwenExecutable: qwen ?? config.qwenExecutable,
      modelPath: whisperModel ?? config.modelPath,
    );
  }

  @override
  Future<TranscriptionConfig> installRecommended(
    TranscriptionConfig config,
  ) async {
    if (_installing) {
      throw const TranscriptionException('识别环境正在安装，请稍候');
    }

    _installing = true;
    _transfer.reset();

    try {
      final profile = await profileResolver.resolve(config);
      if (!_archiveVerifier.profileSupportsManagedRuntime(profile.profile)) {
        throw const TranscriptionException(
          '自动安装目前支持 RTX 5080 和 Intel Mac Profile；'
          '自定义 Profile 请使用高级设置',
        );
      }

      final root = await _paths.managedRoot();
      await _paths.ensureDirectories(root);

      _emit(
        null,
        0.01,
        '正在检查本机已有的识别组件（此阶段不会下载）',
        phase: AsrRuntimeInstallPhase.checkingExisting,
      );

      var repaired = await _repairPaths(profile.config, root);

      var qwenPath = await _paths.resolveExecutable(
        repaired.qwenExecutable,
        managedCandidates: [
          _paths.join(root.path, ['bundle', 'bin', _paths.qwenName]),
        ],
        commandName: _paths.qwenName,
      );
      var whisperPath = await _paths.resolveExecutable(
        repaired.whisperExecutable,
        managedCandidates: [
          _paths.join(root.path, ['bundle', 'bin', _paths.whisperName]),
        ],
        commandName: _paths.whisperName,
      );

      final needsQwen = repaired.mode == TranscriptionMode.highestQuality;
      final qwenUsesManagedBundle = _paths.isManagedRuntimeExecutable(
        qwenPath,
        root,
        _paths.qwenName,
      );
      final managedRuntimeCurrent = await _paths.managedRuntimeBuildIsCurrent(
        root,
      );
      final needsManagedRuntimeRefresh =
          needsQwen && qwenUsesManagedBundle && !managedRuntimeCurrent;
      if (whisperPath == null ||
          (needsQwen && (qwenPath == null || needsManagedRuntimeRefresh))) {
        final installed = await _binaryInstaller.installManagedRuntimeBundle(
          root,
          profile.profile,
          proxyOverride: config.downloadProxy,
        );
        qwenPath = installed.$1;
        whisperPath = installed.$2;
      }

      _throwIfCancelled();

      var ffmpegPath = await _paths.resolveExecutable(
        repaired.ffmpegExecutable,
        managedCandidates: _ffmpegManagedCandidates(root),
        commandName: _paths.ffmpegName,
      );
      ffmpegPath ??= await _binaryInstaller.installFfmpeg(
        root,
        proxyOverride: config.downloadProxy,
      );

      _throwIfCancelled();

      final whisperModelPath = _paths.join(root.path, [
        'models',
        'whisper',
        _whisperModelName,
      ]);
      final whisperModelFile = File(whisperModelPath);
      final whisperModelExists = await whisperModelFile.exists();
      if (whisperModelExists) {
        _emit(
          AsrRuntimeComponent.whisperModel,
          0.35,
          '正在校验已有 Whisper large-v3 的 SHA-256（不会下载）',
          phase: AsrRuntimeInstallPhase.checkingExisting,
        );
      }
      final whisperModelValid = await _archiveVerifier.validWhisperModel(
        whisperModelPath,
        verifyHash: true,
      );
      if (!whisperModelValid) {
        if (whisperModelExists) {
          _emit(
            AsrRuntimeComponent.whisperModel,
            0.355,
            '已有 Whisper large-v3 未通过大小或 SHA-256 校验，将重新下载该模型',
            phase: AsrRuntimeInstallPhase.checkingExisting,
          );
        }
        await _installWhisperModel(
          root,
          whisperModelPath,
          proxyOverride: config.downloadProxy,
        );
      } else if (whisperModelExists) {
        _emit(
          AsrRuntimeComponent.whisperModel,
          0.69,
          '已有 Whisper large-v3 已通过 SHA-256 校验，将直接复用，不会下载',
          phase: AsrRuntimeInstallPhase.checkingExisting,
        );
      }

      _throwIfCancelled();

      repaired = profile.config.copyWith(
        qwenExecutable: qwenPath ?? profile.config.qwenExecutable,
        whisperExecutable: whisperPath,
        ffmpegExecutable: ffmpegPath,
        modelPath: whisperModelPath,
      );

      if (needsQwen) {
        final marker = _paths.qwenReadyMarker(root, profile.profile);
        final markerReady = await _paths.qwenMarkerMatches(marker, repaired);
        if (!markerReady) {
          final executable = qwenPath;
          if (executable == null) {
            throw const TranscriptionException('Qwen runtime 安装失败，请重新安装识别环境');
          }
          await _prepareQwenModels(
            root: root,
            executable: executable,
            config: repaired,
            profile: profile.profile,
          );
        }
      }

      final finalStatus = await inspect(repaired);
      if (!finalStatus.isReady) {
        throw const TranscriptionException('自动安装已结束，但仍有组件未通过检查，请点击“重新检测”或“修复”');
      }

      _emit(null, 1.0, '本地歌词识别环境已准备完成');
      return repaired;
    } finally {
      _activeProcess = null;
      _installing = false;
      _transfer.reset();
    }
  }

  Future<void> _installWhisperModel(
    Directory root,
    String targetPath, {
    required String proxyOverride,
  }) async {
    _emit(
      AsrRuntimeComponent.whisperModel,
      0.36,
      '正在下载 Whisper large-v3（约 3.1 GB，可断点续传）',
      phase: AsrRuntimeInstallPhase.downloading,
    );

    final target = File(targetPath);
    await target.parent.create(recursive: true);

    await _download(
      _whisperModelUri,
      target,
      component: AsrRuntimeComponent.whisperModel,
      startProgress: 0.36,
      endProgress: 0.68,
      resumable: true,
      proxyOverride: proxyOverride,
    );

    _emit(
      AsrRuntimeComponent.whisperModel,
      0.69,
      '正在校验刚下载的 Whisper large-v3 文件 SHA-256',
      phase: AsrRuntimeInstallPhase.verifying,
    );

    final valid = await _archiveVerifier.verifySha256(
      target.path,
      _whisperModelSha256,
    );
    if (!valid) {
      await target.delete();
      throw const TranscriptionException('Whisper 模型校验失败，已删除损坏文件，请重新安装');
    }
  }

  Future<void> _prepareQwenModels({
    required Directory root,
    required String executable,
    required TranscriptionConfig config,
    required TranscriptionProfilePreference profile,
  }) async {
    _emit(AsrRuntimeComponent.qwenModel, 0.72, '正在下载并准备 Qwen 模型；首次安装可能需要较长时间');

    final logTail = <String>[];

    void capture(String line) {
      if (logTail.length >= 60) logTail.removeAt(0);
      logTail.add(line);
      final lower = line.toLowerCase();
      if (lower.contains('download') ||
          lower.contains('fetch') ||
          lower.contains('loading')) {
        _emit(AsrRuntimeComponent.qwenModel, 0.78, '正在下载 / 加载 Qwen 模型，请保持网络连接');
      }
    }

    // The same authenticated launch as transcription: the runtime binds
    // 127.0.0.1:0 itself, receives its session secret on stdin and must
    // prove that secret before the readiness marker is written. A squatter
    // answering /healthz can no longer mark the models as prepared.
    QwenRuntimeSession? session;
    try {
      session = await _qwenRuntimeLauncher.start(
        executable: executable,
        serveArguments: QwenRuntimeSessionProtocol.serveArguments(config),
        workingDirectory: File(executable).parent.path,
        startupTimeout: _qwenPreparationTimeout,
        isCancelled: () => _transfer.isRequested,
        onLogLine: capture,
        onProcessStarted: (process) => _activeProcess = process,
      );
      _throwIfCancelled();

      final marker = _paths.qwenReadyMarker(root, profile);
      await marker.parent.create(recursive: true);
      await marker.writeAsString(
        jsonEncode({
          'preparedAt': DateTime.now().toUtc().toIso8601String(),
          'qwenModel': config.qwenModelPath,
          'alignerModel': config.qwenAlignerModelPath,
          'device': config.qwenDevice,
          'dtype': config.qwenDtype,
          'runtimePatchRevision': _managedRuntimeBuildRevision,
        }),
        flush: true,
      );
      _emit(
        AsrRuntimeComponent.qwenAligner,
        0.96,
        'Qwen 与 ForcedAligner 已准备完成',
      );
    } on QwenRuntimeLaunchException catch (error) {
      _throwIfCancelled();
      final details = error.details.isEmpty
          ? logTail.join('\n')
          : error.details;
      throw switch (error.failure) {
        QwenRuntimeLaunchFailure.startFailed => TranscriptionException(
          '无法启动 Qwen 模型准备程序',
          details: details,
        ),
        QwenRuntimeLaunchFailure.startupTimeout => TranscriptionException(
          'Qwen 模型准备超时',
          details: details,
        ),
        QwenRuntimeLaunchFailure.unsupportedRuntime => TranscriptionException(
          'Qwen runtime 版本过旧，不支持本地会话认证，请重新安装识别引擎',
          details: details,
        ),
        QwenRuntimeLaunchFailure.identityRejected ||
        QwenRuntimeLaunchFailure.identityUnreachable => TranscriptionException(
          'Qwen 模型准备失败：本地服务身份验证未通过',
          details: details,
        ),
        QwenRuntimeLaunchFailure.cancelled =>
          const TranscriptionException.cancelled('识别环境安装已取消'),
        QwenRuntimeLaunchFailure.exitedDuringStartup => TranscriptionException(
          'Qwen 模型准备失败',
          details: details,
        ),
      };
    } finally {
      _activeProcess = null;
      await session?.close();
    }
  }

  Future<void> _download(
    Uri uri,
    File target, {
    required AsrRuntimeComponent component,
    required double startProgress,
    required double endProgress,
    bool resumable = false,
    int? expectedBytes,
    String proxyOverride = '',
  }) async {
    final part = ResumableFileDownload.partFileFor(target);
    final label = switch (component) {
      AsrRuntimeComponent.whisperModel => 'Whisper large-v3',
      AsrRuntimeComponent.ffmpeg => 'FFmpeg',
      _ => 'Elysium Player 识别引擎',
    };
    // Only the large resumable transfers keep their part file on a network
    // error; the others report the raw error to their callers.
    final keepsPartFile =
        component == AsrRuntimeComponent.whisperModel ||
        (component == AsrRuntimeComponent.qwenRuntime && resumable);

    try {
      await _downloader.fetch(
        uri,
        part,
        cancellation: _transfer,
        proxy: proxyOverride,
        resume: resumable,
        expectedBytes: expectedBytes,
        onRetry: (retry) => _emit(
          component,
          startProgress,
          describeDownloadRetry(label, retry),
          phase: AsrRuntimeInstallPhase.downloading,
          downloadedBytes: retry.keptBytes,
          totalBytes: retry.totalBytes,
        ),
        onProgress: (progress) {
          final fraction = progress.fraction;
          _emit(
            component,
            startProgress + (endProgress - startProgress) * (fraction ?? 0),
            fraction == null ? '正在下载…' : '正在下载 ${_percent(fraction)}',
            phase: AsrRuntimeInstallPhase.downloading,
            downloadedBytes: progress.receivedBytes,
            totalBytes: progress.totalBytes,
            bytesPerSecond: progress.bytesPerSecond,
            estimatedRemaining: progress.estimatedRemaining,
          );
        },
      );
      await ResumableFileDownload.promote(part, target);
    } on ResumableDownloadException catch (error) {
      throw switch (error.failure) {
        // The runtime bundle's caller explains a missing release itself.
        DownloadFailure.httpStatus
            when component != AsrRuntimeComponent.whisperModel =>
          HttpException('HTTP ${error.statusCode}', uri: uri),
        DownloadFailure.httpStatus => TranscriptionException(
          '下载 $label 失败，已保留断点文件',
          details: 'HTTP ${error.statusCode}',
        ),
        DownloadFailure.inconsistentResume => TranscriptionException(
          '$label 断点续传响应无效，已清理临时文件',
          details: 'Content-Range: ${error.contentRange}',
        ),
        DownloadFailure.incomplete => TranscriptionException(
          '$label 下载未完成，已保留断点并将自动续传',
          details: error.sizeDetails,
        ),
        DownloadFailure.oversized => TranscriptionException(
          '$label 下载大小异常，已清理损坏的临时文件',
          details: error.sizeDetails,
        ),
      };
    } on TranscriptionException {
      rethrow;
    } catch (error) {
      if (!keepsPartFile) rethrow;
      throw TranscriptionException(
        '下载 $label 失败，已保留断点文件',
        details: error.toString(),
      );
    }
  }

  AsrRuntimeComponentStatus _component(
    AsrRuntimeComponent component,
    String label,
    bool ready, {
    required String readyDetail,
    required String missingDetail,
    String? path,
    bool unavailable = false,
  }) {
    return AsrRuntimeComponentStatus(
      component: component,
      state: unavailable && !ready
          ? AsrRuntimeComponentState.unavailable
          : ready
          ? AsrRuntimeComponentState.ready
          : AsrRuntimeComponentState.missing,
      label: label,
      detail: ready ? readyDetail : missingDetail,
      resolvedPath: path,
    );
  }

  String _percent(double fraction) {
    return '${(fraction * 100).clamp(0, 100).toStringAsFixed(0)}%';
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
    if (!_installing) return;
    _transfer.cancel();
    _activeProcess?.kill();
    _activeProcess = null;
  }

  Future<void> dispose() async {
    _transfer.cancel();
    _activeProcess?.kill();
    await _progressController.close();
  }
}
