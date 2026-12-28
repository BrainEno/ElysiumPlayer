import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/asr_download_http_client_factory.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/asr_model_metadata_client.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/hugging_face_file_metadata.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/resumable_file_download.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';

void main() {
  const sampleSha =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

  test(
    'falls back to ModelScope, caches manifest, and clears cache on demand',
    () async {
      var manifestRequests = 0;
      var hfFail = true;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        if (request.uri.path.startsWith('/hf/')) {
          if (hfFail) {
            request.response.statusCode = HttpStatus.serviceUnavailable;
          } else {
            request.response.statusCode = HttpStatus.ok;
            request.response.headers.set('content-length', '128');
            request.response.headers.set('etag', '"$sampleSha"');
          }
          await request.response.close();
          return;
        }
        if (request.uri.path.startsWith('/ms-manifest/')) {
          manifestRequests++;
          request.response.statusCode = HttpStatus.ok;
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'Code': 200,
              'Success': true,
              'Data': {
                'Files': [
                  {
                    'Name': 'config.json',
                    'Path': 'config.json',
                    'Size': 128,
                    'Sha256': sampleSha,
                    'Type': 'blob',
                  },
                  {
                    'Name': 'vocab.json',
                    'Path': 'vocab.json',
                    'Size': 64,
                    'Sha256': sampleSha,
                    'Type': 'blob',
                  },
                ],
              },
            }),
          );
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });

      final base = 'http://127.0.0.1:${server.port}';
      final client = AsrModelMetadataClient(
        httpClientFactory: AsrDownloadHttpClientFactory(),
        downloadEndpoints: AsrModelDownloadEndpoints(
          huggingFaceFileUri: (modelId, file) =>
              Uri.parse('$base/hf/$modelId/$file'),
          modelScopeManifestUri: (modelId) =>
              Uri.parse('$base/ms-manifest/$modelId'),
          modelScopeFileUri: (modelId, file) =>
              Uri.parse('$base/ms/$modelId/$file'),
        ),
        transfer: AsrTransferCancellation(),
        timeout: const Duration(seconds: 5),
        modelLabel: (id) => 'Label($id)',
      );

      var fallbackCount = 0;
      final first = await client.fetchModelFileMetadata(
        modelId: 'Qwen/Qwen3-ASR-0.6B',
        fileName: 'config.json',
        proxyOverride: '',
        onFallbackToModelScope: () => fallbackCount++,
      );
      expect(first.source, AsrModelDownloadSource.modelScope);
      expect(first.sizeBytes, 128);
      expect(first.sha256, sampleSha);
      expect(fallbackCount, 1);
      expect(manifestRequests, 1);

      // Second ModelScope lookup reuses cached manifest.
      final second = await client.fetchModelScopeFileMetadata(
        modelId: 'Qwen/Qwen3-ASR-0.6B',
        fileName: 'vocab.json',
        proxyOverride: '',
      );
      expect(second.sizeBytes, 64);
      expect(manifestRequests, 1);

      // Clearing cache forces a fresh manifest read.
      client.clearManifestCache();
      await client.fetchModelScopeFileMetadata(
        modelId: 'Qwen/Qwen3-ASR-0.6B',
        fileName: 'vocab.json',
        proxyOverride: '',
      );
      expect(manifestRequests, 2);

      // Missing file throws a clear TranscriptionException.
      await expectLater(
        () => client.fetchModelScopeFileMetadata(
          modelId: 'Qwen/Qwen3-ASR-0.6B',
          fileName: 'nonexistent.bin',
          proxyOverride: '',
        ),
        throwsA(isA<TranscriptionException>()),
      );

      // Primary Hugging Face succeeds when healthy.
      hfFail = false;
      final primary = await client.fetchModelFileMetadata(
        modelId: 'Qwen/Qwen3-ASR-0.6B',
        fileName: 'config.json',
        proxyOverride: '',
      );
      expect(primary.source, AsrModelDownloadSource.huggingFace);
      expect(primary.sizeBytes, 128);
    },
  );

  test('redactDownloadUri strips query parameters and fragments', () {
    final client = AsrModelMetadataClient(
      httpClientFactory: AsrDownloadHttpClientFactory(),
      downloadEndpoints: AsrModelDownloadEndpoints.official,
      transfer: AsrTransferCancellation(),
      timeout: const Duration(seconds: 5),
      modelLabel: (id) => id,
    );

    final redacted = client.redactDownloadUri(
      Uri.parse(
        'https://cdn.example.com:8443/models/file.bin?token=secret&sig=123#frag',
      ),
    );
    expect(redacted, 'https://cdn.example.com:8443/models/file.bin');
    expect(redacted, isNot(contains('secret')));
  });
}
