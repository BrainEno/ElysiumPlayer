import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'ffmpeg_runtime_release.dart';

import '../../../../core/media/bundled_ffmpeg_resolver.dart';
import '../../domain/models/transcription_models.dart';
import '../../domain/services/asr_runtime_manager.dart';
import '../../domain/services/transcription_profile_resolver.dart';
import 'asr_download_http_client_factory.dart';
import 'asr_endpoints.dart';
import 'local_asr_storage_preflight_service.dart';
import 'managed_asr_archive_verifier.dart';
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
        final installed = await _installManagedRuntimeBundle(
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
      ffmpegPath ??= await _installFfmpeg(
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

  Future<(String, String)> _installManagedRuntimeBundle(
    Directory root,
    TranscriptionProfilePreference profile, {
    required String proxyOverride,
  }) async {
    _emit(
      AsrRuntimeComponent.qwenRuntime,
      0.05,
      '识别引擎缺失或版本不匹配，正在下载 Elysium Player 识别引擎',
      phase: AsrRuntimeInstallPhase.downloading,
    );

    final downloads = Directory(_paths.join(root.path, ['downloads']));
    final archive = File(_paths.join(downloads.path, ['asr-runtime.zip']));
    final metadata = await _archiveVerifier.fetchRuntimeReleaseAssetMetadata(
      profile,
      proxyOverride: proxyOverride,
    );

    // A bundle that was downloaded and verified before is kept after a
    // failed extraction, so a retry installs from it instead of fetching
    // 1.2 GB again.
    final reusedArchive = await _archiveVerifier.verifiedArchiveOnDisk(
      archive,
      sizeBytes: metadata.sizeBytes,
      sha256: metadata.sha256,
      onCheckingExisting: () => _emit(
        AsrRuntimeComponent.qwenRuntime,
        0.05,
        '发现已下载的识别引擎安装包，正在校验是否可直接使用',
        phase: AsrRuntimeInstallPhase.checkingExisting,
      ),
    );
    if (reusedArchive) {
      _emit(
        AsrRuntimeComponent.qwenRuntime,
        0.225,
        '已找到上次下载并校验通过的识别引擎安装包，跳过下载',
        phase: AsrRuntimeInstallPhase.checkingExisting,
        downloadedBytes: metadata.sizeBytes,
        totalBytes: metadata.sizeBytes,
      );
    } else {
      try {
        await _download(
          metadata.downloadUri,
          archive,
          component: AsrRuntimeComponent.qwenRuntime,
          startProgress: 0.05,
          endProgress: 0.22,
          resumable: true,
          expectedBytes: metadata.sizeBytes,
          proxyOverride: proxyOverride,
        );
      } on HttpException catch (error) {
        throw TranscriptionException(
          '无法下载 Elysium Player Qwen runtime。'
          '可能是当前版本的 runtime release 尚未发布，请稍后重试。',
          details: error.message,
        );
      }

      _throwIfCancelled();
      _emit(
        AsrRuntimeComponent.qwenRuntime,
        0.225,
        '正在校验 Elysium Player 识别引擎完整性（刚下载的文件）',
        phase: AsrRuntimeInstallPhase.verifying,
      );

      final actualSize = await archive.length();
      if (actualSize != metadata.sizeBytes) {
        await archive.delete();
        throw TranscriptionException(
          '识别引擎安装包大小校验失败，已删除损坏文件，请重新安装',
          details: 'expected=${metadata.sizeBytes}, actual=$actualSize',
        );
      }

      final checksumValid = await _archiveVerifier.verifySha256(
        archive.path,
        metadata.sha256,
      );
      if (!checksumValid) {
        await archive.delete();
        throw const TranscriptionException(
          '识别引擎安装包 SHA-256 校验失败，已删除损坏文件，请重新安装',
        );
      }
    }

    final bundle = Directory(_paths.join(root.path, ['bundle']));
    final staging = Directory(_paths.join(root.path, ['bundle.staging']));
    final backup = Directory(_paths.join(root.path, ['bundle.previous']));
    if (await staging.exists()) {
      await staging.delete(recursive: true);
    }
    await staging.create(recursive: true);

    try {
      _emit(
        AsrRuntimeComponent.qwenRuntime,
        0.23,
        '正在安装本地识别引擎',
        phase: AsrRuntimeInstallPhase.installing,
      );
      final extraction = await _archiveVerifier.extractZip(
        archive.path,
        staging.path,
      );

      final manifest = await _paths.findFile(
        staging,
        ManagedAsrArchiveVerifier.runtimeManifestName,
      );
      if (manifest == null) {
        throw await _archiveVerifier.missingManifestError(extraction, staging);
      }
      String? actualPatchRevision;
      try {
        final decoded = jsonDecode(await manifest.readAsString());
        if (decoded is Map) {
          actualPatchRevision = decoded['runtimePatchRevision']?.toString();
        }
      } catch (_) {
        actualPatchRevision = null;
      }
      if (actualPatchRevision != _managedRuntimeBuildRevision) {
        throw TranscriptionException(
          '识别引擎安装包版本不匹配，已拒绝替换现有 runtime',
          details:
              'expected=$_managedRuntimeBuildRevision, actual=$actualPatchRevision',
        );
      }

      final qwen = await _paths.findFile(staging, _paths.qwenName);
      final whisper = await _paths.findFile(staging, _paths.whisperName);
      if (qwen == null || whisper == null) {
        throw const TranscriptionException('识别引擎安装包不完整，已保留现有 runtime');
      }

      if (!Platform.isWindows) {
        await _paths.makeExecutable(qwen.path);
        await _paths.makeExecutable(whisper.path);
      }

      await _archiveVerifier.verifyExecutable(qwen.path, const [
        '--help',
      ], 'Qwen3-ASR runtime');
      await _archiveVerifier.verifyExecutable(whisper.path, const [
        '--help',
      ], 'Whisper runtime');

      final bin = Directory(_paths.join(staging.path, ['bin']));
      await bin.create(recursive: true);
      final qwenTarget = File(_paths.join(bin.path, [_paths.qwenName]));
      if (qwen.path != qwenTarget.path) {
        await qwen.copy(qwenTarget.path);
        if (!Platform.isWindows) await _paths.makeExecutable(qwenTarget.path);
      }
      final whisperTarget = File(_paths.join(bin.path, [_paths.whisperName]));
      if (whisper.path != whisperTarget.path) {
        await whisper.copy(whisperTarget.path);
        if (!Platform.isWindows)
          await _paths.makeExecutable(whisperTarget.path);
      }

      await _archiveVerifier.verifyExecutable(qwenTarget.path, const [
        '--help',
      ], '已安装的 Qwen3-ASR runtime');
      await _archiveVerifier.verifyExecutable(whisperTarget.path, const [
        '--help',
      ], '已安装的 Whisper runtime');

      if (await backup.exists()) {
        await backup.delete(recursive: true);
      }
      var oldBundleMoved = false;
      try {
        if (await bundle.exists()) {
          await bundle.rename(backup.path);
          oldBundleMoved = true;
        }
        await staging.rename(bundle.path);

        final revisionMarker = _paths.managedRuntimeBuildMarker(root);
        final tempMarker = File('${revisionMarker.path}.tmp');
        await revisionMarker.parent.create(recursive: true);
        await tempMarker.writeAsString(
          '$_managedRuntimeBuildRevision\n',
          flush: true,
        );
        if (await revisionMarker.exists()) {
          await revisionMarker.delete();
        }
        await tempMarker.rename(revisionMarker.path);
      } catch (_) {
        if (await bundle.exists()) {
          await bundle.delete(recursive: true);
        }
        if (oldBundleMoved && await backup.exists()) {
          await backup.rename(bundle.path);
        }
        rethrow;
      }

      if (await backup.exists()) {
        try {
          await backup.delete(recursive: true);
        } catch (_) {
          // The new verified runtime is active; the old bundle may be locked.
        }
      }
      return (
        _paths.join(bundle.path, ['bin', _paths.qwenName]),
        _paths.join(bundle.path, ['bin', _paths.whisperName]),
      );
    } catch (_) {
      if (await staging.exists()) {
        await staging.delete(recursive: true);
      }
      rethrow;
    }
  }

  Future<String> _installFfmpeg(
    Directory root, {
    required String proxyOverride,
  }) async {
    final ffmpegRoot = Directory(_paths.join(root.path, ['ffmpeg']));
    final staging = Directory(_paths.join(root.path, ['ffmpeg-staging']));
    final backup = Directory(_paths.join(root.path, ['ffmpeg-backup']));

    // Recover a previously interrupted swap before starting another install.
    if (await backup.exists()) {
      if (await ffmpegRoot.exists()) {
        final currentExecutable = File(
          _paths.join(ffmpegRoot.path, ['bin', _paths.ffmpegName]),
        );
        var currentInstallValid = await currentExecutable.exists();
        if (currentInstallValid) {
          try {
            await _archiveVerifier.verifyExecutable(
              currentExecutable.path,
              const ['-version'],
              'FFmpeg',
            );
          } catch (_) {
            currentInstallValid = false;
          }
        }

        if (currentInstallValid) {
          await backup.delete(recursive: true);
        } else {
          await ffmpegRoot.delete(recursive: true);
          await backup.rename(ffmpegRoot.path);
        }
      } else {
        await backup.rename(ffmpegRoot.path);
      }
    }
    if (await staging.exists()) {
      await staging.delete(recursive: true);
    }

    _emit(
      AsrRuntimeComponent.ffmpeg,
      0.25,
      'FFmpeg 缺失或无法启动，正在下载 FFmpeg 音频处理组件',
      phase: AsrRuntimeInstallPhase.downloading,
    );

    final downloads = Directory(_paths.join(root.path, ['downloads']));
    final archive = File(_paths.join(downloads.path, ['ffmpeg.zip']));
    final platform = Platform.isWindows
        ? 'windows'
        : Platform.isMacOS
        ? 'macos'
        : Platform.isLinux
        ? 'linux'
        : 'unsupported';
    final architecture = Platform.isWindows
        ? 'x64'
        : await _runtimeArchitecture();
    final release = FfmpegRuntimeRelease.forTarget(
      platform: platform,
      architecture: architecture,
    );

    final reuseFfmpegArchive =
        await archive.exists() &&
        await _archiveVerifier.verifySha256(archive.path, release.sha256);
    if (!reuseFfmpegArchive) {
      await _download(
        release.downloadUri,
        archive,
        component: AsrRuntimeComponent.ffmpeg,
        startProgress: 0.25,
        endProgress: 0.34,
        proxyOverride: proxyOverride,
      );
    }

    if (!await _archiveVerifier.verifySha256(archive.path, release.sha256)) {
      try {
        if (await archive.exists()) await archive.delete();
      } catch (_) {
        // Preserve the integrity error as the primary diagnostic.
      }
      throw TranscriptionException(
        'FFmpeg 安装包 SHA-256 校验失败，已拒绝安装。',
        details: '目标版本：${release.version}\n期望摘要：${release.sha256}',
      );
    }

    await staging.create(recursive: true);
    try {
      await _archiveVerifier.extractZip(archive.path, staging.path);
      final ffmpeg = await _paths.findFile(staging, _paths.ffmpegName);
      if (ffmpeg == null) {
        throw const TranscriptionException('FFmpeg 安装包中没有找到可执行文件');
      }

      final managedBin = Directory(_paths.join(staging.path, ['bin']));
      await managedBin.create(recursive: true);
      final stagedExecutable = File(
        _paths.join(managedBin.path, [_paths.ffmpegName]),
      );
      if (ffmpeg.path != stagedExecutable.path) {
        await ffmpeg.copy(stagedExecutable.path);
      }
      if (!Platform.isWindows) {
        await _paths.makeExecutable(stagedExecutable.path);
      }
      await _archiveVerifier.verifyExecutable(stagedExecutable.path, const [
        '-version',
      ], 'FFmpeg');

      // Keep the old working installation until the candidate is verified.
      if (await ffmpegRoot.exists()) {
        await ffmpegRoot.rename(backup.path);
      }
      try {
        await staging.rename(ffmpegRoot.path);
      } catch (_) {
        if (!await ffmpegRoot.exists() && await backup.exists()) {
          await backup.rename(ffmpegRoot.path);
        }
        rethrow;
      }

      if (await backup.exists()) {
        try {
          await backup.delete(recursive: true);
        } catch (_) {
          // The valid new install is active; retry cleanup on the next run.
        }
      }
      return _paths.join(ffmpegRoot.path, ['bin', _paths.ffmpegName]);
    } finally {
      if (await staging.exists()) {
        try {
          await staging.delete(recursive: true);
        } catch (_) {
          // A staging remnant is cleaned up on the next installation attempt.
        }
      }
    }
  }

  Future<String> _runtimeArchitecture() async {
    final executable = Platform.isMacOS ? '/usr/bin/uname' : 'uname';
    final result = await Process.run(executable, const ['-m']);
    if (result.exitCode != 0) {
      throw TranscriptionException(
        '无法检测 FFmpeg 运行时架构',
        details: result.stderr.toString(),
      );
    }

    final machine = result.stdout.toString().trim().toLowerCase();
    if (machine == 'x86_64' || machine == 'amd64') return 'x64';
    if (machine == 'arm64' || machine == 'aarch64') return 'arm64';
    throw TranscriptionException('当前设备架构没有受支持的 FFmpeg 运行时', details: machine);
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
