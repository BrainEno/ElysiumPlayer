import 'dart:math' as math;
import 'dart:typed_data';

import 'pcm16_wav_writer.dart';

/// Deterministic PCM16 tone synthesis for export-peak fixtures (round 70).
///
/// The P1 finding asked for real rendered evidence instead of
/// filter-string guesses: in-phase sums, out-of-phase sums, transients
/// and quiet takes. Synthesising the inputs in Dart keeps the matrix
/// reproducible on every machine — the only external actor is FFmpeg,
/// which renders exactly the chain the app ships.
abstract final class Pcm16ToneBuilder {
  /// One pure sine tone, interleaved across [channels]. [channelGains]
  /// scales each channel (length must match [channels]); phase is in
  /// radians.
  static Int16List sine({
    required double frequencyHz,
    required double amplitude,
    required Duration duration,
    int sampleRate = 48000,
    int channels = 1,
    double phase = 0,
    List<double>? channelGains,
  }) {
    final frames = (duration.inMicroseconds * sampleRate) ~/ 1000000;
    final samples = Int16List(frames * channels);
    for (var frame = 0; frame < frames; frame++) {
      final t = frame / sampleRate;
      final wave = math.sin(2 * math.pi * frequencyHz * t + phase);
      for (var channel = 0; channel < channels; channel++) {
        final gain = channelGains == null ? 1.0 : channelGains[channel];
        samples[frame * channels + channel] = _toPcm16(wave * amplitude * gain);
      }
    }
    return samples;
  }

  /// Quiet passage with one full-scale click in the middle — the case a
  /// peak meter must not average away.
  static Int16List transientSpike({
    required Duration duration,
    double amplitude = 0.2,
    int sampleRate = 48000,
    int channels = 1,
  }) {
    final samples = sine(
      frequencyHz: 440,
      amplitude: amplitude,
      duration: duration,
      sampleRate: sampleRate,
      channels: channels,
    );
    final middle = (samples.length ~/ (2 * channels)) * channels;
    for (var channel = 0; channel < channels; channel++) {
      samples[middle + channel] = 32767;
    }
    return samples;
  }

  /// Writes a canonical PCM16 WAV (via the same writer the recorder
  /// uses) and returns the path for symmetry with the callers. Samples
  /// are encoded little-endian explicitly, whatever the host is.
  static Future<String> writeWav(
    String path,
    Int16List samples, {
    int sampleRate = 48000,
    int channels = 1,
  }) async {
    final writer = Pcm16WavWriter(sampleRate: sampleRate, channels: channels);
    final bytes = Uint8List(samples.length * 2);
    final view = ByteData.view(bytes.buffer);
    for (var i = 0; i < samples.length; i++) {
      view.setInt16(i * 2, samples[i], Endian.little);
    }
    await writer.open(path);
    writer.addPcm16(bytes);
    await writer.close();
    return path;
  }

  static int _toPcm16(double linear) {
    final scaled = (linear * 32767).round();
    return scaled.clamp(-32768, 32767);
  }
}

/// One export-peak regression case: two stems and the gains the mix
/// chain will apply.
class MixFixtureCase {
  final String name;
  final String description;
  final Int16List backing;
  final Int16List voice;
  final double voiceVolume;
  final double backingVolume;

  /// Whether the unprotected chain is expected to hard-clip here. The
  /// render test asserts BOTH directions: a fixture that should clip and
  /// does not is a broken fixture, not a passing export.
  final bool expectsClippingWithoutProtection;

  const MixFixtureCase({
    required this.name,
    required this.description,
    required this.backing,
    required this.voice,
    this.voiceVolume = 1.0,
    this.backingVolume = 1.0,
    required this.expectsClippingWithoutProtection,
  });
}

/// The shared fixture matrix for `tool/mix_peak_eval.dart` and the
/// FFmpeg-rendered regression test. Every case is deterministic.
abstract final class MixFixtureMatrix {
  static const int sampleRate = 48000;
  static const Duration duration = Duration(milliseconds: 400);

  static List<MixFixtureCase> cases() {
    final inPhaseBacking = Pcm16ToneBuilder.sine(
      frequencyHz: 220,
      amplitude: 0.95,
      duration: duration,
    );
    final inPhaseVoice = Pcm16ToneBuilder.sine(
      frequencyHz: 220,
      amplitude: 0.95,
      duration: duration,
    );
    final invertedVoice = Pcm16ToneBuilder.sine(
      frequencyHz: 220,
      amplitude: 0.95,
      duration: duration,
      phase: math.pi,
    );
    final quietBacking = Pcm16ToneBuilder.sine(
      frequencyHz: 220,
      amplitude: 0.2,
      duration: duration,
    );
    final quietVoice = Pcm16ToneBuilder.sine(
      frequencyHz: 330,
      amplitude: 0.2,
      duration: duration,
    );
    final steadyBacking = Pcm16ToneBuilder.sine(
      frequencyHz: 220,
      amplitude: 0.8,
      duration: duration,
    );
    final hotVoice = Pcm16ToneBuilder.sine(
      frequencyHz: 330,
      amplitude: 0.9,
      duration: duration,
    );
    return [
      MixFixtureCase(
        name: 'in-phase-near-full-scale',
        description: '人声与伴奏同相位叠加（最坏情况，旧链必削波）',
        backing: inPhaseBacking,
        voice: inPhaseVoice,
        voiceVolume: 1.0,
        backingVolume: 1.0,
        expectsClippingWithoutProtection: true,
      ),
      MixFixtureCase(
        name: 'in-phase-hot-voice-gain',
        description: '人声增益 1.8 与伴奏同相位（用户可选增益上限）',
        backing: inPhaseBacking,
        voice: inPhaseVoice,
        voiceVolume: 1.8,
        backingVolume: 1.0,
        expectsClippingWithoutProtection: true,
      ),
      MixFixtureCase(
        name: 'out-of-phase-cancels',
        description: '人声反相抵消（链对齐正确时峰值应很低）',
        backing: inPhaseBacking,
        voice: invertedVoice,
        voiceVolume: 1.0,
        backingVolume: 1.0,
        expectsClippingWithoutProtection: false,
      ),
      MixFixtureCase(
        name: 'transient-spike',
        description: '安静段落中的单点满刻度瞬态（峰表不得平均掉）',
        backing: quietBacking,
        voice: Pcm16ToneBuilder.transientSpike(duration: duration),
        voiceVolume: 1.0,
        backingVolume: 1.0,
        expectsClippingWithoutProtection: true,
      ),
      MixFixtureCase(
        name: 'quiet-takes-stay-quiet',
        description: '安静录音不得被自动抬响（level=disabled 契约）',
        backing: quietBacking,
        voice: quietVoice,
        voiceVolume: 1.0,
        backingVolume: 1.0,
        expectsClippingWithoutProtection: false,
      ),
      MixFixtureCase(
        name: 'hot-voice-over-steady-backing',
        description: '0.9 人声叠 0.8 伴奏，1.0 增益即超满刻度',
        backing: steadyBacking,
        voice: hotVoice,
        voiceVolume: 1.0,
        backingVolume: 1.0,
        expectsClippingWithoutProtection: true,
      ),
    ];
  }
}
