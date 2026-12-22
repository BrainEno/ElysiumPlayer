import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_separation_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/vocal_stem_auditor.dart';

void main() {
  const auditor = VocalStemAuditor();

  StemMeasurement measurement({
    int sampleRate = 44100,
    int channels = 2,
    int frames = 132300,
    double rms = 0.2,
    double peak = 0.8,
  }) => StemMeasurement(
    sampleRate: sampleRate,
    channels: channels,
    frames: frames,
    rms: rms,
    peak: peak,
  );

  group('VocalStemAuditor.audit', () {
    test('a healthy stem passes with the measured numbers', () {
      final report = auditor.audit(
        input: measurement(rms: 0.2),
        vocals: measurement(rms: 0.08),
        accompaniment: measurement(rms: 0.15),
      );
      expect(report.ok, isTrue);
      expect(report.reason, 'ok');
      expect(report.toJson()['ok'], isTrue);
    });

    test('format mismatch is invalid output, not silence', () {
      final report = auditor.audit(
        input: measurement(),
        vocals: measurement(channels: 1),
      );
      expect(report.failure, VocalSeparationFailure.invalidOutput);
      expect(report.reason, 'format_mismatch');
    });

    test('a truncated stem is rejected', () {
      final report = auditor.audit(
        input: measurement(frames: 132300),
        vocals: measurement(frames: 132300 - 44100),
      );
      expect(report.failure, VocalSeparationFailure.invalidOutput);
      expect(report.reason, 'duration_mismatch');
    });

    test('the quarter-second tail tolerance is honoured', () {
      final report = auditor.audit(
        input: measurement(frames: 132300),
        vocals: measurement(frames: 132300 + 8820),
      );
      expect(report.ok, isTrue);
    });

    test('a stem far quieter than the mix has no singing', () {
      final report = auditor.audit(
        input: measurement(rms: 0.2),
        vocals: measurement(rms: 0.002),
      );
      expect(report.failure, VocalSeparationFailure.silentStem);
      expect(report.reason, 'silent_stem');
    });

    test('digital silence is a silent stem even against a quiet mix', () {
      final report = auditor.audit(
        input: measurement(rms: 0.0005),
        vocals: measurement(rms: 0.00005),
      );
      expect(report.failure, VocalSeparationFailure.silentStem);
    });

    test('a stem louder than the mix is an abnormal gain', () {
      final report = auditor.audit(
        input: measurement(rms: 0.1),
        vocals: measurement(rms: 0.5),
      );
      expect(report.failure, VocalSeparationFailure.invalidOutput);
      expect(report.reason, 'abnormal_gain');
    });

    test('a stem that is the mix with a new name is rejected', () {
      final report = auditor.audit(
        input: measurement(rms: 0.2),
        vocals: measurement(rms: 0.198),
        accompaniment: measurement(rms: 0.0005),
      );
      expect(report.failure, VocalSeparationFailure.invalidOutput);
      expect(report.reason, 'copy_of_mix');
    });

    test('the same loudness beside a real accompaniment is not a copy', () {
      final report = auditor.audit(
        input: measurement(rms: 0.2),
        vocals: measurement(rms: 0.198),
        accompaniment: measurement(rms: 0.15),
      );
      expect(report.ok, isTrue);
    });

    test('without an accompaniment no copy claim is made', () {
      final report = auditor.audit(
        input: measurement(rms: 0.2),
        vocals: measurement(rms: 0.198),
      );
      expect(report.ok, isTrue);
    });

    test('the report is machine-readable for run diagnostics', () {
      final report = auditor.audit(
        input: measurement(rms: 0.2),
        vocals: measurement(rms: 0.08),
        accompaniment: measurement(rms: 0.15),
      );
      final json = report.toJson();
      expect(json['vocalsRms'], 0.08);
      expect(json['inputRms'], 0.2);
      expect(json['accompanimentRms'], 0.15);
      expect(json, isNot(contains('failure')));
    });

    test('brick-wall saturated DirectML output is rejected', () {
      final report = auditor.audit(
        input: measurement(rms: 0.55, peak: 1.0),
        vocals: measurement(rms: 0.9999, peak: 1.0),
      );
      expect(report.ok, isFalse);
      expect(report.failure, VocalSeparationFailure.invalidOutput);
      expect(report.reason, 'saturated_stem');
    });

    test('brick-wall saturated accompaniment output is rejected', () {
      final report = auditor.audit(
        input: measurement(rms: 0.25, peak: 0.9),
        vocals: measurement(rms: 0.10, peak: 0.7),
        accompaniment: measurement(rms: 0.9999, peak: 1.0),
      );
      expect(report.ok, isFalse);
      expect(report.failure, VocalSeparationFailure.invalidOutput);
      expect(report.reason, 'saturated_accompaniment');
    });

    test(
      'auditReusableVocalStem catches silent and saturated cached stems',
      () {
        final saturated = auditor.auditReusableVocalStem(
          measurement(rms: 0.9999, peak: 1.0),
        );
        expect(saturated.ok, isFalse);
        expect(saturated.reason, 'saturated_stem');

        final silent = auditor.auditReusableVocalStem(
          measurement(rms: 0.00001, peak: 0.0001),
        );
        expect(silent.ok, isFalse);
        expect(silent.reason, 'silent_stem');

        final healthy = auditor.auditReusableVocalStem(
          measurement(rms: 0.12, peak: 0.85),
        );
        expect(healthy.ok, isTrue);
        expect(healthy.reason, 'ok');
      },
    );
  });
}
