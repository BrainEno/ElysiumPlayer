import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/asr_model_integrity_verifier.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/hugging_face_file_metadata.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/resumable_file_download.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('asr_integrity_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('verifyLocalModelFile checks existence, size, and SHA-256', () async {
    final verifier = AsrModelIntegrityVerifier(
      modelFiles: const {},
      transfer: AsrTransferCancellation(),
    );
    final file = File('${tempDir.path}${Platform.pathSeparator}config.json');
    final bytes = utf8.encode('{"vocab_size": 100}');
    await file.writeAsBytes(bytes);
    final digest = sha256.convert(bytes).toString();

    final validMeta = HuggingFaceFileMetadata(
      sizeBytes: bytes.length,
      etag: digest,
      sha256: digest,
    );
    expect(await verifier.verifyLocalModelFile(file, validMeta), isTrue);

    final wrongSizeMeta = HuggingFaceFileMetadata(
      sizeBytes: bytes.length + 1,
      etag: digest,
      sha256: digest,
    );
    expect(await verifier.verifyLocalModelFile(file, wrongSizeMeta), isFalse);

    final wrongHashMeta = HuggingFaceFileMetadata(
      sizeBytes: bytes.length,
      etag: 'f' * 64,
      sha256: 'f' * 64,
    );
    expect(await verifier.verifyLocalModelFile(file, wrongHashMeta), isFalse);
  });

  test(
    'carryPartialAcrossSources transfers partial bytes only on matching digest',
    () async {
      final verifier = AsrModelIntegrityVerifier(
        modelFiles: const {},
        transfer: AsrTransferCancellation(),
      );
      final target = File('${tempDir.path}${Platform.pathSeparator}model.bin');
      const digest =
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      const hfMeta = HuggingFaceFileMetadata(
        sizeBytes: 100,
        etag: digest,
        sha256: digest,
        source: AsrModelDownloadSource.huggingFace,
      );
      const msMeta = HuggingFaceFileMetadata(
        sizeBytes: 100,
        etag: digest,
        sha256: digest,
        source: AsrModelDownloadSource.modelScope,
      );
      const differentMeta = HuggingFaceFileMetadata(
        sizeBytes: 100,
        etag:
            'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
        sha256:
            'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
        source: AsrModelDownloadSource.modelScope,
      );

      final hfPart = File(
        verifier.partialDownloadPath(
          target,
          AsrModelDownloadSource.huggingFace,
        ),
      );
      await hfPart.writeAsBytes(List<int>.filled(42, 7));

      // Mismatched digest does not carry bytes.
      expect(
        await verifier.carryPartialAcrossSources(
          target: target,
          from: hfMeta,
          to: differentMeta,
        ),
        0,
      );
      expect(await hfPart.exists(), isTrue);

      // Matching digest carries 42 bytes to the ModelScope part file.
      final carried = await verifier.carryPartialAcrossSources(
        target: target,
        from: hfMeta,
        to: msMeta,
      );
      expect(carried, 42);
      final msPart = File(
        verifier.partialDownloadPath(target, AsrModelDownloadSource.modelScope),
      );
      expect(await msPart.exists(), isTrue);
      expect(await msPart.length(), 42);
      expect(await hfPart.exists(), isFalse);
    },
  );

  test(
    'modelDirectoryComplete and verifyModelMarkerHashes validate v2 markers',
    () async {
      const modelId = 'Qwen/Test-Model';
      final verifier = AsrModelIntegrityVerifier(
        modelFiles: const {
          modelId: ['config.json', 'vocab.json'],
        },
        transfer: AsrTransferCancellation(),
      );

      final configBytes = utf8.encode('{"a":1}');
      final vocabBytes = utf8.encode('{"b":2}');
      final configFile = File(
        '${tempDir.path}${Platform.pathSeparator}config.json',
      );
      final vocabFile = File(
        '${tempDir.path}${Platform.pathSeparator}vocab.json',
      );
      await configFile.writeAsBytes(configBytes);
      await vocabFile.writeAsBytes(vocabBytes);

      // Without marker: complete when marker not required, incomplete when required.
      expect(
        await verifier.modelDirectoryComplete(tempDir.path, modelId),
        isTrue,
      );
      expect(
        await verifier.modelDirectoryComplete(
          tempDir.path,
          modelId,
          requireIntegrityMarker: true,
        ),
        isFalse,
      );

      // Write valid v2 integrity marker.
      final marker = File(
        '${tempDir.path}${Platform.pathSeparator}.lyricforge-model.json',
      );
      final configSha = sha256.convert(configBytes).toString();
      final vocabSha = sha256.convert(vocabBytes).toString();
      await marker.writeAsString(
        jsonEncode({
          'schemaVersion': 2,
          'modelId': modelId,
          'files': [
            {
              'name': 'config.json',
              'sizeBytes': configBytes.length,
              'etag': configSha,
              'sha256': configSha,
            },
            {
              'name': 'vocab.json',
              'sizeBytes': vocabBytes.length,
              'etag': vocabSha,
              'sha256': vocabSha,
            },
          ],
        }),
      );

      expect(
        await verifier.modelDirectoryComplete(
          tempDir.path,
          modelId,
          requireIntegrityMarker: true,
        ),
        isTrue,
      );

      final checked = <String>[];
      final ok = await verifier.verifyModelMarkerHashes(
        path: tempDir.path,
        modelId: modelId,
        onCheckingFile: (index, total, name) => checked.add(name),
      );
      expect(ok.hasIntegrityMarker, isTrue);
      expect(ok.failedFile, isNull);
      expect(checked, ['config.json', 'vocab.json']);

      // Tamper with vocab.json (same length, different byte) -> hash fails.
      await vocabFile.writeAsBytes(utf8.encode('{"b":9}'));
      final tampered = await verifier.verifyModelMarkerHashes(
        path: tempDir.path,
        modelId: modelId,
      );
      expect(tampered.hasIntegrityMarker, isTrue);
      expect(tampered.failedFile, 'vocab.json');
    },
  );

  test(
    'inspectLocalModelFile distinguishes missing, sizeMismatch, sha256Mismatch, sizeOnlyVerified, and sha256Verified',
    () async {
      final transfer = AsrTransferCancellation();
      final verifier = AsrModelIntegrityVerifier(
        modelFiles: const {
          'm': ['a.bin'],
        },
        transfer: transfer,
      );
      final missing = File('${tempDir.path}/missing.bin');
      final file = File('${tempDir.path}/a.bin');
      final payload = utf8.encode('hello-world-model');
      await file.writeAsBytes(payload);
      final expectedSha = sha256.convert(payload).toString();
      final wrongSha = sha256
          .convert(utf8.encode('tampered-same-len'))
          .toString();

      final missingRes = await verifier.inspectLocalModelFile(
        missing,
        HuggingFaceFileMetadata(
          etag: expectedSha,
          sizeBytes: payload.length,
          sha256: expectedSha,
        ),
      );
      expect(missingRes.status, ModelFileVerificationStatus.missing);
      expect(missingRes.exists, isFalse);

      final sizeMismatchRes = await verifier.inspectLocalModelFile(
        file,
        HuggingFaceFileMetadata(
          etag: expectedSha,
          sizeBytes: payload.length + 1,
          sha256: expectedSha,
        ),
      );
      expect(sizeMismatchRes.status, ModelFileVerificationStatus.sizeMismatch);
      expect(sizeMismatchRes.sizeMatched, isFalse);

      final plainEtagMeta = HuggingFaceFileMetadata.fromHeaders({
        'etag': '"plain-etag-v1"',
        'content-length': '${payload.length}',
      });
      final sizeOnlyRes = await verifier.inspectLocalModelFile(
        file,
        plainEtagMeta,
      );
      expect(sizeOnlyRes.status, ModelFileVerificationStatus.sizeOnlyVerified);
      expect(sizeOnlyRes.sha256Verified, isFalse);
      expect(
        await verifier.verifyLocalModelFile(
          file,
          plainEtagMeta,
          requireSha256: true,
        ),
        isFalse,
      );

      final mismatchRes = await verifier.inspectLocalModelFile(
        file,
        HuggingFaceFileMetadata(
          etag: wrongSha,
          sizeBytes: payload.length,
          sha256: wrongSha,
        ),
      );
      expect(mismatchRes.status, ModelFileVerificationStatus.sha256Mismatch);
      expect(mismatchRes.isReusable, isFalse);

      final shaEtagMeta = HuggingFaceFileMetadata.fromHeaders({
        'x-linked-etag': '"$expectedSha"',
        'x-linked-size': '${payload.length}',
      });
      final verifiedRes = await verifier.inspectLocalModelFile(
        file,
        shaEtagMeta,
      );
      expect(verifiedRes.status, ModelFileVerificationStatus.sha256Verified);
      expect(verifiedRes.sha256Verified, isTrue);
    },
  );

  test(
    'verifyModelMarkerHashes handles missing sha256, corrupt marker, missing entry, same-size tamper, and cancellation',
    () async {
      final transfer = AsrTransferCancellation();
      final verifier = AsrModelIntegrityVerifier(
        modelFiles: const {
          'm': ['a.json', 'b.bin'],
        },
        transfer: transfer,
      );
      final dir = Directory('${tempDir.path}/model-marker-edge')..createSync();
      final aBytes = utf8.encode('{"a":1}');
      final bBytes = utf8.encode('payload-bytes');
      File('${dir.path}/a.json').writeAsBytesSync(aBytes);
      final bFile = File('${dir.path}/b.bin')..writeAsBytesSync(bBytes);
      final aSha = sha256.convert(aBytes).toString();
      final bSha = sha256.convert(bBytes).toString();
      final marker = File('${dir.path}/.lyricforge-model.json');

      marker.writeAsStringSync(
        jsonEncode({
          'schemaVersion': 2,
          'modelId': 'm',
          'files': [
            {
              'name': 'a.json',
              'etag': aSha,
              'sizeBytes': aBytes.length,
              'sha256': aSha,
            },
            {
              'name': 'b.bin',
              'etag': 'plain-etag',
              'sizeBytes': bBytes.length,
              'sha256': null,
            },
          ],
        }),
      );
      final mixed = await verifier.verifyModelMarkerHashes(
        path: dir.path,
        modelId: 'm',
      );
      expect(mixed.failedFile, isNull);
      expect(mixed.allFilesSha256Verified, isFalse);
      expect(mixed.missingSha256Files, ['b.bin']);

      marker.writeAsStringSync(
        jsonEncode({
          'schemaVersion': 2,
          'modelId': 'm',
          'files': [
            {
              'name': 'a.json',
              'etag': aSha,
              'sizeBytes': aBytes.length,
              'sha256': aSha,
            },
          ],
        }),
      );
      expect(
        (await verifier.verifyModelMarkerHashes(
          path: dir.path,
          modelId: 'm',
        )).failedFile,
        'b.bin',
      );

      marker.writeAsStringSync(
        jsonEncode({'schemaVersion': 1, 'modelId': 'm', 'files': []}),
      );
      expect(
        (await verifier.verifyModelMarkerHashes(
          path: dir.path,
          modelId: 'm',
        )).failedFile,
        '完整性记录',
      );

      marker.writeAsStringSync(
        jsonEncode({
          'schemaVersion': 2,
          'modelId': 'm',
          'files': [
            {
              'name': 'a.json',
              'etag': aSha,
              'sizeBytes': aBytes.length,
              'sha256': aSha,
            },
            {
              'name': 'b.bin',
              'etag': bSha,
              'sizeBytes': bBytes.length,
              'sha256': bSha,
            },
          ],
        }),
      );
      bFile.writeAsBytesSync(utf8.encode('TAMPEREDBYTES'));
      expect(
        (await verifier.verifyModelMarkerHashes(
          path: dir.path,
          modelId: 'm',
        )).failedFile,
        'b.bin',
      );
      bFile.writeAsBytesSync(bBytes);

      await expectLater(
        verifier.verifyModelMarkerHashes(
          path: dir.path,
          modelId: 'm',
          onCheckingFile: (index, total, fileName) {
            if (index == 0) transfer.cancel();
          },
        ),
        throwsA(
          isA<TranscriptionException>().having(
            (e) => e.kind == TranscriptionFailureKind.cancelled,
            'cancelled',
            isTrue,
          ),
        ),
      );
    },
  );
}
