import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('uses the official ModelScope manifest and master download route', () {
    final manager = File(
      'lib/features/transcription/data/services/managed_model_asr_runtime_manager.dart',
    ).readAsStringSync();
    final metadataClient = File(
      'lib/features/transcription/data/services/asr_model_metadata_client.dart',
    ).readAsStringSync();
    final endpoints = File(
      'lib/features/transcription/data/services/asr_endpoints.dart',
    ).readAsStringSync();

    expect(endpoints, contains(r"'/api/v1/models/$modelId/repo/files'"));
    expect(endpoints, contains("'Revision': 'master'"));
    expect(endpoints, contains("'Recursive': 'true'"));
    expect(endpoints, contains(r"'/models/$modelId/resolve/master/$fileName'"));
    expect(metadataClient, contains('AsrEndpoints.modelScopeManifest'));
    expect(metadataClient, contains('AsrEndpoints.modelScopeFile'));
    expect(
      metadataClient,
      contains('fromModelScopeManifest(jsonDecode(body))'),
    );
    expect(metadataClient, contains('_modelScopeManifestCache.clear()'));
    expect(manager, contains('_metadataClient.clearManifestCache()'));
  });

  test('keeps source fallback guarded by size and known SHA-256', () {
    final fileDownloader = File(
      'lib/features/transcription/data/services/asr_model_file_downloader.dart',
    ).readAsStringSync();
    final integrityVerifier = File(
      'lib/features/transcription/data/services/asr_model_integrity_verifier.dart',
    ).readAsStringSync();
    final metadata = File(
      'lib/features/transcription/data/services/hugging_face_file_metadata.dart',
    ).readAsStringSync();

    final compactDownloader = fileDownloader.replaceAll(RegExp(r'\s+'), '');
    expect(
      compactDownloader,
      contains('initialMetadata.isContentCompatibleWith(fallbackMetadata,)'),
    );
    expect(integrityVerifier, contains(r"'${target.path}.modelscope.part'"));
    expect(fileDownloader, contains('await huggingFacePartial.delete()'));
    expect(fileDownloader, contains('contentCompatible'));
    expect(metadata, contains('rawSha256.toLowerCase()'));
    expect(metadata, contains('AsrModelDownloadSource.modelScope'));
  });

  test(
    'preflight verifies both selected model repositories and source prerequisites',
    () {
      final checker = File(
        'lib/features/transcription/data/services/asr_download_connection_checker.dart',
      ).readAsStringSync();

      expect(checker, contains(r"name: '$qwenLabel (Hugging Face)'"));
      expect(checker, contains(r"name: '$alignerLabel (Hugging Face)'"));
      expect(checker, contains("reachable.contains('Whisper large-v3')"));
      expect(checker, contains('modelScopeManifestAvailable:'));
      expect(checker, contains('modelScopeFileAvailable:'));
      expect(checker, contains('modelScopeAlignerManifestAvailable:'));
      expect(checker, contains('modelScopeAlignerFileAvailable:'));
      expect(checker, contains('request.followRedirects = false'));
      expect(checker, contains('HuggingFaceFileMetadata.fromHeaders(headers)'));
      expect(checker, contains('report.requiredModelsAvailable'));
    },
  );
}
