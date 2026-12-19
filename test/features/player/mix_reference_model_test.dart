import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/mix_reference_model.dart';

void main() {
  group('MixReferenceModel（旧链为什么必须防削波）', () {
    test('同相叠加 0.95+0.95 裸峰约 1.9，必削波', () {
      final backing = Int16List(64)..fillRange(0, 64, 31064); // ≈0.95
      final voice = Int16List(64)..fillRange(0, 64, 31064);
      final peak = MixReferenceModel.predictedRawPeak(backing, voice);
      expect(peak, isNotNull);
      expect(peak!, greaterThan(1.8));
      expect(
        MixReferenceModel.predictedClippedSamples(backing, voice),
        64,
      );
    });

    test('反相完全抵消：裸峰≈0、削波 0', () {
      final backing = Int16List(64)..fillRange(0, 64, 31064);
      final voice = Int16List(64)..fillRange(0, 64, -31064);
      final peak = MixReferenceModel.predictedRawPeak(backing, voice);
      expect(peak, moreOrLessEquals(0, epsilon: 1e-6));
      expect(MixReferenceModel.predictedClippedSamples(backing, voice), 0);
    });

    test('增益进入预言：人声 1.8 倍更早撞墙', () {
      final backing = Int16List(32)..fillRange(0, 32, 20000);
      final voice = Int16List(32)..fillRange(0, 32, 20000);
      final quiet = MixReferenceModel.predictedRawPeak(
        backing,
        voice,
        voiceVolume: 1.0,
      )!;
      final hot = MixReferenceModel.predictedRawPeak(
        backing,
        voice,
        voiceVolume: 1.8,
      )!;
      expect(hot, greaterThan(quiet));
      expect(quiet, lessThan(1.3));
      expect(hot, greaterThan(1.6));
    });

    test('长度不匹配是 null 而不是猜一个数', () {
      final backing = Int16List(10);
      final voice = Int16List(11);
      expect(MixReferenceModel.predictedRawPeak(backing, voice), isNull);
    });

    test('建议天花板不高于目标预算', () {
      final backing = Int16List(8)..fillRange(0, 8, 30000);
      final voice = Int16List(8)..fillRange(0, 8, 30000);
      final suggested = MixReferenceModel.suggestedCeilingDbfs(
        backing,
        voice,
        targetDbfs: -1.0,
      );
      expect(suggested, lessThanOrEqualTo(-1.0));
    });

    test('安静夹具不该被预言成削波（fixture sanity 的另一半）', () {
      final backing = Int16List(16)..fillRange(0, 16, 6553);
      final voice = Int16List(16)..fillRange(0, 16, 6553);
      expect(MixReferenceModel.predictedClippedSamples(backing, voice), 0);
    });
  });
}
