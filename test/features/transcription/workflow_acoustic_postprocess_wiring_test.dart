import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_metadata.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_metadata_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_path_canonicalizer.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';
import 'package:lyric_forge_ktv/features/project/domain/repositories/project_repository.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/local_project_transcription_workflow.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/wav_postprocess_runner.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/postprocess/transcription_postprocess_pipeline.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/asr_resource_coordinator.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/asr_runtime_manager.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/transcription_profile_resolver.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/transcription_settings_store.dart';

const _config = TranscriptionConfig(
  mode: TranscriptionMode.whisperOnly,
  whisperExecutable: 'whisper',
  modelPath: 'model',
);

ResolvedTranscriptionProfile _profile(TranscriptionConfig config) =>
    ResolvedTranscriptionProfile(
      profile: TranscriptionProfilePreference.custom,
      label: 'test',
      description: 'test',
      hardware: const TranscriptionHardwareInfo(
        operatingSystem: 'windows',
        architecture: 'x86_64',
      ),
      config: config,
    );

/// Writes a valid 16-bit mono PCM WAV file with vocal-like sine energy between
/// [activeStartSec] and [activeEndSec].
Future<File> _writeTestWav(
  String path, {
  int sampleRate = 16000,
  double durationSec = 4.0,
  double activeStartSec = 0.8,
  double activeEndSec = 3.2,
}) async {
  final numSamples = (sampleRate * durationSec).round();
  final dataBytes = numSamples * 2;
  final byteData = ByteData(44 + dataBytes);

  void writeAscii(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      byteData.setUint8(offset + i, text.codeUnitAt(i));
    }
  }

  writeAscii(0, 'RIFF');
  byteData.setUint32(4, 36 + dataBytes, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  byteData.setUint32(16, 16, Endian.little); // PCM chunk size
  byteData.setUint16(20, 1, Endian.little); // PCM format
  byteData.setUint16(22, 1, Endian.little); // mono
  byteData.setUint32(24, sampleRate, Endian.little);
  byteData.setUint32(28, sampleRate * 2, Endian.little); // byte rate
  byteData.setUint16(32, 2, Endian.little); // block align
  byteData.setUint16(34, 16, Endian.little); // bits per sample
  writeAscii(36, 'data');
  byteData.setUint32(40, dataBytes, Endian.little);

  for (var i = 0; i < numSamples; i++) {
    final t = i / sampleRate;
    final sample = (t >= activeStartSec && t <= activeEndSec)
        ? (math.sin(2 * math.pi * 440.0 * t) * 14000).round()
        : 0;
    byteData.setInt16(44 + i * 2, sample, Endian.little);
  }

  final file = File(path);
  await file.writeAsBytes(byteData.buffer.asUint8List(), flush: true);
  return file;
}

class _Repository implements ProjectRepository {
  _Repository(this.project);
  ProjectManifest project;

  @override
  Future<ProjectManifest?> getProjectById(String id) async => project;

  @override
  Future<ProjectManifest> updateProject(ProjectManifest value) async {
    project = value.copyWith(revision: project.revision + 1);
    return project;
  }

  @override
  Future<ProjectManifest> updateProjectIfUnchanged(
    ProjectManifest value, {
    required int expectedRevision,
  }) async {
    if (project.revision != expectedRevision) {
      throw ProjectUpdateConflictException(currentProject: project);
    }
    return updateProject(value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Service implements TranscriptionService {
  _Service(this.normalizedAudioPath);
  final String normalizedAudioPath;
  final _progress = StreamController<TranscriptionProgress>.broadcast();

  @override
  Future<TranscriptionResult> transcribe(TranscriptionRequest request) async {
    return TranscriptionResult(
      lyrics: const LyricDocument(
        language: 'en',
        lines: [
          LyricLine(
            text: 'Keep your eyes on the road',
            startTime: Duration(milliseconds: 500),
            endTime: Duration(milliseconds: 3000),
          ),
        ],
      ),
      normalizedAudioPath: normalizedAudioPath,
      rawJsonPath: 'raw.json',
      detectedLanguage: 'en',
    );
  }

  @override
  late final Stream<TranscriptionProgress> progressStream = _progress.stream;

  @override
  bool get isRunning => false;

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() async {
    await _progress.close();
  }
}

class _Settings implements TranscriptionSettingsStore {
  @override
  Future<TranscriptionConfig?> load() async => _config;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Resolver implements TranscriptionProfileResolver {
  @override
  Future<ResolvedTranscriptionProfile> resolve(
    TranscriptionConfig config,
  ) async => _profile(config);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Runtime implements AsrRuntimeManager {
  @override
  Future<TranscriptionConfig> repair(TranscriptionConfig config) async =>
      config;
  @override
  Future<AsrRuntimeStatus> inspect(TranscriptionConfig config) async =>
      AsrRuntimeStatus(
        profile: _profile(config),
        components: const [],
        managedRoot: '',
      );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedMetadata implements LocalMediaMetadataRepository {
  @override
  Future<LocalMediaMetadata?> getForAudio(String audioPath) async => null;

  @override
  Future<LocalMediaMetadata> save(LocalMediaMetadata metadata) async =>
      metadata;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedPlayback implements PlaybackSessionService {
  @override
  PlaybackSessionState get currentState => const PlaybackSessionState();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedCanonicalizer implements AudioPathCanonicalizer {
  @override
  String canonicalize(String path) => path;
}

class _SpyPostprocessor extends WavPostprocessRunner {
  _SpyPostprocessor({this.throwError = false});

  final bool throwError;
  int calls = 0;
  String? lastWavPath;

  @override
  Future<WavPostprocessRunResult> run({
    required LyricDocument document,
    String? vocalWavPath,
    PostprocessPipelineConfig config = const PostprocessPipelineConfig(),
    Duration? audioDuration,
    bool runInIsolate = false,
  }) async {
    calls++;
    lastWavPath = vocalWavPath;
    if (throwError) {
      throw StateError('simulated acoustic postprocess crash');
    }
    final modified = document.copyWith(
      lines: [
        for (final line in document.lines)
          line.copyWith(text: '${line.text} [postprocessed]'),
      ],
    );
    return WavPostprocessRunResult(
      output: TranscriptionPostprocessPipeline(
        config: config,
      ).process(document: modified, audioDuration: audioDuration),
      usedVocalWav: true,
      wavReadElapsed: const Duration(milliseconds: 5),
      envelopeWarning: null,
    );
  }
}

void main() {
  group('PR #577 production wiring: LocalProjectTranscriptionWorkflow', () {
    test(
      'invokes acousticPostprocessor, applies processed lyrics, and records metadata',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'workflow_postprocess_spy_',
        );
        addTearDown(() => dir.delete(recursive: true));
        final wav = await _writeTestWav(
          '${dir.path}${Platform.pathSeparator}song.wav',
        );
        final now = DateTime(2026);
        final repo = _Repository(
          ProjectManifest(
            id: 'p1',
            name: 'Roadhouse',
            createdAt: now,
            updatedAt: now,
            audioAsset: AudioAsset(
              originalPath: wav.path,
              format: 'wav',
              duration: const Duration(seconds: 4),
            ),
            projectDirectory: dir.path,
          ),
        );
        final spy = _SpyPostprocessor();
        final workflow = LocalProjectTranscriptionWorkflow(
          projectRepository: repo,
          transcriptionService: _Service(wav.path),
          settingsStore: _Settings(),
          profileResolver: _Resolver(),
          runtimeManager: _Runtime(),
          resources: AsrResourceCoordinator(),
          mediaMetadataRepository: _UnusedMetadata(),
          playbackSession: _UnusedPlayback(),
          pathCanonicalizer: _UnusedCanonicalizer(),
          acousticPostprocessor: spy,
        );

        await workflow.transcribeProject('p1');
        final saved = repo.project;
        expect(spy.calls, 1);
        expect(spy.lastWavPath, wav.path);
        expect(
          saved.lyricDocument!.lines.single.text,
          contains('[postprocessed]'),
        );
        final txMeta = saved.metadata['transcription'] as Map<String, dynamic>;
        final postMeta = txMeta['acousticPostprocess'] as Map<String, dynamic>;
        expect(postMeta['usedVocalWav'], isTrue);
      },
    );

    test(
      'isolates acousticPostprocessor failures without aborting transcription',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'workflow_postprocess_err_',
        );
        addTearDown(() => dir.delete(recursive: true));
        final wav = await _writeTestWav(
          '${dir.path}${Platform.pathSeparator}song.wav',
        );
        final now = DateTime(2026);
        final repo = _Repository(
          ProjectManifest(
            id: 'p2',
            name: 'Roadhouse',
            createdAt: now,
            updatedAt: now,
            audioAsset: AudioAsset(
              originalPath: wav.path,
              format: 'wav',
              duration: const Duration(seconds: 4),
            ),
            projectDirectory: dir.path,
          ),
        );
        final spy = _SpyPostprocessor(throwError: true);
        final workflow = LocalProjectTranscriptionWorkflow(
          projectRepository: repo,
          transcriptionService: _Service(wav.path),
          settingsStore: _Settings(),
          profileResolver: _Resolver(),
          runtimeManager: _Runtime(),
          resources: AsrResourceCoordinator(),
          mediaMetadataRepository: _UnusedMetadata(),
          playbackSession: _UnusedPlayback(),
          pathCanonicalizer: _UnusedCanonicalizer(),
          acousticPostprocessor: spy,
        );

        await workflow.transcribeProject('p2');
        final saved = repo.project;
        expect(spy.calls, 1);
        expect(
          saved.lyricDocument!.lines.single.text,
          'Keep your eyes on the road',
        );
        final txMeta = saved.metadata['transcription'] as Map<String, dynamic>;
        expect(txMeta.containsKey('acousticPostprocess'), isFalse);
      },
    );

    test(
      'runs real WavPostprocessRunner end-to-end against a 16-bit PCM WAV file',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'workflow_postprocess_real_',
        );
        addTearDown(() => dir.delete(recursive: true));
        final wav = await _writeTestWav(
          '${dir.path}${Platform.pathSeparator}normalized.wav',
          activeStartSec: 0.8,
          activeEndSec: 3.2,
        );
        final now = DateTime(2026);
        final repo = _Repository(
          ProjectManifest(
            id: 'p3',
            name: 'Roadhouse',
            createdAt: now,
            updatedAt: now,
            audioAsset: AudioAsset(
              originalPath: wav.path,
              format: 'wav',
              duration: const Duration(seconds: 4),
            ),
            projectDirectory: dir.path,
          ),
        );
        final workflow = LocalProjectTranscriptionWorkflow(
          projectRepository: repo,
          transcriptionService: _Service(wav.path),
          settingsStore: _Settings(),
          profileResolver: _Resolver(),
          runtimeManager: _Runtime(),
          resources: AsrResourceCoordinator(),
          mediaMetadataRepository: _UnusedMetadata(),
          playbackSession: _UnusedPlayback(),
          pathCanonicalizer: _UnusedCanonicalizer(),
          acousticPostprocessor: const WavPostprocessRunner(),
        );

        await workflow.transcribeProject('p3');
        final saved = repo.project;
        expect(saved.lyricDocument!.lines, isNotEmpty);
        final txMeta = saved.metadata['transcription'] as Map<String, dynamic>;
        final postMeta = txMeta['acousticPostprocess'] as Map<String, dynamic>;
        expect(postMeta['usedVocalWav'], isTrue);
        expect(postMeta['pipeline'], isA<Map<String, dynamic>>());
      },
    );
  });
}
