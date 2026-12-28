import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/managed_asr_runtime_paths.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('asr_paths_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test(
    'ensureDirectories, marker checks, and executable resolution work cleanly',
    () async {
      const revision = 'rev-test-v1';
      final paths = ManagedAsrRuntimePaths(
        managedRootResolver: () async => tempDir,
        managedRuntimeBuildRevision: revision,
      );

      final root = await paths.managedRoot();
      await paths.ensureDirectories(root);

      expect(
        Directory(paths.join(root.path, ['downloads'])).existsSync(),
        isTrue,
      );
      expect(Directory(paths.join(root.path, ['bundle'])).existsSync(), isTrue);
      expect(Directory(paths.join(root.path, ['ffmpeg'])).existsSync(), isTrue);
      expect(
        Directory(paths.join(root.path, ['models', 'whisper'])).existsSync(),
        isTrue,
      );
      expect(Directory(paths.join(root.path, ['state'])).existsSync(), isTrue);

      // Build revision marker check.
      expect(await paths.managedRuntimeBuildIsCurrent(root), isFalse);
      await paths.managedRuntimeBuildMarker(root).writeAsString('$revision\n');
      expect(await paths.managedRuntimeBuildIsCurrent(root), isTrue);

      // Managed executable path detection and case-insensitive findFile.
      final managedQwen = File(
        paths.join(root.path, ['bundle', 'bin', paths.qwenName]),
      );
      await managedQwen.create(recursive: true);
      expect(
        paths.isManagedRuntimeExecutable(
          managedQwen.path,
          root,
          paths.qwenName,
        ),
        isTrue,
      );
      expect(
        paths.isManagedRuntimeExecutable(
          paths.join(root.path, ['other', paths.qwenName]),
          root,
          paths.qwenName,
        ),
        isFalse,
      );

      final found = await paths.findFile(root, paths.qwenName.toUpperCase());
      expect(found?.path, managedQwen.path);

      // Qwen readiness marker matching.
      const config = TranscriptionConfig(
        whisperExecutable: '/bin/whisper-cli',
        modelPath: '/models/ggml-large-v3.bin',
        qwenModelPath: '/models/qwen-1.7b',
        qwenAlignerModelPath: '/models/aligner-0.6b',
        qwenDevice: 'cuda',
        qwenDtype: 'bfloat16',
      );
      final readyMarker = paths.qwenReadyMarker(
        root,
        TranscriptionProfilePreference.rtx5080HighQuality,
      );
      expect(await paths.qwenMarkerMatches(readyMarker, config), isFalse);

      await readyMarker.writeAsString(
        jsonEncode({
          'qwenModel': config.qwenModelPath,
          'alignerModel': config.qwenAlignerModelPath,
          'device': config.qwenDevice,
          'dtype': config.qwenDtype,
          'runtimePatchRevision': revision,
        }),
      );
      expect(await paths.qwenMarkerMatches(readyMarker, config), isTrue);

      // Changing any config field invalidates the marker match.
      expect(
        await paths.qwenMarkerMatches(
          readyMarker,
          config.copyWith(qwenDevice: 'cpu'),
        ),
        isFalse,
      );
    },
  );

  test('looksLikePath and qwenModelLabel classify inputs accurately', () {
    const paths = ManagedAsrRuntimePaths(managedRuntimeBuildRevision: 'v1');
    expect(paths.looksLikePath('/usr/bin/ffmpeg'), isTrue);
    expect(paths.looksLikePath(r'C:\tools\ffmpeg.exe'), isTrue);
    expect(paths.looksLikePath('ffmpeg'), isFalse);

    expect(paths.qwenModelLabel('Qwen/Qwen3-ASR-0.6B'), 'Qwen3-ASR 0.6B 模型');
    expect(paths.qwenModelLabel('Qwen/Qwen3-ASR-1.7B'), 'Qwen3-ASR 1.7B 模型');
  });
}
