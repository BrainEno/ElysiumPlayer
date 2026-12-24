/// Reproducible lyric recognition, vocal-separation, A/B comparison,
/// proofreading, and live MCP round-trip benchmark CLI.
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
import 'package:lyric_forge_ktv/features/transcription/data/services/qwen3_asr_native_transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/whisper_cpp_transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/whisper_spoken_language_detector.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/spoken_language.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcript_sanity.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_degradation.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_gap_fill_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_separation_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/transcription_vocal_gap_fill.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/vocal_activity_lyric_gate.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/vocal_stem_auditor.dart';

import 'lyric_benchmark_pipeline.dart';

const _tokenizer = LyricTokenizer();
const _maxEditCells = 12000000;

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
  final report = await _runSingleEvaluation(
    flags: flags,
    vocalSeparation: vocalSeparation,
  );
  if (report == null) return;
  final title = report['title'] as String;
  final stages = report['stages'] as Map<String, dynamic>;
  final raw = stages['rawAsr'] as Map<String, dynamic>;
  final fin = (stages['finalAsr'] ?? raw) as Map<String, dynamic>;
  final pr = stages['oneClickProofread'] as Map<String, dynamic>;
  final mcp = stages['mcpAutoProofread'] as Map<String, dynamic>;
  final reportPath = report['reportPath'] as String;
  stdout.writeln(
    'DONE $title [${report['inputAudioKind']}] '
    '| Raw CER=${_pct(raw['cerFolded'])} WER=${_pct(raw['wer'])} '
    '| Final CER=${_pct(fin['cerFolded'])} WER=${_pct(fin['wer'])} '
    '| Proofread CER=${_pct(pr['cerFolded'])} WER=${_pct(pr['wer'])} '
    '| MCP CER=${_pct(mcp['cerFolded'])} Issues=${mcp['timelineIssueCount']} '
    '| Audition=${_pct(mcp['auditionableRatio'])} '
    '| Report: $reportPath',
  );
}

Future<void> _abSong(Map<String, String> flags) async {
  if (flags['settings'] == null || !await File(flags['settings']!).exists()) {
    stderr.writeln('ab-song requires a valid --settings <json>');
    exitCode = 66;
    return;
  }
  if (flags['reuse-asr'] != null) {
    stderr.writeln('ab-song cannot be combined with --reuse-asr');
    exitCode = 64;
    return;
  }

  stdout.writeln('=== A/B Path A: Original Mix → ASR → Post-processing ===');
  final pathA = await _runSingleEvaluation(
    flags: flags,
    vocalSeparation: false,
    customSubdir: 'path_a_mix',
    useSettingsLanguageByDefault: true,
  );
  if (pathA == null) return;

  stdout.writeln(
    '=== A/B Path B: Mix → Vocal Separation → Stem Audit → ASR → Vocal Check → Gap Fill → Post-processing ===',
  );
  final pathB = await _runSingleEvaluation(
    flags: flags,
    vocalSeparation: true,
    customSubdir: 'path_b_vocal_separated',
    useSettingsLanguageByDefault: true,
  );
  if (pathB == null) return;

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

  stdout.writeln(markdown);
  stdout.writeln('A/B JSON: $abJsonPath');
  stdout.writeln('A/B MD:   $abMdPath');
}

Future<Map<String, dynamic>?> _runSingleEvaluation({
  required Map<String, String> flags,
  required bool vocalSeparation,
  String? customSubdir,
  bool useSettingsLanguageByDefault = false,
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
  final parser = ReferenceLyricTextParser(LocalLyricFileImportService());
  final parsedRef = parser.parsePasted(refText, title: title, artist: artist);
  final refPlain = parsedRef.lines.map((l) => l.text).join('\n');

  final stopwatch = Stopwatch()..start();
  LyricDocument rawDoc;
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
  int? vocalStemAuditMs;
  int? languageDetectionMs;
  int? vocalCheckMs;
  int? vocalGapFillMs;
  int? postProcessingMs;
  VocalSeparationOutcome? separationOutcome;
  VocalStemAuditReport? stemAuditReport;
  SpokenLanguageResolution? spokenLanguage;
  VocalCheckReport? vocalCheckReport;
  VocalGapFillReport? vocalGapFillReport;
  var retriedOnOriginalMix = false;

  final reusePath = flags['reuse-asr'];
  if (reusePath != null) {
    final jsonMap =
        jsonDecode(await File(reusePath).readAsString())
            as Map<String, dynamic>;
    rawDoc = LyricDocument.fromJson(jsonMap);
    finalAsrDoc = rawDoc;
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

    audioDuration = await _probeDuration(config.ffmpegExecutable, audioPath);
    await Directory(layout.asrDir).create(recursive: true);

    final downmixProbe = AsrStereoDownmixProbe();
    final qwenService = Qwen3AsrNativeTranscriptionService(
      downmixProbe: downmixProbe,
    );
    final whisperService = WhisperCppTranscriptionService(
      downmixProbe: downmixProbe,
    );
    final service = HighQualityTranscriptionService(
      primary: qwenService,
      fallback: whisperService,
    );
    final languageDetector = WhisperSpokenLanguageDetector(
      downmixProbe: downmixProbe,
    );
    LocalProjectVocalSeparator? separator;
    LocalTranscriptionVocalGapFill? gapFillService;

    StreamSubscription<ProcessSignal>? sigintSub;
    var cancelledBySignal = false;
    try {
      sigintSub = ProcessSignal.sigint.watch().listen((_) {
        cancelledBySignal = true;
        stderr.writeln(
          '\nCancellation requested (SIGINT); stopping pipeline...',
        );
        unawaited(separator?.cancel());
        unawaited(languageDetector.cancel());
        unawaited(service.cancel());
        unawaited(gapFillService?.cancel());
      });
    } on SignalException {
      // Some non-interactive runners do not expose SIGINT watch.
    }

    final sub = service.progressStream.listen((p) {
      stdout.writeln(
        '[${p.stage.name} ${(p.progress * 100).toStringAsFixed(0)}%] ${p.message}',
      );
    });

    try {
      final hints = RecognitionHints(songTitle: title, artist: artist);
      final separatorRoot = resolveSeparatorRootDirectory(
        explicitRoot: flags['separator-root'],
        config: config,
      );

      // Step 1: Production vocal separation + Stem Auditor (only when enabled).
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

        final timingAuditor = TimingVocalStemAuditor();
        final runtime = CliVocalSeparatorRuntime(rootDirectory: separatorRoot);
        separator = LocalProjectVocalSeparator(
          runtime: runtime,
          auditor: timingAuditor,
        );

        final sepWatch = Stopwatch()..start();
        final prepared = await separator.separate(
          benchProject,
          config: config.copyWith(
            vocalSeparation: VocalSeparationPreference.automatic,
          ),
          workDirectory: stemsDir.path,
          onProgress: (p) {
            stdout.writeln(
              '[separate ${(p.progress * 100).toStringAsFixed(0)}%] ${p.message}',
            );
          },
        );
        sepWatch.stop();
        vocalSeparationMs = sepWatch.elapsedMilliseconds;
        vocalStemAuditMs = timingAuditor.elapsedMs;
        stemAuditReport = timingAuditor.lastReport;
        separationOutcome = prepared.outcome;
        vocalStemCacheHit =
            separationOutcome.status == VocalSeparationStatus.reused;

        if (separationOutcome.usesSeparatedVocal &&
            separationOutcome.vocalPath != null) {
          effectiveInputPath = separationOutcome.vocalPath!;
          inputAudioKind = BenchmarkAudioInputKind.separatedVocal;
          if (prepared.updatedAudio != null) {
            await _saveCachedStemAsset(
              layout.stemManifestPath!,
              prepared.updatedAudio!,
            );
          }
        }
        stdout.writeln('[separate] ${separationOutcome.summary}');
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
        stdout.writeln(
          '[language] ${spokenLanguage.summary} -> ${recognitionConfig.language}',
        );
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

      // Step 4: Vocal activity check (only on separated vocal input).
      VocalCheckResult? checked;
      if (vocalSeparation &&
          inputAudioKind == BenchmarkAudioInputKind.separatedVocal) {
        final checkWatch = Stopwatch()..start();
        checked = await const LocalTranscriptionVocalCheck().check(
          workingDoc,
          audioPaths: [asrResult.normalizedAudioPath, effectiveInputPath],
        );
        checkWatch.stop();
        vocalCheckMs = checkWatch.elapsedMilliseconds;
        vocalCheckReport = checked.report;
        workingDoc = checked.document;
        stdout.writeln(
          '[vocal-check] applied=${checked.report.applied} '
          'uncoveredSpans=${checked.report.record.uncoveredSpans.length} '
          'skip=${checked.report.skipReason?.name ?? 'none'}',
        );

        // Step 5: Vocal gap fill (production engine policy + shared Qwen).
        if (config.vocalGapFill != VocalGapFillPreference.off &&
            checked.report.applied &&
            checked.report.record.uncoveredSpans.isNotEmpty) {
          final resolvedProfile = await NativeTranscriptionProfileResolver()
              .resolve(recognitionConfig);
          final runtimeStatus = inspectCliAsrRuntimeStatus(
            config: recognitionConfig,
            profile: resolvedProfile,
            managedRoot: separatorRoot.parent.path,
          );
          final engines = vocalGapFillEngines(
            config: recognitionConfig,
            status: runtimeStatus,
            degraded: TranscriptionQualityMetadata.isDegraded(rawDoc.metadata),
          );
          if (engines.isNotEmpty) {
            gapFillService = LocalTranscriptionVocalGapFill(
              sharedQwen: qwenService,
            );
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
                  stdout.writeln(
                    '[gap-fill ${(p.progress * 100).toStringAsFixed(0)}%] ${p.message}',
                  );
                },
              ),
            );
            gapWatch.stop();
            vocalGapFillMs = gapWatch.elapsedMilliseconds;
            vocalGapFillReport = filled.report;
            workingDoc = filled.document;
            stdout.writeln('[gap-fill] ${filled.report.summary}');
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
          stdout.writeln(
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
            retriedOnOriginalMix = true;
          }
        }
      }

      // Step 6: Production post-processing (Chinese script unification).
      final postWatch = Stopwatch()..start();
      final scriptPlan = const ChineseScriptUnificationService().plan(
        workingDoc,
        preference: recognitionConfig.chineseScriptPreference,
      );
      finalAsrDoc = scriptPlan.applyTo(workingDoc);
      postWatch.stop();
      postProcessingMs = postWatch.elapsedMilliseconds;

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
      await sigintSub?.cancel();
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
      audioDuration = await _probeDuration(ffmpeg, audioPath);
    }
  }
  if (audioDuration == null && finalAsrDoc.lines.isNotEmpty) {
    audioDuration = finalAsrDoc.lines.last.endTime;
  }

  final engineTelemetry = AsrEngineTelemetry.fromDocumentMetadata(
    rawDoc.metadata,
  );

  // Stage 1: Raw ASR & Final (post-processed) ASR metrics.
  final rawMetrics = _evaluateDocument(
    doc: rawDoc,
    referenceText: refPlain,
    audioDuration: audioDuration,
  );
  final finalAsrMetrics = _evaluateDocument(
    doc: finalAsrDoc,
    referenceText: refPlain,
    audioDuration: audioDuration,
  );

  // Stage 2: One-Click Proofread metrics.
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

  // Stage 3: Live loopback MCP round-trip verification.
  final mcpResult = await _runMcpRoundTrip(
    title: title,
    artist: artist,
    audioPath: audioPath,
    audioDuration: audioDuration,
    rawDoc: finalAsrDoc,
    refText: refText,
    matcher: matcher,
  );
  final mcpDoc = mcpResult.finalDocument;
  final mcpMetrics = _evaluateDocument(
    doc: mcpDoc,
    referenceText: refPlain,
    audioDuration: audioDuration,
  );

  stopwatch.stop();
  final timings = BenchmarkStageTimings(
    vocalSeparationMs: vocalSeparationMs,
    vocalStemAuditMs: vocalStemAuditMs,
    languageDetectionMs: languageDetectionMs,
    qwenAsrMs: engineTelemetry.qwenAsrMs,
    whisperAsrMs: engineTelemetry.whisperAsrMs,
    vocalCheckMs: vocalCheckMs,
    vocalGapFillMs: vocalGapFillMs,
    postProcessingMs: postProcessingMs,
    totalElapsedMs: stopwatch.elapsedMilliseconds,
  );

  final report = <String, dynamic>{
    'schemaVersion': 2,
    'title': title,
    'artist': artist,
    'language': effectiveLanguage,
    'audioPath': audioPath,
    'effectiveInputPath': effectiveInputPath,
    'inputAudioKind': inputAudioKind.wireName,
    'vocalSeparationEnabled': vocalSeparation,
    'audioSha256': audioSha256,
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
    'vocalSeparation': separationOutcome?.toJson(),
    'vocalStemAudit': stemAuditReport?.toJson(),
    'spokenLanguage': spokenLanguage?.toJson(),
    'vocalCheck': vocalCheckReport?.toJson(),
    'vocalGapFill': vocalGapFillReport?.toJson(),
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
      'finalAsr': finalAsrMetrics,
      'oneClickProofread': <String, dynamic>{
        ...proofreadMetrics,
        'correctedLines': pass.correctedLines,
        'insertedLines': pass.insertedLines,
        'removedLines': pass.removedLines,
        'timelineFixes': pass.timelineFixes,
        'uncertainLines': pass.uncertainLines,
      },
      'mcpAutoProofread': <String, dynamic>{
        ...mcpMetrics,
        'roundTripOk': mcpResult.ok,
        'toolCount': mcpResult.toolCount,
        'hasBackup': mcpResult.hasBackup,
        'hasProvenance': mcpResult.hasProvenance,
        'timelineIssueCount': mcpResult.timelineIssueCount,
      },
    },
    'reportPath': layout.reportPath,
  };

  final outFile = File(layout.reportPath);
  await outFile.writeAsString(
    const JsonEncoder.withIndent('  ').convert(report),
  );
  return report;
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
        '| Song | Input | Provider | Raw CER | Raw WER | Final CER | Final WER | Proofread CER | MCP CER | Timeline Issues (Raw → MCP) | Auditionable % | Sep Time | ASR Time | Total Time |',
      )
      ..writeln(
        '| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | :---: | ---: | ---: | ---: | ---: |',
      );
    for (final file in singleFiles) {
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final stages = data['stages'] as Map<String, dynamic>;
      final raw = stages['rawAsr'] as Map<String, dynamic>;
      final fin = (stages['finalAsr'] ?? raw) as Map<String, dynamic>;
      final pr = stages['oneClickProofread'] as Map<String, dynamic>;
      final mcp = stages['mcpAutoProofread'] as Map<String, dynamic>;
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
      buf.writeln(
        '| ${data['title']} '
        '| ${data['inputAudioKind'] ?? 'mix'} '
        '| ${data['actualSeparationProvider'] ?? '—'} '
        '| ${_pct(raw['cerFolded'])} '
        '| ${_pct(raw['wer'])} '
        '| ${_pct(fin['cerFolded'])} '
        '| ${_pct(fin['wer'])} '
        '| ${_pct(pr['cerFolded'])} '
        '| ${_pct(mcp['cerFolded'])} '
        '| ${raw['timelineIssues']} → ${mcp['timelineIssueCount']} '
        '| ${_pct(mcp['auditionableRatio'])} '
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
