/// Shared models, timing instrumentation, cache-isolation helpers, and A/B
/// comparison builders for `tool/lyric_benchmark_workflow.dart`.
library;

import 'dart:io';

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

/// Exact stage timings for one benchmark run.
///
/// Any stage that did not execute MUST remain `null` (never `0`) so reports
/// never disguise skipped or disabled stages as zero-millisecond successes.
class BenchmarkStageTimings {
  final int? vocalSeparationMs;
  final int? vocalStemAuditMs;
  final int? languageDetectionMs;
  final int? qwenAsrMs;
  final int? whisperAsrMs;
  final int? vocalCheckMs;
  final int? vocalGapFillMs;
  final int? postProcessingMs;
  final int totalElapsedMs;

  const BenchmarkStageTimings({
    this.vocalSeparationMs,
    this.vocalStemAuditMs,
    this.languageDetectionMs,
    this.qwenAsrMs,
    this.whisperAsrMs,
    this.vocalCheckMs,
    this.vocalGapFillMs,
    this.postProcessingMs,
    required this.totalElapsedMs,
  });

  Map<String, Object?> toJson() => {
    'vocalSeparationMs': vocalSeparationMs,
    'vocalStemAuditMs': vocalStemAuditMs,
    'languageDetectionMs': languageDetectionMs,
    'qwenAsrMs': qwenAsrMs,
    'whisperAsrMs': whisperAsrMs,
    'vocalCheckMs': vocalCheckMs,
    'vocalGapFillMs': vocalGapFillMs,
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

/// Wraps the production [VocalStemAuditor] without altering any threshold or
/// decision, measuring exact wall-clock time spent auditing written stems.
class TimingVocalStemAuditor extends VocalStemAuditor {
  TimingVocalStemAuditor({Stopwatch Function()? stopwatch})
    : _stopwatch = stopwatch ?? Stopwatch.new;

  final Stopwatch Function() _stopwatch;
  int _elapsedMs = 0;
  int _invocations = 0;
  VocalStemAuditReport? _lastReport;

  /// Total milliseconds spent auditing stems, or `null` if never invoked.
  int? get elapsedMs => _invocations == 0 ? null : _elapsedMs;

  int get invocations => _invocations;

  VocalStemAuditReport? get lastReport => _lastReport;

  void reset() {
    _elapsedMs = 0;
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
      _elapsedMs += sw.elapsedMilliseconds;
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
      _elapsedMs += sw.elapsedMilliseconds;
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
///
/// Search order:
/// 1. Explicit `--separator-root` override.
/// 2. Sibling/ancestor `VocalSeparator` next to configured ASR runtime/model
///    paths (matches `VocalSeparatorLocation` under the shared ASRRuntime root).
/// 3. Standard platform app-support path (`%APPDATA%\BrainEno\Elysium Player\LyricForge\VocalSeparator`
///    on Windows).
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
Map<String, dynamic> buildAbComparisonReport({
  required String title,
  required String artist,
  required String language,
  required String audioPath,
  required String audioSha256,
  required Duration? audioDuration,
  required String referencePath,
  required Map<String, dynamic> pathA,
  required Map<String, dynamic> pathB,
}) {
  final aStages = pathA['stages'] as Map<String, dynamic>;
  final bStages = pathB['stages'] as Map<String, dynamic>;
  final aRaw = aStages['rawAsr'] as Map<String, dynamic>;
  final bRaw = bStages['rawAsr'] as Map<String, dynamic>;
  final aFinal = (aStages['finalAsr'] ?? aRaw) as Map<String, dynamic>;
  final bFinal = (bStages['finalAsr'] ?? bRaw) as Map<String, dynamic>;

  double? delta(Object? bVal, Object? aVal) {
    if (bVal is! num || aVal is! num) return null;
    return ((bVal - aVal) * 10000).round() / 10000;
  }

  int? intDelta(Object? bVal, Object? aVal) {
    if (bVal is! num || aVal is! num) return null;
    return bVal.round() - aVal.round();
  }

  return <String, dynamic>{
    'schemaVersion': 2,
    'kind': 'ab_comparison',
    'title': title,
    'artist': artist,
    'language': language,
    'audioPath': audioPath,
    'audioSha256': audioSha256,
    'audioDurationMs': audioDuration?.inMilliseconds,
    'referencePath': referencePath,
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

/// Renders a concise Markdown comparison table for one or more A/B reports.
String renderAbComparisonMarkdown(List<Map<String, dynamic>> abReports) {
  String pct(Object? value) {
    if (value is! num) return 'n/a';
    return '${(value * 100).toStringAsFixed(1)}%';
  }

  String ms(Object? value) {
    if (value is! num) return '—';
    return '${(value / 1000).toStringAsFixed(1)}s';
  }

  final buf = StringBuffer()
    ..writeln('# LyricForgeKTV A/B Vocal Separation Benchmark')
    ..writeln()
    ..writeln(
      '| Song | Path | Input | Provider | Engines | Raw CER | Raw WER | Final CER | Final WER | Lines | Missing / Extra | Timeline Issues | Sep Time | ASR Time | Total Time | Cache (Stem/ASR) |',
    )
    ..writeln(
      '| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: | :---: | ---: | ---: | ---: | ---: | :---: |',
    );

  void writeRow(String song, String label, Map<String, dynamic> run) {
    final stages = run['stages'] as Map<String, dynamic>;
    final raw = stages['rawAsr'] as Map<String, dynamic>;
    final fin = (stages['finalAsr'] ?? raw) as Map<String, dynamic>;
    final timings = (run['stageTimings'] as Map<String, dynamic>?) ?? const {};
    final cache = (run['cache'] as Map<String, dynamic>?) ?? const {};
    final engines = (run['actualAsrEngines'] as List?)?.join(' + ') ?? '—';
    final provider = run['actualSeparationProvider']?.toString() ?? '—';
    final inputKind = run['inputAudioKind']?.toString() ?? 'mix';
    final stemHit = cache['vocalStemCacheHit'] == true ? 'hit' : 'miss';
    final asrHit = cache['asrCacheHit'] == true ? 'hit' : 'miss';
    buf.writeln(
      '| $song | $label | $inputKind | $provider | $engines '
      '| ${pct(raw['cerFolded'])} | ${pct(raw['wer'])} '
      '| ${pct(fin['cerFolded'])} | ${pct(fin['wer'])} '
      '| ${fin['lineCount']} '
      '| ${fin['missingTokenCount'] ?? '—'} / ${fin['extraTokenCount'] ?? '—'} '
      '| ${fin['timelineIssues']} '
      '| ${ms(timings['vocalSeparationMs'])} '
      '| ${ms(run['asrElapsedMs'])} '
      '| ${ms(timings['totalElapsedMs'] ?? run['totalElapsedMs'])} '
      '| $stemHit / $asrHit |',
    );
  }

  for (final report in abReports) {
    final title = report['title']?.toString() ?? 'Unknown';
    writeRow(title, 'A (Mix)', report['pathA'] as Map<String, dynamic>);
    writeRow(title, 'B (Vocal Sep)', report['pathB'] as Map<String, dynamic>);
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
