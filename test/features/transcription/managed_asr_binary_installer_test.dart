import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/asr_download_http_client_factory.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/managed_asr_archive_verifier.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/managed_asr_binary_installer.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/managed_asr_runtime_paths.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/resumable_file_download.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/runtime_release_asset_metadata.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/zip_bundle_extractor.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/asr_runtime_manager.dart';

class _StubArchiveVerifier extends ManagedAsrArchiveVerifier {
  _StubArchiveVerifier({this.metadata, this.sha256Valid = false})
    : super(
        httpClientFactory: AsrDownloadHttpClientFactory(),
        transfer: AsrTransferCancellation(),
        zipExtractor: ZipBundleExtractor(),
        downloadTimeout: const Duration(seconds: 5),
        runtimeReleaseTag: 'asr-runtime-v3',
        whisperModelSha256: '0' * 64,
      );

  final RuntimeReleaseAssetMetadata? metadata;
  final bool sha256Valid;

  @override
  Future<RuntimeReleaseAssetMetadata> fetchRuntimeReleaseAssetMetadata(
    TranscriptionProfilePreference profile, {
    required String proxyOverride,
  }) async {
    return metadata!;
  }

  @override
  Future<bool> verifiedArchiveOnDisk(
    File archive, {
    required int sizeBytes,
    required String sha256,
    void Function()? onCheckingExisting,
  }) async {
    return false;
  }

  @override
  Future<bool> verifySha256(String filePath, String expectedSha256) async {
    return sha256Valid;
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'managed_asr_binary_installer_test_',
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('ManagedAsrBinaryInstaller architecture detection', () {
    test('normalizes supported architectures and rejects unknown ones', () {
      expect(
        ManagedAsrBinaryInstaller.normalizeMachineArchitecture('x86_64\n'),
        'x64',
      );
      expect(
        ManagedAsrBinaryInstaller.normalizeMachineArchitecture('AMD64'),
        'x64',
      );
      expect(
        ManagedAsrBinaryInstaller.normalizeMachineArchitecture('arm64'),
        'arm64',
      );
      expect(
        ManagedAsrBinaryInstaller.normalizeMachineArchitecture('aarch64'),
        'arm64',
      );
      expect(
        () => ManagedAsrBinaryInstaller.normalizeMachineArchitecture('riscv64'),
        throwsA(isA<TranscriptionException>()),
      );
    });

    test('uses /usr/bin/uname on macOS and propagates non-zero exit', () async {
      String? invokedExecutable;
      final arch = await ManagedAsrBinaryInstaller.detectRuntimeArchitecture(
        isMacOS: true,
        runProcess: (executable, args) async {
          invokedExecutable = executable;
          expect(args, const ['-m']);
          return ProcessResult(1, 0, 'arm64\n', '');
        },
      );
      expect(invokedExecutable, '/usr/bin/uname');
      expect(arch, 'arm64');

      await expectLater(
        ManagedAsrBinaryInstaller.detectRuntimeArchitecture(
          isMacOS: false,
          runProcess: (_, _) async => ProcessResult(1, 1, '', 'uname failed'),
        ),
        throwsA(
          isA<TranscriptionException>().having(
            (e) => e.message,
            'message',
            contains('无法检测 FFmpeg 运行时架构'),
          ),
        ),
      );
    });
  });

  group('ManagedAsrBinaryInstaller install flows', () {
    test(
      'installFfmpeg restores interrupted backup and deletes corrupt archive on SHA-256 mismatch',
      () async {
        final paths = ManagedAsrRuntimePaths(
          managedRootResolver: () async => tempDir,
          managedRuntimeBuildRevision: 'rev-1',
        );
        final backupDir = Directory(
          paths.join(tempDir.path, ['ffmpeg-backup']),
        );
        await backupDir.create(recursive: true);
        final markerFile = File(paths.join(backupDir.path, ['restored.txt']));
        await markerFile.writeAsString('ok');

        final emitted = <AsrRuntimeComponent?>[];
        var downloadCalled = false;
        final installer = ManagedAsrBinaryInstaller(
          paths: paths,
          archiveVerifier: _StubArchiveVerifier(sha256Valid: false),
          managedRuntimeBuildRevision: 'rev-1',
          platformOverride: 'macos',
          architectureDetector: () async => 'arm64',
          download:
              (
                uri,
                destination, {
                required component,
                required startProgress,
                required endProgress,
                bool resumable = false,
                int? expectedBytes,
                required proxyOverride,
              }) async {
                downloadCalled = true;
                await destination.parent.create(recursive: true);
                await destination.writeAsBytes(const <int>[1, 2, 3, 4]);
              },
          emitProgress:
              (
                component,
                progress,
                message, {
                AsrRuntimeInstallPhase phase = AsrRuntimeInstallPhase.preparing,
                downloadedBytes,
                totalBytes,
                bytesPerSecond,
                estimatedRemaining,
              }) {
                emitted.add(component);
              },
          throwIfCancelled: () {},
        );

        await expectLater(
          installer.installFfmpeg(tempDir, proxyOverride: ''),
          throwsA(
            isA<TranscriptionException>().having(
              (e) => e.message,
              'message',
              contains('SHA-256 校验失败'),
            ),
          ),
        );

        expect(downloadCalled, isTrue);
        expect(emitted, contains(AsrRuntimeComponent.ffmpeg));
        // Backup directory should have been restored into ffmpeg/.
        expect(
          await File(
            paths.join(tempDir.path, ['ffmpeg', 'restored.txt']),
          ).exists(),
          isTrue,
        );
        // Corrupt archive should have been deleted.
        expect(
          await File(
            paths.join(tempDir.path, ['downloads', 'ffmpeg.zip']),
          ).exists(),
          isFalse,
        );
      },
    );

    test(
      'installManagedRuntimeBundle wraps HttpException and rejects wrong archive size',
      () async {
        final paths = ManagedAsrRuntimePaths(
          managedRootResolver: () async => tempDir,
          managedRuntimeBuildRevision: 'rev-1',
        );
        final metadata = RuntimeReleaseAssetMetadata(
          name: 'asr-runtime.zip',
          downloadUri: Uri.parse('https://example.com/asr-runtime.zip'),
          sizeBytes: 1024,
          sha256: 'a' * 64,
        );

        final httpFailInstaller = ManagedAsrBinaryInstaller(
          paths: paths,
          archiveVerifier: _StubArchiveVerifier(metadata: metadata),
          managedRuntimeBuildRevision: 'rev-1',
          download:
              (
                uri,
                destination, {
                required component,
                required startProgress,
                required endProgress,
                bool resumable = false,
                int? expectedBytes,
                required proxyOverride,
              }) async {
                throw const HttpException('404 Not Found');
              },
          emitProgress:
              (
                component,
                progress,
                message, {
                AsrRuntimeInstallPhase phase = AsrRuntimeInstallPhase.preparing,
                downloadedBytes,
                totalBytes,
                bytesPerSecond,
                estimatedRemaining,
              }) {},
          throwIfCancelled: () {},
        );

        await expectLater(
          httpFailInstaller.installManagedRuntimeBundle(
            tempDir,
            TranscriptionProfilePreference.automatic,
            proxyOverride: '',
          ),
          throwsA(
            isA<TranscriptionException>().having(
              (e) => e.message,
              'message',
              contains('无法下载 Elysium Player Qwen runtime'),
            ),
          ),
        );

        final sizeMismatchInstaller = ManagedAsrBinaryInstaller(
          paths: paths,
          archiveVerifier: _StubArchiveVerifier(metadata: metadata),
          managedRuntimeBuildRevision: 'rev-1',
          download:
              (
                uri,
                destination, {
                required component,
                required startProgress,
                required endProgress,
                bool resumable = false,
                int? expectedBytes,
                required proxyOverride,
              }) async {
                await destination.parent.create(recursive: true);
                await destination.writeAsBytes(const <int>[1, 2, 3]);
              },
          emitProgress:
              (
                component,
                progress,
                message, {
                AsrRuntimeInstallPhase phase = AsrRuntimeInstallPhase.preparing,
                downloadedBytes,
                totalBytes,
                bytesPerSecond,
                estimatedRemaining,
              }) {},
          throwIfCancelled: () {},
        );

        await expectLater(
          sizeMismatchInstaller.installManagedRuntimeBundle(
            tempDir,
            TranscriptionProfilePreference.automatic,
            proxyOverride: '',
          ),
          throwsA(
            isA<TranscriptionException>().having(
              (e) => e.message,
              'message',
              contains('大小校验失败'),
            ),
          ),
        );

        expect(
          await File(
            paths.join(tempDir.path, ['downloads', 'asr-runtime.zip']),
          ).exists(),
          isFalse,
        );
      },
    );
  });
}
