import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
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
}
