import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/local_project_vocal_separator.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/separator_manifest.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/vocal_separator_runtime.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_separation_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/project_vocal_separator.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/vocal_separation_planner.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/vocal_stem_auditor.dart';

import '../vocal_check/wav_fixture.dart';

const _revision = 'htdemucs-ft-vocals-onnx-v1';
const _config = TranscriptionConfig(
  whisperExecutable: 'whisper',
  modelPath: 'model',
  ffmpegExecutable: 'ffmpeg',
);

const _manifest = SeparatorManifest(
  separatorRevision: _revision,
  platform: 'windows-x64',
  executable: 'bin/lyricforge-separator.exe',
  modelFile: 'models/htdemucs_ft_vocals.onnx',
  modelBytes: 1,
  modelSha256:
      'aa11bb22cc33dd44ee55ff6600778899aa11bb22cc33dd44ee55ff6600778899',
  vocalsIndex: 3,
  providers: ['dml', 'cpu'],
);

class _Runtime implements VocalSeparatorRuntime {
  @override
  String get separatorRevision => _revision;

  @override
  bool get supportsCurrentPlatform => true;

  @override
  Future<VocalSeparatorInstallation?> inspect() async => null;

  @override
  Future<VocalSeparatorInstallation> ensureInstalled({
    String proxy = '',
    void Function(double fraction, String message)? onProgress,
  }) async {
    return const VocalSeparatorInstallation(
      root: '/opt/separator',
      manifest: _manifest,
    );
  }

  @override
  void cancel() {}
}

class _FakeProcess implements Process {
  final _stdout = StreamController<List<int>>();
  final _stderr = StreamController<List<int>>();
  final _exit = Completer<int>();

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
  int get pid => 4242;
  @override
  IOSink get stdin => throw UnsupportedError('stdin is not used');
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    finish(-1);
    return true;
  }
}

/// Samples of a synthetic two-second stereo file at 8 kHz: a tone wherever
/// someone "sings", near-silence otherwise. [amplitude] controls the loud
/// stretches; an anti-phase flag inverts the right channel.
Int16List songSamples({double amplitude = 0.5}) {
  const rate = 8000;
  const seconds = 2;
  final samples = Int16List(rate * seconds * 2);
  for (var i = 0; i < rate * seconds; i++) {
    final time = i / rate;
    final singing = time >= 0.2 && time < 1.8;
    final value = singing
        ? amplitude * math.sin(2 * math.pi * 220 * time)
        : 0.0002 * math.sin(2 * math.pi * 50 * time);
    final quantized = (value * 32767).round();
    samples[i * 2] = quantized;
    samples[i * 2 + 1] = quantized;
  }
  return samples;
}

Int16List silentSamples() {
  return Int16List(8000 * 2 * 2);
}

typedef Behaviour = Future<void> Function(List<String> args, _FakeProcess p);

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('stem-audit-');
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  Future<ProjectManifest> project() async {
    final song = File('${root.path}/source.flac');
    await song.writeAsBytes(List<int>.filled(2000, 7));
    final now = DateTime.utc(2026, 12, 9);
    return ProjectManifest(
      id: 'p',
      name: 'Song',
      createdAt: now,
      updatedAt: now,
      audioAsset: AudioAsset(
        originalPath: song.path,
        format: 'flac',
        metadata: const {'title': 'Song'},
      ),
      projectDirectory: root.path,
    );
  }

  Future<ProjectVocalSeparation> run({
    required Behaviour separate,
    VocalStemAuditor? auditor,
  }) async {
    final behaviours = <String, Behaviour>{
      'convert': (arguments, process) async {
        await File(
          arguments.last,
        ).writeAsBytes(wavBytes(songSamples(), sampleRate: 8000, channels: 2));
        process.finish(0);
      },
      'separate': separate,
    };
    final separator = LocalProjectVocalSeparator(
      runtime: _Runtime(),
      startProcess: (executable, arguments) async {
        final process = _FakeProcess();
        final behaviour = arguments.contains('--model')
            ? behaviours['separate']!
            : behaviours['convert']!;
        scheduleMicrotask(() => unawaited(behaviour(arguments, process)));
        return process;
      },
      now: () => DateTime.utc(2026, 12, 9, 12),
      auditor: auditor,
    );
    return separator.separate(
      await project(),
      config: _config,
      workDirectory: '${root.path}/stems',
      onProgress: (_) {},
    );
  }

  void writeStems(List<String> arguments, {double vocalAmplitude = 0.2}) {
    final output = arguments[arguments.indexOf('--output-dir') + 1];
    final vocals = songSamples(amplitude: vocalAmplitude);
    File(
      '$output/vocals.wav',
    ).writeAsBytesSync(wavBytes(vocals, sampleRate: 8000, channels: 2));
    final accompaniment = songSamples(amplitude: 0.3);
    File(
      '$output/accompaniment.wav',
    ).writeAsBytesSync(wavBytes(accompaniment, sampleRate: 8000, channels: 2));
  }

  List<String> doneLines({bool includeStats = true}) => [
    'LF_STAGE load-model',
    'LF_PROVIDER dml',
    'LF_STAGE separate',
    'LF_PROGRESS 1.0000',
    'LF_STAGE write',
    if (includeStats)
      'LF_STATS mix_rms=0.2 vocals_rms=0.08 accompaniment_rms=0.15 seconds=2',
    'LF_DONE vocals=x accompaniment=y',
  ];

  test('healthy stems pass the measured audit', () async {
    final result = await run(
      auditor: const VocalStemAuditor(),
      separate: (arguments, process) async {
        writeStems(arguments);
        for (final line in doneLines()) {
          process.emit(line);
        }
        process.finish(0);
      },
    );
    expect(result.outcome.status, VocalSeparationStatus.separated);
  });

  test('a silent stem is caught without LF_STATS', () async {
    // The historical gap: stdout loss removed the only silence check and a
    // broken stem sailed into ASR. The audit reads the written file.
    final result = await run(
      auditor: const VocalStemAuditor(),
      separate: (arguments, process) async {
        final output = arguments[arguments.indexOf('--output-dir') + 1];
        File('$output/vocals.wav').writeAsBytesSync(
          wavBytes(silentSamples(), sampleRate: 8000, channels: 2),
        );
        File('$output/accompaniment.wav').writeAsBytesSync(
          wavBytes(songSamples(amplitude: 0.3), sampleRate: 8000, channels: 2),
        );
        for (final line in doneLines(includeStats: false)) {
          process.emit(line);
        }
        process.finish(0);
      },
    );
    expect(result.outcome.status, VocalSeparationStatus.failed);
    expect(result.outcome.failure, VocalSeparationFailure.silentStem);
  });

  test('an unmeasurable stem is invalid output, not a lucky pass', () async {
    final result = await run(
      auditor: const VocalStemAuditor(),
      separate: (arguments, process) async {
        final output = arguments[arguments.indexOf('--output-dir') + 1];
        File('$output/vocals.wav').writeAsBytesSync(List<int>.filled(500, 2));
        for (final line in doneLines(includeStats: false)) {
          process.emit(line);
        }
        process.finish(0);
      },
    );
    expect(result.outcome.status, VocalSeparationStatus.failed);
    expect(result.outcome.failure, VocalSeparationFailure.invalidOutput);
    expect(result.outcome.detail, 'vocals.wav cannot be measured');
  });

  test('without an auditor the legacy acceptance path is unchanged', () async {
    final result = await run(
      auditor: null,
      separate: (arguments, process) async {
        final output = arguments[arguments.indexOf('--output-dir') + 1];
        File('$output/vocals.wav').writeAsBytesSync(List<int>.filled(500, 2));
        for (final line in doneLines(includeStats: false)) {
          process.emit(line);
        }
        process.finish(0);
      },
    );
    expect(result.outcome.status, VocalSeparationStatus.separated);
  });

  test('saturated dml output retries once on cpu and succeeds', () async {
    final providers = <String>[];
    final result = await run(
      auditor: const VocalStemAuditor(),
      separate: (arguments, process) async {
        final provider = arguments[arguments.indexOf('--provider') + 1];
        providers.add(provider);
        final output = arguments[arguments.indexOf('--output-dir') + 1];
        if (providers.length == 1) {
          // Simulate brick-wall clipped DirectML static (RMS ≈ 1.0, Peak ≈ 1.0).
          final brick = Int16List.fromList(
            List<int>.filled(8000 * 2 * 2, 32767),
          );
          File(
            '$output/vocals.wav',
          ).writeAsBytesSync(wavBytes(brick, sampleRate: 8000, channels: 2));
          process.emit(
            'LF_STAGE {"stage":"separate","label":"Separating","provider":"dml"}',
          );
          process.emit('LF_DONE {"elapsed_ms":12,"provider":"dml"}');
        } else {
          writeStems(arguments, vocalAmplitude: 0.25);
          process.emit(
            'LF_STAGE {"stage":"separate","label":"Separating","provider":"cpu"}',
          );
          process.emit('LF_DONE {"elapsed_ms":15,"provider":"cpu"}');
        }
        process.finish(0);
      },
    );
    expect(providers, ['auto', 'cpu']);
    expect(result.outcome.status, VocalSeparationStatus.separated);
    expect(result.outcome.provider, 'cpu');
  });

  test('reused saturated vocals.wav is rejected and re-separated', () async {
    final song = File('${root.path}/source.flac');
    await song.writeAsBytes(List<int>.filled(2000, 7));
    final badStem = File('${root.path}/old_vocals.wav');
    final brick = Int16List.fromList(List<int>.filled(8000 * 2 * 2, 32767));
    await badStem.writeAsBytes(wavBytes(brick, sampleRate: 8000, channels: 2));
    final facts = VocalSeparationFacts(
      sourceExists: true,
      sourceBytes: 2000,
      sourceModified: song.lastModifiedSync(),
      vocalFileExists: true,
      accompanimentFileExists: false,
    );
    final manifest = ProjectManifest(
      id: 'p-reuse',
      name: 'Roadhouse',
      createdAt: DateTime.utc(2026, 12, 9),
      updatedAt: DateTime.utc(2026, 12, 9),
      audioAsset: AudioAsset(
        originalPath: song.path,
        vocalPath: badStem.path,
        format: 'flac',
        metadata: {
          VocalStemMarker.metadataKey: VocalStemMarker(
            separatorRevision: _revision,
            sourceFingerprint: VocalSeparationPlanner.fingerprintOf(
              song.path,
              facts,
            ),
            vocalPath: badStem.path,
            provider: 'dml',
            generatedAt: DateTime.utc(2026, 12, 9),
          ).toJson(),
        },
      ),
      projectDirectory: root.path,
    );

    var separateCalls = 0;
    final separator = LocalProjectVocalSeparator(
      runtime: _Runtime(),
      auditor: const VocalStemAuditor(),
      now: () => DateTime.utc(2026, 12, 22, 18),
      startProcess: (executable, arguments) async {
        final process = _FakeProcess();
        scheduleMicrotask(() async {
          if (arguments.contains('--model')) {
            separateCalls++;
            writeStems(arguments, vocalAmplitude: 0.25);
            for (final line in doneLines(includeStats: false)) {
              process.emit(line);
            }
          } else {
            await File(arguments.last).writeAsBytes(
              wavBytes(songSamples(), sampleRate: 8000, channels: 2),
            );
          }
          process.finish(0);
        });
        return process;
      },
    );

    final outcome = await separator.separate(
      manifest,
      config: _config,
      workDirectory: '${root.path}/stems',
      onProgress: (_) {},
    );
    expect(separateCalls, 1);
    expect(outcome.outcome.status, VocalSeparationStatus.separated);
    expect(outcome.outcome.vocalPath, isNot(badStem.path));
  });
}
