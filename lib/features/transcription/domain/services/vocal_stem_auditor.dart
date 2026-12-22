import '../models/vocal_separation_models.dart';

/// One measured audio file behind [VocalStemAuditor.audit].
class StemMeasurement {
  const StemMeasurement({
    required this.sampleRate,
    required this.channels,
    required this.frames,
    required this.rms,
    required this.peak,
  });

  final int sampleRate;
  final int channels;
  final int frames;

  /// Energy RMS across channels, linear 0–1 full scale (the same definition
  /// the separator reports as `vocals_rms` in `LF_STATS`).
  final double rms;

  /// Highest absolute sample, linear 0–1 full scale.
  final double peak;

  int get durationMs =>
      sampleRate <= 0 ? 0 : (frames * 1000 / sampleRate).round();
}

/// What the file measurements said about one separation output.
class VocalStemAuditReport {
  const VocalStemAuditReport({
    required this.failure,
    required this.reason,
    required this.vocalsRms,
    required this.inputRms,
    this.accompanimentRms,
  });

  /// Null when the stem passed every check.
  final VocalSeparationFailure? failure;

  /// Stable reason code for diagnostics: `ok`, `format_mismatch`,
  /// `duration_mismatch`, `silent_stem`, `abnormal_gain`, `copy_of_mix`.
  final String reason;

  final double vocalsRms;
  final double inputRms;
  final double? accompanimentRms;

  bool get ok => failure == null;

  Map<String, Object?> toJson() => {
    'ok': ok,
    'reason': reason,
    'vocalsRms': _round(vocalsRms),
    'inputRms': _round(inputRms),
    if (accompanimentRms != null) 'accompanimentRms': _round(accompanimentRms!),
    if (failure != null) 'failure': failure!.name,
  };
}

/// Audits separation output against the audio it was separated from, so
/// "the process exited 0 and wrote a WAV" can no longer stand in for "the
/// vocal stem contains vocals" (D-043's gap: `LF_STATS` may be missing when
/// the separator's stdout is lost, and nothing checked duration or format).
///
/// Pure decisions over measured numbers: the caller measures the files, this
/// class judges them. Every threshold has a reason next to it and a test.
class VocalStemAuditor {
  const VocalStemAuditor();

  /// The separator output must describe the same music as its input. Demucs
  /// segmentation and engine-agnostic padding may shift the tail slightly,
  /// so a quarter second is tolerated; more means truncated or padded audio.
  static const int maxDurationDeltaMs = 250;

  /// A vocal stem quieter than this fraction of the mix (about −30 dB) has
  /// no usable singing; recognising it would drop every lyric. Same value as
  /// `LocalProjectVocalSeparator.silentStemRatio`, kept here so the measured
  /// path and the stdout path agree.
  static const double silentStemRatio = 0.03;

  /// Below this absolute RMS (about −80 dBFS) a stem is digital silence even
  /// if the mix is quiet too.
  static const double absoluteSilentRms = 0.0001;

  /// Separation splits the mix into components that sum back to it, so a
  /// stem louder than twice the mix means the output was amplified, not
  /// separated.
  static const double maxGainRatio = 2.0;

  /// Sustained RMS above this level (about −1.4 dBFS) across an entire song
  /// indicates brick-wall clipped static (observed on corrupted DirectML
  /// outputs), never singing.
  static const double maxSustainedRms = 0.85;

  /// A near-full-scale peak combined with a crest factor below
  /// [minCrestFactor] means the waveform is flattened/saturated noise.
  static const double saturatedPeakFloor = 0.98;
  static const double minCrestFactor = 1.25;

  /// Accompaniment under 1 % of the mix means the "vocals" hold the whole
  /// signal; combined with a vocals/mix RMS match that is a copy of the mix
  /// (`check_stems.py` rejects the same shape of output).
  static const double silentAccompanimentRatio = 0.01;

  /// Vocals and mix within 2 % RMS of each other, with no accompaniment
  /// beside them, mean the stem is the mix wearing a new filename.
  static const double copyOfMixRmsTolerance = 0.02;

  /// Format equality is a hard contract: the stem is the input's music in a
  /// new file, so rate and channels must match what the separator read.
  VocalStemAuditReport audit({
    required StemMeasurement input,
    required StemMeasurement vocals,
    StemMeasurement? accompaniment,
  }) {
    final inputRms = input.rms;
    final vocalsRms = vocals.rms;
    final accRms = accompaniment?.rms;

    if (vocals.sampleRate != input.sampleRate ||
        vocals.channels != input.channels) {
      return VocalStemAuditReport(
        failure: VocalSeparationFailure.invalidOutput,
        reason: 'format_mismatch',
        vocalsRms: vocalsRms,
        inputRms: inputRms,
        accompanimentRms: accRms,
      );
    }
    final durationDelta = (vocals.durationMs - input.durationMs).abs();
    if (durationDelta > maxDurationDeltaMs) {
      return VocalStemAuditReport(
        failure: VocalSeparationFailure.invalidOutput,
        reason: 'duration_mismatch',
        vocalsRms: vocalsRms,
        inputRms: inputRms,
        accompanimentRms: accRms,
      );
    }
    if (vocalsRms < absoluteSilentRms ||
        (inputRms > 0 && vocalsRms / inputRms < silentStemRatio)) {
      return VocalStemAuditReport(
        failure: VocalSeparationFailure.silentStem,
        reason: 'silent_stem',
        vocalsRms: vocalsRms,
        inputRms: inputRms,
        accompanimentRms: accRms,
      );
    }
    if (_isSaturated(vocals)) {
      return VocalStemAuditReport(
        failure: VocalSeparationFailure.invalidOutput,
        reason: 'saturated_stem',
        vocalsRms: vocalsRms,
        inputRms: inputRms,
        accompanimentRms: accRms,
      );
    }
    if (accompaniment != null && _isSaturated(accompaniment)) {
      return VocalStemAuditReport(
        failure: VocalSeparationFailure.invalidOutput,
        reason: 'saturated_accompaniment',
        vocalsRms: vocalsRms,
        inputRms: inputRms,
        accompanimentRms: accRms,
      );
    }
    if (inputRms > 0 && vocalsRms / inputRms > maxGainRatio) {
      return VocalStemAuditReport(
        failure: VocalSeparationFailure.invalidOutput,
        reason: 'abnormal_gain',
        vocalsRms: vocalsRms,
        inputRms: inputRms,
        accompanimentRms: accRms,
      );
    }
    if (accompaniment != null &&
        inputRms > 0 &&
        accRms! / inputRms < silentAccompanimentRatio &&
        (vocalsRms - inputRms).abs() / inputRms < copyOfMixRmsTolerance) {
      return VocalStemAuditReport(
        failure: VocalSeparationFailure.invalidOutput,
        reason: 'copy_of_mix',
        vocalsRms: vocalsRms,
        inputRms: inputRms,
        accompanimentRms: accRms,
      );
    }
    return VocalStemAuditReport(
      failure: null,
      reason: 'ok',
      vocalsRms: vocalsRms,
      inputRms: inputRms,
      accompanimentRms: accRms,
    );
  }

  /// Standalone sanity check for a previously generated vocal stem before
  /// reusing it (when the converted mix WAV is no longer on disk). Rejects
  /// digital silence and brick-wall saturated/clipped DirectML garbage.
  VocalStemAuditReport auditReusableVocalStem(StemMeasurement vocals) {
    if (vocals.rms < absoluteSilentRms) {
      return VocalStemAuditReport(
        failure: VocalSeparationFailure.silentStem,
        reason: 'silent_stem',
        vocalsRms: vocals.rms,
        inputRms: 0,
      );
    }
    if (_isSaturated(vocals)) {
      return VocalStemAuditReport(
        failure: VocalSeparationFailure.invalidOutput,
        reason: 'saturated_stem',
        vocalsRms: vocals.rms,
        inputRms: 0,
      );
    }
    return VocalStemAuditReport(
      failure: null,
      reason: 'ok',
      vocalsRms: vocals.rms,
      inputRms: 0,
    );
  }

  static bool _isSaturated(StemMeasurement vocals) {
    if (vocals.rms >= maxSustainedRms) return true;
    return vocals.peak >= saturatedPeakFloor &&
        vocals.rms > 0 &&
        (vocals.peak / vocals.rms) < minCrestFactor;
  }
}

double _round(double value) => double.parse(value.toStringAsFixed(6));
