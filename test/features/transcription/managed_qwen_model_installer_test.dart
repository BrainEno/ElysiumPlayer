import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/asr_download_http_client_factory.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/asr_model_file_downloader.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/asr_model_integrity_verifier.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/asr_model_metadata_client.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/managed_qwen_model_installer.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/resumable_file_download.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/asr_runtime_manager.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'managed_qwen_model_installer_test_',
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  ManagedQwenModelInstaller createInstaller({
    void Function(AsrRuntimeComponent?, double, String)? onProgress,
  }) {
    final httpFactory = AsrDownloadHttpClientFactory();
    final transfer = AsrTransferCancellation();
    final metadataClient = AsrModelMetadataClient(
      httpClientFactory: httpFactory,
      downloadEndpoints: AsrModelDownloadEndpoints.official,
      transfer: transfer,
      timeout: const Duration(seconds: 5),
      modelLabel: ManagedQwenModelInstaller.modelLabel,
    );
    final integrityVerifier = AsrModelIntegrityVerifier(
      modelFiles: ManagedQwenModelInstaller.modelFiles,
      transfer: transfer,
    );
    final downloader = ResumableFileDownload(
      clientFactory: httpFactory,
      timeout: const Duration(seconds: 5),
      transientRetries: 1,
      retryDelay: Duration.zero,
    );
    final fileDownloader = AsrModelFileDownloader(
      metadataClient: metadataClient,
      integrityVerifier: integrityVerifier,
      downloader: downloader,
      transfer: transfer,
      downloadEndpoints: AsrModelDownloadEndpoints.official,
    );
    return ManagedQwenModelInstaller(
      metadataClient: metadataClient,
      integrityVerifier: integrityVerifier,
      fileDownloader: fileDownloader,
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
            onProgress?.call(component, progress, message);
          },
      throwIfCancelled: transfer.throwIfRequested,
    );
  }

  Future<void> writeCompleteModelDir(
    Directory dir,
    String modelId, {
    bool writeIntegrityMarker = true,
  }) async {
    await dir.create(recursive: true);
    final files = ManagedQwenModelInstaller.modelFiles[modelId]!;
    final markerEntries = <Map<String, Object?>>[];
    for (final fileName in files) {
      final file = File(
        ManagedQwenModelInstaller.joinPath(dir.path, [fileName]),
      );
      final content = 'payload-$fileName';
      await file.writeAsString(content);
      final sha = sha256.convert(utf8.encode(content)).toString();
      markerEntries.add({
        'name': fileName,
        'etag': sha,
        'sizeBytes': content.length,
        'sha256': sha,
        'source': 'huggingFace',
      });
    }
    if (writeIntegrityMarker) {
      final marker = File(
        ManagedQwenModelInstaller.joinPath(dir.path, [
          '.lyricforge-model.json',
        ]),
      );
      await marker.writeAsString(
        jsonEncode({
          'schemaVersion': 2,
          'modelId': modelId,
          'verifiedAt': DateTime.now().toUtc().toIso8601String(),
          'files': markerEntries,
        }),
      );
    }
  }

  test('maps profiles, labels, and sanitized model directories cleanly', () {
    expect(
      ManagedQwenModelInstaller.qwenModelForProfile(
        TranscriptionProfilePreference.rtx5080HighQuality,
      ),
      ManagedQwenModelInstaller.qwen17,
    );
    expect(
      ManagedQwenModelInstaller.qwenModelForProfile(
        TranscriptionProfilePreference.intelMacHighQuality,
      ),
      ManagedQwenModelInstaller.qwen06,
    );
    expect(
      ManagedQwenModelInstaller.qwenModelForProfile(
        TranscriptionProfilePreference.custom,
      ),
      isNull,
    );
    expect(
      ManagedQwenModelInstaller.alignerForProfile(
        TranscriptionProfilePreference.intelMacHighQuality,
      ),
      ManagedQwenModelInstaller.aligner06,
    );
    expect(
      ManagedQwenModelInstaller.modelLabel(ManagedQwenModelInstaller.qwen17),
      'Qwen3-ASR 1.7B',
    );
    expect(
      ManagedQwenModelInstaller.modelLabel(ManagedQwenModelInstaller.aligner06),
      'Qwen ForcedAligner 0.6B',
    );
    expect(
      ManagedQwenModelInstaller.modelDirectory(
        tempDir,
        ManagedQwenModelInstaller.qwen06,
      ).path,
      endsWith(
        'models${Platform.pathSeparator}qwen${Platform.pathSeparator}Qwen--Qwen3-ASR-0.6B',
      ),
    );
  });

  test(
    'resolvePreparedModel prefers complete configured dir and requires v2 marker for managed dir',
    () async {
      final installer = createInstaller();
      const modelId = ManagedQwenModelInstaller.qwen06;

      // Empty root returns null.
      expect(
        await installer.resolvePreparedModel(
          configured: '',
          root: tempDir,
          modelId: modelId,
        ),
        isNull,
      );

      // Managed dir without v2 marker is rejected.
      final managedDir = ManagedQwenModelInstaller.modelDirectory(
        tempDir,
        modelId,
      );
      await writeCompleteModelDir(
        managedDir,
        modelId,
        writeIntegrityMarker: false,
      );
      expect(
        await installer.resolvePreparedModel(
          configured: '',
          root: tempDir,
          modelId: modelId,
        ),
        isNull,
      );

      // Managed dir with v2 marker is accepted.
      await writeCompleteModelDir(
        managedDir,
        modelId,
        writeIntegrityMarker: true,
      );
      expect(
        await installer.resolvePreparedModel(
          configured: '',
          root: tempDir,
          modelId: modelId,
        ),
        managedDir.path,
      );

      // Complete configured dir takes precedence over managed dir.
      final customDir = Directory(
        ManagedQwenModelInstaller.joinPath(tempDir.path, ['external-qwen']),
      );
      await writeCompleteModelDir(
        customDir,
        modelId,
        writeIntegrityMarker: false,
      );
      expect(
        await installer.resolvePreparedModel(
          configured: customDir.path,
          root: tempDir,
          modelId: modelId,
        ),
        customDir.path,
      );
    },
  );

  test(
    'useOrInstallModel reuses verified managed directory without downloading and rejects unknown models',
    () async {
      final messages = <String>[];
      final installer = createInstaller(
        onProgress: (_, _, message) => messages.add(message),
      );
      const modelId = ManagedQwenModelInstaller.aligner06;
      final managedDir = ManagedQwenModelInstaller.modelDirectory(
        tempDir,
        modelId,
      );
      await writeCompleteModelDir(
        managedDir,
        modelId,
        writeIntegrityMarker: true,
      );

      final resolved = await installer.useOrInstallModel(
        configured: '',
        root: tempDir,
        modelId: modelId,
        component: AsrRuntimeComponent.qwenAligner,
        startProgress: 0.43,
        endProgress: 0.61,
        proxyOverride: '',
      );

      expect(resolved, managedDir.path);
      expect(messages.any((m) => m.contains('SHA-256')), isTrue);
      expect(messages.any((m) => m.contains('复用')), isTrue);

      await expectLater(
        installer.installModel(
          root: tempDir,
          modelId: 'Qwen/Unknown-Model',
          component: AsrRuntimeComponent.qwenModel,
          startProgress: 0.0,
          endProgress: 1.0,
          proxyOverride: '',
        ),
        throwsA(
          isA<TranscriptionException>().having(
            (e) => e.message,
            'message',
            contains('尚未定义'),
          ),
        ),
      );
    },
  );
}
