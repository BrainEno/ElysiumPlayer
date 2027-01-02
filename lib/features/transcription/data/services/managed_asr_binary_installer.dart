import 'dart:convert';
import 'dart:io';

import '../../domain/models/transcription_models.dart';
import '../../domain/services/asr_runtime_manager.dart';
import 'ffmpeg_runtime_release.dart';
import 'managed_asr_archive_verifier.dart';
import 'managed_asr_runtime_paths.dart';

typedef AsrBinaryDownloadCallback =
    Future<void> Function(
      Uri uri,
      File destination, {
      required AsrRuntimeComponent component,
      required double startProgress,
      required double endProgress,
      bool resumable,
      int? expectedBytes,
      required String proxyOverride,
    });

typedef AsrBinaryProgressEmitter =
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

/// Downloads, verifies, extracts, and atomically swaps managed native ASR
/// runtime binaries (Qwen/Whisper bundle and FFmpeg) inside the managed root.
class ManagedAsrBinaryInstaller {
  final ManagedAsrRuntimePaths _paths;
  final ManagedAsrArchiveVerifier _archiveVerifier;
  final String _managedRuntimeBuildRevision;
  final AsrBinaryDownloadCallback _download;
  final AsrBinaryProgressEmitter _emit;
  final void Function() _throwIfCancelled;
  final Future<String> Function() _architectureDetector;
  final String? _platformOverride;

  ManagedAsrBinaryInstaller({
    required ManagedAsrRuntimePaths paths,
    required ManagedAsrArchiveVerifier archiveVerifier,
    required String managedRuntimeBuildRevision,
    required AsrBinaryDownloadCallback download,
    required AsrBinaryProgressEmitter emitProgress,
    required void Function() throwIfCancelled,
    Future<String> Function()? architectureDetector,
    String? platformOverride,
  }) : _paths = paths,
       _archiveVerifier = archiveVerifier,
       _managedRuntimeBuildRevision = managedRuntimeBuildRevision,
       _download = download,
       _emit = emitProgress,
       _throwIfCancelled = throwIfCancelled,
       _architectureDetector =
           architectureDetector ?? detectRuntimeArchitecture,
       _platformOverride = platformOverride;

  /// Installs or atomically upgrades the managed Qwen3-ASR + Whisper native
  /// runtime bundle under `<root>/bundle/bin`, returning `(qwenPath, whisperPath)`.
  Future<(String, String)> installManagedRuntimeBundle(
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
        if (!Platform.isWindows) {
          await _paths.makeExecutable(qwenTarget.path);
        }
      }
      final whisperTarget = File(_paths.join(bin.path, [_paths.whisperName]));
      if (whisper.path != whisperTarget.path) {
        await whisper.copy(whisperTarget.path);
        if (!Platform.isWindows) {
          await _paths.makeExecutable(whisperTarget.path);
        }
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

  /// Installs or atomically replaces the managed FFmpeg executable under
  /// `<root>/ffmpeg/bin`, recovering from any interrupted prior swap.
  Future<String> installFfmpeg(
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
    final platform =
        _platformOverride ??
        (Platform.isWindows
            ? 'windows'
            : Platform.isMacOS
            ? 'macos'
            : Platform.isLinux
            ? 'linux'
            : 'unsupported');
    final architecture = platform == 'windows'
        ? 'x64'
        : await _architectureDetector();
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
        if (await archive.exists()) {
          await archive.delete();
        }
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

  /// Detects the host CPU architecture (`x64` or `arm64`) via `uname -m`.
  static Future<String> detectRuntimeArchitecture({
    Future<ProcessResult> Function(String, List<String>)? runProcess,
    bool? isMacOS,
  }) async {
    final runner = runProcess ?? Process.run;
    final executable = (isMacOS ?? Platform.isMacOS)
        ? '/usr/bin/uname'
        : 'uname';
    final result = await runner(executable, const ['-m']);
    if (result.exitCode != 0) {
      throw TranscriptionException(
        '无法检测 FFmpeg 运行时架构',
        details: result.stderr.toString(),
      );
    }
    return normalizeMachineArchitecture(result.stdout.toString());
  }

  /// Normalizes `uname -m` output into a supported FFmpeg release architecture.
  static String normalizeMachineArchitecture(String rawMachine) {
    final machine = rawMachine.trim().toLowerCase();
    if (machine == 'x86_64' || machine == 'amd64') return 'x64';
    if (machine == 'arm64' || machine == 'aarch64') return 'arm64';
    throw TranscriptionException('当前设备架构没有受支持的 FFmpeg 运行时', details: machine);
  }
}
