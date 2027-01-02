import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final source = File(
    'lib/features/transcription/data/services/managed_qwen_model_installer.dart',
  ).readAsStringSync();
  final metadataClientSource = File(
    'lib/features/transcription/data/services/asr_model_metadata_client.dart',
  ).readAsStringSync();
  final integrityVerifierSource = File(
    'lib/features/transcription/data/services/asr_model_integrity_verifier.dart',
  ).readAsStringSync();
  final fileDownloaderSource = File(
    'lib/features/transcription/data/services/asr_model_file_downloader.dart',
  ).readAsStringSync();

  test(
    'fetches Hugging Face metadata before trusting an existing model file',
    () {
      final installStart = source.indexOf('Future<String> installModel');
      final metadataIndex = source.indexOf(
        'var metadata = await _metadataClient.fetchModelFileMetadata',
        installStart,
      );
      final localCheckIndex = source.indexOf(
        'reusable = await _integrityVerifier.verifyLocalModelFile(',
        installStart,
      );

      expect(installStart, greaterThanOrEqualTo(0));
      expect(metadataIndex, greaterThan(installStart));
      expect(localCheckIndex, greaterThan(metadataIndex));
    },
  );

  test(
    'uses HEAD without redirects so linked ETag and size remain available',
    () {
      expect(
        metadataClientSource,
        contains('final request = await client.headUrl(uri);'),
      );
      expect(
        metadataClientSource,
        contains('request.followRedirects = false;'),
      );
      expect(
        metadataClientSource,
        contains("HttpHeaders.acceptEncodingHeader, 'identity'"),
      );
    },
  );

  test(
    'redacts signed redirect queries but reports host and HTTP response details',
    () {
      expect(
        fileDownloaderSource.replaceAll(RegExp(r'\s+'), ''),
        contains(
          'metadataClient.downloadResponseDiagnostics(uri,error.response,)',
        ),
      );
      expect(
        metadataClientSource,
        contains('redactDownloadUri(redirect.location)'),
      );
      expect(
        metadataClientSource,
        contains("response.headers.value('content-range')"),
      );
      expect(metadataClientSource, contains('redirects='));
      expect(metadataClientSource, contains('response.reasonPhrase'));
    },
  );

  test(
    'validates resumed ranges and final size before accepting the part file',
    () {
      // The range and size rules live in ResumableFileDownload; the model
      // installer hands it the expected size and verifies before promoting.
      final downloadStart = fileDownloaderSource.indexOf(
        'Future<void> downloadModelFile',
      );
      final rangeCheck = fileDownloaderSource.indexOf(
        'downloader.fetch(',
        downloadStart,
      );
      final sizeCheck = fileDownloaderSource.indexOf(
        'expectedBytes: size',
        downloadStart,
      );
      final integrityCheck = fileDownloaderSource.indexOf(
        'integrityVerifier.verifyLocalModelFile(part, metadata)',
        sizeCheck,
      );
      final rename = fileDownloaderSource.indexOf(
        'await ResumableFileDownload.promote(part, target);',
        integrityCheck,
      );

      expect(rangeCheck, greaterThan(downloadStart));
      expect(sizeCheck, greaterThan(rangeCheck));
      expect(integrityCheck, greaterThan(sizeCheck));
      expect(rename, greaterThan(integrityCheck));
    },
  );

  test(
    'keeps short partial files for resume but deletes corrupt full files',
    () {
      expect(fileDownloaderSource, contains('下载未完成，下次将从断点继续'));
      expect(fileDownloaderSource, contains('完整性校验失败，已删除损坏文件'));
      expect(fileDownloaderSource, contains('await part.delete();'));
    },
  );

  test('managed model reuse requires the v2 integrity marker', () {
    expect(source, contains("'schemaVersion': 2"));
    expect(source, contains('requireIntegrityMarker: true'));
    expect(integrityVerifierSource, contains("decoded['schemaVersion'] != 2"));
    expect(fileDownloaderSource, contains('metadata.sizeBytes'));
  });

  test('managed model reuse verifies every SHA-256 stored in the marker', () {
    expect(source, contains('_verifyModelMarkerHashes'));
    expect(
      integrityVerifierSource,
      contains('final expectedSha256 = metadata.sha256'),
    );
    expect(
      integrityVerifierSource.replaceAll(RegExp(r'\s+'), ''),
      contains('verifyFileSha256(file,expectedSha256,'),
    );
    expect(source, contains('未通过 SHA-256 校验；将只重新下载不匹配的文件'));
    expect(source, contains('已校验并复用'));
  });

  test('Whisper reuse requires the pinned SHA-256 before skipping download', () {
    final whisperSource = File(
      'lib/features/transcription/data/services/managed_asr_runtime_manager.dart',
    ).readAsStringSync();
    final archiveVerifierSource = File(
      'lib/features/transcription/data/services/managed_asr_archive_verifier.dart',
    ).readAsStringSync();

    expect(whisperSource, contains('verifyHash: true'));
    expect(
      archiveVerifierSource,
      contains('await verifySha256(path, whisperModelSha256)'),
    );
    expect(whisperSource, contains('正在校验已有 Whisper large-v3 的 SHA-256（不会下载）'));
    expect(whisperSource, contains('未通过大小或 SHA-256 校验，将重新下载该模型'));
  });

  test('awaits post-install repair before finally cleanup', () {
    final managerSource = File(
      'lib/features/transcription/data/services/managed_model_asr_runtime_manager.dart',
    ).readAsStringSync();
    expect(managerSource, contains('return await repair(installed);'));
  });
}
