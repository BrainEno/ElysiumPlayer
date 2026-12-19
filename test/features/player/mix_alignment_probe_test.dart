import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/mix_alignment_probe.dart';

void main() {
  group('MixAlignmentProbe（渲染对齐烟雾报警）', () {
    Int16List delayedTone(Duration delay, Duration total) {
      final samples = Int16List((total.inMicroseconds * 48000) ~/ 1000000);
      final startFrame = (delay.inMicroseconds * 48000) ~/ 1000000;
      for (var i = startFrame; i < samples.length; i++) {
        samples[i] = 20000;
      }
      return samples;
    }

    test('100 ms 静音后的音调，onset 在 100 ms 附近', () {
      const probe = MixAlignmentProbe();
      final onset = probe.onset(
        delayedTone(
          const Duration(milliseconds: 100),
          const Duration(seconds: 1),
        ),
      );
      expect(onset, isNotNull);
      final drift = onset! - const Duration(milliseconds: 100);
      expect(drift.abs(), lessThanOrEqualTo(const Duration(milliseconds: 30)));
    });

    test('滞后 = 实测 onset − 期望', () {
      const probe = MixAlignmentProbe();
      final drift = probe.lag(
        delayedTone(
          const Duration(milliseconds: 100),
          const Duration(seconds: 1),
        ),
        expectedOnset: const Duration(milliseconds: 100),
      );
      expect(drift, isNotNull);
      expect(drift!.abs(), lessThanOrEqualTo(const Duration(milliseconds: 30)));
    });

    test('纯静音是 null，绝不谎称对齐', () {
      const probe = MixAlignmentProbe();
      expect(probe.onset(Int16List(48000)), isNull);
      expect(
        probe.alignedWithin(Int16List(48000), expectedOnset: Duration.zero),
        isNull,
      );
    });

    test('大幅偏移会被抓到', () {
      const probe = MixAlignmentProbe();
      final aligned = probe.alignedWithin(
        delayedTone(
          const Duration(milliseconds: 500),
          const Duration(seconds: 1),
        ),
        expectedOnset: const Duration(milliseconds: 500),
      );
      final shifted = probe.alignedWithin(
        delayedTone(
          const Duration(milliseconds: 500),
          const Duration(seconds: 1),
        ),
        expectedOnset: Duration.zero,
      );
      expect(aligned, isTrue);
      expect(shifted, isFalse);
    });
  });
}
