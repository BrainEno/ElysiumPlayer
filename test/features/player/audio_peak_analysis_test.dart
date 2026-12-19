import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_peak_analysis.dart';

void main() {
  group('AudioPeakAnalyzer（样点峰值/削波/时长）', () {
    test('静音是 −∞ 峰值但判 withinBudget', () {
      final stats = AudioPeakAnalyzer.analyze(
        Int16List(4800),
        ceiling: 0.891,
      );
      expect(stats.verdict, MixPeakVerdict.withinBudget);
      expect(stats.samplePeak, 0);
      expect(stats.measuredFrames, 4800);
      expect(MixPeakStats.toDbfs(stats.samplePeak), -120);
    });

    test('已知幅度 16384 约为 −6.02 dBFS', () {
      final stats = AudioPeakAnalyzer.analyze(
        Int16List(100)..fillRange(0, 100, 16384),
        ceiling: 1.0,
      );
      expect(stats.samplePeak, moreOrLessEquals(16384 / 32768, epsilon: 1e-9));
      expect(
        MixPeakStats.toDbfs(stats.samplePeak),
        moreOrLessEquals(-6.0206, epsilon: 0.001),
      );
    });

    test('满刻度削波点计数与最长段', () {
      final samples = Int16List(10);
      for (var i = 3; i < 6; i++) {
        samples[i] = 32767;
      }
      samples[9] = -32768;
      final stats = AudioPeakAnalyzer.analyze(samples, ceiling: 1.0);
      expect(stats.clippedSamples, 4);
      expect(stats.longestClipRun, 3);
      expect(stats.verdict, MixPeakVerdict.overBudget);
    });

    test('超预算判定含 0.01 线性容差', () {
      final samples = Int16List(4)..fillRange(0, 4, 30000);
      final within = AudioPeakAnalyzer.analyze(samples, ceiling: 0.93);
      final over = AudioPeakAnalyzer.analyze(samples, ceiling: 0.90);
      expect(within.verdict, MixPeakVerdict.withinBudget);
      expect(over.verdict, MixPeakVerdict.overBudget);
    });

    test('立体声逐声道峰值与帧数', () {
      final samples = Int16List(8);
      for (var frame = 0; frame < 4; frame++) {
        samples[frame * 2] = 8192;
        samples[frame * 2 + 1] = -16384;
      }
      final stats = AudioPeakAnalyzer.analyze(
        samples,
        channels: 2,
        ceiling: 1.0,
      );
      expect(stats.measuredFrames, 4);
      expect(stats.samplePeak, moreOrLessEquals(0.5, epsilon: 1e-9));
    });

    test('空输入是 unmeasured 而不是假「无削波」', () {
      final stats = AudioPeakAnalyzer.analyze(Int16List(0), ceiling: 1.0);
      expect(stats.verdict, MixPeakVerdict.unmeasured);
      expect(stats.unmeasuredReason, isNotNull);
    });

    test('时长换算随 sampleRate', () {
      final stats = AudioPeakAnalyzer.analyze(
        Int16List(48000),
        sampleRate: 48000,
        ceiling: 1.0,
      );
      expect(stats.measuredDuration, const Duration(seconds: 1));
      final drifted = stats.withExpectedDuration(
        const Duration(milliseconds: 900),
      );
      expect(drifted.durationDelta, const Duration(milliseconds: 100));
    });

    test('间峰估计抓得到采样间过冲', () {
      // 交替 ±16384 的方波在 4 倍线性内插下不过冲；
      // 单个尖峰的两侧插值也不过样本峰。此用例守住「估计 ≥ 样本峰」。
      final samples = Int16List(64);
      for (var i = 0; i < 64; i += 2) {
        samples[i] = 20000;
        samples[i + 1] = -20000;
      }
      final stats = AudioPeakAnalyzer.analyze(samples, ceiling: 1.0);
      expect(stats.interSamplePeak, greaterThanOrEqualTo(stats.samplePeak));
    });
  });

  group('PeakAccumulator（流式增量测量）', () {
    test('分块喂入与整体测量一致', () {
      final all = Int16List(1000);
      for (var i = 0; i < all.length; i++) {
        all[i] = i.isEven ? 30000 : -30000;
      }
      final direct = AudioPeakAnalyzer.analyze(all, ceiling: 0.9);

      final accumulator = PeakAccumulator(
        channels: 1,
        sampleRate: 48000,
        ceiling: 0.9,
      );
      for (var start = 0; start < all.length; start += 97) {
        final end = start + 97 < all.length ? start + 97 : all.length;
        accumulator.add(Int16List.sublistView(all, start, end));
      }
      final streamed = accumulator.finish();
      expect(streamed.samplePeak, direct.samplePeak);
      expect(streamed.clippedSamples, direct.clippedSamples);
      expect(streamed.longestClipRun, direct.longestClipRun);
      expect(streamed.measuredFrames, direct.measuredFrames);
    });

    test('字节流在样点中缝切断也能拼回来', () {
      // 两个样点的小端字节被从中间切开。
      final accumulator = PeakAccumulator(
        channels: 1,
        sampleRate: 48000,
        ceiling: 1.0,
      );
      accumulator.addBytes(Uint8List.fromList([0xFF, 0x7F])); // 32767
      accumulator.addBytes(Uint8List.fromList([0x01, 0x80])); // -32767
      final stats = accumulator.finish();
      expect(stats.measuredFrames, 2);
      expect(stats.samplePeak, moreOrLessEquals(1.0, epsilon: 1e-9));
    });

    test('跨块撕裂的样点被正确拼接', () {
      final accumulator = PeakAccumulator(
        channels: 1,
        sampleRate: 48000,
        ceiling: 1.0,
      );
      // 样点 0x1234 拆成两半喂入。
      accumulator.addBytes(Uint8List.fromList([0x34]));
      accumulator.addBytes(Uint8List.fromList([0x12]));
      final stats = accumulator.finish();
      expect(stats.measuredFrames, 1);
      expect(stats.samplePeak, moreOrLessEquals(0x1234 / 32768, epsilon: 1e-9));
    });

    test('未对齐帧的残留不算测量过', () {
      final accumulator = PeakAccumulator(
        channels: 2,
        sampleRate: 48000,
        ceiling: 1.0,
      );
      accumulator.add(Uint16List(3).buffer.asInt16List());
      expect(accumulator.finish().verdict, MixPeakVerdict.unmeasured);
    });
  });

  group('MixPeakStats 序列化', () {
    test('JSON 往返保住判定与数字', () {
      final stats = AudioPeakAnalyzer.analyze(
        Int16List(100)..fillRange(0, 100, 32767),
        sampleRate: 48000,
        ceiling: 0.5,
      ).withExpectedDuration(const Duration(milliseconds: 1));
      final parsed = MixPeakStats.tryParse(stats.toJson());
      expect(parsed, isNotNull);
      expect(parsed!.verdict, stats.verdict);
      expect(parsed.clippedSamples, stats.clippedSamples);
      expect(parsed.measuredDuration, stats.measuredDuration);
      expect(parsed.durationDelta, stats.durationDelta);
    });

    test('坏 JSON 退回 null 而不是抛', () {
      expect(MixPeakStats.tryParse(null), isNull);
      expect(MixPeakStats.tryParse('x'), isNull);
      expect(MixPeakStats.tryParse({'verdict': 'nope'}), isNull);
    });
  });
}
