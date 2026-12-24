import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/asr_engine_run_record.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_separation_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/vocal_stem_auditor.dart';

import '../../tool/lyric_benchmark_pipeline.dart';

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

  group('BenchmarkStageTimings', () {
    test('keeps unexecuted stages null instead of zero', () {
      const timings = BenchmarkStageTimings(
        qwenAsrMs: 12000,
        whisperAsrMs: 18500,
        postProcessingMs: 4,
        totalElapsedMs: 32000,
      );
      final json = timings.toJson();
      expect(json['vocalSeparationMs'], isNull);
      expect(json['vocalStemAuditMs'], isNull);
      expect(json['languageDetectionMs'], isNull);
      expect(json['vocalCheckMs'], isNull);
      expect(json['vocalGapFillMs'], isNull);
      expect(json['qwenAsrMs'], 12000);
      expect(json['whisperAsrMs'], 18500);
      expect(json['postProcessingMs'], 4);
      expect(json['totalElapsedMs'], 32000);
    });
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

    test('isolates A/B path subdirectories cleanly', () {
      final pathA = BenchmarkCacheLayout.forRun(
        outDir: 'bench_out',
        slug: 'moonlight_drive',
        vocalSeparation: false,
        customSubdir: 'path_a_mix',
      );
      final pathB = BenchmarkCacheLayout.forRun(
        outDir: 'bench_out',
        slug: 'moonlight_drive',
        vocalSeparation: true,
        customSubdir: 'path_b_vocal_separated',
      );

      expect(pathA.runDir, endsWith('path_a_mix'));
      expect(pathB.runDir, endsWith('path_b_vocal_separated'));
      expect(pathA.rawAsrPath, isNot(pathB.rawAsrPath));
      expect(pathA.stemsDir, isNull);
      expect(pathB.stemsDir, isNotNull);
    });
  });

  group('TimingVocalStemAuditor', () {
    test('reports null elapsedMs until invoked and delegates decisions', () {
      final auditor = TimingVocalStemAuditor();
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
      expect(auditor.elapsedMs, isNotNull);
      expect(auditor.lastReport, same(report));
    });
  });

  group('AsrEngineTelemetry', () {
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

    test('captures both engines when dual-engine fusion completes', () {
      final telemetry = AsrEngineTelemetry.fromDocumentMetadata({
        AsrEngineRunRecord.metadataKey: [
          const AsrEngineRunRecord(
            engine: 'qwen3-asr',
            status: AsrEngineRunStatus.completed,
            elapsedMs: 9100,
            producedValidResult: true,
            participatedInFusion: true,
          ).toJson(),
          const AsrEngineRunRecord(
            engine: 'whisper',
            status: AsrEngineRunStatus.completed,
            elapsedMs: 15400,
            producedValidResult: true,
            participatedInFusion: true,
          ).toJson(),
        ],
      });

      expect(telemetry.qwenAsrMs, 9100);
      expect(telemetry.whisperAsrMs, 15400);
      expect(telemetry.actualAsrEngines, ['qwen3-asr', 'whisper']);
    });
  });

  group('BenchmarkTokenDiff', () {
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
    test('computes deltas and renders complete A/B table', () {
      Map<String, dynamic> fakeRun({
        required String inputKind,
        required String? provider,
        required double rawCer,
        required double finalCer,
        required int lines,
        required int missing,
        required int extra,
        required int? sepMs,
        required int asrMs,
        required int totalMs,
      }) => {
        'inputAudioKind': inputKind,
        'actualSeparationProvider': provider,
        'actualAsrEngines': ['qwen3-asr', 'whisper'],
        'asrElapsedMs': asrMs,
        'totalElapsedMs': totalMs,
        'stageTimings': {'vocalSeparationMs': sepMs, 'totalElapsedMs': totalMs},
        'cache': {'vocalStemCacheHit': false, 'asrCacheHit': false},
        'stages': {
          'rawAsr': {
            'cerFolded': rawCer,
            'wer': rawCer * 1.5,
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

      final ab = buildAbComparisonReport(
        title: 'Roadhouse Blues',
        artist: 'The Doors',
        language: 'en',
        audioPath: 'roadhouse.mp3',
        audioSha256: 'abc',
        audioDuration: const Duration(minutes: 4, seconds: 4),
        referencePath: 'roadhouse.txt',
        pathA: fakeRun(
          inputKind: 'mix',
          provider: null,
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
    });
  });
}
