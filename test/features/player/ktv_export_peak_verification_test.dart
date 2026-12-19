import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/export_peak_verifier.dart';
import 'package:lyric_forge_ktv/features/player/data/services/file_ktv_export_preference_store.dart';
import 'package:lyric_forge_ktv/features/player/data/services/local_ktv_recording_service.dart';
import 'package:lyric_forge_ktv/features/player/data/services/pcm16_tone_builder.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_peak_analysis.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/mix_headroom_policy.dart';

import '../../support/ktv_export_fixture.dart';

/// Round 70 的导出自检契约：导出永远成功，判定永远诚实。
void main() {
  test('假档导出成功，但判定是 unmeasured 而不是「无削波」', () async {
    final fixture = await KtvExportFixture.create();
    addTearDown(() => fixture.root.deleteSync(recursive: true));
    final runner = CapturingProcessRunner();
    runner.createOutput = true; // 写出 [9,8,7] 三字节假档
    final service = LocalKtvRecordingService(
      audioService: UnusedAudioPlayer(),
      microphoneService: UnusedMicrophone(),
      loadFfmpegExecutable: () async => 'ffmpeg',
      processRunner: runner.run,
    );

    final exported = await service.exportMix(fixture.session);
    expect(exported.mixedOutputPath, isNotNull);
    expect(File(exported.mixedOutputPath!).existsSync(), isTrue);
    final stats = exported.mixPeakStats;
    expect(stats, isNotNull);
    expect(stats!.verdict, MixPeakVerdict.unmeasured);
    expect(stats.unmeasuredReason, isNotNull);

    // manifest 落了来源与判语，且老条目没丢。
    final manifest =
        jsonDecode(await fixture.manifest.readAsString())
            as Map<String, dynamic>;
    expect((manifest['mixPeakStats'] as Map)['verdict'], 'unmeasured');
    expect(manifest['displayName'], '原始名称');
  });

  test('真 WAV 档实测出数字并记录时长偏差', () async {
    final fixture = await KtvExportFixture.create();
    addTearDown(() => fixture.root.deleteSync(recursive: true));
    final samples = Int16List(4800);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = 20000;
    }
    final runner = _WavWritingRunner(samples);
    final service = LocalKtvRecordingService(
      audioService: UnusedAudioPlayer(),
      microphoneService: UnusedMicrophone(),
      loadFfmpegExecutable: () async => 'ffmpeg',
      processRunner: runner.run,
    );

    final exported = await service.exportMix(
      fixture.session,
      policy: MixHeadroomPolicy.legacy,
    );
    final stats = exported.mixPeakStats!;
    expect(stats.verdict, MixPeakVerdict.withinBudget);
    expect(stats.samplePeak, moreOrLessEquals(20000 / 32768, epsilon: 1e-9));
    expect(stats.measuredFrames, 4800);
    expect(stats.clippedSamples, 0);
    // 夹具音频 100 ms，take 期望 3450 ms——偏差必须如实记账。
    expect(stats.durationDelta, const Duration(milliseconds: -3350));
    expect(exported.mixPolicy, MixHeadroomPolicy.legacy);

    final manifest =
        jsonDecode(await fixture.manifest.readAsString())
            as Map<String, dynamic>;
    final recorded = manifest['mixPeakStats'] as Map<String, dynamic>;
    expect(recorded['verdict'], 'withinBudget');
    expect(recorded['durationDeltaUs'], -3350000);
    expect((manifest['mixPolicy'] as Map)['useLimiter'], false);
  });

  test('默认政策进链：alimiter 在 amix 之后，map 是 [mo]', () async {
    final fixture = await KtvExportFixture.create();
    addTearDown(() => fixture.root.deleteSync(recursive: true));
    final runner = CapturingProcessRunner();
    final service = LocalKtvRecordingService(
      audioService: UnusedAudioPlayer(),
      microphoneService: UnusedMicrophone(),
      loadFfmpegExecutable: () async => 'ffmpeg',
      processRunner: runner.run,
    );

    await service.exportMix(fixture.session);
    final args = runner.argumentLists.single;
    final filter = args[args.indexOf('-filter_complex') + 1];
    final amixEnd = filter.indexOf('normalize=0[m]');
    final limiter = filter.indexOf(';[m]alimiter=limit=');
    expect(amixEnd, greaterThan(0), reason: '旧链子串 amix normalize=0 不许丢');
    expect(limiter, greaterThan(amixEnd), reason: 'alimiter 必须接在 amix 之后');
    expect(filter, contains('level=disabled'));
    expect(args[args.indexOf('-map') + 1], '[mo]');
    // 旧链子串整段保留。
    expect(filter, contains('volume=0.7000[b]'));
    expect(filter, contains('volume=1.0000[v]'));
    expect(filter, contains('amix=inputs=2:duration=shortest'));
  });

  test('旧链政策零改动：无 alimiter、map 仍是 [m]', () async {
    final fixture = await KtvExportFixture.create();
    addTearDown(() => fixture.root.deleteSync(recursive: true));
    final runner = CapturingProcessRunner();
    final service = LocalKtvRecordingService(
      audioService: UnusedAudioPlayer(),
      microphoneService: UnusedMicrophone(),
      loadFfmpegExecutable: () async => 'ffmpeg',
      processRunner: runner.run,
    );

    await service.exportMix(fixture.session, policy: MixHeadroomPolicy.legacy);
    final args = runner.argumentLists.single;
    final filter = args[args.indexOf('-filter_complex') + 1];
    expect(filter, isNot(contains('alimiter')));
    expect(args[args.indexOf('-map') + 1], '[m]');
  });

  test('remeasureMix 给老 take 补判语，不碰音频', () async {
    final fixture = await KtvExportFixture.create();
    addTearDown(() => fixture.root.deleteSync(recursive: true));
    // 老 take：有 mix.wav、无峰值记录。
    final samples = Int16List(960)..fillRange(0, 960, 32767);
    final mixPath =
        '${fixture.root.path}${Platform.pathSeparator}take 1${Platform.pathSeparator}mix.wav';
    await Pcm16ToneBuilder.writeWav(mixPath, samples);
    final beforeBytes = File(mixPath).readAsBytesSync();
    final old = fixture.session.copyWith(mixedOutputPath: mixPath);
    await fixture.writeSession(old);

    final service = LocalKtvRecordingService(
      audioService: UnusedAudioPlayer(),
      microphoneService: UnusedMicrophone(),
      loadFfmpegExecutable: () async => 'ffmpeg',
      processRunner: (exe, args) async => ProcessResult(0, 0, '', ''),
    );
    final updated = await service.remeasureMix(old);
    expect(updated.mixPeakStats, isNotNull);
    expect(updated.mixPeakStats!.clippedSamples, 960);
    expect(updated.mixPeakStats!.verdict, MixPeakVerdict.overBudget);
    // 音频一个字节都没动。
    expect(File(mixPath).readAsBytesSync(), beforeBytes);
    final manifest =
        jsonDecode(await fixture.manifest.readAsString())
            as Map<String, dynamic>;
    expect((manifest['mixPeakStats'] as Map)['verdict'], 'overBudget');
  });

  test('验证器对缺档也是 unmeasured，绝不谎称安全', () async {
    const verifier = ExportPeakVerifier();
    final stats = await verifier.verify(
      '/nonexistent/mix.wav',
      policy: MixHeadroomPolicy.defaultPolicy,
    );
    expect(stats.verdict, MixPeakVerdict.unmeasured);
    expect(stats.unmeasuredReason, isNotNull);
  });

  group('导出保护偏好档', () {
    test('保存后读回同一个政策', () async {
      final dir = await Directory.systemTemp.createTemp('ktv_export_prefs');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = FileKtvExportPreferenceStore(
        resolveDirectory: () async => dir,
      );
      expect(await store.load(), MixHeadroomPolicy.defaultPolicy);
      await store.save(const MixHeadroomPolicy(ceilingDbfs: -3));
      final loaded = await store.load();
      expect(loaded.ceilingDbfs, -3);
    });

    test('损坏的偏好档退回安全默认，不挡导出', () async {
      final dir = await Directory.systemTemp.createTemp('ktv_export_prefs');
      addTearDown(() => dir.deleteSync(recursive: true));
      File(
        '${dir.path}${Platform.pathSeparator}${FileKtvExportPreferenceStore.fileName}',
      ).writeAsStringSync('{broken');
      final store = FileKtvExportPreferenceStore(
        resolveDirectory: () async => dir,
      );
      expect(await store.load(), MixHeadroomPolicy.defaultPolicy);
    });
  });
}

/// 写出真实 PCM16 WAV 的假 FFmpeg：参数照收，输出换成真样点。
class _WavWritingRunner {
  _WavWritingRunner(this.samples);
  final Int16List samples;
  final List<List<String>> args = [];

  Future<ProcessResult> call(String executable, List<String> arguments) async {
    args.add(List.of(arguments));
    await Pcm16ToneBuilder.writeWav(arguments.last, samples);
    return ProcessResult(0, 0, '', '');
  }
}
