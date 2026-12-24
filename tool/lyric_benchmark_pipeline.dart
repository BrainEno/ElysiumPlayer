/// Shared models, microsecond-precision timing instrumentation, cache-isolation
/// helpers, and A/B comparison builders for `tool/lyric_benchmark_workflow.dart`.
library;

import 'dart:io';

import 'package:lyric_forge_ktv/features/transcription/data/services/pcm_wav_channel_stats.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/separator_manifest.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/vocal_separator_runtime_contract.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/asr_engine_run_record.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/asr_runtime_manager.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/vocal_stem_auditor.dart';

/// Distinguishes original-mix input from separated lead-vocal stem input.
enum BenchmarkAudioInputKind {
  mix('mix'),
  separatedVocal('separated_vocal');

  const BenchmarkAudioInputKind(this.wireName);

  final String wireName;
}

double _usToMs(int microseconds) =>
    (microseconds / 1000.0 * 1000).round() / 1000.0;

/// Exact stage timings for one benchmark run.
///
/// Any stage that did not execute MUST remain `null` (never `0`) so reports
/// never disguise skipped or disabled stages as zero-millisecond successes.
///
/// Sub-millisecond stages (stem measurement, stem audit decision, smart line
/// splitting, script unification) are captured with microsecond precision and
/// serialized in milliseconds with up to 3 decimal places.
///
/// Definitions:
/// - `vocalStemMeasurementMs`: WAV file I/O, PCM decoding, and RMS/Peak
///   calculation inside `PcmWavChannelStatsReader.read()`.
/// - `vocalStemAuditDecisionMs`: pure threshold judgment inside
///   `VocalStemAuditor.audit()` / `auditReusableVocalStem()`.
/// - `vocalStemAuditTotalMs`: non-overlapping sum of `vocalStemMeasurementMs`
///   and `vocalStemAuditDecisionMs` (`null` if neither ran).
/// - `asrInferenceMs`: sum of executed ASR engine inference times
///   (`qwenAsrMs` + `whisperAsrMs`), distinct from `totalElapsedMs` (full
///   end-to-end workflow time including separation, language detection, vocal
///   check, gap fill, post-processing, and evaluation).
class BenchmarkStageTimings {
  final int? vocalSeparationMs;
  final double? vocalStemMeasurementMs;
  final double? vocalStemAuditDecisionMs;
  final double? vocalStemAuditTotalMs;
  final int? languageDetectionMs;
  final int? qwenAsrMs;
  final int? whisperAsrMs;
  final int? asrInferenceMs;
  final int? vocalCheckMs;
  final int? vocalGapFillMs;
  final double? smartLineSplitMs;
  final double? otherPostProcessingMs;
  final double? postProcessingMs;
  final int totalElapsedMs;

  const BenchmarkStageTimings({
    this.vocalSeparationMs,
    this.vocalStemMeasurementMs,
    this.vocalStemAuditDecisionMs,
    this.vocalStemAuditTotalMs,
    this.languageDetectionMs,
    this.qwenAsrMs,
    this.whisperAsrMs,
    this.asrInferenceMs,
    this.vocalCheckMs,
    this.vocalGapFillMs,
    this.smartLineSplitMs,
    this.otherPostProcessingMs,
    this.postProcessingMs,
    required this.totalElapsedMs,
  });

  /// Builds [BenchmarkStageTimings] from raw microsecond/millisecond counters
  /// so derived totals (`vocalStemAuditTotalMs`, `asrInferenceMs`,
  /// `postProcessingMs`) stay mathematically consistent without double-counting.
  factory BenchmarkStageTimings.fromCounters({
    int? vocalSeparationMs,
    int? vocalStemMeasurementUs,
    int? vocalStemAuditDecisionUs,
    int? languageDetectionMs,
    int? qwenAsrMs,
    int? whisperAsrMs,
    int? vocalCheckMs,
    int? vocalGapFillMs,
    int? smartLineSplitUs,
    int? otherPostProcessingUs,
    required int totalElapsedMs,
  }) {
    final measurementMs = vocalStemMeasurementUs == null
        ? null
        : _usToMs(vocalStemMeasurementUs);
    final decisionMs = vocalStemAuditDecisionUs == null
        ? null
        : _usToMs(vocalStemAuditDecisionUs);
    final auditTotalMs =
        (vocalStemMeasurementUs == null && vocalStemAuditDecisionUs == null)
        ? null
        : _usToMs(
            (vocalStemMeasurementUs ?? 0) + (vocalStemAuditDecisionUs ?? 0),
          );
    final inferenceMs = (qwenAsrMs == null && whisperAsrMs == null)
        ? null
        : (qwenAsrMs ?? 0) + (whisperAsrMs ?? 0);
    final splitMs = smartLineSplitUs == null ? null : _usToMs(smartLineSplitUs);
    final otherPostMs = otherPostProcessingUs == null
        ? null
        : _usToMs(otherPostProcessingUs);
    final postTotalMs =
        (smartLineSplitUs == null && otherPostProcessingUs == null)
        ? null
        : _usToMs((smartLineSplitUs ?? 0) + (otherPostProcessingUs ?? 0));

    return BenchmarkStageTimings(
      vocalSeparationMs: vocalSeparationMs,
      vocalStemMeasurementMs: measurementMs,
      vocalStemAuditDecisionMs: decisionMs,
      vocalStemAuditTotalMs: auditTotalMs,
      languageDetectionMs: languageDetectionMs,
      qwenAsrMs: qwenAsrMs,
      whisperAsrMs: whisperAsrMs,
      asrInferenceMs: inferenceMs,
      vocalCheckMs: vocalCheckMs,
      vocalGapFillMs: vocalGapFillMs,
      smartLineSplitMs: splitMs,
      otherPostProcessingMs: otherPostMs,
      postProcessingMs: postTotalMs,
      totalElapsedMs: totalElapsedMs,
    );
  }

  Map<String, Object?> toJson() => {
    'vocalSeparationMs': vocalSeparationMs,
    'vocalStemMeasurementMs': vocalStemMeasurementMs,
    'vocalStemAuditDecisionMs': vocalStemAuditDecisionMs,
    'vocalStemAuditTotalMs': vocalStemAuditTotalMs,
    // Legacy alias kept aligned with vocalStemAuditTotalMs (null when skipped).
    'vocalStemAuditMs': vocalStemAuditTotalMs,
    'languageDetectionMs': languageDetectionMs,
    'qwenAsrMs': qwenAsrMs,
    'whisperAsrMs': whisperAsrMs,
    'asrInferenceMs': asrInferenceMs,
    'vocalCheckMs': vocalCheckMs,
    'vocalGapFillMs': vocalGapFillMs,
    'smartLineSplitMs': smartLineSplitMs,
    'otherPostProcessingMs': otherPostProcessingMs,
    'postProcessingMs': postProcessingMs,
    'totalElapsedMs': totalElapsedMs,
  };
}

/// Token-level omission (missing from hypothesis) and insertion (extra in
/// hypothesis) summary relative to human-verified reference lyrics.
class BenchmarkTokenDiff {
  final int missingTokenCount;
  final int extraTokenCount;
  final List<String> missingTokensSample;
  final List<String> extraTokensSample;

  const BenchmarkTokenDiff({
    required this.missingTokenCount,
    required this.extraTokenCount,
    required this.missingTokensSample,
    required this.extraTokensSample,
  });

  /// Computes multiset missing/extra counts and representative samples (capped
  /// at [sampleLimit]) between tokenized reference and hypothesis text.
  factory BenchmarkTokenDiff.compute(
    List<String> refTokens,
    List<String> hypTokens, {
    int sampleLimit = 20,
  }) {
    final refRemaining = <String, int>{};
    for (final token in refTokens) {
      refRemaining[token] = (refRemaining[token] ?? 0) + 1;
    }

    var extraCount = 0;
    final extraSample = <String>[];
    for (final token in hypTokens) {
      final count = refRemaining[token] ?? 0;
      if (count > 0) {
        refRemaining[token] = count - 1;
      } else {
        extraCount++;
        if (extraSample.length < sampleLimit) {
          extraSample.add(token);
        }
      }
    }

    var missingCount = 0;
    final missingSample = <String>[];
    final seenMissing = <String, int>{};
    for (final token in refTokens) {
      final remaining = refRemaining[token] ?? 0;
      final alreadyCounted = seenMissing[token] ?? 0;
      if (alreadyCounted < remaining) {
        seenMissing[token] = alreadyCounted + 1;
        missingCount++;
        if (missingSample.length < sampleLimit) {
          missingSample.add(token);
        }
      }
    }

    return BenchmarkTokenDiff(
      missingTokenCount: missingCount,
      extraTokenCount: extraCount,
      missingTokensSample: List.unmodifiable(missingSample),
      extraTokensSample: List.unmodifiable(extraSample),
    );
  }

  Map<String, Object?> toJson() => {
    'missingTokenCount': missingTokenCount,
    'extraTokenCount': extraTokenCount,
    'missingTokensSample': missingTokensSample,
    'extraTokensSample': extraTokensSample,
  };
}

/// Isolated directory layout per song and benchmark mode so vocal-separation
/// runs never overwrite or pollute mix-mode recognition caches.
class BenchmarkCacheLayout {
  final String songRootDir;
  final String runDir;
  final String asrDir;
  final String rawAsrPath;
  final String reportPath;
  final String? stemsDir;
  final String? stemManifestPath;

  const BenchmarkCacheLayout({
    required this.songRootDir,
    required this.runDir,
    required this.asrDir,
    required this.rawAsrPath,
    required this.reportPath,
    this.stemsDir,
    this.stemManifestPath,
  });

  factory BenchmarkCacheLayout.forRun({
    required String outDir,
    required String slug,
    required bool vocalSeparation,
    String? customSubdir,
  }) {
    final sep = Platform.pathSeparator;
    final songRootDir = '$outDir$sep$slug';
    final runDir = customSubdir != null && customSubdir.isNotEmpty
        ? '$songRootDir$sep$customSubdir'
        : vocalSeparation
        ? '$songRootDir${sep}vocal_separated'
        : songRootDir;
    final asrDir = '$runDir${sep}asr';
    final rawAsrPath = '$runDir${sep}raw_asr.json';
    final reportFile = vocalSeparation && customSubdir == null
        ? '$slug.vocal_separated.benchmark.json'
        : '$slug.benchmark.json';
    final reportPath = '$runDir$sep$reportFile';
    final stemsDir = vocalSeparation ? '$runDir${sep}stems' : null;
    final stemManifestPath = vocalSeparation
        ? '$runDir${sep}stems${sep}stem_manifest.json'
        : null;
    return BenchmarkCacheLayout(
      songRootDir: songRootDir,
      runDir: runDir,
      asrDir: asrDir,
      rawAsrPath: rawAsrPath,
      reportPath: reportPath,
      stemsDir: stemsDir,
      stemManifestPath: stemManifestPath,
    );
  }
}

/// Wraps the production [PcmWavChannelStatsReader] without altering WAV parsing
/// or double-reading files, measuring exact microsecond wall-clock time spent
/// reading/decoding WAV files and computing RMS/Peak stats.
class TimingPcmWavChannelStatsReader extends PcmWavChannelStatsReader {
  TimingPcmWavChannelStatsReader({
    super.chunkBytes,
    Stopwatch Function()? stopwatch,
  }) : _stopwatch = stopwatch ?? Stopwatch.new;

  final Stopwatch Function() _stopwatch;
  int _elapsedUs = 0;
  int _invocations = 0;
  int _failures = 0;

  /// Total microseconds spent reading and measuring WAV stems, or `null` if
  /// never invoked.
  int? get elapsedUs => _invocations == 0 ? null : _elapsedUs;

  /// Total milliseconds (3-decimal precision) spent measuring WAV stems, or
  /// `null` if never invoked.
  double? get elapsedMs => _invocations == 0 ? null : _usToMs(_elapsedUs);

  int get invocations => _invocations;
  int get failures => _failures;

  void reset() {
    _elapsedUs = 0;
    _invocations = 0;
    _failures = 0;
  }

  @override
  Future<PcmWavChannelStats> read(String path) async {
    final sw = _stopwatch()..start();
    try {
      return await super.read(path);
    } catch (_) {
      _failures++;
      rethrow;
    } finally {
      sw.stop();
      _invocations++;
      _elapsedUs += sw.elapsedMicroseconds;
    }
  }
}

/// Wraps the production [VocalStemAuditor] without altering any threshold or
/// decision, measuring exact microsecond wall-clock time spent on threshold
/// decisions over measured stems.
class TimingVocalStemAuditor extends VocalStemAuditor {
  TimingVocalStemAuditor({Stopwatch Function()? stopwatch})
    : _stopwatch = stopwatch ?? Stopwatch.new;

  final Stopwatch Function() _stopwatch;
  int _elapsedUs = 0;
  int _invocations = 0;
  VocalStemAuditReport? _lastReport;

  /// Total microseconds spent in audit threshold decisions, or `null` if never
  /// invoked.
  int? get elapsedUs => _invocations == 0 ? null : _elapsedUs;

  /// Total milliseconds (3-decimal precision) spent in audit threshold
  /// decisions, or `null` if never invoked.
  double? get elapsedMs => _invocations == 0 ? null : _usToMs(_elapsedUs);

  int get invocations => _invocations;

  VocalStemAuditReport? get lastReport => _lastReport;

  void reset() {
    _elapsedUs = 0;
    _invocations = 0;
    _lastReport = null;
  }

  @override
  VocalStemAuditReport audit({
    required StemMeasurement input,
    required StemMeasurement vocals,
    StemMeasurement? accompaniment,
  }) {
    final sw = _stopwatch()..start();
    try {
      final report = super.audit(
        input: input,
        vocals: vocals,
        accompaniment: accompaniment,
      );
      _lastReport = report;
      return report;
    } finally {
      sw.stop();
      _invocations++;
      _elapsedUs += sw.elapsedMicroseconds;
    }
  }

  @override
  VocalStemAuditReport auditReusableVocalStem(StemMeasurement stem) {
    final sw = _stopwatch()..start();
    try {
      final report = super.auditReusableVocalStem(stem);
      _lastReport = report;
      return report;
    } finally {
      sw.stop();
      _invocations++;
      _elapsedUs += sw.elapsedMicroseconds;
    }
  }
}

/// Per-engine ASR telemetry extracted from `AsrEngineRunRecord` metadata.
class AsrEngineTelemetry {
  final int? qwenAsrMs;
  final int? whisperAsrMs;
  final List<String> actualAsrEngines;

  const AsrEngineTelemetry({
    required this.qwenAsrMs,
    required this.whisperAsrMs,
    required this.actualAsrEngines,
  });

  factory AsrEngineTelemetry.fromDocumentMetadata(
    Map<String, dynamic> metadata,
  ) {
    final rawRuns = metadata[AsrEngineRunRecord.metadataKey];
    int? qwenMs;
    int? whisperMs;
    final executed = <String>[];

    if (rawRuns is List) {
      for (final item in rawRuns) {
        final record = AsrEngineRunRecord.tryParse(item);
        if (record == null) continue;
        final ran =
            record.status == AsrEngineRunStatus.completed ||
            record.status == AsrEngineRunStatus.failed ||
            record.status == AsrEngineRunStatus.started;
        if (!ran) continue;
        if (!executed.contains(record.engine)) {
          executed.add(record.engine);
        }
        final engineLower = record.engine.toLowerCase();
        if (engineLower.contains('qwen')) {
          if (record.elapsedMs != null) {
            qwenMs = (qwenMs ?? 0) + record.elapsedMs!;
          }
        } else if (engineLower.contains('whisper')) {
          if (record.elapsedMs != null) {
            whisperMs = (whisperMs ?? 0) + record.elapsedMs!;
          }
        }
      }
    }

    if (executed.isEmpty) {
      final primary = metadata['primaryEngine']?.toString();
      final fallback = metadata['fallbackEngine']?.toString();
      final fallbackStatus = metadata['fallbackStatus']?.toString();
      final generatedBy = metadata['generatedBy']?.toString();
      if (primary != null && primary.isNotEmpty) {
        executed.add(primary);
      } else if (generatedBy != null && generatedBy.isNotEmpty) {
        executed.add(generatedBy);
      }
      if (fallback != null &&
          fallback.isNotEmpty &&
          fallbackStatus != 'skipped' &&
          !executed.contains(fallback)) {
        executed.add(fallback);
      }
    }

    return AsrEngineTelemetry(
      qwenAsrMs: qwenMs,
      whisperAsrMs: whisperMs,
      actualAsrEngines: List.unmodifiable(executed),
    );
  }
}

/// Parses `--key value` and boolean `--flag` CLI arguments.
Map<String, String> parseBenchmarkFlags(List<String> args) {
  final flags = <String, String>{};
  for (var i = 0; i < args.length; i++) {
    final token = args[i];
    if (!token.startsWith('--')) continue;
    final key = token.substring(2);
    if (i + 1 < args.length && !args[i + 1].startsWith('--')) {
      flags[key] = args[++i];
    } else {
      flags[key] = 'true';
    }
  }
  return flags;
}

/// Whether a boolean CLI flag (such as `--vocal-separation`) is enabled.
bool isBenchmarkFlagEnabled(Map<String, String> flags, String key) {
  final raw = flags[key]?.trim().toLowerCase();
  if (raw == null || raw.isEmpty) return false;
  return raw != 'false' && raw != '0' && raw != 'no' && raw != 'off';
}

/// Discovers the desktop VocalSeparator root directory for CLI runs without
/// invoking Flutter's `path_provider` binding.
Directory resolveSeparatorRootDirectory({
  String? explicitRoot,
  required TranscriptionConfig config,
  Map<String, String>? environment,
}) {
  final sep = Platform.pathSeparator;
  if (explicitRoot != null && explicitRoot.trim().isNotEmpty) {
    return Directory(explicitRoot.trim());
  }

  final probes = <String>[
    config.modelPath,
    config.whisperExecutable,
    config.qwenModelPath,
    config.qwenExecutable,
    config.ffmpegExecutable,
  ];
  for (final rawPath in probes) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) continue;
    var current = File(trimmed).parent;
    for (var depth = 0; depth < 6; depth++) {
      final candidate = Directory('${current.path}${sep}VocalSeparator');
      if (Directory('${candidate.path}${sep}current').existsSync()) {
        return candidate;
      }
      final parent = current.parent;
      if (parent.path == current.path) break;
      current = parent;
    }
  }

  final env = environment ?? Platform.environment;
  if (Platform.isWindows) {
    final appData = env['APPDATA'];
    if (appData != null && appData.isNotEmpty) {
      return Directory(
        '$appData${sep}BrainEno${sep}Elysium Player${sep}LyricForge${sep}VocalSeparator',
      );
    }
  }
  final home = env['HOME'] ?? env['USERPROFILE'] ?? Directory.current.path;
  return Directory('$home$sep.lyricforge${sep}VocalSeparator');
}

/// Builds a structured A/B comparison payload from Path A (original mix) and
/// Path B (full vocal-separation pipeline) run reports.
///
/// Validates that both paths share the exact same `audioSha256` and
/// `referenceSha256`, and that Path B's final ASR input was actually the
/// separated vocal stem (`inputAudioKind == 'separated_vocal'`) without
/// falling back to the original mix (`retriedOnOriginalMix != true`) or
/// failing vocal separation (`vocalSeparationSucceeded != false`).
Map<String, dynamic> buildAbComparisonReport({
  required String title,
  required String artist,
  required String language,
  required String audioPath,
  required String audioSha256,
  required Duration? audioDuration,
  required String referencePath,
  String? referenceSha256,
  required Map<String, dynamic> pathA,
  required Map<String, dynamic> pathB,
}) {
  final aStages = pathA['stages'] as Map<String, dynamic>;
  final bStages = pathB['stages'] as Map<String, dynamic>;
  final aRaw = aStages['rawAsr'] as Map<String, dynamic>;
  final bRaw = bStages['rawAsr'] as Map<String, dynamic>;
  final aFinal = (aStages['finalAsr'] ?? aRaw) as Map<String, dynamic>;
  final bFinal = (bStages['finalAsr'] ?? bRaw) as Map<String, dynamic>;

  final sameAudio =
      pathA['audioSha256'] == audioSha256 &&
      pathB['audioSha256'] == audioSha256;
  final sameRef =
      referenceSha256 == null ||
      (pathA['referenceSha256'] == referenceSha256 &&
          pathB['referenceSha256'] == referenceSha256);
  final pathBEffectiveInputAudioKind =
      pathB['inputAudioKind']?.toString() ??
      BenchmarkAudioInputKind.mix.wireName;
  final pathBRetriedOnOriginalMix = pathB['retriedOnOriginalMix'] == true;
  final pathBUsedSeparatedVocal =
      pathBEffectiveInputAudioKind ==
      BenchmarkAudioInputKind.separatedVocal.wireName;
  final pathBSeparationFailed = pathB['vocalSeparationSucceeded'] == false;
  final pathBSepOk =
      pathBUsedSeparatedVocal &&
      !pathBRetriedOnOriginalMix &&
      !pathBSeparationFailed;

  final invalidReasons = <String>[
    if (!sameAudio) 'Path A and Path B audio SHA-256 mismatch',
    if (!sameRef) 'Path A and Path B reference lyric SHA-256 mismatch',
    if (pathBRetriedOnOriginalMix)
      'Path B fell back to original mix via safety-net retry '
          '(retriedOnOriginalMix=true, final inputAudioKind=$pathBEffectiveInputAudioKind'
          '${pathB['mixRetryReason'] != null ? ', reason=${pathB['mixRetryReason']}' : ''})'
    else if (!pathBUsedSeparatedVocal)
      'Path B final ASR input was "$pathBEffectiveInputAudioKind" instead of '
          '"${BenchmarkAudioInputKind.separatedVocal.wireName}" '
          '(${(pathB['vocalSeparation'] as Map?)?['failure'] ?? (pathB['vocalSeparation'] as Map?)?['status'] ?? pathB['status'] ?? 'unknown'})'
    else if (pathBSeparationFailed)
      'Path B vocal separation did not produce a usable vocal stem '
          '(${(pathB['vocalSeparation'] as Map?)?['failure'] ?? (pathB['vocalSeparation'] as Map?)?['status'] ?? 'unknown'})',
  ];
  final abValid = invalidReasons.isEmpty && pathBSepOk;

  double? delta(Object? bVal, Object? aVal) {
    if (!abValid || bVal is! num || aVal is! num) return null;
    return ((bVal - aVal) * 10000).round() / 10000;
  }

  int? intDelta(Object? bVal, Object? aVal) {
    if (!abValid || bVal is! num || aVal is! num) return null;
    return bVal.round() - aVal.round();
  }

  return <String, dynamic>{
    'schemaVersion': 3,
    'kind': 'ab_comparison',
    'status': abValid ? 'ok' : 'invalid_ab_run',
    'abValid': abValid,
    if (invalidReasons.isNotEmpty) 'invalidReasons': invalidReasons,
    'validityDiagnostics': <String, dynamic>{
      'sameAudioSha256': sameAudio,
      'sameReferenceSha256': sameRef,
      'pathBVocalSeparationSucceeded': pathB['vocalSeparationSucceeded'],
      'pathBEffectiveInputAudioKind': pathBEffectiveInputAudioKind,
      'pathBUsedSeparatedVocal': pathBUsedSeparatedVocal,
      'pathBRetriedOnOriginalMix': pathBRetriedOnOriginalMix,
      if (pathB['mixRetryReason'] != null)
        'pathBMixRetryReason': pathB['mixRetryReason'],
      'pathBStatus': pathB['status'],
      'pathBSeparationProvider': pathB['actualSeparationProvider'],
    },
    'title': title,
    'artist': artist,
    'language': language,
    'audioPath': audioPath,
    'audioSha256': audioSha256,
    'audioDurationMs': audioDuration?.inMilliseconds,
    'referencePath': referencePath,
    'referenceSha256': ?referenceSha256,
    'pathA': pathA,
    'pathB': pathB,
    'comparison': <String, dynamic>{
      'rawCerDelta': delta(bRaw['cerFolded'], aRaw['cerFolded']),
      'rawWerDelta': delta(bRaw['wer'], aRaw['wer']),
      'finalCerDelta': delta(bFinal['cerFolded'], aFinal['cerFolded']),
      'finalWerDelta': delta(bFinal['wer'], aFinal['wer']),
      'lineCountDelta': intDelta(bFinal['lineCount'], aFinal['lineCount']),
      'missingTokenDelta': intDelta(
        bFinal['missingTokenCount'],
        aFinal['missingTokenCount'],
      ),
      'extraTokenDelta': intDelta(
        bFinal['extraTokenCount'],
        aFinal['extraTokenCount'],
      ),
      'timelineIssuesDelta': intDelta(
        bFinal['timelineIssues'],
        aFinal['timelineIssues'],
      ),
      'totalElapsedMsDelta': intDelta(
        pathB['totalElapsedMs'],
        pathA['totalElapsedMs'],
      ),
    },
  };
}

/// Renders a concise Markdown comparison table for one or more A/B reports,
/// matching the JSON metrics verbatim (strictly excluding MCP proofread metrics
/// from Raw / Gap Fill / Smart Split / Final ASR columns).
String renderAbComparisonMarkdown(List<Map<String, dynamic>> abReports) {
  String pct(Object? value) {
    if (value is! num) return 'n/a';
    return '${(value * 100).toStringAsFixed(1)}%';
  }

  String sec(Object? value) {
    if (value is! num) return '—';
    return '${(value / 1000).toStringAsFixed(1)}s';
  }

  String msPrecise(Object? value) {
    if (value is! num) return '—';
    return value < 10
        ? '${value.toStringAsFixed(2)}ms'
        : '${value.toStringAsFixed(1)}ms';
  }

  final buf = StringBuffer()
    ..writeln('# LyricForgeKTV A/B Vocal Separation Benchmark')
    ..writeln();

  final validReports = <Map<String, dynamic>>[];
  final invalidReports = <Map<String, dynamic>>[];
  for (final report in abReports) {
    if (report['abValid'] == true) {
      validReports.add(report);
    } else {
      invalidReports.add(report);
      final reasons = (report['invalidReasons'] as List?)?.join('; ') ?? '';
      buf.writeln(
        '> **WARNING (${report['title']})**: Invalid A/B comparison — $reasons',
      );
      buf.writeln();
    }
  }

  void writeTableHeader() {
    buf
      ..writeln(
        '| Song | Path | Status | Input | Provider | Engines | Raw CER/WER | GapFill CER/WER | SmartSplit CER/WER | Final CER/WER | Lines (Raw→Split→Final) | Split Events | Missing / Extra | Timeline Issues (Raw→Final) | Sep Time | Stem Measure / Audit | ASR Inference | Total Time | Cache (Stem/ASR) |',
      )
      ..writeln(
        '| --- | --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | :---: | ---: | :---: | :---: | ---: | :---: | ---: | ---: | :---: |',
      );
  }

  void writeRow(String song, String label, Map<String, dynamic> run) {
    final stages = run['stages'] as Map<String, dynamic>;
    final raw = stages['rawAsr'] as Map<String, dynamic>;
    final gap = stages['afterGapFill'] as Map<String, dynamic>?;
    final split = stages['afterSmartSplit'] as Map<String, dynamic>?;
    final fin = (stages['finalAsr'] ?? raw) as Map<String, dynamic>;
    final splitMeta =
        (run['smartLineSplit'] as Map<String, dynamic>?) ?? const {};
    final timings = (run['stageTimings'] as Map<String, dynamic>?) ?? const {};
    final cache = (run['cache'] as Map<String, dynamic>?) ?? const {};
    final engines = (run['actualAsrEngines'] as List?)?.join(' + ') ?? '—';
    final provider = run['actualSeparationProvider']?.toString() ?? '—';
    final inputKind = run['inputAudioKind']?.toString() ?? 'mix';
    final status = run['status']?.toString() ?? 'ok';
    final stemHit = cache['vocalStemCacheHit'] == true ? 'hit' : 'miss';
    final asrHit = cache['asrCacheHit'] == true ? 'hit' : 'miss';
    final gapCell = gap == null
        ? '—'
        : '${pct(gap['cerFolded'])} / ${pct(gap['wer'])}';
    final splitCell = split == null
        ? '—'
        : '${pct(split['cerFolded'])} / ${pct(split['wer'])}';
    final splitLines = split?['lineCount'] ?? '—';
    final splitEvents = splitMeta['splitLineCount'] ?? 0;
    final addedLines = splitMeta['addedLineCount'] ?? 0;
    final measureAudit =
        timings['vocalStemMeasurementMs'] == null &&
            timings['vocalStemAuditDecisionMs'] == null
        ? '—'
        : '${msPrecise(timings['vocalStemMeasurementMs'])} / ${msPrecise(timings['vocalStemAuditDecisionMs'])}';

    buf.writeln(
      '| $song | $label | $status | $inputKind | $provider | $engines '
      '| ${pct(raw['cerFolded'])} / ${pct(raw['wer'])} '
      '| $gapCell '
      '| $splitCell '
      '| ${pct(fin['cerFolded'])} / ${pct(fin['wer'])} '
      '| ${raw['lineCount']}→$splitLines→${fin['lineCount']} '
      '| $splitEvents (+$addedLines) '
      '| ${fin['missingTokenCount'] ?? '—'} / ${fin['extraTokenCount'] ?? '—'} '
      '| ${raw['timelineIssues']} → ${fin['timelineIssues']} '
      '| ${sec(timings['vocalSeparationMs'])} '
      '| $measureAudit '
      '| ${sec(timings['asrInferenceMs'] ?? run['asrElapsedMs'])} '
      '| ${sec(timings['totalElapsedMs'] ?? run['totalElapsedMs'])} '
      '| $stemHit / $asrHit |',
    );
  }

  if (validReports.isNotEmpty) {
    writeTableHeader();
    for (final report in validReports) {
      final title = report['title']?.toString() ?? 'Unknown';
      writeRow(title, 'A (Mix)', report['pathA'] as Map<String, dynamic>);
      writeRow(title, 'B (Vocal Sep)', report['pathB'] as Map<String, dynamic>);
    }
  }

  if (invalidReports.isNotEmpty) {
    if (validReports.isNotEmpty) {
      buf.writeln();
    }
    buf
      ..writeln('## Invalid A/B Runs (Excluded from Vocal Separation Stats)')
      ..writeln();
    writeTableHeader();
    for (final report in invalidReports) {
      final title = report['title']?.toString() ?? 'Unknown';
      final pathB = report['pathB'] as Map<String, dynamic>;
      final pathBLabel = pathB['retriedOnOriginalMix'] == true
          ? 'B (Invalid: Mix Retry)'
          : 'B (Invalid)';
      writeRow(title, 'A (Mix)', report['pathA'] as Map<String, dynamic>);
      writeRow(title, pathBLabel, pathB);
    }
  }
  return buf.toString();
}

/// Pure-Dart [VocalSeparatorRuntime] for CLI benchmarks: locates and validates
/// the already-installed desktop separator bundle (`current/separator-manifest.json`)
/// without requiring Flutter's `path_provider` binding.
class CliVocalSeparatorRuntime implements VocalSeparatorRuntime {
  static const String defaultRevision = 'htdemucs-ft-vocals-onnx-v1';
  static const String manifestFileName = 'separator-manifest.json';

  final Directory rootDirectory;
  final bool? platformSupportedOverride;
  String _revision = defaultRevision;

  CliVocalSeparatorRuntime({
    required this.rootDirectory,
    this.platformSupportedOverride,
  });

  @override
  String get separatorRevision => _revision;

  @override
  bool get supportsCurrentPlatform =>
      platformSupportedOverride ??
      (Platform.isWindows && Platform.version.contains('windows_x64'));

  @override
  Future<VocalSeparatorInstallation?> inspect() async {
    final sep = Platform.pathSeparator;
    final currentDir = Directory('${rootDirectory.path}${sep}current');
    final manifestFile = File('${currentDir.path}$sep$manifestFileName');
    if (!await manifestFile.exists()) return null;
    try {
      final manifest = SeparatorManifest.parse(
        await manifestFile.readAsString(),
      );
      final installation = VocalSeparatorInstallation(
        root: currentDir.path,
        manifest: manifest,
      );
      if (!await File(installation.executablePath).exists() ||
          !await File(installation.modelPath).exists()) {
        return null;
      }
      _revision = manifest.separatorRevision;
      return installation;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<VocalSeparatorInstallation> ensureInstalled({
    String proxy = '',
    void Function(double fraction, String message)? onProgress,
  }) async {
    final existing = await inspect();
    if (existing != null) return existing;
    throw VocalSeparatorInstallException(
      '本机未找到已安装的人声分离组件',
      details:
          'Expected verified bundle under ${rootDirectory.path}${Platform.pathSeparator}current',
    );
  }

  @override
  void cancel() {}
}

/// Pure-Dart [AsrRuntimeStatus] inspector for CLI gap-fill engine selection
/// without requiring Flutter's `path_provider` binding.
AsrRuntimeStatus inspectCliAsrRuntimeStatus({
  required TranscriptionConfig config,
  required ResolvedTranscriptionProfile profile,
  required String managedRoot,
}) {
  AsrRuntimeComponentStatus check(
    AsrRuntimeComponent component,
    String label,
    String path, {
    bool allowDirectory = false,
  }) {
    final trimmed = path.trim();
    final exists =
        trimmed.isNotEmpty &&
        (File(trimmed).existsSync() ||
            (allowDirectory && Directory(trimmed).existsSync()));
    return AsrRuntimeComponentStatus(
      component: component,
      state: exists
          ? AsrRuntimeComponentState.ready
          : AsrRuntimeComponentState.missing,
      label: label,
      detail: exists ? trimmed : 'missing',
      resolvedPath: exists ? trimmed : null,
    );
  }

  return AsrRuntimeStatus(
    profile: profile,
    managedRoot: managedRoot,
    components: [
      check(AsrRuntimeComponent.ffmpeg, 'FFmpeg', config.ffmpegExecutable),
      check(
        AsrRuntimeComponent.whisperRuntime,
        'Whisper',
        config.whisperExecutable,
      ),
      check(
        AsrRuntimeComponent.whisperModel,
        'Whisper Model',
        config.modelPath,
      ),
      check(
        AsrRuntimeComponent.qwenRuntime,
        'Qwen Runtime',
        config.qwenExecutable,
      ),
      check(
        AsrRuntimeComponent.qwenModel,
        'Qwen Model',
        config.qwenModelPath,
        allowDirectory: true,
      ),
      check(
        AsrRuntimeComponent.qwenAligner,
        'Qwen Aligner',
        config.qwenAlignerModelPath,
        allowDirectory: true,
      ),
    ],
  );
}
