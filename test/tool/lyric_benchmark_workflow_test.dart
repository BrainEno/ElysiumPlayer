import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/vocal_check_record.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_span_rerecognition.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/local_project_vocal_separator.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/separator_manifest.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/vocal_separator_runtime.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/asr_engine_run_record.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/spoken_language.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_activity.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_gap_fill_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_separation_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/asr_runtime_manager.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/spoken_language_detector.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/transcription_vocal_check.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/transcription_vocal_gap_fill.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/vocal_activity_lyric_gate.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/vocal_stem_auditor.dart';

import '../../tool/lyric_benchmark_pipeline.dart';
import '../../tool/lyric_benchmark_workflow.dart';

const _testSeparatorRevision = 'htdemucs-ft-vocals-onnx-v1';

const _testSeparatorManifest = SeparatorManifest(
  separatorRevision: _testSeparatorRevision,
  platform: 'windows-x64',
  executable: 'bin/lyricforge-separator.exe',
  modelFile: 'models/htdemucs_ft_vocals.onnx',
  modelBytes: 1,
  modelSha256:
      'aa11bb22cc33dd44ee55ff6600778899aa11bb22cc33dd44ee55ff6600778899',
  vocalsIndex: 3,
  providers: ['dml', 'cpu'],
);

AsrRuntimeStatus _readyRuntimeStatus(
  TranscriptionConfig config,
  String managedRoot,
) {
  return AsrRuntimeStatus(
    profile: ResolvedTranscriptionProfile(
      profile: TranscriptionProfilePreference.custom,
      label: 'Test',
      description: 'Test profile',
      hardware: const TranscriptionHardwareInfo(
        operatingSystem: 'windows',
        architecture: 'x86_64',
      ),
      config: config,
    ),
    components: const [
      AsrRuntimeComponentStatus(
        component: AsrRuntimeComponent.ffmpeg,
        state: AsrRuntimeComponentState.ready,
        label: 'ffmpeg',
        detail: 'ready',
      ),
      AsrRuntimeComponentStatus(
        component: AsrRuntimeComponent.whisperRuntime,
        state: AsrRuntimeComponentState.ready,
        label: 'whisper',
        detail: 'ready',
      ),
      AsrRuntimeComponentStatus(
        component: AsrRuntimeComponent.whisperModel,
        state: AsrRuntimeComponentState.ready,
        label: 'whisper-model',
        detail: 'ready',
      ),
    ],
    managedRoot: managedRoot,
  );
}

/// Writes a valid 16-bit stereo PCM WAV file with the requested amplitude so
/// [PcmWavChannelStatsReader] and [TimingPcmWavChannelStatsReader] perform
/// genuine WAV header parsing and RMS/Peak measurement.
Future<void> _writeSineWav(
  String path, {
  required double amplitude,
  int sampleRate = 8000,
  int frames = 4000,
}) async {
  const channels = 2;
  const bitsPerSample = 16;
  final dataBytes = frames * channels * (bitsPerSample ~/ 8);
  final bytes = ByteData(44 + dataBytes);
  void writeAscii(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      bytes.setUint8(offset + i, text.codeUnitAt(i));
    }
  }

  writeAscii(0, 'RIFF');
  bytes.setUint32(4, 36 + dataBytes, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  bytes.setUint32(16, 16, Endian.little);
  bytes.setUint16(20, 1, Endian.little); // PCM
  bytes.setUint16(22, channels, Endian.little);
  bytes.setUint32(24, sampleRate, Endian.little);
  bytes.setUint32(28, sampleRate * channels * 2, Endian.little);
  bytes.setUint16(32, channels * 2, Endian.little);
  bytes.setUint16(34, bitsPerSample, Endian.little);
  writeAscii(36, 'data');
  bytes.setUint32(40, dataBytes, Endian.little);

  var offset = 44;
  for (var i = 0; i < frames; i++) {
    final s = (math.sin(2 * math.pi * 440 * i / sampleRate) * amplitude * 32767)
        .round()
        .clamp(-32768, 32767);
    bytes.setInt16(offset, s, Endian.little);
    bytes.setInt16(offset + 2, s, Endian.little);
    offset += 4;
  }
  await File(path).parent.create(recursive: true);
  await File(path).writeAsBytes(bytes.buffer.asUint8List(), flush: true);
}

class _FakeRuntime implements VocalSeparatorRuntime {
  Object? error;
  int installs = 0;
  int cancels = 0;

  @override
  String get separatorRevision => _testSeparatorRevision;

  @override
  bool get supportsCurrentPlatform => true;

  @override
  Future<VocalSeparatorInstallation?> inspect() async => null;

  @override
  Future<VocalSeparatorInstallation> ensureInstalled({
    String proxy = '',
    void Function(double fraction, String message)? onProgress,
  }) async {
    installs++;
    if (error != null) throw error!;
    return const VocalSeparatorInstallation(
      root: '/fake/separator',
      manifest: _testSeparatorManifest,
    );
  }

  @override
  void cancel() => cancels++;
}

class _FakeProcess implements Process {
  final _stdout = StreamController<List<int>>();
  final _stderr = StreamController<List<int>>();
  final _exit = Completer<int>();
  bool killed = false;

  void emit(String line) => _stdout.add(utf8.encode('$line\r\n'));

  void finish(int code) {
    if (_exit.isCompleted) return;
    unawaited(_stdout.close());
    unawaited(_stderr.close());
    _exit.complete(code);
  }

  @override
  Stream<List<int>> get stdout => _stdout.stream;
  @override
  Stream<List<int>> get stderr => _stderr.stream;
  @override
  Future<int> get exitCode => _exit.future;
  @override
  int get pid => 9999;
  @override
  IOSink get stdin => throw UnsupportedError('stdin unused');
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    finish(-1);
    return true;
  }
}

class _FakeSeparatorProcesses {
  final calls = <List<String>>[];
  final separatorProviders = <String>[];
  bool failDmlWithSilentStem = false;
  bool failAllSeparation = false;
  bool hangSeparatorUntilKilled = false;
  _FakeProcess? lastProcess;

  Future<Process> start(String executable, List<String> arguments) async {
    calls.add(List<String>.from(arguments));
    final process = _FakeProcess();
    lastProcess = process;
    final isSeparator = arguments.contains('--model');
    scheduleMicrotask(() async {
      if (!isSeparator) {
        final outPath = arguments.last;
        if (outPath.toLowerCase().endsWith('.wav')) {
          await _writeSineWav(outPath, amplitude: 0.45);
        } else {
          await File(outPath).parent.create(recursive: true);
          await File(outPath).writeAsBytes(List<int>.filled(512, 7));
        }
        process.finish(0);
        return;
      }

      if (hangSeparatorUntilKilled) {
        return;
      }

      final providerIdx = arguments.indexOf('--provider');
      final requestedProvider = providerIdx >= 0
          ? arguments[providerIdx + 1]
          : 'auto';
      final effectiveProvider = requestedProvider == 'auto'
          ? 'dml'
          : requestedProvider;
      separatorProviders.add(requestedProvider);

      if (failAllSeparation) {
        process.finish(1);
        return;
      }

      final outputDir = arguments[arguments.indexOf('--output-dir') + 1];
      final sep = Platform.pathSeparator;
      final vocalsPath = '$outputDir${sep}vocals.wav';
      final accompanimentPath = '$outputDir${sep}accompaniment.wav';
      final isSilentDml = failDmlWithSilentStem && effectiveProvider == 'dml';
      final vocalAmp = isSilentDml ? 0.0005 : 0.35;
      await _writeSineWav(vocalsPath, amplitude: vocalAmp);
      await _writeSineWav(accompanimentPath, amplitude: 0.30);

      for (final line in [
        'LF_STAGE load-model',
        'LF_PROVIDER $effectiveProvider',
        'LF_STAGE separate',
        'LF_PROGRESS 1.0000',
        'LF_STAGE write',
        'LF_STATS mix_rms=0.318 vocals_rms=${isSilentDml ? '0.0003' : '0.247'} accompaniment_rms=0.212 seconds=0.5',
        'LF_DONE vocals=$vocalsPath accompaniment=$accompanimentPath',
      ]) {
        process.emit(line);
      }
      process.finish(0);
    });
    return process;
  }
}

class _RecordingTranscriptionService implements TranscriptionService {
  final _progress = StreamController<TranscriptionProgress>.broadcast();
  final requests = <TranscriptionRequest>[];
  final LyricDocument Function(TranscriptionRequest request) onTranscribe;
  bool cancelled = false;
  bool _running = false;

  _RecordingTranscriptionService({required this.onTranscribe});

  @override
  Stream<TranscriptionProgress> get progressStream => _progress.stream;

  @override
  bool get isRunning => _running;

  @override
  Future<TranscriptionResult> transcribe(TranscriptionRequest request) async {
    _running = true;
    requests.add(request);
    try {
      final doc = onTranscribe(request);
      return TranscriptionResult(
        lyrics: doc,
        normalizedAudioPath: request.inputAudioPath,
        rawJsonPath: '',
        detectedLanguage: doc.language,
      );
    } finally {
      _running = false;
    }
  }

  @override
  Future<void> cancel() async {
    cancelled = true;
  }

  @override
  Future<void> dispose() async {
    await _progress.close();
  }
}

class _FakeLanguageDetector implements SpokenLanguageDetector {
  bool cancelled = false;
  final SpokenLanguageResolution result;

  _FakeLanguageDetector({
    this.result = const SpokenLanguageResolution(
      language: 'en',
      source: SpokenLanguageSource.configured,
    ),
  });

  @override
  Future<SpokenLanguageResolution> detect(TranscriptionRequest request) async =>
      result;

  @override
  Future<void> cancel() async {
    cancelled = true;
  }
}

class _FakeVocalCheck implements TranscriptionVocalCheck {
  final VocalCheckReport Function(LyricDocument draft) reportBuilder;

  _FakeVocalCheck({required this.reportBuilder});

  @override
  Future<VocalCheckResult> check(
    LyricDocument draft, {
    required List<String> audioPaths,
  }) async {
    return VocalCheckResult.unchanged(draft, reportBuilder(draft));
  }
}

class _FakeVocalGapFill implements TranscriptionVocalGapFill {
  final VocalGapFillResult Function(
    LyricDocument draft,
    VocalGapFillRequest request,
  )
  onFill;
  bool cancelled = false;

  _FakeVocalGapFill({required this.onFill});

  @override
  Future<VocalGapFillResult> fill(
    LyricDocument draft,
    VocalGapFillRequest request,
  ) async => onFill(draft, request);

  @override
  Future<void> cancel() async {
    cancelled = true;
  }
}

Future<({Directory dir, String audioPath, String refPath, String settingsPath})>
_createBenchmarkFixture({
  required String referenceLyrics,
  Map<String, dynamic>? settingsOverrides,
}) async {
  final dir = await Directory.systemTemp.createTemp('bench_e2e_');
  final sep = Platform.pathSeparator;
  final audioPath = '${dir.path}${sep}track.wav';
  await _writeSineWav(audioPath, amplitude: 0.45);
  final refPath = '${dir.path}${sep}ref.txt';
  await File(refPath).writeAsString(referenceLyrics);
  final settingsPath = '${dir.path}${sep}settings.json';
  final settings = <String, dynamic>{
    'mode': 'highestQuality',
    'whisperExecutable': 'whisper-cli',
    'modelPath': '${dir.path}${sep}model.bin',
    'ffmpegExecutable': 'ffmpeg',
    'language': 'en',
    'vocalSeparation': 'automatic',
    'vocalSeparationProvider': 'auto',
    ...?settingsOverrides,
  };
  await File(settingsPath).writeAsString(jsonEncode(settings));
  return (
    dir: dir,
    audioPath: audioPath,
    refPath: refPath,
    settingsPath: settingsPath,
  );
}

LyricDocument _makeDocWithWords({
  required List<LyricLine> lines,
  int qwenMs = 1200,
  int whisperMs = 2400,
}) {
  return LyricDocument(
    language: 'en',
    lines: lines,
    metadata: {
      AsrEngineRunRecord.metadataKey: [
        AsrEngineRunRecord(
          engine: 'qwen3-asr',
          status: AsrEngineRunStatus.completed,
          elapsedMs: qwenMs,
          producedValidResult: true,
          participatedInFusion: true,
        ).toJson(),
        AsrEngineRunRecord(
          engine: 'whisper',
          status: AsrEngineRunStatus.completed,
          elapsedMs: whisperMs,
          producedValidResult: true,
          participatedInFusion: true,
        ).toJson(),
      ],
    },
  );
}

void main() {
  group('parseBenchmarkFlags & isBenchmarkFlagEnabled', () {
    test('defaults --vocal-separation to false when omitted', () {
      final flags = parseBenchmarkFlags([
        '--audio',
        'song.mp3',
        '--ref',
        'ref.txt',
      ]);
      expect(flags['audio'], 'song.mp3');
      expect(flags['ref'], 'ref.txt');
      expect(isBenchmarkFlagEnabled(flags, 'vocal-separation'), isFalse);
    });

    test('parses bare --vocal-separation and explicit false', () {
      final enabled = parseBenchmarkFlags([
        '--audio',
        'song.mp3',
        '--vocal-separation',
        '--ref',
        'ref.txt',
      ]);
      expect(isBenchmarkFlagEnabled(enabled, 'vocal-separation'), isTrue);

      final disabled = parseBenchmarkFlags(['--vocal-separation', 'false']);
      expect(isBenchmarkFlagEnabled(disabled, 'vocal-separation'), isFalse);
    });
  });

  group('BenchmarkStageTimings & microsecond instrumentation', () {
    test(
      'keeps unexecuted stages null and computes non-overlapping totals',
      () {
        final timings = BenchmarkStageTimings.fromCounters(
          vocalSeparationMs: 4200,
          vocalStemMeasurementUs: 15250,
          vocalStemAuditDecisionUs: 420,
          qwenAsrMs: 12000,
          whisperAsrMs: 18500,
          smartLineSplitUs: 850,
          otherPostProcessingUs: 150,
          totalElapsedMs: 36000,
        );
        final json = timings.toJson();
        expect(json['vocalSeparationMs'], 4200);
        expect(json['vocalStemMeasurementMs'], closeTo(15.25, 0.0001));
        expect(json['vocalStemAuditDecisionMs'], closeTo(0.42, 0.0001));
        expect(json['vocalStemAuditTotalMs'], closeTo(15.67, 0.0001));
        expect(json['vocalStemAuditMs'], closeTo(15.67, 0.0001));
        expect(json['languageDetectionMs'], isNull);
        expect(json['vocalCheckMs'], isNull);
        expect(json['vocalGapFillMs'], isNull);
        expect(json['asrInferenceMs'], 30500);
        expect(json['smartLineSplitMs'], closeTo(0.85, 0.0001));
        expect(json['otherPostProcessingMs'], closeTo(0.15, 0.0001));
        expect(json['postProcessingMs'], closeTo(1.0, 0.0001));
        expect(json['totalElapsedMs'], 36000);
      },
    );

    test(
      'TimingPcmWavChannelStatsReader measures real WAV without double-read',
      () async {
        final dir = await Directory.systemTemp.createTemp('bench_wav_stats_');
        try {
          final wavPath = '${dir.path}${Platform.pathSeparator}sample.wav';
          await _writeSineWav(wavPath, amplitude: 0.4);
          final reader = TimingPcmWavChannelStatsReader();
          expect(reader.elapsedUs, isNull);
          expect(reader.elapsedMs, isNull);
          expect(reader.invocations, 0);

          final stats = await reader.read(wavPath);
          expect(stats.sampleRate, 8000);
          expect(stats.channels, 2);
          expect(stats.energyRms, greaterThan(0.2));
          expect(reader.invocations, 1);
          expect(reader.elapsedUs, isNotNull);
          expect(reader.elapsedUs!, greaterThan(0));
          expect(reader.elapsedMs, isNotNull);
        } finally {
          await dir.delete(recursive: true);
        }
      },
    );

    test(
      'TimingVocalStemAuditor reports null until invoked and keeps sub-ms precision',
      () {
        final auditor = TimingVocalStemAuditor();
        expect(auditor.elapsedUs, isNull);
        expect(auditor.elapsedMs, isNull);
        expect(auditor.invocations, 0);

        const input = StemMeasurement(
          sampleRate: 44100,
          channels: 2,
          frames: 441000,
          rms: 0.25,
          peak: 0.9,
        );
        const silentVocals = StemMeasurement(
          sampleRate: 44100,
          channels: 2,
          frames: 441000,
          rms: 0.001,
          peak: 0.01,
        );

        final report = auditor.audit(input: input, vocals: silentVocals);
        expect(report.ok, isFalse);
        expect(report.failure, VocalSeparationFailure.silentStem);
        expect(auditor.invocations, 1);
        expect(auditor.elapsedUs, isNotNull);
        expect(auditor.elapsedMs, isNotNull);
        expect(auditor.lastReport, same(report));
      },
    );
  });

  group('BenchmarkCacheLayout', () {
    test('isolates vocal-separation cache from default mix cache', () {
      final mix = BenchmarkCacheLayout.forRun(
        outDir: 'bench_out',
        slug: 'roadhouse_blues',
        vocalSeparation: false,
      );
      final separated = BenchmarkCacheLayout.forRun(
        outDir: 'bench_out',
        slug: 'roadhouse_blues',
        vocalSeparation: true,
      );

      expect(mix.runDir, isNot(separated.runDir));
      expect(mix.asrDir, isNot(separated.asrDir));
      expect(mix.rawAsrPath, isNot(separated.rawAsrPath));
      expect(mix.reportPath, isNot(separated.reportPath));
      expect(mix.stemsDir, isNull);
      expect(separated.stemsDir, isNotNull);
      expect(separated.stemManifestPath, isNotNull);
    });
  });

  group('AsrEngineTelemetry & BenchmarkTokenDiff', () {
    test('extracts executed engines and leaves skipped engines null', () {
      final telemetry = AsrEngineTelemetry.fromDocumentMetadata({
        AsrEngineRunRecord.metadataKey: [
          const AsrEngineRunRecord(
            engine: 'qwen3-asr',
            status: AsrEngineRunStatus.skipped,
            skipReason: 'whisperOnly mode',
          ).toJson(),
          const AsrEngineRunRecord(
            engine: 'whisper',
            status: AsrEngineRunStatus.completed,
            elapsedMs: 14250,
            producedValidResult: true,
          ).toJson(),
        ],
      });

      expect(telemetry.qwenAsrMs, isNull);
      expect(telemetry.whisperAsrMs, 14250);
      expect(telemetry.actualAsrEngines, ['whisper']);
    });

    test('counts missing and extra tokens accurately', () {
      final diff = BenchmarkTokenDiff.compute(
        ['keep', 'your', 'eyes', 'on', 'the', 'road'],
        ['keep', 'your', 'hands', 'on', 'the', 'road', 'yeah'],
      );
      expect(diff.missingTokenCount, 1);
      expect(diff.missingTokensSample, ['eyes']);
      expect(diff.extraTokenCount, 2);
      expect(diff.extraTokensSample, ['hands', 'yeah']);
    });
  });

  group('resolveSeparatorRootDirectory', () {
    test(
      'discovers VocalSeparator/current alongside configured model',
      () async {
        final temp = await Directory.systemTemp.createTemp('bench_sep_root_');
        try {
          final sep = Platform.pathSeparator;
          final currentDir = Directory(
            '${temp.path}${sep}ASRRuntime${sep}VocalSeparator${sep}current',
          );
          await currentDir.create(recursive: true);
          final modelFile = File(
            '${temp.path}${sep}ASRRuntime${sep}models${sep}ggml-large-v3.bin',
          );
          await modelFile.parent.create(recursive: true);
          await modelFile.writeAsString('stub');

          final config = TranscriptionConfig(
            whisperExecutable: 'whisper-cli',
            modelPath: modelFile.path,
          );
          final resolved = resolveSeparatorRootDirectory(config: config);
          expect(resolved.path, currentDir.parent.path);
        } finally {
          await temp.delete(recursive: true);
        }
      },
    );
  });

  group('A/B comparison report & Markdown', () {
    Map<String, dynamic> fakeRun({
      required String inputKind,
      required String? provider,
      required bool vocalSepEnabled,
      required bool vocalSepSucceeded,
      required double rawCer,
      required double finalCer,
      required int lines,
      required int missing,
      required int extra,
      required int? sepMs,
      required int asrMs,
      required int totalMs,
      String audioSha256 = 'abc',
      String refSha256 = 'ref123',
    }) => {
      'audioSha256': audioSha256,
      'referenceSha256': refSha256,
      'vocalSeparationEnabled': vocalSepEnabled,
      'vocalSeparationSucceeded': vocalSepSucceeded,
      'status': (vocalSepEnabled && !vocalSepSucceeded)
          ? 'degraded_mix_fallback'
          : 'ok',
      'inputAudioKind': inputKind,
      'actualSeparationProvider': provider,
      'actualAsrEngines': ['qwen3-asr', 'whisper'],
      'asrElapsedMs': asrMs,
      'totalElapsedMs': totalMs,
      'stageTimings': {
        'vocalSeparationMs': sepMs,
        'vocalStemMeasurementMs': sepMs == null ? null : 18.4,
        'vocalStemAuditDecisionMs': sepMs == null ? null : 0.35,
        'vocalStemAuditTotalMs': sepMs == null ? null : 18.75,
        'asrInferenceMs': asrMs,
        'smartLineSplitMs': 0.9,
        'totalElapsedMs': totalMs,
      },
      'smartLineSplit': {
        'executed': true,
        'linesBefore': lines - 2,
        'linesAfter': lines,
        'splitLineCount': 1,
        'addedLineCount': 2,
      },
      'cache': {'vocalStemCacheHit': false, 'asrCacheHit': false},
      'stages': {
        'rawAsr': {
          'cerFolded': rawCer,
          'wer': rawCer * 1.5,
          'lineCount': lines - 2,
          'missingTokenCount': missing,
          'extraTokenCount': extra,
          'timelineIssues': 0,
        },
        'afterSmartSplit': {
          'cerFolded': finalCer,
          'wer': finalCer * 1.5,
          'lineCount': lines,
          'missingTokenCount': missing,
          'extraTokenCount': extra,
          'timelineIssues': 0,
        },
        'finalAsr': {
          'cerFolded': finalCer,
          'wer': finalCer * 1.5,
          'lineCount': lines,
          'missingTokenCount': missing,
          'extraTokenCount': extra,
          'timelineIssues': 0,
        },
      },
    };

    test('computes deltas and renders complete A/B table for valid runs', () {
      final ab = buildAbComparisonReport(
        title: 'Roadhouse Blues',
        artist: 'The Doors',
        language: 'en',
        audioPath: 'roadhouse.mp3',
        audioSha256: 'abc',
        audioDuration: const Duration(minutes: 4, seconds: 4),
        referencePath: 'roadhouse.txt',
        referenceSha256: 'ref123',
        pathA: fakeRun(
          inputKind: 'mix',
          provider: null,
          vocalSepEnabled: false,
          vocalSepSucceeded: false,
          rawCer: 0.24,
          finalCer: 0.24,
          lines: 42,
          missing: 35,
          extra: 8,
          sepMs: null,
          asrMs: 30000,
          totalMs: 31000,
        ),
        pathB: fakeRun(
          inputKind: 'separated_vocal',
          provider: 'cpu',
          vocalSepEnabled: true,
          vocalSepSucceeded: true,
          rawCer: 0.14,
          finalCer: 0.11,
          lines: 56,
          missing: 12,
          extra: 5,
          sepMs: 18000,
          asrMs: 32000,
          totalMs: 58000,
        ),
      );

      expect(ab['abValid'], isTrue);
      expect(ab['status'], 'ok');
      final cmp = ab['comparison'] as Map<String, dynamic>;
      expect(cmp['rawCerDelta'], closeTo(-0.10, 0.0001));
      expect(cmp['finalCerDelta'], closeTo(-0.13, 0.0001));
      expect(cmp['lineCountDelta'], 14);
      expect(cmp['missingTokenDelta'], -23);
      expect(cmp['totalElapsedMsDelta'], 27000);

      final md = renderAbComparisonMarkdown([ab]);
      expect(md, contains('Roadhouse Blues'));
      expect(md, contains('A (Mix)'));
      expect(md, contains('B (Vocal Sep)'));
      expect(md, contains('separated_vocal'));
      expect(md, contains('cpu'));
      expect(md, contains('qwen3-asr + whisper'));
      expect(md, contains('18.4ms'));
      expect(md, isNot(contains('Invalid A/B comparison')));
    });

    test(
      'marks A/B report invalid when Path B separation fails or SHA mismatches',
      () {
        final ab = buildAbComparisonReport(
          title: 'Roadhouse Blues',
          artist: 'The Doors',
          language: 'en',
          audioPath: 'roadhouse.mp3',
          audioSha256: 'abc',
          audioDuration: const Duration(minutes: 4, seconds: 4),
          referencePath: 'roadhouse.txt',
          referenceSha256: 'ref123',
          pathA: fakeRun(
            inputKind: 'mix',
            provider: null,
            vocalSepEnabled: false,
            vocalSepSucceeded: false,
            rawCer: 0.24,
            finalCer: 0.24,
            lines: 42,
            missing: 35,
            extra: 8,
            sepMs: null,
            asrMs: 30000,
            totalMs: 31000,
          ),
          pathB: fakeRun(
            inputKind: 'mix',
            provider: null,
            vocalSepEnabled: true,
            vocalSepSucceeded: false,
            rawCer: 0.24,
            finalCer: 0.24,
            lines: 42,
            missing: 35,
            extra: 8,
            sepMs: 1200,
            asrMs: 30000,
            totalMs: 32000,
          ),
        );

        expect(ab['abValid'], isFalse);
        expect(ab['status'], 'invalid_ab_run');
        expect(ab['invalidReasons'], isNotEmpty);
        final cmp = ab['comparison'] as Map<String, dynamic>;
        expect(cmp['finalCerDelta'], isNull);

        final md = renderAbComparisonMarkdown([ab]);
        expect(md, contains('Invalid A/B comparison'));
      },
    );
  });

  group('End-to-end benchmark orchestration (11 scenarios)', () {
    VocalCheckReport alignedCheckReport(String audioPath) =>
        VocalCheckReport.applied(
          audioPath: audioPath,
          profile: const VocalActivityProfile(
            duration: Duration(seconds: 12),
            referenceDb: -12,
            floorDb: -48,
            thresholdDb: -30,
            regions: [
              LyricVocalCheckSpan(Duration(seconds: 1), Duration(seconds: 8)),
            ],
          ),
          record: const LyricVocalCheckRecord(),
        );

    VocalCheckReport missingSpanCheckReport(String audioPath) =>
        VocalCheckReport.applied(
          audioPath: audioPath,
          profile: const VocalActivityProfile(
            duration: Duration(seconds: 12),
            referenceDb: -12,
            floorDb: -48,
            thresholdDb: -30,
            regions: [
              LyricVocalCheckSpan(Duration(seconds: 1), Duration(seconds: 3)),
              LyricVocalCheckSpan(Duration(seconds: 5), Duration(seconds: 8)),
            ],
          ),
          record: const LyricVocalCheckRecord(
            uncoveredSpans: [
              LyricVocalCheckSpan(Duration(seconds: 5), Duration(seconds: 8)),
            ],
          ),
        );

    // Scenarios 1, 2, 3: Identical audio & ref, identical ASR params, Path B uses separated vocal stem.
    test(
      '1-3: Path A & Path B share identical audio/ref/ASR params and Path B feeds separated vocal stem',
      () async {
        final fixture = await _createBenchmarkFixture(
          referenceLyrics:
              'Keep your eyes on the road\nYour hands upon the wheel\n',
        );
        try {
          final sepProcs = _FakeSeparatorProcesses();
          final asr = _RecordingTranscriptionService(
            onTranscribe: (_) => _makeDocWithWords(
              lines: [
                LyricLine(
                  startTime: const Duration(seconds: 1),
                  endTime: const Duration(seconds: 4),
                  text: 'Keep your eyes on the road',
                ),
                LyricLine(
                  startTime: const Duration(seconds: 5),
                  endTime: const Duration(seconds: 8),
                  text: 'Your hands upon the wheel',
                ),
              ],
            ),
          );
          final deps = BenchmarkPipelineDependencies(
            createSeparatorRuntime: (_) => _FakeRuntime(),
            createSeparator:
                ({required runtime, required auditor, required statsReader}) =>
                    LocalProjectVocalSeparator(
                      runtime: runtime,
                      auditor: auditor,
                      statsReader: statsReader,
                      startProcess: sepProcs.start,
                    ),
            createLanguageDetector: _FakeLanguageDetector.new,
            createTranscriptionServices: () => (service: asr, sharedQwen: null),
            createVocalCheck: () => _FakeVocalCheck(
              reportBuilder: (_) => alignedCheckReport(fixture.audioPath),
            ),
            inspectRuntimeStatus: (cfg, root) async =>
                _readyRuntimeStatus(cfg, root),
            probeDuration: (_, _) async => const Duration(seconds: 12),
            runMcpRoundTrip: false,
            log: (_) {},
          );

          final outDir = '${fixture.dir.path}${Platform.pathSeparator}out';
          final ab = await runAbBenchmark(
            flags: {
              'audio': fixture.audioPath,
              'ref': fixture.refPath,
              'settings': fixture.settingsPath,
              'title': 'Roadhouse Test',
              'artist': 'The Doors',
              'out': outDir,
            },
            dependencies: deps,
          );

          expect(ab, isNotNull);
          expect(ab!['abValid'], isTrue);
          expect(ab['status'], 'ok');

          final pathA = ab['pathA'] as Map<String, dynamic>;
          final pathB = ab['pathB'] as Map<String, dynamic>;

          // (1) Identical audio & reference SHA256.
          expect(pathA['audioSha256'], pathB['audioSha256']);
          expect(pathA['referenceSha256'], pathB['referenceSha256']);
          expect(ab['audioSha256'], pathA['audioSha256']);
          expect(ab['referenceSha256'], pathA['referenceSha256']);

          // (2) Identical ASR config parameters across Path A and Path B.
          expect(asr.requests.length, 2);
          final cfgA = asr.requests[0].config;
          final cfgB = asr.requests[1].config;
          expect(cfgA.language, cfgB.language);
          expect(cfgA.mode, cfgB.mode);
          expect(cfgA.modelPath, cfgB.modelPath);
          expect(cfgA.whisperExecutable, cfgB.whisperExecutable);
          expect(
            asr.requests[0].recognitionHints.songTitle,
            asr.requests[1].recognitionHints.songTitle,
          );

          // (3) Path A used original mix; Path B used separated vocal stem.
          expect(pathA['inputAudioKind'], 'mix');
          expect(pathB['inputAudioKind'], 'separated_vocal');
          expect(pathB['vocalSeparationSucceeded'], isTrue);
          expect(asr.requests[0].inputAudioPath, fixture.audioPath);
          expect(asr.requests[1].inputAudioPath, isNot(fixture.audioPath));
          expect(asr.requests[1].inputAudioPath, contains('vocals'));

          // Audit timings are separated and sum cleanly without double-counting.
          final timingsB = pathB['stageTimings'] as Map<String, dynamic>;
          final measMs = timingsB['vocalStemMeasurementMs'] as double?;
          final decMs = timingsB['vocalStemAuditDecisionMs'] as double?;
          final totMs = timingsB['vocalStemAuditTotalMs'] as double?;
          expect(measMs, isNotNull);
          expect(measMs!, greaterThan(0));
          expect(decMs, isNotNull);
          expect(totMs, closeTo(measMs + decMs!, 0.01));

          // Path A did not run separation, so separation/audit timings stay null.
          final timingsA = pathA['stageTimings'] as Map<String, dynamic>;
          expect(timingsA['vocalSeparationMs'], isNull);
          expect(timingsA['vocalStemMeasurementMs'], isNull);
          expect(timingsA['vocalStemAuditDecisionMs'], isNull);
          expect(timingsA['vocalStemAuditTotalMs'], isNull);
        } finally {
          await fixture.dir.delete(recursive: true);
        }
      },
    );

    // Scenarios 4 & 11: Path B separation fails -> degraded status & invalid A/B report.
    test(
      '4 & 11: Path B separation failure degrades cleanly and marks A/B report invalid',
      () async {
        final fixture = await _createBenchmarkFixture(
          referenceLyrics: 'Keep your eyes on the road\n',
        );
        try {
          final sepProcs = _FakeSeparatorProcesses()..failAllSeparation = true;
          final asr = _RecordingTranscriptionService(
            onTranscribe: (_) => _makeDocWithWords(
              lines: [
                LyricLine(
                  startTime: const Duration(seconds: 1),
                  endTime: const Duration(seconds: 4),
                  text: 'Keep your eyes on the road',
                ),
              ],
            ),
          );
          final deps = BenchmarkPipelineDependencies(
            createSeparatorRuntime: (_) => _FakeRuntime(),
            createSeparator:
                ({required runtime, required auditor, required statsReader}) =>
                    LocalProjectVocalSeparator(
                      runtime: runtime,
                      auditor: auditor,
                      statsReader: statsReader,
                      startProcess: sepProcs.start,
                    ),
            createLanguageDetector: _FakeLanguageDetector.new,
            createTranscriptionServices: () => (service: asr, sharedQwen: null),
            createVocalCheck: () => _FakeVocalCheck(
              reportBuilder: (_) => alignedCheckReport(fixture.audioPath),
            ),
            inspectRuntimeStatus: (cfg, root) async =>
                _readyRuntimeStatus(cfg, root),
            probeDuration: (_, _) async => const Duration(seconds: 10),
            runMcpRoundTrip: false,
            log: (_) {},
          );

          final outDir = '${fixture.dir.path}${Platform.pathSeparator}out';
          final ab = await runAbBenchmark(
            flags: {
              'audio': fixture.audioPath,
              'ref': fixture.refPath,
              'settings': fixture.settingsPath,
              'title': 'Fail Sep Song',
              'out': outDir,
            },
            dependencies: deps,
          );

          expect(ab, isNotNull);
          expect(ab!['abValid'], isFalse);
          expect(ab['status'], 'invalid_ab_run');
          expect(ab['invalidReasons'], isNotEmpty);

          final pathB = ab['pathB'] as Map<String, dynamic>;
          expect(pathB['vocalSeparationSucceeded'], isFalse);
          expect(pathB['status'], 'degraded_mix_fallback');
          expect(pathB['inputAudioKind'], 'mix');

          final cmp = ab['comparison'] as Map<String, dynamic>;
          expect(cmp['rawCerDelta'], isNull);
          expect(cmp['finalCerDelta'], isNull);

          final mdPath =
              '$outDir${Platform.pathSeparator}fail_sep_song${Platform.pathSeparator}fail_sep_song.ab.md';
          final md = await File(mdPath).readAsString();
          expect(md, contains('Invalid A/B comparison'));
        } finally {
          await fixture.dir.delete(recursive: true);
        }
      },
    );

    // Scenario 5: Vocal stem cache hit & cache invalidation.
    test(
      '5: Vocal stem cache hits on repeat run and invalidates on --no-stem-cache',
      () async {
        final fixture = await _createBenchmarkFixture(
          referenceLyrics: 'Moonlight drive tonight\n',
        );
        try {
          final sepProcs = _FakeSeparatorProcesses();
          BenchmarkPipelineDependencies makeDeps() =>
              BenchmarkPipelineDependencies(
                createSeparatorRuntime: (_) => _FakeRuntime(),
                createSeparator:
                    ({
                      required runtime,
                      required auditor,
                      required statsReader,
                    }) => LocalProjectVocalSeparator(
                      runtime: runtime,
                      auditor: auditor,
                      statsReader: statsReader,
                      startProcess: sepProcs.start,
                    ),
                createLanguageDetector: _FakeLanguageDetector.new,
                createTranscriptionServices: () => (
                  service: _RecordingTranscriptionService(
                    onTranscribe: (_) => _makeDocWithWords(
                      lines: [
                        LyricLine(
                          startTime: const Duration(seconds: 1),
                          endTime: const Duration(seconds: 3),
                          text: 'Moonlight drive tonight',
                        ),
                      ],
                    ),
                  ),
                  sharedQwen: null,
                ),
                createVocalCheck: () => _FakeVocalCheck(
                  reportBuilder: (_) => alignedCheckReport(fixture.audioPath),
                ),
                inspectRuntimeStatus: (cfg, root) async =>
                    _readyRuntimeStatus(cfg, root),
                probeDuration: (_, _) async => const Duration(seconds: 10),
                runMcpRoundTrip: false,
                log: (_) {},
              );

          final outDir = '${fixture.dir.path}${Platform.pathSeparator}out';
          final baseFlags = {
            'audio': fixture.audioPath,
            'ref': fixture.refPath,
            'settings': fixture.settingsPath,
            'title': 'Cache Song',
            'out': outDir,
          };

          // Run 1: cold separation -> populates stem cache.
          final run1 = await runBenchmarkEvaluation(
            flags: baseFlags,
            vocalSeparation: true,
            dependencies: makeDeps(),
          );
          expect(run1!['vocalSeparationSucceeded'], isTrue);
          expect((run1['cache'] as Map)['vocalStemCacheHit'], isFalse);
          expect(sepProcs.separatorProviders.length, 1);

          // Run 2: warm stem cache hit -> separator executable is NOT re-run.
          final run2 = await runBenchmarkEvaluation(
            flags: baseFlags,
            vocalSeparation: true,
            dependencies: makeDeps(),
          );
          expect(run2!['vocalSeparationSucceeded'], isTrue);
          expect((run2['cache'] as Map)['vocalStemCacheHit'], isTrue);
          expect(sepProcs.separatorProviders.length, 1);

          // Run 3: --no-stem-cache forces invalidation & fresh separation.
          final run3 = await runBenchmarkEvaluation(
            flags: {...baseFlags, 'no-stem-cache': 'true'},
            vocalSeparation: true,
            dependencies: makeDeps(),
          );
          expect(run3!['vocalSeparationSucceeded'], isTrue);
          expect((run3['cache'] as Map)['vocalStemCacheHit'], isFalse);
          expect(sepProcs.separatorProviders.length, 2);
        } finally {
          await fixture.dir.delete(recursive: true);
        }
      },
    );

    // Scenario 6: DirectML silent-stem anomaly -> automatic CPU fallback.
    test(
      '6: DirectML silent-stem anomaly triggers automatic CPU fallback with real audit timings',
      () async {
        final fixture = await _createBenchmarkFixture(
          referenceLyrics: 'Riders on the storm\n',
        );
        try {
          final sepProcs = _FakeSeparatorProcesses()
            ..failDmlWithSilentStem = true;
          final deps = BenchmarkPipelineDependencies(
            createSeparatorRuntime: (_) => _FakeRuntime(),
            createSeparator:
                ({required runtime, required auditor, required statsReader}) =>
                    LocalProjectVocalSeparator(
                      runtime: runtime,
                      auditor: auditor,
                      statsReader: statsReader,
                      startProcess: sepProcs.start,
                    ),
            createLanguageDetector: _FakeLanguageDetector.new,
            createTranscriptionServices: () => (
              service: _RecordingTranscriptionService(
                onTranscribe: (_) => _makeDocWithWords(
                  lines: [
                    LyricLine(
                      startTime: const Duration(seconds: 1),
                      endTime: const Duration(seconds: 3),
                      text: 'Riders on the storm',
                    ),
                  ],
                ),
              ),
              sharedQwen: null,
            ),
            createVocalCheck: () => _FakeVocalCheck(
              reportBuilder: (_) => alignedCheckReport(fixture.audioPath),
            ),
            inspectRuntimeStatus: (cfg, root) async =>
                _readyRuntimeStatus(cfg, root),
            probeDuration: (_, _) async => const Duration(seconds: 10),
            runMcpRoundTrip: false,
            log: (_) {},
          );

          final outDir = '${fixture.dir.path}${Platform.pathSeparator}out';
          final report = await runBenchmarkEvaluation(
            flags: {
              'audio': fixture.audioPath,
              'ref': fixture.refPath,
              'settings': fixture.settingsPath,
              'title': 'DML Fallback Song',
              'out': outDir,
            },
            vocalSeparation: true,
            dependencies: deps,
          );

          expect(report, isNotNull);
          expect(sepProcs.separatorProviders, ['auto', 'cpu']);
          expect(report!['vocalSeparationSucceeded'], isTrue);
          expect(report['actualSeparationProvider'], 'cpu');
          expect(report['inputAudioKind'], 'separated_vocal');

          final timings = report['stageTimings'] as Map<String, dynamic>;
          expect(timings['vocalStemMeasurementMs'], greaterThan(0));
          expect(timings['vocalStemAuditDecisionMs'], isNotNull);
          expect(
            timings['vocalStemAuditTotalMs'],
            closeTo(
              (timings['vocalStemMeasurementMs'] as double) +
                  (timings['vocalStemAuditDecisionMs'] as double),
              0.01,
            ),
          );
        } finally {
          await fixture.dir.delete(recursive: true);
        }
      },
    );

    // Scenario 7: Gap Fill skipped when no engine is available.
    test(
      '7: Gap Fill skips cleanly when no engine is available and keeps vocalGapFillMs null',
      () async {
        final fixture = await _createBenchmarkFixture(
          referenceLyrics: 'Keep your eyes on the road\n',
        );
        try {
          final sepProcs = _FakeSeparatorProcesses();
          final deps = BenchmarkPipelineDependencies(
            createSeparatorRuntime: (_) => _FakeRuntime(),
            createSeparator:
                ({required runtime, required auditor, required statsReader}) =>
                    LocalProjectVocalSeparator(
                      runtime: runtime,
                      auditor: auditor,
                      statsReader: statsReader,
                      startProcess: sepProcs.start,
                    ),
            createLanguageDetector: _FakeLanguageDetector.new,
            createTranscriptionServices: () => (
              service: _RecordingTranscriptionService(
                onTranscribe: (_) => _makeDocWithWords(
                  lines: [
                    LyricLine(
                      startTime: const Duration(seconds: 1),
                      endTime: const Duration(seconds: 3),
                      text: 'Keep your eyes on the road',
                    ),
                  ],
                ),
              ),
              sharedQwen: null,
            ),
            createVocalCheck: () => _FakeVocalCheck(
              reportBuilder: (_) => missingSpanCheckReport(fixture.audioPath),
            ),
            // Report Whisper baseline as missing so vocalGapFillEngines returns [].
            inspectRuntimeStatus: (cfg, root) async => AsrRuntimeStatus(
              profile: _readyRuntimeStatus(cfg, root).profile,
              components: const [
                AsrRuntimeComponentStatus(
                  component: AsrRuntimeComponent.whisperRuntime,
                  state: AsrRuntimeComponentState.missing,
                  label: 'whisper',
                  detail: 'missing',
                ),
              ],
              managedRoot: root,
            ),
            probeDuration: (_, _) async => const Duration(seconds: 12),
            runMcpRoundTrip: false,
            log: (_) {},
          );

          final outDir = '${fixture.dir.path}${Platform.pathSeparator}out';
          final report = await runBenchmarkEvaluation(
            flags: {
              'audio': fixture.audioPath,
              'ref': fixture.refPath,
              'settings': fixture.settingsPath,
              'title': 'GapFill Skip Song',
              'out': outDir,
            },
            vocalSeparation: true,
            dependencies: deps,
          );

          expect(report, isNotNull);
          final gapFill = report!['vocalGapFill'] as Map<String, dynamic>;
          expect(gapFill['applied'], isFalse);
          expect(gapFill['skipReason'], 'noEngine');
          expect((report['stageTimings'] as Map)['vocalGapFillMs'], isNull);
          expect((report['stages'] as Map)['afterGapFill'], isNull);
        } finally {
          await fixture.dir.delete(recursive: true);
        }
      },
    );

    // Scenario 8: Gap Fill inserts lines while preserving untouched Raw ASR.
    test(
      '8: Gap Fill inserts recovered lines while preserving untouched rawAsr',
      () async {
        final fixture = await _createBenchmarkFixture(
          referenceLyrics: 'First line here\nRecovered second line\n',
        );
        try {
          final sepProcs = _FakeSeparatorProcesses();
          final rawLine = LyricLine(
            startTime: const Duration(seconds: 1),
            endTime: const Duration(seconds: 3),
            text: 'First line here',
          );
          final insertedLine = LyricLine(
            startTime: const Duration(seconds: 5),
            endTime: const Duration(seconds: 8),
            text: 'Recovered second line',
          );
          final deps = BenchmarkPipelineDependencies(
            createSeparatorRuntime: (_) => _FakeRuntime(),
            createSeparator:
                ({required runtime, required auditor, required statsReader}) =>
                    LocalProjectVocalSeparator(
                      runtime: runtime,
                      auditor: auditor,
                      statsReader: statsReader,
                      startProcess: sepProcs.start,
                    ),
            createLanguageDetector: _FakeLanguageDetector.new,
            createTranscriptionServices: () => (
              service: _RecordingTranscriptionService(
                onTranscribe: (_) => _makeDocWithWords(lines: [rawLine]),
              ),
              sharedQwen: null,
            ),
            createVocalCheck: () => _FakeVocalCheck(
              reportBuilder: (_) => missingSpanCheckReport(fixture.audioPath),
            ),
            createVocalGapFill: (_) => _FakeVocalGapFill(
              onFill: (draft, _) => VocalGapFillResult(
                draft.copyWith(lines: [rawLine, insertedLine]),
                const VocalGapFillReport.applied(
                  engines: [LyricSpanEngine.whisper],
                  spans: [
                    VocalGapFillSpanReport(
                      start: Duration(seconds: 5),
                      end: Duration(seconds: 8),
                      outcome: VocalGapFillOutcome.filled,
                      engine: LyricSpanEngine.whisper,
                      insertedLines: 1,
                    ),
                  ],
                  elapsed: Duration(milliseconds: 45),
                ),
              ),
            ),
            inspectRuntimeStatus: (cfg, root) async =>
                _readyRuntimeStatus(cfg, root),
            probeDuration: (_, _) async => const Duration(seconds: 12),
            runMcpRoundTrip: false,
            log: (_) {},
          );

          final outDir = '${fixture.dir.path}${Platform.pathSeparator}out';
          final report = await runBenchmarkEvaluation(
            flags: {
              'audio': fixture.audioPath,
              'ref': fixture.refPath,
              'settings': fixture.settingsPath,
              'title': 'GapFill Insert Song',
              'out': outDir,
            },
            vocalSeparation: true,
            dependencies: deps,
          );

          expect(report, isNotNull);
          final stages = report!['stages'] as Map<String, dynamic>;
          final raw = stages['rawAsr'] as Map<String, dynamic>;
          final afterGap = stages['afterGapFill'] as Map<String, dynamic>;
          final fin = stages['finalAsr'] as Map<String, dynamic>;

          expect(raw['lineCount'], 1);
          expect(afterGap['lineCount'], 2);
          expect(fin['lineCount'], 2);
          expect(afterGap['cerFolded'], lessThan(raw['cerFolded'] as double));
          expect((report['stageTimings'] as Map)['vocalGapFillMs'], isNotNull);
        } finally {
          await fixture.dir.delete(recursive: true);
        }
      },
    );

    // Scenario 9: SmartLyricLineSplitter participates in final post-processing.
    test(
      '9: SmartLyricLineSplitter splits multi-clause glued line and preserves rawAsr',
      () async {
        final fixture = await _createBenchmarkFixture(
          referenceLyrics:
              'Keep your eyes on the road.\n'
              'Your hands upon the wheel.\n'
              'Going to the roadhouse.\n'
              'Gonna have a real good time.\n',
        );
        try {
          final gluedWords = <LyricWordTiming>[
            const LyricWordTiming(
              text: 'Keep',
              start: Duration(milliseconds: 1000),
              end: Duration(milliseconds: 1300),
            ),
            const LyricWordTiming(
              text: 'your',
              start: Duration(milliseconds: 1350),
              end: Duration(milliseconds: 1600),
            ),
            const LyricWordTiming(
              text: 'eyes',
              start: Duration(milliseconds: 1650),
              end: Duration(milliseconds: 2000),
            ),
            const LyricWordTiming(
              text: 'on',
              start: Duration(milliseconds: 2050),
              end: Duration(milliseconds: 2250),
            ),
            const LyricWordTiming(
              text: 'the',
              start: Duration(milliseconds: 2300),
              end: Duration(milliseconds: 2500),
            ),
            const LyricWordTiming(
              text: 'road.',
              start: Duration(milliseconds: 2550),
              end: Duration(milliseconds: 3000),
            ),
            const LyricWordTiming(
              text: 'Your',
              start: Duration(milliseconds: 3900),
              end: Duration(milliseconds: 4200),
            ),
            const LyricWordTiming(
              text: 'hands',
              start: Duration(milliseconds: 4250),
              end: Duration(milliseconds: 4600),
            ),
            const LyricWordTiming(
              text: 'upon',
              start: Duration(milliseconds: 4650),
              end: Duration(milliseconds: 5000),
            ),
            const LyricWordTiming(
              text: 'the',
              start: Duration(milliseconds: 5050),
              end: Duration(milliseconds: 5250),
            ),
            const LyricWordTiming(
              text: 'wheel.',
              start: Duration(milliseconds: 5300),
              end: Duration(milliseconds: 5900),
            ),
            const LyricWordTiming(
              text: 'Going',
              start: Duration(milliseconds: 7000),
              end: Duration(milliseconds: 7400),
            ),
            const LyricWordTiming(
              text: 'to',
              start: Duration(milliseconds: 7450),
              end: Duration(milliseconds: 7650),
            ),
            const LyricWordTiming(
              text: 'the',
              start: Duration(milliseconds: 7700),
              end: Duration(milliseconds: 7900),
            ),
            const LyricWordTiming(
              text: 'roadhouse.',
              start: Duration(milliseconds: 7950),
              end: Duration(milliseconds: 8800),
            ),
            const LyricWordTiming(
              text: 'Gonna',
              start: Duration(milliseconds: 9800),
              end: Duration(milliseconds: 10200),
            ),
            const LyricWordTiming(
              text: 'have',
              start: Duration(milliseconds: 10250),
              end: Duration(milliseconds: 10600),
            ),
            const LyricWordTiming(
              text: 'a',
              start: Duration(milliseconds: 10650),
              end: Duration(milliseconds: 10800),
            ),
            const LyricWordTiming(
              text: 'real',
              start: Duration(milliseconds: 10850),
              end: Duration(milliseconds: 11200),
            ),
            const LyricWordTiming(
              text: 'good',
              start: Duration(milliseconds: 11250),
              end: Duration(milliseconds: 11600),
            ),
            const LyricWordTiming(
              text: 'time.',
              start: Duration(milliseconds: 11650),
              end: Duration(milliseconds: 12400),
            ),
          ];
          final gluedLine = LyricLine(
            startTime: const Duration(milliseconds: 1000),
            endTime: const Duration(milliseconds: 12400),
            text:
                'Keep your eyes on the road. Your hands upon the wheel. '
                'Going to the roadhouse. Gonna have a real good time.',
            words: gluedWords,
          );

          final deps = BenchmarkPipelineDependencies(
            createLanguageDetector: _FakeLanguageDetector.new,
            createTranscriptionServices: () => (
              service: _RecordingTranscriptionService(
                onTranscribe: (_) => _makeDocWithWords(lines: [gluedLine]),
              ),
              sharedQwen: null,
            ),
            inspectRuntimeStatus: (cfg, root) async =>
                _readyRuntimeStatus(cfg, root),
            probeDuration: (_, _) async => const Duration(seconds: 15),
            runMcpRoundTrip: false,
            log: (_) {},
          );

          final outDir = '${fixture.dir.path}${Platform.pathSeparator}out';
          final report = await runBenchmarkEvaluation(
            flags: {
              'audio': fixture.audioPath,
              'ref': fixture.refPath,
              'settings': fixture.settingsPath,
              'title': 'SmartSplit Song',
              'out': outDir,
            },
            vocalSeparation: false,
            dependencies: deps,
          );

          expect(report, isNotNull);
          final smart = report!['smartLineSplit'] as Map<String, dynamic>;
          expect(smart['executed'], isTrue);
          expect(smart['linesBefore'], 1);
          expect(smart['linesAfter'], greaterThan(1));
          expect(smart['splitLineCount'], 1);
          expect(smart['addedLineCount'], greaterThan(0));
          expect(
            smart['maxLineDurationMsAfter'],
            lessThan(smart['maxLineDurationMsBefore'] as int),
          );

          final stages = report['stages'] as Map<String, dynamic>;
          expect((stages['rawAsr'] as Map)['lineCount'], 1);
          expect(
            (stages['afterSmartSplit'] as Map)['lineCount'],
            smart['linesAfter'],
          );
          expect((stages['finalAsr'] as Map)['lineCount'], smart['linesAfter']);
          expect((stages['finalAsr'] as Map)['cerFolded'], closeTo(0.0, 0.001));
          expect(
            (report['stageTimings'] as Map)['smartLineSplitMs'],
            isNotNull,
          );
        } finally {
          await fixture.dir.delete(recursive: true);
        }
      },
    );

    // Scenario 10: SIGINT cancellation releases processes & resources cleanly.
    test(
      '10: SIGINT cancellation cancels active separator process and releases resources',
      () async {
        final fixture = await _createBenchmarkFixture(
          referenceLyrics: 'Cancel test\n',
        );
        final cancelController = StreamController<void>.broadcast();
        try {
          final sepProcs = _FakeSeparatorProcesses()
            ..hangSeparatorUntilKilled = true;
          final runtime = _FakeRuntime();
          final detector = _FakeLanguageDetector();
          final asr = _RecordingTranscriptionService(
            onTranscribe: (_) => _makeDocWithWords(lines: const []),
          );

          final deps = BenchmarkPipelineDependencies(
            createSeparatorRuntime: (_) => runtime,
            createSeparator:
                ({required runtime, required auditor, required statsReader}) =>
                    LocalProjectVocalSeparator(
                      runtime: runtime,
                      auditor: auditor,
                      statsReader: statsReader,
                      startProcess: sepProcs.start,
                    ),
            createLanguageDetector: () => detector,
            createTranscriptionServices: () => (service: asr, sharedQwen: null),
            inspectRuntimeStatus: (cfg, root) async =>
                _readyRuntimeStatus(cfg, root),
            probeDuration: (_, _) async => const Duration(seconds: 10),
            runMcpRoundTrip: false,
            cancelSignal: cancelController.stream,
            log: (_) {},
          );

          final outDir = '${fixture.dir.path}${Platform.pathSeparator}out';
          final runFuture = runBenchmarkEvaluation(
            flags: {
              'audio': fixture.audioPath,
              'ref': fixture.refPath,
              'settings': fixture.settingsPath,
              'title': 'Cancel Song',
              'out': outDir,
            },
            vocalSeparation: true,
            dependencies: deps,
          );

          for (var i = 0; i < 40 && sepProcs.lastProcess == null; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          cancelController.add(null);

          await runFuture;
          expect(sepProcs.lastProcess?.killed, isTrue);
          expect(runtime.cancels, greaterThan(0));
          expect(detector.cancelled, isTrue);
          expect(asr.cancelled, isTrue);
        } finally {
          await cancelController.close();
          await fixture.dir.delete(recursive: true);
        }
      },
    );

    // Round 3 P1 regression: vocal separation succeeds, but TranscriptSanity
    // triggers production safety-net retry on original mix -> invalid A/B run.
    test(
      '12: vocal separation succeeds then TranscriptSanity retries on original mix -> invalid A/B, null deltas, warning MD, non-zero CLI exit',
      () async {
        final fixture = await _createBenchmarkFixture(
          referenceLyrics:
              'Keep your eyes on the road\nYour hands upon the wheel\n',
        );
        try {
          final sepProcs = _FakeSeparatorProcesses();
          final asr = _RecordingTranscriptionService(
            onTranscribe: (req) {
              // Separated vocal stem produces a credit-like suspect transcript
              // that triggers real TranscriptSanity.creditLikePattern.
              if (req.inputAudioPath.contains('vocals')) {
                return _makeDocWithWords(
                  lines: [
                    LyricLine(
                      startTime: const Duration(seconds: 1),
                      endTime: const Duration(seconds: 3),
                      text: 'Subtitles by Amara.org',
                    ),
                  ],
                );
              }
              return _makeDocWithWords(
                lines: [
                  LyricLine(
                    startTime: const Duration(seconds: 1),
                    endTime: const Duration(seconds: 4),
                    text: 'Keep your eyes on the road',
                  ),
                  LyricLine(
                    startTime: const Duration(seconds: 5),
                    endTime: const Duration(seconds: 8),
                    text: 'Your hands upon the wheel',
                  ),
                ],
              );
            },
          );
          final deps = BenchmarkPipelineDependencies(
            createSeparatorRuntime: (_) => _FakeRuntime(),
            createSeparator:
                ({required runtime, required auditor, required statsReader}) =>
                    LocalProjectVocalSeparator(
                      runtime: runtime,
                      auditor: auditor,
                      statsReader: statsReader,
                      startProcess: sepProcs.start,
                    ),
            createLanguageDetector: _FakeLanguageDetector.new,
            createTranscriptionServices: () => (service: asr, sharedQwen: null),
            createVocalCheck: () => _FakeVocalCheck(
              reportBuilder: (_) => alignedCheckReport(fixture.audioPath),
            ),
            inspectRuntimeStatus: (cfg, root) async =>
                _readyRuntimeStatus(cfg, root),
            probeDuration: (_, _) async => const Duration(seconds: 12),
            runMcpRoundTrip: false,
            log: (_) {},
          );

          final outDir = '${fixture.dir.path}${Platform.pathSeparator}out';
          final cliErrors = <String>[];
          final code = await runAbSongCli(
            flags: {
              'audio': fixture.audioPath,
              'ref': fixture.refPath,
              'settings': fixture.settingsPath,
              'title': 'Mix Retry Song',
              'artist': 'The Doors',
              'out': outDir,
            },
            dependencies: deps,
            logError: cliErrors.add,
          );

          // CLI must exit non-zero and log the invalid A/B reason.
          expect(code, 1);
          expect(cliErrors, isNotEmpty);
          expect(cliErrors.first, contains('A/B run invalid'));

          // ASR invocations: Path A (mix), Path B attempt 1 (vocals), Path B
          // safety-net retry (original mix).
          expect(asr.requests.length, 3);
          expect(asr.requests[0].inputAudioPath, fixture.audioPath);
          expect(asr.requests[1].inputAudioPath, contains('vocals'));
          expect(asr.requests[2].inputAudioPath, fixture.audioPath);

          final abJsonFile = File(
            '$outDir${Platform.pathSeparator}mix_retry_song'
            '${Platform.pathSeparator}mix_retry_song.ab.benchmark.json',
          );
          expect(await abJsonFile.exists(), isTrue);
          final ab =
              jsonDecode(await abJsonFile.readAsString())
                  as Map<String, dynamic>;

          // A/B validity must fail cleanly without falsifying separation status.
          expect(ab['abValid'], isFalse);
          expect(ab['status'], 'invalid_ab_run');
          final reasons = (ab['invalidReasons'] as List).cast<String>();
          expect(reasons, isNotEmpty);
          expect(reasons.join(' '), contains('retriedOnOriginalMix=true'));

          final pathB = ab['pathB'] as Map<String, dynamic>;
          expect(pathB['vocalSeparationSucceeded'], isTrue);
          expect(pathB['actualSeparationProvider'], 'dml');
          expect(pathB['inputAudioKind'], 'mix');
          expect(pathB['retriedOnOriginalMix'], isTrue);
          expect(pathB['mixRetryReason'], 'credit_like_only');
          expect(pathB['status'], 'degraded_mix_retry');

          final diag = ab['validityDiagnostics'] as Map<String, dynamic>;
          expect(diag['pathBVocalSeparationSucceeded'], isTrue);
          expect(diag['pathBEffectiveInputAudioKind'], 'mix');
          expect(diag['pathBUsedSeparatedVocal'], isFalse);
          expect(diag['pathBRetriedOnOriginalMix'], isTrue);
          expect(diag['pathBMixRetryReason'], 'credit_like_only');
          expect(diag['pathBSeparationProvider'], 'dml');

          // Every comparison delta must be null on an invalid A/B run.
          final cmp = ab['comparison'] as Map<String, dynamic>;
          expect(cmp.values.every((v) => v == null), isTrue);

          // Markdown must show explicit Invalid A/B warning and isolate the
          // invalid run from valid vocal-separation rows.
          final mdFile = File(
            '$outDir${Platform.pathSeparator}mix_retry_song'
            '${Platform.pathSeparator}mix_retry_song.ab.md',
          );
          final md = await mdFile.readAsString();
          expect(md, contains('Invalid A/B comparison'));
          expect(
            md,
            contains(
              '## Invalid A/B Runs (Excluded from Vocal Separation Stats)',
            ),
          );
          expect(md, contains('B (Invalid: Mix Retry)'));
          expect(md, isNot(contains('B (Vocal Sep)')));
        } finally {
          await fixture.dir.delete(recursive: true);
        }
      },
    );

    // Round 3 Part 3: unexpected exceptions surface cleanly (never swallowed
    // into a fake report) and cancellation produces no fake A/B report.
    test(
      '13: unexpected Path B exception propagates without writing a fake A/B report',
      () async {
        final fixture = await _createBenchmarkFixture(
          referenceLyrics: 'Keep your eyes on the road\n',
        );
        try {
          final sepProcs = _FakeSeparatorProcesses();
          var callCount = 0;
          final asr = _RecordingTranscriptionService(
            onTranscribe: (_) {
              callCount++;
              if (callCount == 2) {
                throw StateError('Simulated unexpected ASR crash');
              }
              return _makeDocWithWords(
                lines: [
                  LyricLine(
                    startTime: const Duration(seconds: 1),
                    endTime: const Duration(seconds: 4),
                    text: 'Keep your eyes on the road',
                  ),
                ],
              );
            },
          );
          final deps = BenchmarkPipelineDependencies(
            createSeparatorRuntime: (_) => _FakeRuntime(),
            createSeparator:
                ({required runtime, required auditor, required statsReader}) =>
                    LocalProjectVocalSeparator(
                      runtime: runtime,
                      auditor: auditor,
                      statsReader: statsReader,
                      startProcess: sepProcs.start,
                    ),
            createLanguageDetector: _FakeLanguageDetector.new,
            createTranscriptionServices: () => (service: asr, sharedQwen: null),
            createVocalCheck: () => _FakeVocalCheck(
              reportBuilder: (_) => alignedCheckReport(fixture.audioPath),
            ),
            inspectRuntimeStatus: (cfg, root) async =>
                _readyRuntimeStatus(cfg, root),
            probeDuration: (_, _) async => const Duration(seconds: 12),
            runMcpRoundTrip: false,
            log: (_) {},
          );

          final outDir = '${fixture.dir.path}${Platform.pathSeparator}out';
          await expectLater(
            runAbBenchmark(
              flags: {
                'audio': fixture.audioPath,
                'ref': fixture.refPath,
                'settings': fixture.settingsPath,
                'title': 'Crash Song',
                'out': outDir,
              },
              dependencies: deps,
            ),
            throwsA(isA<StateError>()),
          );

          final abJsonFile = File(
            '$outDir${Platform.pathSeparator}crash_song'
            '${Platform.pathSeparator}crash_song.ab.benchmark.json',
          );
          expect(await abJsonFile.exists(), isFalse);
        } finally {
          await fixture.dir.delete(recursive: true);
        }
      },
    );
  });
}
