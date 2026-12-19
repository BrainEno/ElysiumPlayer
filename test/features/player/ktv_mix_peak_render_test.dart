import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/export_peak_verifier.dart';
import 'package:lyric_forge_ktv/features/player/data/services/local_ktv_recording_service.dart';
import 'package:lyric_forge_ktv/features/player/data/services/pcm16_tone_builder.dart';
import 'package:lyric_forge_ktv/features/player/data/services/pcm16_wav_reader.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/ktv_recording_session.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_peak_analysis.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/mix_alignment_probe.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/mix_headroom_policy.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';

/// P1 的「可重复的门」：真 FFmpeg 渲染、真样点测量。
///
/// 每个合成夹具都以两条链各渲染一次：
/// * 旧链必须在最坏夹具上真削波（否则夹具或链失真，回归不再可信）；
/// * 默认限幅链必须守住峰值预算、零削波、不偷时长。
///
/// 没有 FFmpeg 的机器跳过（CI 的 ubuntu runner 自带 FFmpeg，真跑）。
void main() {
  final ffmpeg = Platform.environment['FFMPEG'] ?? 'ffmpeg';
  final hasFfmpeg = _hasExecutable(ffmpeg);

  group('FFmpeg 真渲染峰值回归', () {
    for (final fixture in MixFixtureMatrix.cases()) {
      test('旧链 sanity：${fixture.name}', () async {
        final measured = await _render(
          ffmpeg,
          fixture,
          MixHeadroomPolicy.legacy,
        );
        if (fixture.expectsClippingWithoutProtection) {
          expect(
            measured.stats.clippedSamples,
            greaterThan(0),
            reason: '${fixture.description}：最坏情况没有真削波，夹具或链失真',
          );
          expect(measured.stats.verdict, MixPeakVerdict.overBudget);
        } else {
          expect(
            measured.stats.clippedSamples,
            0,
            reason: '${fixture.description}：不该削波却削波了',
          );
        }
      });

      test('默认限幅链守住预算：${fixture.name}', () async {
        final measured = await _render(
          ffmpeg,
          fixture,
          MixHeadroomPolicy.defaultPolicy,
        );
        final stats = measured.stats;
        final ceiling = ExportPeakVerifier.budgetFor(
          MixHeadroomPolicy.defaultPolicy,
        );
        expect(
          stats.samplePeak,
          lessThanOrEqualTo(ceiling + 0.01),
          reason: '${fixture.description}：样点峰越过上限',
        );
        expect(
          stats.interSamplePeak,
          lessThanOrEqualTo(ceiling + 0.01),
          reason: '${fixture.description}：间峰估计越过上限',
        );
        expect(stats.clippedSamples, 0, reason: '${fixture.description}：仍有点被削');
        expect(stats.verdict, MixPeakVerdict.withinBudget);
      });
    }

    test('限幅不偷时长：渲染长度 = 请求长度 ±20 ms', () async {
      for (final fixture in MixFixtureMatrix.cases()) {
        final measured = await _render(
          ffmpeg,
          fixture,
          MixHeadroomPolicy.defaultPolicy,
        );
        final delta = measured.stats.durationDelta;
        expect(delta, isNotNull);
        expect(
          delta!.abs(),
          lessThanOrEqualTo(const Duration(milliseconds: 20)),
          reason: '${fixture.name}：时长被改动',
        );
      }
    });

    test('level=disabled 契约：安静夹具不被自动抬响', () async {
      final quiet = MixFixtureMatrix.cases().firstWhere(
        (fixture) => fixture.name == 'quiet-takes-stay-quiet',
      );
      final measured = await _render(
        ffmpeg,
        quiet,
        MixHeadroomPolicy.defaultPolicy,
      );
      // 裸和约 0.4；若 alimiter 自动增益会顶到 0.891 附近。
      expect(
        measured.stats.samplePeak,
        lessThan(0.6),
        reason: '安静录音被抬响了',
      );
    });

    test('反相夹具链对齐正确：输出几乎静音', () async {
      final cancelled = MixFixtureMatrix.cases().firstWhere(
        (fixture) => fixture.name == 'out-of-phase-cancels',
      );
      final measured = await _render(
        ffmpeg,
        cancelled,
        MixHeadroomPolicy.defaultPolicy,
      );
      // 两个 0.95 正弦反相精确抵消（±一个 LSB 的合成误差）。
      expect(measured.stats.samplePeak, lessThan(0.02));
    });

    test('对齐不被偷走：延迟人声渲染后 onset 仍在原位', () async {
      // 伴奏全静音、人声 100 ms 后才进——渲染的 onset 必须还在 100 ms。
      final silence = Pcm16ToneBuilder.sine(
        frequencyHz: 1,
        amplitude: 0,
        duration: const Duration(seconds: 1),
      );
      final delayed = Int16List(silence.length);
      final start = (0.1 * 48000).round();
      for (var i = start; i < delayed.length; i++) {
        delayed[i] = 20000;
      }
      final case_ = MixFixtureCase(
        name: 'delayed-voice',
        description: '人声延迟 100 ms 进场',
        backing: silence,
        voice: delayed,
        expectsClippingWithoutProtection: false,
      );
      for (final policy in [
        MixHeadroomPolicy.legacy,
        MixHeadroomPolicy.defaultPolicy,
      ]) {
        final rendered = await _render(ffmpeg, case_, policy);
        const probe = MixAlignmentProbe();
        final drift = probe.lag(
          rendered.samples,
          expectedOnset: const Duration(milliseconds: 100),
          channels: rendered.channels,
          sampleRate: rendered.sampleRate,
        );
        expect(drift, isNotNull, reason: 'rendered onset 未测到');
        expect(
          drift!.abs(),
          lessThanOrEqualTo(const Duration(milliseconds: 25)),
          reason: '${policy.describe()}：人声进场时间被改动',
        );
      }
    });

    test('解析模型与实测一致：同相最坏夹具裸峰约 1.9', () async {
      final worst = MixFixtureMatrix.cases().firstWhere(
        (fixture) => fixture.name == 'in-phase-near-full-scale',
      );
      final predicted = worst.voice[0] / 32767 + worst.backing[0] / 32767;
      expect(predicted, greaterThan(1.8));
      final measured = await _render(
        ffmpeg,
        worst,
        MixHeadroomPolicy.legacy,
      );
      // 旧链进 s16 硬钳：实测只能是满刻度附近，削波点必然存在。
      expect(measured.stats.samplePeak, greaterThan(0.99));
      expect(measured.stats.longestClipRun, greaterThan(0));
    });
  }, skip: hasFfmpeg ? false : '本机无 FFmpeg；CI ubuntu runner 会真跑此组');
}

bool _hasExecutable(String executable) {
  try {
    final result = Process.runSync(executable, ['-version']);
    return result.exitCode == 0;
  } on Object {
    return false;
  }
}

class _Rendered {
  final MixPeakStats stats;
  final Int16List samples;
  final int channels;
  final int sampleRate;
  const _Rendered(this.stats, this.samples, this.channels, this.sampleRate);
}

Future<_Rendered> _render(
  String ffmpeg,
  MixFixtureCase fixture,
  MixHeadroomPolicy policy,
) async {
  final dir = Directory.systemTemp.createTempSync('mix_peak_render');
  try {
    final backingPath = await Pcm16ToneBuilder.writeWav(
      '${dir.path}${Platform.pathSeparator}backing.wav',
      fixture.backing,
    );
    final voicePath = await Pcm16ToneBuilder.writeWav(
      '${dir.path}${Platform.pathSeparator}voice.wav',
      fixture.voice,
    );
    final outputPath =
        '${dir.path}${Platform.pathSeparator}mix-${policy.useLimiter ? 'limited' : 'legacy'}.wav';
    final session = KtvRecordingSession(
      id: 'render',
      projectId: 'render',
      startedAt: DateTime.utc(2026, 1, 1),
      backingSource: AudioSourceType.instrumental,
      backingPath: backingPath,
      startPosition: Duration.zero,
      duration: MixFixtureMatrix.duration,
      micStemPath: voicePath,
      manifestPath: '${dir.path}${Platform.pathSeparator}session.json',
      backingVolume: 1.0,
      monitorMicGain: 1.0,
    );
    final args = buildKtvMixFfmpegArguments(
      session,
      outputPath: outputPath,
      voiceVolume: fixture.voiceVolume,
      backingVolume: fixture.backingVolume,
      policy: policy,
    );
    final result = await Process.run(ffmpeg, args);
    expect(result.exitCode, 0, reason: 'FFmpeg 失败：${result.stderr}');
    final read = await Pcm16WavReader.read(outputPath);
    expect(read.ok, isTrue, reason: read.failure);
    final data = read.data!;
    final stats = AudioPeakAnalyzer.analyze(
      data.samples,
      channels: data.channels,
      sampleRate: data.sampleRate,
      ceiling: ExportPeakVerifier.budgetFor(policy),
    ).withExpectedDuration(MixFixtureMatrix.duration);
    return _Rendered(stats, data.samples, data.channels, data.sampleRate);
  } finally {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}
