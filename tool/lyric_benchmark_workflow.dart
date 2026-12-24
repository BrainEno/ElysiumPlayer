/// Reproducible lyric recognition, vocal-separation, A/B comparison,
/// smart line splitting, proofreading, and live MCP round-trip benchmark CLI.
///
/// Usage:
///   dart run tool/lyric_benchmark_workflow.dart eval-song \
///     --audio `<path>` --ref `<path>` [--title `<t>`] [--artist `<a>`] \
///     [--language `<lang>`] [--settings `<transcription_settings.json>`] \
///     [--reuse-asr `<lyric_document.json>`] [--out `<dir>`] \
///     [--vocal-separation] [--separator-root `<dir>`] [--no-stem-cache]
///
///   dart run tool/lyric_benchmark_workflow.dart ab-song \
///     --audio `<path>` --ref `<path>` [--title `<t>`] [--artist `<a>`] \
///     [--language `<lang>`] --settings `<transcription_settings.json>` \
///     [--out `<dir>`] [--separator-root `<dir>`] [--no-stem-cache]
///
///   dart run tool/lyric_benchmark_workflow.dart summarize \
///     --dir `<out_dir>` [--markdown `<report.md>`]
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:lyric_forge_ktv/core/mcp/mcp_server.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_matcher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/agent_adjudication_tools.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/lyric_tokenizer.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/one_click_proofread_use_case.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_proposal.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/chinese_script_unification_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_audition_window_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_draft_health_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_timeline_validator.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_lyric_text_parser.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/smart_lyric_line_splitter.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/asr_stereo_downmix_probe.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/high_quality_transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/local_project_vocal_separator.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/local_transcription_vocal_check.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/local_transcription_vocal_gap_fill.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/native_transcription_profile_resolver.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/pcm_wav_channel_stats.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/qwen3_asr_native_transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/vocal_separator_runtime_contract.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/whisper_cpp_transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/whisper_spoken_language_detector.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/spoken_language.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcript_sanity.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_degradation.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_gap_fill_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_separation_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/asr_runtime_manager.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/project_vocal_separator.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/spoken_language_detector.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/transcription_vocal_check.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/transcription_vocal_gap_fill.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/vocal_activity_lyric_gate.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/vocal_stem_auditor.dart';

import 'lyric_benchmark_pipeline.dart';

const _tokenizer = LyricTokenizer();
const _maxEditCells = 12000000;
const _longLineThresholdMs = 6500;

/// Injectable dependency bundle for [runBenchmarkEvaluation] and
/// [runAbBenchmark]. Production CLI runs use the default real services;
/// end-to-end tests can inject lightweight doubles without duplicating
/// orchestration logic.
class BenchmarkPipelineDependencies {
  final VocalSeparatorRuntime Function(Directory root)? createSeparatorRuntime;
  final ProjectVocalSeparator Function({
    required VocalSeparatorRuntime runtime,
    required VocalStemAuditor auditor,
    required PcmWavChannelStatsReader statsReader,
  })?
  createSeparator;
  final SpokenLanguageDetector Function()? createLanguageDetector;
  final ({TranscriptionService service, TranscriptionService? sharedQwen})
  Function()?
  createTranscriptionServices;
  final TranscriptionVocalCheck Function()? createVocalCheck;
  final TranscriptionVocalGapFill Function(TranscriptionService? sharedQwen)?
  createVocalGapFill;
  final Future<AsrRuntimeStatus> Function(
    TranscriptionConfig config,
    String managedRoot,
  )?
  inspectRuntimeStatus;
  final SmartLyricLineSplitter lineSplitter;
  final ChineseScriptUnificationService scriptUnification;
  final Future<Duration?> Function(String ffmpeg, String audioPath)?
  probeDuration;
  final bool runMcpRoundTrip;
  final Stream<void>? cancelSignal;
  final void Function(String line)? log;

  const BenchmarkPipelineDependencies({
    this.createSeparatorRuntime,
    this.createSeparator,
    this.createLanguageDetector,
    this.createTranscriptionServices,
    this.createVocalCheck,
    this.createVocalGapFill,
    this.inspectRuntimeStatus,
    this.lineSplitter = const SmartLyricLineSplitter(),
    this.scriptUnification = const ChineseScriptUnificationService(),
    this.probeDuration,
    this.runMcpRoundTrip = true,
    this.cancelSignal,
    this.log,
  });

  void _log(String line) {
    final sink = log;
    if (sink != null) {
      sink(line);
    } else {
      stdout.writeln(line);
    }
  }
}

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    _printUsage();
    exitCode = 64;
    return;
  }
  final command = args.first;
  final flags = parseBenchmarkFlags(args.sublist(1));
  switch (command) {
    case 'eval-song':
      await _evalSong(flags);
    case 'ab-song':
      await _abSong(flags);
    case 'summarize':
      await _summarize(flags);
    default:
      stderr.writeln('Unknown subcommand: $command');
      _printUsage();
      exitCode = 64;
  }
}

void _printUsage() {
  stdout.writeln(
    'Usage:\n'
    '  dart run tool/lyric_benchmark_workflow.dart eval-song '
    '--audio <path> --ref <path> [--title <t>] [--artist <a>] '
    '[--language <lang>] [--settings <json>] [--reuse-asr <json>] '
    '[--out <dir>] [--vocal-separation] [--separator-root <dir>] '
    '[--no-stem-cache]\n'
    '  dart run tool/lyric_benchmark_workflow.dart ab-song '
    '--audio <path> --ref <path> [--title <t>] [--artist <a>] '
    '[--language <lang>] --settings <json> [--out <dir>] '
    '[--separator-root <dir>] [--no-stem-cache]\n'
    '  dart run tool/lyric_benchmark_workflow.dart summarize '
    '--dir <out_dir> [--markdown <report.md>]',
  );
}

Future<void> _evalSong(Map<String, String> flags) async {
  final vocalSeparation = isBenchmarkFlagEnabled(flags, 'vocal-separation');
  final report = await runBenchmarkEvaluation(
    flags: flags,
    vocalSeparation: vocalSeparation,
  );
  if (report == null) return;
  final title = report['title'] as String;
  final stages = report['stages'] as Map<String, dynamic>;
  final raw = stages['rawAsr'] as Map<String, dynamic>;
  final fin = (stages['finalAsr'] ?? raw) as Map<String, dynamic>;
  final pr = stages['oneClickProofread'] as Map<String, dynamic>;
  final mcp = stages['mcpAutoProofread'] as Map<String, dynamic>?;
  final reportPath = report['reportPath'] as String;
  stdout.writeln(
    'DONE $title [${report['inputAudioKind']} / ${report['status']}] '
    '| Raw CER=${_pct(raw['cerFolded'])} WER=${_pct(raw['wer'])} '
    '| Final CER=${_pct(fin['cerFolded'])} WER=${_pct(fin['wer'])} '
    '| Proofread CER=${_pct(pr['cerFolded'])} WER=${_pct(pr['wer'])} '
    '${mcp == null ? '' : '| MCP CER=${_pct(mcp['cerFolded'])} Issues=${mcp['timelineIssueCount']} '}'
    '| Report: $reportPath',
  );
}

/// Executes the `ab-song` CLI workflow and returns the process exit code
/// (`0` for a valid A/B run, `1` for an invalid A/B run, or the active
/// non-zero error/cancellation code when [runAbBenchmark] returns `null`).
Future<int> runAbSongCli({
  required Map<String, String> flags,
  BenchmarkPipelineDependencies dependencies =
      const BenchmarkPipelineDependencies(),
  void Function(String line)? logError,
}) async {
  final abReport = await runAbBenchmark(
    flags: flags,
    dependencies: dependencies,
  );
  if (abReport == null) {
    return exitCode != 0 ? exitCode : 1;
  }
  if (abReport['abValid'] != true) {
    final msg =
        'A/B run invalid: ${(abReport['invalidReasons'] as List?)?.join('; ')}';
    if (logError != null) {
      logError(msg);
    } else {
      stderr.writeln(msg);
    }
    return 1;
  }
  return 0;
}

Future<void> _abSong(Map<String, String> flags) async {
  final code = await runAbSongCli(flags: flags);
  if (code != 0) {
    exitCode = code;
  }
}

/// Runs a repeatable A/B comparison (Path A: Mix → ASR → Post-processing vs
/// Path B: Mix → Vocal Separation → Stem Audit → ASR → Vocal Check → Gap Fill
/// → Smart Line Split → Script Unification) using identical audio, reference
/// lyrics, scoring algorithm, and recognition parameters.
Future<Map<String, dynamic>?> runAbBenchmark({
  required Map<String, String> flags,
  BenchmarkPipelineDependencies dependencies =
      const BenchmarkPipelineDependencies(),
}) async {
  if (flags['settings'] == null || !await File(flags['settings']!).exists()) {
    stderr.writeln('ab-song requires a valid --settings <json>');
    exitCode = 66;
    return null;
  }
  if (flags['reuse-asr'] != null) {
    stderr.writeln('ab-song cannot be combined with --reuse-asr');
    exitCode = 64;
    return null;
  }

  dependencies._log(
    '=== A/B Path A: Original Mix → ASR → Smart Split → Post-processing ===',
  );
  final pathA = await runBenchmarkEvaluation(
    flags: flags,
    vocalSeparation: false,
    customSubdir: 'path_a_mix',
    useSettingsLanguageByDefault: true,
    dependencies: dependencies,
  );
  if (pathA == null) return null;

  dependencies._log(
    '=== A/B Path B: Mix → Vocal Separation → Stem Audit → ASR → Vocal Check → Gap Fill → Smart Split → Post-processing ===',
  );
  final pathB = await runBenchmarkEvaluation(
    flags: flags,
    vocalSeparation: true,
    customSubdir: 'path_b_vocal_separated',
    useSettingsLanguageByDefault: true,
    dependencies: dependencies,
  );
  if (pathB == null) return null;

  final title = pathA['title'] as String;
  final slug = _slug(title);
  final outDir = flags['out'] ?? 'benchmark_out';
  final songRoot = Directory('$outDir${Platform.pathSeparator}$slug');
  await songRoot.create(recursive: true);

  final durationMs = pathA['audioDurationMs'] as int?;
  final abReport = buildAbComparisonReport(
    title: title,
    artist: pathA['artist'] as String,
    language: pathA['language'] as String,
    audioPath: pathA['audioPath'] as String,
    audioSha256: pathA['audioSha256'] as String,
    audioDuration: durationMs == null
        ? null
        : Duration(milliseconds: durationMs),
    referencePath: flags['ref']!,
    referenceSha256: pathA['referenceSha256'] as String?,
    pathA: pathA,
    pathB: pathB,
  );

  final abJsonPath =
      '${songRoot.path}${Platform.pathSeparator}$slug.ab.benchmark.json';
  await File(
    abJsonPath,
  ).writeAsString(const JsonEncoder.withIndent('  ').convert(abReport));

  final markdown = renderAbComparisonMarkdown([abReport]);
  final abMdPath = '${songRoot.path}${Platform.pathSeparator}$slug.ab.md';
  await File(abMdPath).writeAsString(markdown);

  dependencies._log(markdown);
  dependencies._log('A/B JSON: $abJsonPath');
  dependencies._log('A/B MD:   $abMdPath');
  return abReport;
}

/// Runs a single benchmark evaluation (mix or vocal-separated) with full
/// microsecond-precision stage instrumentation, [SmartLyricLineSplitter]
/// post-processing, and isolated cache paths.
Future<Map<String, dynamic>?> runBenchmarkEvaluation({
  required Map<String, String> flags,
  required bool vocalSeparation,
  String? customSubdir,
  bool useSettingsLanguageByDefault = false,
  BenchmarkPipelineDependencies dependencies =
      const BenchmarkPipelineDependencies(),
}) async {
  final audioPath = flags['audio'];
  final refPath = flags['ref'];
  if (audioPath == null || refPath == null) {
    stderr.writeln('Missing required --audio or --ref');
    exitCode = 64;
    return null;
  }
  final audioFile = File(audioPath);
  final refFile = File(refPath);
  if (!await audioFile.exists()) {
    stderr.writeln('Audio file not found: $audioPath');
    exitCode = 66;
    return null;
  }
  if (!await refFile.exists()) {
    stderr.writeln('Reference lyric file not found: $refPath');
    exitCode = 66;
    return null;
  }

  final fileName = audioFile.uri.pathSegments.last;
  final defaultTitle = fileName.replaceFirst(RegExp(r'\.[^.]+$'), '');
  final title = flags['title'] ?? defaultTitle;
  final artist = flags['artist'] ?? '';
  final slug = _slug(title);
  final outDir = Directory(flags['out'] ?? 'benchmark_out');
  await outDir.create(recursive: true);

  final layout = BenchmarkCacheLayout.forRun(
    outDir: outDir.path,
    slug: slug,
    vocalSeparation: vocalSeparation,
    customSubdir: customSubdir,
  );
  await Directory(layout.runDir).create(recursive: true);

  final audioBytes = await audioFile.readAsBytes();
  final audioSha256 = sha256.convert(audioBytes).toString();
  final refText = await refFile.readAsString();
  final referenceSha256 = sha256.convert(utf8.encode(refText)).toString();
  final parser = ReferenceLyricTextParser(LocalLyricFileImportService());
  final parsedRef = parser.parsePasted(refText, title: title, artist: artist);
  final refPlain = parsedRef.lines.map((l) => l.text).join('\n');

  final stopwatch = Stopwatch()..start();
  LyricDocument rawDoc;
  LyricDocument? afterGapFillDoc;
  LyricDocument? afterSmartSplitDoc;
  LyricDocument finalAsrDoc;
  Duration? audioDuration;
  String asrSource = 'fresh';
  var asrCacheHit = false;
  var vocalStemCacheHit = false;
  int asrElapsedMs = 0;
  var inputAudioKind = BenchmarkAudioInputKind.mix;
  var effectiveInputPath = audioPath;
  var effectiveLanguage = flags['language'] ?? 'en';

  int? vocalSeparationMs;
  int? vocalStemMeasurementUs;
  int? vocalStemAuditDecisionUs;
  int? languageDetectionMs;
  int? vocalCheckMs;
  int? vocalGapFillMs;
  int? smartLineSplitUs;
  int? otherPostProcessingUs;
  VocalSeparationOutcome? separationOutcome;
  VocalStemAuditReport? stemAuditReport;
  SpokenLanguageResolution? spokenLanguage;
  VocalCheckReport? vocalCheckReport;
  VocalGapFillReport? vocalGapFillReport;
  SmartLineSplitResult? smartSplitResult;
  Map<String, dynamic>? smartSplitSummary;
  var retriedOnOriginalMix = false;
  var vocalSeparationSucceeded = false;
  String? mixRetryReason;

  final reusePath = flags['reuse-asr'];
  if (reusePath != null) {
    final jsonMap =
        jsonDecode(await File(reusePath).readAsString())
            as Map<String, dynamic>;
    rawDoc = LyricDocument.fromJson(jsonMap);
    final splitWatch = Stopwatch()..start();
    smartSplitResult = dependencies.lineSplitter.splitDocument(rawDoc);
    splitWatch.stop();
    smartLineSplitUs = splitWatch.elapsedMicroseconds;
    afterSmartSplitDoc = smartSplitResult.document;
    finalAsrDoc = afterSmartSplitDoc;
    asrSource = 'reused:$reusePath';
    asrCacheHit = true;
  } else {
    final settingsPath = flags['settings'];
    if (settingsPath == null || !await File(settingsPath).exists()) {
      stderr.writeln('Missing valid --settings <transcription_settings.json>');
      exitCode = 66;
      return null;
    }
    final settingsJson =
        jsonDecode(await File(settingsPath).readAsString())
            as Map<String, dynamic>;
    var config = TranscriptionConfig.fromJson(settingsJson);
    if (flags['language'] != null && flags['language']!.trim().isNotEmpty) {
      effectiveLanguage = flags['language']!.trim();
      config = config.copyWith(language: effectiveLanguage);
    } else if (useSettingsLanguageByDefault || vocalSeparation) {
      effectiveLanguage = config.language;
    } else {
      effectiveLanguage = 'en';
      config = config.copyWith(language: effectiveLanguage);
    }

    audioDuration = await (dependencies.probeDuration ?? _probeDuration)(
      config.ffmpegExecutable,
      audioPath,
    );
    await Directory(layout.asrDir).create(recursive: true);

    final downmixProbe = AsrStereoDownmixProbe();
    final createdAsr = dependencies.createTranscriptionServices?.call();
    final TranscriptionService service;
    final TranscriptionService? sharedQwen;
    if (createdAsr != null) {
      service = createdAsr.service;
      sharedQwen = createdAsr.sharedQwen;
    } else {
      final qwenService = Qwen3AsrNativeTranscriptionService(
        downmixProbe: downmixProbe,
      );
      final whisperService = WhisperCppTranscriptionService(
        downmixProbe: downmixProbe,
      );
      service = HighQualityTranscriptionService(
        primary: qwenService,
        fallback: whisperService,
      );
      sharedQwen = qwenService;
    }
    final languageDetector =
        dependencies.createLanguageDetector?.call() ??
        WhisperSpokenLanguageDetector(downmixProbe: downmixProbe);
    ProjectVocalSeparator? separator;
    TranscriptionVocalGapFill? gapFillService;

    StreamSubscription<Object?>? cancelSub;
    var cancelledBySignal = false;
    void triggerCancel() {
      if (cancelledBySignal) return;
      cancelledBySignal = true;
      stderr.writeln(
        '\nCancellation requested; stopping benchmark pipeline...',
      );
      unawaited(separator?.cancel());
      unawaited(languageDetector.cancel());
      unawaited(service.cancel());
      unawaited(gapFillService?.cancel());
    }

    if (dependencies.cancelSignal != null) {
      cancelSub = dependencies.cancelSignal!.listen((_) => triggerCancel());
    } else {
      try {
        cancelSub = ProcessSignal.sigint.watch().listen((_) => triggerCancel());
      } on SignalException {
        // Some non-interactive runners do not expose SIGINT watch.
      }
    }

    final sub = service.progressStream.listen((p) {
      dependencies._log(
        '[${p.stage.name} ${(p.progress * 100).toStringAsFixed(0)}%] ${p.message}',
      );
    });

    try {
      final hints = RecognitionHints(songTitle: title, artist: artist);
      final separatorRoot = resolveSeparatorRootDirectory(
        explicitRoot: flags['separator-root'],
        config: config,
      );

      // Step 1: Production vocal separation + Stem Measurement & Auditor
      // (only when enabled).
      if (vocalSeparation) {
        final stemsDir = Directory(layout.stemsDir!);
        await stemsDir.create(recursive: true);
        final noStemCache = isBenchmarkFlagEnabled(flags, 'no-stem-cache');
        final cachedAsset = await _loadCachedStemAsset(
          manifestPath: layout.stemManifestPath!,
          audioPath: audioPath,
          audioDuration: audioDuration,
          noStemCache: noStemCache,
        );
        final now = DateTime.now().toUtc();
        final benchProject = ProjectManifest(
          id: 'bench-$slug',
          name: title,
          artist: artist.isEmpty ? null : artist,
          createdAt: now,
          updatedAt: now,
          audioAsset: cachedAsset,
        );

        final timingStatsReader = TimingPcmWavChannelStatsReader();
        final timingAuditor = TimingVocalStemAuditor();
        final runtime =
            dependencies.createSeparatorRuntime?.call(separatorRoot) ??
            CliVocalSeparatorRuntime(rootDirectory: separatorRoot);
        separator =
            dependencies.createSeparator?.call(
              runtime: runtime,
              auditor: timingAuditor,
              statsReader: timingStatsReader,
            ) ??
            LocalProjectVocalSeparator(
              runtime: runtime,
              auditor: timingAuditor,
              statsReader: timingStatsReader,
            );

        final sepWatch = Stopwatch()..start();
        final prepared = await separator.separate(
          benchProject,
          config: config.copyWith(
            vocalSeparation: VocalSeparationPreference.automatic,
          ),
          workDirectory: stemsDir.path,
          onProgress: (p) {
            dependencies._log(
              '[separate ${(p.progress * 100).toStringAsFixed(0)}%] ${p.message}',
            );
          },
        );
        sepWatch.stop();
        vocalSeparationMs = sepWatch.elapsedMilliseconds;
        vocalStemMeasurementUs = timingStatsReader.elapsedUs;
        vocalStemAuditDecisionUs = timingAuditor.elapsedUs;
        stemAuditReport = timingAuditor.lastReport;
        separationOutcome = prepared.outcome;
        vocalStemCacheHit =
            separationOutcome.status == VocalSeparationStatus.reused;

        if (separationOutcome.usesSeparatedVocal &&
            separationOutcome.vocalPath != null) {
          vocalSeparationSucceeded = true;
          effectiveInputPath = separationOutcome.vocalPath!;
          inputAudioKind = BenchmarkAudioInputKind.separatedVocal;
          if (prepared.updatedAudio != null) {
            await _saveCachedStemAsset(
              layout.stemManifestPath!,
              prepared.updatedAudio!,
            );
          }
        }
        dependencies._log('[separate] ${separationOutcome.summary}');
      }

      if (cancelledBySignal) {
        throw const TranscriptionException.cancelled('歌词识别已取消');
      }

      // Step 2: Desktop-consistent language detection when language is auto.
      var recognitionConfig = config;
      if (SpokenLanguagePolicy.isAuto(config.language)) {
        final langWatch = Stopwatch()..start();
        spokenLanguage = await languageDetector.detect(
          TranscriptionRequest(
            inputAudioPath: effectiveInputPath,
            outputDirectory: layout.asrDir,
            config: config,
            recognitionHints: hints,
          ),
        );
        langWatch.stop();
        languageDetectionMs = langWatch.elapsedMilliseconds;
        recognitionConfig = SpokenLanguagePolicy.applyResolution(
          config,
          spokenLanguage,
        );
        dependencies._log(
          '[language] ${spokenLanguage.summary} -> ${recognitionConfig.language}',
        );
      }

      if (cancelledBySignal) {
        throw const TranscriptionException.cancelled('歌词识别已取消');
      }

      // Step 3: Dual-engine ASR (Qwen3-ASR + Whisper second opinion).
      final asrWatch = Stopwatch()..start();
      var asrResult = await service.transcribe(
        TranscriptionRequest(
          inputAudioPath: effectiveInputPath,
          outputDirectory: layout.asrDir,
          config: recognitionConfig,
          recognitionHints: hints,
        ),
      );
      asrWatch.stop();
      asrElapsedMs = asrWatch.elapsedMilliseconds;
      rawDoc = asrResult.lyrics;
      var workingDoc = rawDoc;

      if (cancelledBySignal) {
        throw const TranscriptionException.cancelled('歌词识别已取消');
      }

      // Step 4: Vocal activity check (only on separated vocal input).
      VocalCheckResult? checked;
      if (vocalSeparation &&
          inputAudioKind == BenchmarkAudioInputKind.separatedVocal) {
        final vocalCheck =
            dependencies.createVocalCheck?.call() ??
            const LocalTranscriptionVocalCheck();
        final checkWatch = Stopwatch()..start();
        checked = await vocalCheck.check(
          workingDoc,
          audioPaths: [asrResult.normalizedAudioPath, effectiveInputPath],
        );
        checkWatch.stop();
        vocalCheckMs = checkWatch.elapsedMilliseconds;
        vocalCheckReport = checked.report;
        workingDoc = checked.document;
        dependencies._log(
          '[vocal-check] applied=${checked.report.applied} '
          'uncoveredSpans=${checked.report.record.uncoveredSpans.length} '
          'skip=${checked.report.skipReason?.name ?? 'none'}',
        );

        // Step 5: Vocal gap fill (production engine policy + shared Qwen).
        if (config.vocalGapFill != VocalGapFillPreference.off &&
            checked.report.applied &&
            checked.report.record.uncoveredSpans.isNotEmpty) {
          final AsrRuntimeStatus runtimeStatus;
          if (dependencies.inspectRuntimeStatus != null) {
            runtimeStatus = await dependencies.inspectRuntimeStatus!(
              recognitionConfig,
              separatorRoot.parent.path,
            );
          } else {
            final resolvedProfile = await NativeTranscriptionProfileResolver()
                .resolve(recognitionConfig);
            runtimeStatus = inspectCliAsrRuntimeStatus(
              config: recognitionConfig,
              profile: resolvedProfile,
              managedRoot: separatorRoot.parent.path,
            );
          }
          final engines = vocalGapFillEngines(
            config: recognitionConfig,
            status: runtimeStatus,
            degraded: TranscriptionQualityMetadata.isDegraded(rawDoc.metadata),
          );
          if (engines.isNotEmpty) {
            gapFillService =
                dependencies.createVocalGapFill?.call(sharedQwen) ??
                LocalTranscriptionVocalGapFill(sharedQwen: sharedQwen);
            final gapWatch = Stopwatch()..start();
            final filled = await gapFillService.fill(
              workingDoc,
              VocalGapFillRequest(
                audioPath: effectiveInputPath,
                config: recognitionConfig,
                engines: engines,
                hints: hints,
                audioDuration:
                    audioDuration != null && audioDuration > Duration.zero
                    ? audioDuration
                    : null,
                onProgress: (p) {
                  dependencies._log(
                    '[gap-fill ${(p.progress * 100).toStringAsFixed(0)}%] ${p.message}',
                  );
                },
              ),
            );
            gapWatch.stop();
            vocalGapFillMs = gapWatch.elapsedMilliseconds;
            vocalGapFillReport = filled.report;
            workingDoc = filled.document;
            afterGapFillDoc = workingDoc;
            dependencies._log('[gap-fill] ${filled.report.summary}');
          } else {
            vocalGapFillReport = const VocalGapFillReport.skipped(
              VocalGapFillSkipReason.noEngine,
            );
          }
        } else if (config.vocalGapFill == VocalGapFillPreference.off) {
          vocalGapFillReport = const VocalGapFillReport.skipped(
            VocalGapFillSkipReason.disabled,
          );
        } else if (!checked.report.applied) {
          vocalGapFillReport = const VocalGapFillReport.skipped(
            VocalGapFillSkipReason.noVocalCheck,
          );
        } else {
          vocalGapFillReport = const VocalGapFillReport.skipped(
            VocalGapFillSkipReason.noGaps,
          );
        }

        // Production safety net: retry once on original mix if separated stem
        // draft is suspect or vocal profile was unreliable.
        final sanity = const TranscriptSanity().assess(
          lines: workingDoc.lines,
          audioDuration: audioDuration,
        );
        final vocalProfileUnreliable =
            checked.report.skipReason == VocalCheckSkipReason.unreliableProfile;
        if (sanity.suspect || vocalProfileUnreliable) {
          dependencies._log(
            '[safety-net] Separated vocal draft suspect/unreliable; retrying on original mix...',
          );
          final mixFallbackDir = Directory(
            '${layout.asrDir}${Platform.pathSeparator}mix_fallback',
          );
          await mixFallbackDir.create(recursive: true);
          final mixAsrWatch = Stopwatch()..start();
          final mixResult = await service.transcribe(
            TranscriptionRequest(
              inputAudioPath: audioPath,
              outputDirectory: mixFallbackDir.path,
              config: recognitionConfig,
              recognitionHints: hints,
            ),
          );
          mixAsrWatch.stop();
          asrElapsedMs += mixAsrWatch.elapsedMilliseconds;
          final mixSanity = const TranscriptSanity().assess(
            lines: mixResult.lyrics.lines,
            audioDuration: audioDuration,
          );
          if (!mixSanity.suspect && sanity.suspect) {
            asrResult = mixResult;
            effectiveInputPath = audioPath;
            inputAudioKind = BenchmarkAudioInputKind.mix;
            workingDoc = mixResult.lyrics;
            afterGapFillDoc = null;
            retriedOnOriginalMix = true;
            final sanityReasons = <String>[
              if (sanity.sparseLines) 'sparse_lines',
              if (sanity.sparseText) 'sparse_text',
              if (sanity.creditLikeOnly) 'credit_like_only',
              if (sanity.loopDominated) 'loop_dominated',
              if (vocalProfileUnreliable) 'unreliable_vocal_profile',
            ];
            mixRetryReason = sanityReasons.isEmpty
                ? 'transcript_sanity_suspect'
                : sanityReasons.join(',');
          }
        }
      }

      if (cancelledBySignal) {
        throw const TranscriptionException.cancelled('歌词识别已取消');
      }

      // Step 6: Production post-processing in exact desktop workflow order:
      //   6a. SmartLyricLineSplitter.splitDocument()
      //   6b. ChineseScriptUnificationService.plan().applyTo()
      final preSplitDoc = workingDoc;
      final splitWatch = Stopwatch()..start();
      smartSplitResult = dependencies.lineSplitter.splitDocument(preSplitDoc);
      splitWatch.stop();
      smartLineSplitUs = splitWatch.elapsedMicroseconds;
      afterSmartSplitDoc = smartSplitResult.document;

      final scriptWatch = Stopwatch()..start();
      final scriptPlan = dependencies.scriptUnification.plan(
        afterSmartSplitDoc,
        preference: recognitionConfig.chineseScriptPreference,
      );
      finalAsrDoc = scriptPlan.applyTo(afterSmartSplitDoc);
      scriptWatch.stop();
      otherPostProcessingUs = scriptWatch.elapsedMicroseconds;

      final preSplitValidation = const LyricTimelineValidator().validate(
        lines: preSplitDoc.lines,
        audioDuration: audioDuration,
        globalOffset: preSplitDoc.globalOffset ?? Duration.zero,
      );
      final postSplitValidation = const LyricTimelineValidator().validate(
        lines: afterSmartSplitDoc.lines,
        audioDuration: audioDuration,
        globalOffset: afterSmartSplitDoc.globalOffset ?? Duration.zero,
      );
      smartSplitSummary = <String, dynamic>{
        'executed': true,
        'linesBefore': preSplitDoc.lines.length,
        'linesAfter': afterSmartSplitDoc.lines.length,
        'splitLineCount': smartSplitResult.splitLineCount,
        'addedLineCount': smartSplitResult.addedLineCount,
        'timelineIssuesBefore': preSplitValidation.issues.length,
        'timelineIssuesAfter': postSplitValidation.issues.length,
        'maxLineDurationMsBefore': _maxLineDurationMs(preSplitDoc.lines),
        'maxLineDurationMsAfter': _maxLineDurationMs(afterSmartSplitDoc.lines),
        'longLinesOver6500msBefore': _countLongLines(
          preSplitDoc.lines,
          _longLineThresholdMs,
        ),
        'longLinesOver6500msAfter': _countLongLines(
          afterSmartSplitDoc.lines,
          _longLineThresholdMs,
        ),
        'events': [for (final e in smartSplitResult.events) e.toJson()],
      };
      dependencies._log(
        '[smart-split] lines ${preSplitDoc.lines.length} -> ${afterSmartSplitDoc.lines.length} '
        '(split=${smartSplitResult.splitLineCount}, added=+${smartSplitResult.addedLineCount}, '
        'issues ${preSplitValidation.issues.length} -> ${postSplitValidation.issues.length})',
      );

      await File(layout.rawAsrPath).writeAsString(
        const JsonEncoder.withIndent('  ').convert(rawDoc.toJson()),
      );
      await File(
        '${layout.runDir}${Platform.pathSeparator}final_asr.json',
      ).writeAsString(
        const JsonEncoder.withIndent('  ').convert(finalAsrDoc.toJson()),
      );
    } on TranscriptionException catch (error) {
      if (error.kind == TranscriptionFailureKind.cancelled ||
          cancelledBySignal) {
        stderr.writeln('Benchmark run cancelled: ${error.message}');
        exitCode = 130;
        return null;
      }
      rethrow;
    } finally {
      await cancelSub?.cancel();
      await sub.cancel();
      await service.dispose();
    }
  }

  if (audioDuration == null && flags['settings'] != null) {
    final settingsFile = File(flags['settings']!);
    if (await settingsFile.exists()) {
      final settingsJson =
          jsonDecode(await settingsFile.readAsString()) as Map<String, dynamic>;
      final ffmpeg = settingsJson['ffmpegExecutable']?.toString() ?? 'ffmpeg';
      audioDuration = await (dependencies.probeDuration ?? _probeDuration)(
        ffmpeg,
        audioPath,
      );
    }
  }
  if (audioDuration == null && finalAsrDoc.lines.isNotEmpty) {
    audioDuration = finalAsrDoc.lines.last.endTime;
  }

  // Ensure smartSplitSummary is also populated on --reuse-asr runs.
  if (smartSplitSummary == null) {
    final preVal = const LyricTimelineValidator().validate(
      lines: rawDoc.lines,
      audioDuration: audioDuration,
      globalOffset: rawDoc.globalOffset ?? Duration.zero,
    );
    final postVal = const LyricTimelineValidator().validate(
      lines: afterSmartSplitDoc.lines,
      audioDuration: audioDuration,
      globalOffset: afterSmartSplitDoc.globalOffset ?? Duration.zero,
    );
    smartSplitSummary = <String, dynamic>{
      'executed': true,
      'linesBefore': rawDoc.lines.length,
      'linesAfter': afterSmartSplitDoc.lines.length,
      'splitLineCount': smartSplitResult.splitLineCount,
      'addedLineCount': smartSplitResult.addedLineCount,
      'timelineIssuesBefore': preVal.issues.length,
      'timelineIssuesAfter': postVal.issues.length,
      'maxLineDurationMsBefore': _maxLineDurationMs(rawDoc.lines),
      'maxLineDurationMsAfter': _maxLineDurationMs(afterSmartSplitDoc.lines),
      'longLinesOver6500msBefore': _countLongLines(
        rawDoc.lines,
        _longLineThresholdMs,
      ),
      'longLinesOver6500msAfter': _countLongLines(
        afterSmartSplitDoc.lines,
        _longLineThresholdMs,
      ),
      'events': [for (final e in smartSplitResult.events) e.toJson()],
    };
  }

  final engineTelemetry = AsrEngineTelemetry.fromDocumentMetadata(
    rawDoc.metadata,
  );

  // Stage 1: Raw ASR, After Gap Fill, After Smart Split, and Final ASR
  // (all strictly blind to reference lyrics and MCP proofreading).
  final rawMetrics = _evaluateDocument(
    doc: rawDoc,
    referenceText: refPlain,
    audioDuration: audioDuration,
  );
  final afterGapFillMetrics = afterGapFillDoc == null
      ? null
      : _evaluateDocument(
          doc: afterGapFillDoc,
          referenceText: refPlain,
          audioDuration: audioDuration,
        );
  final afterSmartSplitMetrics = _evaluateDocument(
    doc: afterSmartSplitDoc,
    referenceText: refPlain,
    audioDuration: audioDuration,
  );
  final finalAsrMetrics = _evaluateDocument(
    doc: finalAsrDoc,
    referenceText: refPlain,
    audioDuration: audioDuration,
  );

  // Stage 2: One-Click Proofread metrics (kept separate from Raw/Final ASR).
  final matcher = OnlineLyricMatcher(parser: parser);
  final candidate = OnlineLyricCandidate(
    source: OnlineLyricSourceKind.lrclib,
    sourceId: 'benchmark-ref',
    title: title,
    artist: artist,
    duration: audioDuration,
    lyricText: refText,
  );
  final query = OnlineLyricQuery(
    title: title,
    artist: artist,
    duration: audioDuration,
  );
  final match = matcher.evaluate(
    draft: finalAsrDoc,
    candidate: candidate,
    query: query,
  );
  final pass = const OneClickProofreadUseCase().build(
    draft: finalAsrDoc,
    reference: match,
    audioDuration: audioDuration,
    highConfidenceOnly: match != null && !match.accepted,
    appliedAt: DateTime.now().toUtc(),
  );
  final proofreadMetrics = _evaluateDocument(
    doc: pass.document,
    referenceText: refPlain,
    audioDuration: audioDuration,
  );

  // Stage 3: Live loopback MCP round-trip verification (strictly separate).
  Map<String, dynamic>? mcpStage;
  if (dependencies.runMcpRoundTrip) {
    final mcpResult = await _runMcpRoundTrip(
      title: title,
      artist: artist,
      audioPath: audioPath,
      audioDuration: audioDuration,
      rawDoc: finalAsrDoc,
      refText: refText,
      matcher: matcher,
    );
    final mcpMetrics = _evaluateDocument(
      doc: mcpResult.finalDocument,
      referenceText: refPlain,
      audioDuration: audioDuration,
    );
    mcpStage = <String, dynamic>{
      ...mcpMetrics,
      'roundTripOk': mcpResult.ok,
      'toolCount': mcpResult.toolCount,
      'hasBackup': mcpResult.hasBackup,
      'hasProvenance': mcpResult.hasProvenance,
      'timelineIssueCount': mcpResult.timelineIssueCount,
    };
  }

  stopwatch.stop();
  final timings = BenchmarkStageTimings.fromCounters(
    vocalSeparationMs: vocalSeparationMs,
    vocalStemMeasurementUs: vocalStemMeasurementUs,
    vocalStemAuditDecisionUs: vocalStemAuditDecisionUs,
    languageDetectionMs: languageDetectionMs,
    qwenAsrMs: engineTelemetry.qwenAsrMs,
    whisperAsrMs: engineTelemetry.whisperAsrMs,
    vocalCheckMs: vocalCheckMs,
    vocalGapFillMs: vocalGapFillMs,
    smartLineSplitUs: smartLineSplitUs,
    otherPostProcessingUs: otherPostProcessingUs,
    totalElapsedMs: stopwatch.elapsedMilliseconds,
  );

  final runStatus = !vocalSeparation
      ? 'ok'
      : vocalSeparationSucceeded
      ? (retriedOnOriginalMix ? 'degraded_mix_retry' : 'ok')
      : 'degraded_mix_fallback';

  final report = <String, dynamic>{
    'schemaVersion': 3,
    'status': runStatus,
    'title': title,
    'artist': artist,
    'language': effectiveLanguage,
    'audioPath': audioPath,
    'effectiveInputPath': effectiveInputPath,
    'inputAudioKind': inputAudioKind.wireName,
    'vocalSeparationEnabled': vocalSeparation,
    'vocalSeparationSucceeded': vocalSeparation
        ? vocalSeparationSucceeded
        : null,
    'audioSha256': audioSha256,
    'referenceSha256': referenceSha256,
    'audioDurationMs': audioDuration?.inMilliseconds,
    'asrSource': asrSource,
    'asrElapsedMs': asrElapsedMs,
    'totalElapsedMs': stopwatch.elapsedMilliseconds,
    'stageTimings': timings.toJson(),
    'cache': <String, dynamic>{
      'vocalStemCacheHit': vocalStemCacheHit,
      'asrCacheHit': asrCacheHit,
      'runDir': layout.runDir,
    },
    'actualAsrEngines': engineTelemetry.actualAsrEngines,
    'actualSeparationProvider': separationOutcome?.provider,
    if (retriedOnOriginalMix) 'retriedOnOriginalMix': true,
    'mixRetryReason': ?mixRetryReason,
    'vocalSeparation': separationOutcome?.toJson(),
    'vocalStemAudit': stemAuditReport?.toJson(),
    'spokenLanguage': spokenLanguage?.toJson(),
    'vocalCheck': vocalCheckReport?.toJson(),
    'vocalGapFill': vocalGapFillReport?.toJson(),
    'smartLineSplit': smartSplitSummary,
    'referenceLineCount': parsedRef.lines.length,
    'referenceTimed': parsedRef.timed,
    'referenceMatch': match == null
        ? null
        : <String, dynamic>{
            'accepted': match.accepted,
            'draftCoverage': _round4(match.draftCoverage),
            'referenceCoverage': _round4(match.referenceCoverage),
            'timingDropped': match.timingDropped,
          },
    'stages': <String, dynamic>{
      'rawAsr': rawMetrics,
      'afterGapFill': afterGapFillMetrics,
      'afterSmartSplit': afterSmartSplitMetrics,
      'finalAsr': finalAsrMetrics,
      'oneClickProofread': <String, dynamic>{
        ...proofreadMetrics,
        'correctedLines': pass.correctedLines,
        'insertedLines': pass.insertedLines,
        'removedLines': pass.removedLines,
        'timelineFixes': pass.timelineFixes,
        'uncertainLines': pass.uncertainLines,
      },
      'mcpAutoProofread': mcpStage,
    },
    'reportPath': layout.reportPath,
  };

  final outFile = File(layout.reportPath);
  await outFile.writeAsString(
    const JsonEncoder.withIndent('  ').convert(report),
  );
  return report;
}

int _maxLineDurationMs(List<LyricLine> lines) {
  var maxMs = 0;
  for (final line in lines) {
    final ms = (line.endTime - line.startTime).inMilliseconds;
    if (ms > maxMs) maxMs = ms;
  }
  return maxMs;
}

int _countLongLines(List<LyricLine> lines, int thresholdMs) {
  var count = 0;
  for (final line in lines) {
    if ((line.endTime - line.startTime).inMilliseconds > thresholdMs) {
      count++;
    }
  }
  return count;
}

Future<AudioAsset> _loadCachedStemAsset({
  required String manifestPath,
  required String audioPath,
  required Duration? audioDuration,
  required bool noStemCache,
}) async {
  final ext = audioPath.contains('.')
      ? audioPath.split('.').last.toLowerCase()
      : 'mp3';
  final fresh = AudioAsset(
    originalPath: audioPath,
    format: ext,
    duration: audioDuration,
  );
  if (noStemCache) return fresh;
  final file = File(manifestPath);
  if (!await file.exists()) return fresh;
  try {
    final json = jsonDecode(await file.readAsString());
    if (json is! Map<String, dynamic>) return fresh;
    final restored = AudioAsset.fromJson(json);
    if (restored.originalPath != audioPath) return fresh;
    return restored.copyWith(duration: audioDuration ?? restored.duration);
  } catch (_) {
    return fresh;
  }
}

Future<void> _saveCachedStemAsset(String manifestPath, AudioAsset asset) async {
  final file = File(manifestPath);
  await file.parent.create(recursive: true);
  await file.writeAsString(
    const JsonEncoder.withIndent('  ').convert(asset.toJson()),
  );
}

Future<
  ({
    bool ok,
    int toolCount,
    bool hasBackup,
    bool hasProvenance,
    int timelineIssueCount,
    LyricDocument finalDocument,
  })
>
_runMcpRoundTrip({
  required String title,
  required String artist,
  required String audioPath,
  required Duration? audioDuration,
  required LyricDocument rawDoc,
  required String refText,
  required OnlineLyricMatcher matcher,
}) async {
  final repo = MemoryProjectRepository();
  final now = DateTime.now().toUtc();
  final project = ProjectManifest(
    id: 'bench-proj',
    name: title,
    artist: artist.isEmpty ? null : artist,
    createdAt: now,
    updatedAt: now,
    audioAsset: AudioAsset(
      originalPath: audioPath,
      format: 'mp3',
      duration: audioDuration,
    ),
    lyricDocument: rawDoc,
  );
  await repo.restoreProject(project);

  final tools = AgentAdjudicationTools(
    repository: repo,
    search: OnlineLyricSearchService(sources: const []),
    matcher: matcher,
    proofreadApplier: const ProofreadProposalApplier(),
    clock: () => now,
  );
  final handle = await McpServer.start(tools: tools.tools(), port: 0);
  try {
    final init = await _mcpPost(handle, '', {
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': {'protocolVersion': McpServer.protocolVersion},
    });
    final session = init['sessionId'] as String;
    final listRes = await _mcpPost(handle, session, {
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/list',
    });
    final toolList = (listRes['body']['result']['tools'] as List);
    await _mcpCall(handle, session, 3, 'list_projects', {});
    final draftRes = await _mcpCall(handle, session, 4, 'get_draft', {
      'projectId': 'bench-proj',
    });
    final rev = draftRes['revision'] as int;
    await _mcpCall(handle, session, 5, 'evaluate_reference_lyrics', {
      'projectId': 'bench-proj',
      'referenceText': refText,
      'title': title,
      'artist': artist,
      'source': 'benchmark-web',
    });
    final autoRes =
        await _mcpCall(handle, session, 6, 'auto_proofread_project', {
          'projectId': 'bench-proj',
          'actor': 'mcp:benchmark-opencode',
          'expectedRevision': rev,
          'referenceText': refText,
          'allowLowCoverageReplace': true,
        });
    final after = await repo.getProjectById('bench-proj');
    final finalDoc = after?.lyricDocument ?? rawDoc;
    final hasBackup = finalDoc.metadata.containsKey('referenceAlignmentBackup');
    final hasProv = finalDoc.metadata.containsKey(
      kProofreadProposalProvenanceKey,
    );
    final issues = (autoRes['timelineIssueCount'] as int?) ?? -1;
    return (
      ok: autoRes['projectId'] == 'bench-proj',
      toolCount: toolList.length,
      hasBackup: hasBackup,
      hasProvenance: hasProv,
      timelineIssueCount: issues,
      finalDocument: finalDoc,
    );
  } finally {
    await handle.close();
  }
}

Future<Map<String, dynamic>> _mcpCall(
  McpServerHandle handle,
  String session,
  int id,
  String name,
  Map<String, dynamic> arguments,
) async {
  final res = await _mcpPost(handle, session, {
    'jsonrpc': '2.0',
    'id': id,
    'method': 'tools/call',
    'params': {'name': name, 'arguments': arguments},
  });
  final result = res['body']['result'] as Map<String, dynamic>;
  if (result['isError'] == true) {
    throw StateError('MCP tool $name failed: ${result['content']}');
  }
  final text = ((result['content'] as List).first as Map)['text'] as String;
  return jsonDecode(text) as Map<String, dynamic>;
}

Future<Map<String, dynamic>> _mcpPost(
  McpServerHandle handle,
  String sessionId,
  Map<String, dynamic> body,
) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(handle.endpoint);
    request.headers.set('Authorization', 'Bearer ${handle.token}');
    if (sessionId.isNotEmpty) {
      request.headers.set('Mcp-Session-Id', sessionId);
    }
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    return {
      'status': response.statusCode,
      'sessionId': response.headers.value('mcp-session-id') ?? sessionId,
      'body': text.isEmpty ? <String, dynamic>{} : jsonDecode(text),
    };
  } finally {
    client.close(force: true);
  }
}

Map<String, dynamic> _evaluateDocument({
  required LyricDocument doc,
  required String referenceText,
  required Duration? audioDuration,
}) {
  final hypText = doc.lines.map((l) => l.text).join('\n');
  final refTokens = _tokenizer.tokenize(referenceText);
  final hypTokens = _tokenizer.tokenize(hypText);
  final refChars = refTokens.join().runes.toList();
  final hypChars = hypTokens.join().runes.toList();
  final tokenEdits = _editDistance(refTokens, hypTokens);
  final charEdits = _editDistance(refChars, hypChars);
  final wer = refTokens.isEmpty ? 0.0 : tokenEdits / refTokens.length;
  final cer = refChars.isEmpty ? 0.0 : charEdits / refChars.length;
  final f1 = _tokenF1(refTokens, hypTokens);
  final tokenDiff = BenchmarkTokenDiff.compute(refTokens, hypTokens);

  final health = const LyricDraftHealthService().analyze(doc);
  final validation = const LyricTimelineValidator().validate(
    lines: doc.lines,
    audioDuration: audioDuration,
    globalOffset: doc.globalOffset ?? Duration.zero,
  );
  const windowSvc = LyricAuditionWindowService();
  var auditionable = 0;
  for (final line in doc.lines) {
    final win = windowSvc.calculate(
      lineStart: line.startTime,
      lineEnd: line.endTime,
      globalOffset: doc.globalOffset ?? Duration.zero,
      audioDuration: audioDuration,
    );
    if (win.canAudition) auditionable++;
  }
  final auditionRatio = doc.lines.isEmpty
      ? 1.0
      : auditionable / doc.lines.length;

  return <String, dynamic>{
    'lineCount': doc.lines.length,
    'refTokenCount': refTokens.length,
    'hypTokenCount': hypTokens.length,
    'cerFolded': _round4(cer),
    'wer': _round4(wer),
    'tokenF1': _round4(f1),
    ...tokenDiff.toJson(),
    'maxLineDurationMs': _maxLineDurationMs(doc.lines),
    'longLinesOver6500ms': _countLongLines(doc.lines, _longLineThresholdMs),
    'captionRows': health.captionRows,
    'loopRows': health.loopRows,
    'timelineIssues': validation.issues.length,
    'auditionableRatio': _round4(auditionRatio),
  };
}

double _tokenF1(List<String> ref, List<String> hyp) {
  if (ref.isEmpty && hyp.isEmpty) return 1.0;
  if (ref.isEmpty || hyp.isEmpty) return 0.0;
  final counts = <String, int>{};
  for (final token in ref) {
    counts[token] = (counts[token] ?? 0) + 1;
  }
  var overlap = 0;
  for (final token in hyp) {
    final left = counts[token] ?? 0;
    if (left > 0) {
      overlap++;
      counts[token] = left - 1;
    }
  }
  final precision = overlap / hyp.length;
  final recall = overlap / ref.length;
  if (precision + recall == 0) return 0.0;
  return 2 * precision * recall / (precision + recall);
}

int _editDistance<T>(List<T> a, List<T> b) {
  final n = a.length;
  final m = b.length;
  if ((n + 1) * (m + 1) > _maxEditCells) {
    throw StateError('Sequence too large for edit distance ($n x $m)');
  }
  var prev = Int32List.fromList(List.generate(m + 1, (i) => i));
  var curr = Int32List(m + 1);
  for (var i = 1; i <= n; i++) {
    curr[0] = i;
    for (var j = 1; j <= m; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      var best = prev[j - 1] + cost;
      final del = prev[j] + 1;
      final ins = curr[j - 1] + 1;
      if (del < best) best = del;
      if (ins < best) best = ins;
      curr[j] = best;
    }
    final tmp = prev;
    prev = curr;
    curr = tmp;
  }
  return prev[m];
}

Future<Duration?> _probeDuration(String ffmpeg, String audioPath) async {
  try {
    final ffprobe = ffmpeg.toLowerCase().endsWith('ffmpeg.exe')
        ? '${ffmpeg.substring(0, ffmpeg.length - 10)}ffprobe.exe'
        : 'ffprobe';
    final res = await Process.run(ffprobe, [
      '-v',
      'error',
      '-show_entries',
      'format=duration',
      '-of',
      'default=noprint_wrappers=1:nokey=1',
      audioPath,
    ]);
    if (res.exitCode != 0) return null;
    final seconds = double.tryParse(res.stdout.toString().trim());
    if (seconds == null || seconds <= 0) return null;
    return Duration(milliseconds: (seconds * 1000).round());
  } catch (_) {
    return null;
  }
}

Future<void> _summarize(Map<String, String> flags) async {
  final dirPath = flags['dir'];
  if (dirPath == null) {
    stderr.writeln('Missing --dir');
    exitCode = 64;
    return;
  }
  final dir = Directory(dirPath);
  if (!await dir.exists()) {
    stderr.writeln('Directory not found: $dirPath');
    exitCode = 66;
    return;
  }

  final abFiles =
      dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.ab.benchmark.json'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

  final singleFiles =
      dir
          .listSync(recursive: true)
          .whereType<File>()
          .where(
            (f) =>
                f.path.endsWith('.benchmark.json') &&
                !f.path.endsWith('.ab.benchmark.json'),
          )
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

  final buf = StringBuffer();
  if (abFiles.isNotEmpty) {
    final abReports = <Map<String, dynamic>>[];
    for (final file in abFiles) {
      abReports.add(
        jsonDecode(await file.readAsString()) as Map<String, dynamic>,
      );
    }
    buf.writeln(renderAbComparisonMarkdown(abReports));
  }

  if (singleFiles.isNotEmpty) {
    buf
      ..writeln('# LyricForgeKTV Benchmark Summary')
      ..writeln()
      ..writeln(
        '| Song | Input | Provider | Raw CER | Raw WER | SmartSplit Lines | Final CER | Final WER | Proofread CER | MCP CER | Timeline Issues (Raw → Final → MCP) | Sep Time | ASR Time | Total Time |',
      )
      ..writeln(
        '| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :---: | ---: | ---: | ---: |',
      );
    for (final file in singleFiles) {
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final stages = data['stages'] as Map<String, dynamic>;
      final raw = stages['rawAsr'] as Map<String, dynamic>;
      final split = stages['afterSmartSplit'] as Map<String, dynamic>?;
      final fin = (stages['finalAsr'] ?? raw) as Map<String, dynamic>;
      final pr = stages['oneClickProofread'] as Map<String, dynamic>;
      final mcp = stages['mcpAutoProofread'] as Map<String, dynamic>?;
      final timings =
          (data['stageTimings'] as Map<String, dynamic>?) ?? const {};
      final sepMs = timings['vocalSeparationMs'];
      final sepSec = sepMs is num
          ? '${(sepMs / 1000).toStringAsFixed(1)}s'
          : '—';
      final asrSec = ((data['asrElapsedMs'] as num? ?? 0) / 1000)
          .toStringAsFixed(1);
      final totalSec = ((data['totalElapsedMs'] as num? ?? 0) / 1000)
          .toStringAsFixed(1);
      final mcpCer = mcp == null ? '—' : _pct(mcp['cerFolded']);
      final mcpIssues = mcp == null ? '—' : '${mcp['timelineIssueCount']}';
      buf.writeln(
        '| ${data['title']} '
        '| ${data['inputAudioKind'] ?? 'mix'} '
        '| ${data['actualSeparationProvider'] ?? '—'} '
        '| ${_pct(raw['cerFolded'])} '
        '| ${_pct(raw['wer'])} '
        '| ${split?['lineCount'] ?? '—'} '
        '| ${_pct(fin['cerFolded'])} '
        '| ${_pct(fin['wer'])} '
        '| ${_pct(pr['cerFolded'])} '
        '| $mcpCer '
        '| ${raw['timelineIssues']} → ${fin['timelineIssues']} → $mcpIssues '
        '| $sepSec '
        '| ${asrSec}s '
        '| ${totalSec}s |',
      );
    }
  }

  final markdown = buf.toString();
  stdout.write(markdown);
  final outMd = flags['markdown'];
  if (outMd != null) {
    await File(outMd).writeAsString(markdown);
  }
}

String _slug(String input) => input
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
    .replaceAll(RegExp(r'^_+|_+$'), '');

double _round4(double value) => (value * 10000).round() / 10000;

String _pct(dynamic value) {
  if (value is! num) return 'n/a';
  return '${(value * 100).toStringAsFixed(1)}%';
}
