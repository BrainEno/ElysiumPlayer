import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/asr_download_http_client_factory.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/managed_asr_archive_verifier.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/resumable_file_download.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/zip_bundle_extractor.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('asr_archive_verifier_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test(
    'profileSupportsManagedRuntime and runtimeAssetName map profiles cleanly',
    () {
      final verifier = ManagedAsrArchiveVerifier(
        httpClientFactory: AsrDownloadHttpClientFactory(),
        transfer: AsrTransferCancellation(),
        zipExtractor: ZipBundleExtractor(),
        downloadTimeout: const Duration(seconds: 5),
        runtimeReleaseTag: 'asr-runtime-v3',
        whisperModelSha256: '0' * 64,
      );

      expect(
        verifier.profileSupportsManagedRuntime(
          TranscriptionProfilePreference.rtx5080HighQuality,
        ),
        isTrue,
      );
      expect(
        verifier.profileSupportsManagedRuntime(
          TranscriptionProfilePreference.intelMacHighQuality,
        ),
        isTrue,
      );
      expect(
        verifier.profileSupportsManagedRuntime(
          TranscriptionProfilePreference.custom,
        ),
        isFalse,
      );
      expect(
        verifier.runtimeAssetName(
          TranscriptionProfilePreference.rtx5080HighQuality,
        ),
        'lyricforge-asr-runtime-windows-x64-cuda.zip',
      );
      expect(
        verifier.runtimeAssetName(
          TranscriptionProfilePreference.intelMacHighQuality,
        ),
        'lyricforge-asr-runtime-macos-x64.zip',
      );
      expect(
        () => verifier.runtimeAssetName(TranscriptionProfilePreference.custom),
        throwsA(isA<TranscriptionException>()),
      );
    },
  );

  test(
    'verifiedArchiveOnDisk reuses valid archive and deletes mismatched ones',
    () async {
      final verifier = ManagedAsrArchiveVerifier(
        httpClientFactory: AsrDownloadHttpClientFactory(),
        transfer: AsrTransferCancellation(),
        zipExtractor: ZipBundleExtractor(),
        downloadTimeout: const Duration(seconds: 5),
        runtimeReleaseTag: 'asr-runtime-v3',
        whisperModelSha256: '0' * 64,
      );
      final archive = File(
        '${tempDir.path}${Platform.pathSeparator}bundle.zip',
      );
      final payload = utf8.encode('fake-zip-bytes-for-sha256');
      final digest = sha256.convert(payload).toString();
      await archive.writeAsBytes(payload);

      var checkingCalled = 0;
      expect(
        await verifier.verifiedArchiveOnDisk(
          archive,
          sizeBytes: payload.length,
          sha256: digest,
          onCheckingExisting: () => checkingCalled++,
        ),
        isTrue,
      );
      expect(checkingCalled, 1);
      expect(await archive.exists(), isTrue);

      // Wrong SHA-256 deletes the corrupted cached archive.
      expect(
        await verifier.verifiedArchiveOnDisk(
          archive,
          sizeBytes: payload.length,
          sha256: 'e' * 64,
        ),
        isFalse,
      );
      expect(await archive.exists(), isFalse);

      // Wrong size deletes the stale cached archive without hashing.
      await archive.writeAsBytes(payload);
      expect(
        await verifier.verifiedArchiveOnDisk(
          archive,
          sizeBytes: payload.length + 10,
          sha256: digest,
        ),
        isFalse,
      );
      expect(await archive.exists(), isFalse);
    },
  );

  test(
    'fetchRuntimeReleaseAssetMetadata parses valid GitHub release JSON',
    () async {
      const expectedSha =
          '1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef';
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'assets': [
              {
                'name': 'lyricforge-asr-runtime-windows-x64-cuda.zip',
                'size': 2048,
                'digest': 'sha256:$expectedSha',
                'browser_download_url':
                    'https://github.com/example/releases/download/v3/runtime.zip',
              },
            ],
          }),
        );
        await request.response.close();
      });

      final verifier = ManagedAsrArchiveVerifier(
        httpClientFactory: AsrDownloadHttpClientFactory(),
        transfer: AsrTransferCancellation(),
        zipExtractor: ZipBundleExtractor(),
        downloadTimeout: const Duration(seconds: 5),
        runtimeReleaseTag: 'asr-runtime-v3',
        whisperModelSha256: '0' * 64,
        releaseMetadataUriBuilder: (tag) =>
            Uri.parse('http://127.0.0.1:${server.port}/releases/tags/$tag'),
      );

      final metadata = await verifier.fetchRuntimeReleaseAssetMetadata(
        TranscriptionProfilePreference.rtx5080HighQuality,
        proxyOverride: '',
      );
      expect(metadata.sizeBytes, 2048);
      expect(metadata.sha256, expectedSha);
    },
  );
}
