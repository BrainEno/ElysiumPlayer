import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/mix_headroom_policy.dart';

void main() {
  group('MixHeadroomPolicy（余量换算）', () {
    test('−1 dBFS 的线性上限约为 0.891', () {
      expect(
        MixHeadroomPolicy.defaultPolicy.limitLinear,
        moreOrLessEquals(math.pow(10, -1 / 20).toDouble(), epsilon: 1e-9),
      );
      expect(
        MixHeadroomPolicy.defaultPolicy.limitLinear,
        closeTo(0.8913, 0.001),
      );
    });

    test('0 dBFS 封顶到 alimiter 上限 1.0', () {
      const policy = MixHeadroomPolicy(ceilingDbfs: 0);
      expect(policy.limitLinear, 1.0);
    });

    test('低于 alimiter 可用范围时钳到 0.0625', () {
      const policy = MixHeadroomPolicy(ceilingDbfs: -24);
      expect(policy.limitLinear, 0.0625);
    });
  });

  group('滤镜链翻译（不许丢旧链子串）', () {
    test('默认政策在 amix 之后接 alimiter，标注输出 [mo]', () {
      final stage = MixHeadroomPolicy.defaultPolicy.limiterStage(
        input: 'm',
        output: 'mo',
      );
      expect(stage, startsWith(';[m]alimiter=limit='));
      expect(stage, contains('level=disabled'));
      expect(stage, contains('attack=5'));
      expect(stage, contains('release=50'));
      expect(stage, endsWith('[mo]'));
      expect(MixHeadroomPolicy.defaultPolicy.mapLabel(mixLabel: 'm'), 'mo');
    });

    test('旧链政策零改动：无 alimiter、map 标签保持 [m]', () {
      expect(
        MixHeadroomPolicy.legacy.limiterStage(input: 'm', output: 'mo'),
        '',
      );
      expect(MixHeadroomPolicy.legacy.mapLabel(mixLabel: 'm'), 'm');
    });

    test('level=disabled 是硬契约：不得自动抬响安静段', () {
      // 自动增益（level=enabled）会把安静录音推到上限附近，
      // 那不是「防削波」而是「改作品」。这条断言守住。
      final stage = MixHeadroomPolicy.defaultPolicy.limiterStage(
        input: 'm',
        output: 'mo',
      );
      expect(stage, isNot(contains('level=enabled')));
      expect(stage, contains('level=disabled'));
    });
  });

  group('来源记录', () {
    test('describe 给 manifest 人读行', () {
      expect(MixHeadroomPolicy.defaultPolicy.describe(), '限幅 -1.0 dB');
      expect(MixHeadroomPolicy.legacy.describe(), '不限幅（旧链）');
    });

    test('JSON 往返', () {
      final parsed = MixHeadroomPolicy.tryParse(
        const MixHeadroomPolicy(ceilingDbfs: -2, attackMs: 7).toJson(),
      );
      expect(parsed, isNotNull);
      expect(parsed!.ceilingDbfs, -2);
      expect(parsed.attackMs, 7);
      expect(parsed.useLimiter, isTrue);
    });

    test('坏 JSON 退回 null', () {
      expect(MixHeadroomPolicy.tryParse(null), isNull);
      expect(MixHeadroomPolicy.tryParse({'useLimiter': 'yes'}), isNull);
    });

    test('值相等支撑 SegmentedButton 的集合比较', () {
      expect(
        const MixHeadroomPolicy(ceilingDbfs: -1),
        MixHeadroomPolicy.defaultPolicy,
      );
      expect(
        MixHeadroomPolicy.legacy == const MixHeadroomPolicy(useLimiter: false),
        isTrue,
      );
    });
  });
}
