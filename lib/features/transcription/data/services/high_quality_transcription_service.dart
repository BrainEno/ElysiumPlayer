import 'dart:async';
import 'dart:io';

import '../../../lyrics/domain/models/secondary_only_suggestion.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../domain/models/independent_asr_evidence.dart';
import '../../domain/models/fusion_timing_evidence.dart';
import '../../domain/models/asr_engine_run_record.dart';
import '../../domain/models/stereo_downmix.dart';
import '../../domain/models/transcription_degradation.dart';
import '../../domain/models/transcription_model_identity.dart';
import '../../domain/models/transcription_models.dart';
import '../../domain/services/transcription_service.dart';
import '../../domain/services/whisper_loop_arbiter.dart';
import 'asr_audio_normalization.dart';
import 'asr_evidence_audio_verifier.dart';
import 'asr_stereo_downmix_probe.dart';
import 'asr_text_comparison.dart';
import 'asr_process_supervisor.dart';
import 'whisper_cpp_transcription_service.dart'
    show kWhisperDecodingMetadataKey, kWhisperLoopRecoveryMetadataKey;

class HighQualityTranscriptionService implements TranscriptionService {
  // Surface borderline ASR disagreements for human review; never auto-apply
  // on this threshold alone.
  static const double _reviewDisagreementThreshold = 0.80;
  static const _textComparison = AsrTextComparison();
  static const _loopArbiter = WhisperLoopArbiter();

  /// Metadata key for what the fusion step did with Whisper loops.
  static const String whisperLoopArbitrationKey = 'whisperLoopArbitration';

  /// Review priority of a row a Whisper loop decision touched: above every
  /// ordinary disagreement, because a loop is the error users notice first.
  static const int _loopReviewPriority = 1000;

  final TranscriptionService primary;
  final TranscriptionService fallback;

  final StreamController<TranscriptionProgress> _progressController =
      StreamController<TranscriptionProgress>.broadcast();

  bool _running = false;
  bool _cancelRequested = false;
  Process? _sharedNormalizationProcess;
  final AsrProcessSupervisor _processSupervisor;
  final Future<Duration> Function(String inputPath) _sharedAudioTimeoutForFile;

  /// Injectable so orchestration tests can verify the shared-input contract
  /// without depending on an installed FFmpeg executable.
  final Future<String> Function(TranscriptionRequest request)?
  sharedAudioPreparer;

  /// Measures the source's channel relationship and steers the stereo-to-mono
  /// downmix away from phase cancellation. Null keeps the historical `-ac 1`
  /// average unconditionally (tests, and callers that pin their own policy).
  final AsrStereoDownmixProbe? downmixProbe;

  /// What the last shared-input build decided, for result metadata.
  StereoDownmixDecision? _sharedDownmixDecision;

  /// Per-engine run evidence of the latest [transcribe] call, written from
  /// the real call lifecycle — never inferred from `generatedBy`.
  AsrEngineRunRecorder _runs = AsrEngineRunRecorder();

  /// Engines already released during the current call (release is
  /// idempotent, but the unload time is only recorded once).
  final Set<String> _releasedEngines = <String>{};

  /// Snapshot of what each engine actually did during the latest call.
  List<AsrEngineRunRecord> get lastEngineRuns => _runs.build();

  HighQualityTranscriptionService({
    required this.primary,
    required this.fallback,
    this.sharedAudioPreparer,
    this.downmixProbe,
    AsrProcessSupervisor? processSupervisor,
    Future<Duration> Function(String inputPath)? sharedAudioTimeoutForFile,
  }) : _processSupervisor = processSupervisor ?? AsrProcessSupervisor(),
       _sharedAudioTimeoutForFile =
           sharedAudioTimeoutForFile ??
           AsrProcessTimeoutPolicy.ffmpegPreprocessingForFile;

  @override
  Stream<TranscriptionProgress> get progressStream =>
      _progressController.stream;

  @override
  bool get isRunning => _running;

  @override
  Future<TranscriptionResult> transcribe(TranscriptionRequest request) async {
    _runs = AsrEngineRunRecorder();
    _releasedEngines.clear();
    try {
      final result = await _transcribeInner(request);
      // Serial residency: every model a task loaded is released before the
      // result is published, so no runtime survives the task that needed it.
      await _releaseEngine(primary);
      await _releaseEngine(fallback);
      return _withEngineRunEvidence(result);
    } finally {
      await _releaseEngine(primary);
      await _releaseEngine(fallback);
    }
  }

  /// Attaches the per-engine run ledger to the returned document so report
  /// layers read real lifecycle evidence instead of inferring engine status
  /// from `generatedBy`.
  TranscriptionResult _withEngineRunEvidence(TranscriptionResult result) {
    final lyrics = result.lyrics;
    return TranscriptionResult(
      lyrics: lyrics.copyWith(
        metadata: {
          ...lyrics.metadata,
          AsrEngineRunRecord.metadataKey: _runs.toJson(),
        },
      ),
      normalizedAudioPath: result.normalizedAudioPath,
      rawJsonPath: result.rawJsonPath,
      detectedLanguage: result.detectedLanguage,
    );
  }

  /// Releases one engine's resident runtime memory, recording the unload
  /// time once. Serial residency: call this BEFORE the other engine loads.
  Future<void> _releaseEngine(TranscriptionService engine) async {
    final engineId = _engineId(engine);
    if (!_releasedEngines.add(engineId)) return;
    if (engine is! AsrEngineRuntimeControl) return;
    final control = engine as AsrEngineRuntimeControl;
    final stopwatch = Stopwatch()..start();
    await control.releaseEngineResources();
    stopwatch.stop();
    _runs.noteRelease(engineId, stopwatch.elapsedMilliseconds);
  }

  /// Runs one engine under the run ledger: what actually started, finished,
  /// failed and how long it took, all from the real call lifecycle.
  Future<TranscriptionResult> _runEngine(
    TranscriptionService engine,
    String role,
    TranscriptionRequest request,
  ) async {
    final engineId = _engineId(engine);
    _runs.markStarted(engineId);
    _runs.noteDetail(engineId, role);
    try {
      final result = await engine.transcribe(request);
      _noteLoad(engineId, engine);
      _runs.markCompleted(
        engineId,
        producedValidResult: result.lyrics.lines.isNotEmpty,
        exitCode: _exitCodeOf(engine),
      );
      return result;
    } on Object catch (error) {
      _noteLoad(engineId, engine);
      _runs.markFailed(
        engineId,
        detail: error.toString(),
        exitCode: _exitCodeOf(engine),
      );
      rethrow;
    }
  }

  static String _engineId(TranscriptionService engine) {
    if (engine is AsrEngineRuntimeControl) {
      return (engine as AsrEngineRuntimeControl).engineName;
    }
    // Engines without the runtime-control surface (test doubles) still get
    // distinct ledger identities so two instances of one class never share
    // (and corrupt) each other's lifecycle evidence.
    return '${engine.runtimeType}#${identityHashCode(engine)}';
  }

  int? _exitCodeOf(TranscriptionService engine) {
    if (engine is AsrEngineRuntimeControl) {
      return (engine as AsrEngineRuntimeControl).lastProcessExitCode;
    }
    return null;
  }

  /// Records how long the engine's most recent cold load took, so per-task
  /// reload cost is measurable instead of anecdotal.
  void _noteLoad(String engineId, TranscriptionService engine) {
    if (engine is AsrEngineRuntimeControl) {
      final loadMs = (engine as AsrEngineRuntimeControl).lastLoadMs;
      if (loadMs != null) {
        _runs.noteLoad(engineId, loadMs);
      }
    }
  }

  Future<TranscriptionResult> _transcribeInner(
    TranscriptionRequest request,
  ) async {
    if (_running) {
      throw const TranscriptionException('已有歌词识别任务正在运行');
    }

    _running = true;
    _cancelRequested = false;
    _sharedDownmixDecision = null;

    try {
      // Whisper is the baseline every mode depends on. Without it there is
      // nothing to run and nothing to degrade to.
      if (!request.config.isWhisperConfigured) {
        throw const TranscriptionException.environment(
          '尚未配置 Whisper 本地识别引擎与模型，无法识别歌词',
        );
      }

      if (request.config.mode == TranscriptionMode.whisperOnly) {
        _runs.markSkipped(
          _engineId(primary),
          reason: 'engine order whisperOnly; primary not invoked',
        );
        final result = await _runWhisperOnly(request);
        _throwIfCancelled();
        if (!result.lyrics.metadata.containsKey(
              IndependentAsrEvidence.metadataKey,
            ) &&
            !result.lyrics.metadata.containsKey(
              FusionTimingEvidence.metadataKey,
            )) {
          return result;
        }
        return TranscriptionResult(
          lyrics: result.lyrics.copyWith(
            metadata: _withoutIndependentEvidence(result.lyrics.metadata),
          ),
          normalizedAudioPath: result.normalizedAudioPath,
          rawJsonPath: result.rawJsonPath,
          detectedLanguage: result.detectedLanguage,
        );
      }

      // Highest quality is a capability request: the second engine is optional
      // and its absence degrades the run instead of failing it.
      if (!request.config.isQwenConfigured) {
        _runs.markSkipped(_engineId(primary), reason: 'qwen not configured');
        return await _runDegradedToWhisper(
          request,
          reason: TranscriptionDegradationReason.qwenNotConfigured,
          detail: '未配置 Qwen3-ASR / ForcedAligner，已用 Whisper large-v3 单引擎识别',
        );
      }

      // A caller-supplied normalized WAV is not necessarily derived from the
      // source path, so it cannot establish provenance for that source.
      final initialSourceHash =
          request.normalizedInputAudioPath == null &&
              sharedAudioPreparer == null
          ? await _tryHashSource(request.inputAudioPath)
          : null;
      _throwIfCancelled();
      final sharedNormalizedPath =
          request.normalizedInputAudioPath ??
          await (sharedAudioPreparer ?? _prepareSharedAudio)(request);
      final initialNormalizedHash = initialSourceHash == null
          ? null
          : await _tryHashSource(sharedNormalizedPath);
      _throwIfCancelled();
      final sharedRequest = TranscriptionRequest(
        inputAudioPath: request.inputAudioPath,
        normalizedInputAudioPath: sharedNormalizedPath,
        outputDirectory: request.outputDirectory,
        config: request.config,
        context: request.context,
        recognitionHints: request.recognitionHints,
      );

      _throwIfCancelled();
      if (request.config.engineOrder ==
          TranscriptionEngineOrder.whisperPrimary) {
        return await _transcribeWhisperPrimary(
          sharedRequest,
          initialSourceHash: initialSourceHash,
          initialNormalizedHash: initialNormalizedHash,
        );
      }

      TranscriptionResult primaryResult;
      try {
        primaryResult = await _runPrimary(sharedRequest);
      } on TranscriptionException catch (error) {
        _throwIfCancelled();
        if (error.kind == TranscriptionFailureKind.cancelled) rethrow;
        if (!_canDegradeToWhisper(error)) {
          _runs.markNotStarted(
            _engineId(fallback),
            reason: 'primary hard failure ended the task',
          );
          rethrow;
        }
        _runs.noteTriggeredFallback(_engineId(primary));
        // One broken engine must not cost the song. The error is recorded in
        // the document instead of escaping, so a missing driver, an exhausted
        // GPU or a moved model file still leaves a Whisper draft the user can
        // correct — and no longer pauses the whole transcription queue.
        return await _runDegradedToWhisper(
          TranscriptionRequest(
            inputAudioPath: request.inputAudioPath,
            normalizedInputAudioPath: sharedNormalizedPath,
            outputDirectory: request.outputDirectory,
            config: request.config,
            context: request.context,
            recognitionHints: request.recognitionHints,
          ),
          reason: TranscriptionDegradationReason.qwenUnavailable,
          detail: error.toString(),
        );
      }
      _throwIfCancelled();

      // Serial residency: the primary engine's runtime memory is released
      // BEFORE the second engine loads, so the models never stack in RAM.
      await _releaseEngine(primary);

      _emit(TranscriptionStage.fallback, 0.76, 'Whisper large-v3 正在进行全曲第二意见识别');

      final fallbackDirectory = Directory(
        '${request.outputDirectory}${Platform.pathSeparator}whisper_second_opinion',
      );
      await fallbackDirectory.create(recursive: true);
      _throwIfCancelled();

      TranscriptionResult fallbackResult;
      try {
        fallbackResult = await _runFallbackFullSong(
          TranscriptionRequest(
            inputAudioPath: request.inputAudioPath,
            normalizedInputAudioPath: sharedRequest.normalizedInputAudioPath,
            outputDirectory: fallbackDirectory.path,
            config: request.config.copyWith(
              mode: TranscriptionMode.whisperOnly,
            ),
            context: request.context,
            recognitionHints: request.recognitionHints,
          ),
        );
      } on TranscriptionException catch (error) {
        _throwIfCancelled();
        if (error.kind == TranscriptionFailureKind.cancelled) rethrow;

        _emit(TranscriptionStage.completed, 1.0, 'Qwen 识别完成，但 Whisper 第二意见失败');

        return TranscriptionResult(
          lyrics: primaryResult.lyrics.copyWith(
            metadata: {
              ..._withoutIndependentEvidence(primaryResult.lyrics.metadata),
              ...TranscriptionQualityMetadata.degradedFields(
                TranscriptionDegradationReason.whisperSecondOpinionFailed,
                detail: error.toString(),
              ),
              'qualityMode': 'highestQuality',
              'primaryEngine': TranscriptionModelIdentity.qwenAsrEngine(
                request.config.qwenModelPath,
              ),
              'alignmentEngine': TranscriptionModelIdentity.qwenAlignerEngine(
                request.config.qwenAlignerModelPath,
              ),
              'fallbackEngine': TranscriptionModelIdentity.whisperEngine(
                request.config.modelPath,
              ),
              'fallbackStatus': 'failed',
              'fallbackError': error.toString(),
              'fallbackCandidateCount': 0,
              'fallbackAppliedCount': 0,
            },
          ),
          normalizedAudioPath: primaryResult.normalizedAudioPath,
          rawJsonPath: primaryResult.rawJsonPath,
          detectedLanguage: primaryResult.detectedLanguage,
        );
      }
      _throwIfCancelled();

      _emit(TranscriptionStage.parsing, 0.96, '正在比较 Qwen 与 Whisper 的歌词分歧');

      // A Whisper loop would otherwise be inserted row by row as
      // "secondary-only" suggestions. Resolving it against Qwen first turns a
      // disproved loop into Qwen's own rows, which then simply match.
      final whisperLoops = _loopArbiter.arbitrate(
        primary: fallbackResult.lyrics.lines,
        secondary: primaryResult.lyrics.lines,
      );
      final merge = _mergeIndependentResults(
        primary: primaryResult.lyrics,
        fallback: whisperLoops.changed
            ? fallbackResult.lyrics.copyWith(lines: whisperLoops.lines)
            : fallbackResult.lyrics,
        config: request.config,
      );
      _runs.noteFusion(_engineId(primary), participated: true);
      _runs.noteFusion(_engineId(fallback), participated: true);

      final sourceHash = await _verifiedSourceHash(
        sourcePath: request.inputAudioPath,
        initialSourceHash: initialSourceHash,
        normalizedPath: sharedNormalizedPath,
        initialNormalizedHash: initialNormalizedHash,
      );
      _throwIfCancelled();
      final evidence = _captureIndependentEvidence(
        sourceAudioSha256: sourceHash,
        primary: primaryResult.lyrics,
        primaryEngine: TranscriptionModelIdentity.qwenAsrEngine(
          request.config.qwenModelPath,
        ),
        secondary: fallbackResult.lyrics,
        secondaryEngine: TranscriptionModelIdentity.whisperEngine(
          request.config.modelPath,
        ),
      );
      final mergedDocument = primaryResult.lyrics.copyWith(
        lines: merge.lines,
        metadata: {
          ..._withoutIndependentEvidence(primaryResult.lyrics.metadata),
          if (evidence != null) IndependentAsrEvidence.metadataKey: evidence,
          FusionTimingEvidence.metadataKey: merge.timingEvidence,
          'qualityMode': 'highestQuality',
          'primaryEngine': TranscriptionModelIdentity.qwenAsrEngine(
            request.config.qwenModelPath,
          ),
          'alignmentEngine': TranscriptionModelIdentity.qwenAlignerEngine(
            request.config.qwenAlignerModelPath,
          ),
          'fallbackEngine': TranscriptionModelIdentity.whisperEngine(
            request.config.modelPath,
          ),
          'fallbackStrategy': 'fullSongSecondOpinion',
          'fallbackStatus': 'completed',
          'fallbackCandidateCount': merge.candidates.length,
          'fallbackAppliedCount': merge.appliedCount,
          'fallbackCandidates': merge.candidates,
          'fallbackHighlightLimit': request.config.maxFallbackSegments,
          'secondaryOnlyLineCount': merge.secondaryOnlyLineIndices.length,
          'secondaryOnlyLineIndices': merge.secondaryOnlyLineIndices,
          SecondaryOnlySuggestion.metadataKey: SecondaryOnlySuggestion.wrap(
            merge.suggestions,
          ),
          'segmentationOnlySecondaryCount':
              merge.segmentationOnlySecondary.length,
          if (merge.segmentationOnlySecondary.isNotEmpty)
            'segmentationOnlySecondary': merge.segmentationOnlySecondary,
          'fusionPolicy':
              'add_unmatched_secondary_as_low_confidence_review_lines',
          'audioDownmix': ?_sharedDownmixDecision?.toJson(),
          kWhisperDecodingMetadataKey:
              ?fallbackResult.lyrics.metadata[kWhisperDecodingMetadataKey],
          kWhisperLoopRecoveryMetadataKey:
              ?fallbackResult.lyrics.metadata[kWhisperLoopRecoveryMetadataKey],
          if (whisperLoops.decisions.isNotEmpty)
            whisperLoopArbitrationKey: whisperLoops.toMetadata(),
          'whisperRawJsonPath': fallbackResult.rawJsonPath,
        },
      );

      _emit(
        TranscriptionStage.completed,
        1.0,
        [
          '最高质量识别完成',
          if (merge.secondaryOnlyLineIndices.isNotEmpty)
            '补入 ${merge.secondaryOnlyLineIndices.length} 行备用引擎独有歌词（列入建议复核）',
          if (merge.candidates.isNotEmpty)
            '发现 ${merge.candidates.length} 行需要重点校对',
          if (merge.candidates.isEmpty &&
              merge.secondaryOnlyLineIndices.isEmpty)
            '两套引擎结果未发现明显分歧',
        ].join('；'),
      );

      return TranscriptionResult(
        lyrics: mergedDocument,
        normalizedAudioPath: primaryResult.normalizedAudioPath,
        rawJsonPath: primaryResult.rawJsonPath,
        detectedLanguage: primaryResult.detectedLanguage,
      );
    } on _HighQualityCancelledException {
      _emit(TranscriptionStage.cancelled, 0.0, '歌词识别已取消');
      throw const TranscriptionException.cancelled('歌词识别已取消');
    } on TranscriptionException catch (error) {
      if (error.kind == TranscriptionFailureKind.cancelled) {
        _emit(TranscriptionStage.cancelled, 0.0, '歌词识别已取消');
      } else {
        _emit(TranscriptionStage.failed, 0.0, '最高质量歌词识别失败');
      }
      rethrow;
    } finally {
      _running = false;
      _cancelRequested = false;
    }
  }

  Future<String> _prepareSharedAudio(TranscriptionRequest request) async {
    _throwIfCancelled();
    if (!await File(request.inputAudioPath).exists()) {
      throw const TranscriptionException.input('待识别音频文件不存在');
    }

    final outputDirectory = Directory(request.outputDirectory);
    await outputDirectory.create(recursive: true);
    final output = File(
      '${outputDirectory.path}${Platform.pathSeparator}high_quality_shared_input.wav',
    );
    final inputPath = File(request.inputAudioPath).absolute.path;
    final outputPath = output.absolute.path;
    final samePath = Platform.isWindows
        ? inputPath.toLowerCase() == outputPath.toLowerCase()
        : inputPath == outputPath;
    if (samePath) {
      throw const TranscriptionException.input('共享标准化音频输出路径不能覆盖原始音频');
    }
    if (await output.exists()) {
      try {
        await output.delete();
      } on FileSystemException catch (error) {
        throw TranscriptionException.environment(
          '无法替换上一次双引擎共享音频',
          details: error.message,
        );
      }
    }

    var succeeded = false;
    try {
      _throwIfCancelled();
      _emit(
        TranscriptionStage.preprocessing,
        0.01,
        '正在为双引擎生成一次共享的 16 kHz 单声道输入',
      );

      // Evidence first: measure the channels so a phase-cancelled stereo
      // source is not averaged into silence (StereoDownmixPolicy). Without a
      // probe the historical average is kept and the metadata says so.
      final downmixProbe = this.downmixProbe;
      final decision = downmixProbe == null
          ? const StereoDownmixDecision.notProbed()
          : await downmixProbe.decide(
              ffmpegExecutable: request.config.ffmpegExecutable,
              inputPath: request.inputAudioPath,
              workDirectory: outputDirectory.path,
            );
      _sharedDownmixDecision = decision;

      final timeout = await _sharedAudioTimeoutForFile(request.inputAudioPath);
      final result = await _processSupervisor.run(
        request.config.ffmpegExecutable,
        AsrAudioNormalization.ffmpegArguments(
          inputPath: request.inputAudioPath,
          outputPath: output.path,
          downmix: decision.mode,
        ),
        timeout: timeout,
        operation: '最高质量共享音频预处理',
        maxOutputLines: 80,
        maxLineLength: 2048,
        onProcessChanged: (process) {
          _sharedNormalizationProcess = process;
          if (process != null && _cancelRequested) {
            unawaited(_processSupervisor.terminate(process));
          }
        },
      );

      _throwIfCancelled();
      final diagnostic = result.stderrTail.join('\n');
      if (result.exitCode != 0) {
        throw TranscriptionException.input(
          'FFmpeg 双引擎共享音频预处理失败',
          details: diagnostic,
        );
      }
      if (!await output.exists() || await output.length() <= 44) {
        throw TranscriptionException.input(
          'FFmpeg 未生成有效的双引擎共享 WAV 文件',
          details: diagnostic.isEmpty ? null : diagnostic,
        );
      }

      succeeded = true;
      return output.path;
    } on AsrProcessTimeoutException catch (error) {
      _throwIfCancelled();
      throw TranscriptionException.environment(
        'FFmpeg 双引擎共享音频预处理超时',
        details: error.toString(),
      );
    } on ProcessException catch (error) {
      _throwIfCancelled();
      throw TranscriptionException.environment(
        '无法启动 FFmpeg 生成双引擎共享音频',
        details: error.message,
      );
    } finally {
      _sharedNormalizationProcess = null;
      if (!succeeded && await output.exists()) {
        try {
          await output.delete();
        } on FileSystemException {
          // Preserve the original processing error if cleanup also fails.
        }
      }
    }
  }

  Future<TranscriptionResult> _transcribeWhisperPrimary(
    TranscriptionRequest request, {
    required String? initialSourceHash,
    required String? initialNormalizedHash,
  }) async {
    final qwenModelKey = TranscriptionModelIdentity.qwenAsrEngine(
      request.config.qwenModelPath,
    );
    final qwenModelLabel = TranscriptionModelIdentity.qwenAsrLabel(
      request.config.qwenModelPath,
    );

    _emit(TranscriptionStage.transcribing, 0.02, 'Whisper large-v3 正在进行主识别');

    final whisperSubscription = fallback.progressStream.listen((progress) {
      if (_cancelRequested) return;
      final mapped = 0.02 + progress.progress * 0.54;
      _emit(
        _nonTerminalStage(progress.stage),
        mapped.clamp(0.02, 0.56).toDouble(),
        'Whisper 主识别 · ${progress.message}',
      );
    });

    late final TranscriptionResult whisperResult;
    try {
      whisperResult = await _runEngine(
        fallback,
        'whisper primary',
        TranscriptionRequest(
          inputAudioPath: request.inputAudioPath,
          normalizedInputAudioPath: request.normalizedInputAudioPath,
          outputDirectory:
              '${request.outputDirectory}${Platform.pathSeparator}whisper_primary',
          config: request.config.copyWith(mode: TranscriptionMode.whisperOnly),
          context: request.context,
          recognitionHints: request.recognitionHints,
        ),
      );
    } finally {
      await whisperSubscription.cancel();
    }

    _throwIfCancelled();

    // Serial residency: release the whisper side before Qwen's runtime
    // loads, so the models never stack in RAM.
    await _releaseEngine(fallback);

    _emit(TranscriptionStage.fallback, 0.58, '$qwenModelLabel 正在进行第二意见识别');

    final qwenDirectory = Directory(
      '${request.outputDirectory}${Platform.pathSeparator}qwen_second_opinion',
    );
    await qwenDirectory.create(recursive: true);
    _throwIfCancelled();

    TranscriptionResult qwenResult;
    try {
      final qwenSubscription = primary.progressStream.listen((progress) {
        if (_cancelRequested) return;
        final mapped = 0.58 + progress.progress * 0.34;
        _emit(
          TranscriptionStage.fallback,
          mapped.clamp(0.58, 0.92).toDouble(),
          'Qwen 第二意见 · ${progress.message}',
        );
      });

      try {
        qwenResult = await _runEngine(
          primary,
          'qwen second opinion',
          TranscriptionRequest(
            inputAudioPath: request.inputAudioPath,
            normalizedInputAudioPath: request.normalizedInputAudioPath,
            outputDirectory: qwenDirectory.path,
            config: request.config,
            context: request.context,
            recognitionHints: request.recognitionHints,
          ),
        );
      } finally {
        await qwenSubscription.cancel();
      }
    } on TranscriptionException catch (error) {
      _throwIfCancelled();
      if (error.kind == TranscriptionFailureKind.cancelled) rethrow;

      _emit(TranscriptionStage.completed, 1.0, 'Whisper 主识别完成，但 Qwen 第二意见失败');

      final loops = _loopArbiter.arbitrate(primary: whisperResult.lyrics.lines);
      final loopCandidates = _loopReviewCandidates(loops);
      return TranscriptionResult(
        lyrics: whisperResult.lyrics.copyWith(
          lines: loops.lines,
          metadata: {
            ..._withoutIndependentEvidence(whisperResult.lyrics.metadata),
            ..._loopMetadata(loops, loopCandidates),
            ...TranscriptionQualityMetadata.degradedFields(
              TranscriptionDegradationReason.qwenSecondOpinionFailed,
              detail: error.toString(),
            ),
            'qualityMode': 'highestQuality',
            'primaryEngine': TranscriptionModelIdentity.whisperEngine(
              request.config.modelPath,
            ),
            'alignmentEngine': 'whisper-segment-timestamps',
            'fallbackEngine': qwenModelKey,
            'fallbackAlignmentEngine':
                TranscriptionModelIdentity.qwenAlignerEngine(
                  request.config.qwenAlignerModelPath,
                ),
            'fallbackStatus': 'failed',
            'fallbackError': error.toString(),
            'fallbackCandidateCount': loopCandidates.length,
            'fallbackAppliedCount': 0,
          },
        ),
        normalizedAudioPath: whisperResult.normalizedAudioPath,
        rawJsonPath: whisperResult.rawJsonPath,
        detectedLanguage: whisperResult.detectedLanguage,
      );
    }

    _throwIfCancelled();

    _emit(TranscriptionStage.parsing, 0.95, '正在比较 Whisper 与 Qwen 的歌词分歧');

    final merge = _mergeWhisperPrimaryResults(
      whisperPrimary: whisperResult.lyrics,
      qwenSecondOpinion: qwenResult.lyrics,
      config: request.config,
    );
    _runs.noteFusion(_engineId(primary), participated: true);
    _runs.noteFusion(_engineId(fallback), participated: true);

    final sourceHash = await _verifiedSourceHash(
      sourcePath: request.inputAudioPath,
      initialSourceHash: initialSourceHash,
      normalizedPath: request.normalizedInputAudioPath!,
      initialNormalizedHash: initialNormalizedHash,
    );
    _throwIfCancelled();
    final evidence = _captureIndependentEvidence(
      sourceAudioSha256: sourceHash,
      primary: whisperResult.lyrics,
      primaryEngine: TranscriptionModelIdentity.whisperEngine(
        request.config.modelPath,
      ),
      secondary: qwenResult.lyrics,
      secondaryEngine: qwenModelKey,
    );
    final mergedDocument = whisperResult.lyrics.copyWith(
      lines: merge.lines,
      metadata: {
        ..._withoutIndependentEvidence(whisperResult.lyrics.metadata),
        if (evidence != null) IndependentAsrEvidence.metadataKey: evidence,
        FusionTimingEvidence.metadataKey: merge.timingEvidence,
        'qualityMode': 'highestQuality',
        'primaryEngine': TranscriptionModelIdentity.whisperEngine(
          request.config.modelPath,
        ),
        'alignmentEngine': 'whisper-segment-timestamps',
        'fallbackEngine': qwenModelKey,
        'fallbackAlignmentEngine': TranscriptionModelIdentity.qwenAlignerEngine(
          request.config.qwenAlignerModelPath,
        ),
        'fallbackStrategy': 'fullSongSecondOpinion',
        'fallbackStatus': 'completed',
        'fallbackCandidateCount': merge.candidates.length,
        'fallbackAppliedCount': merge.appliedCount,
        'fallbackCandidates': merge.candidates,
        'fallbackHighlightLimit': request.config.maxFallbackSegments,
        'secondaryOnlyLineCount': merge.secondaryOnlyLineIndices.length,
        'secondaryOnlyLineIndices': merge.secondaryOnlyLineIndices,
        SecondaryOnlySuggestion.metadataKey: SecondaryOnlySuggestion.wrap(
          merge.suggestions,
        ),
        'segmentationOnlySecondaryCount':
            merge.segmentationOnlySecondary.length,
        if (merge.segmentationOnlySecondary.isNotEmpty)
          'segmentationOnlySecondary': merge.segmentationOnlySecondary,
        'fusionPolicy':
            'add_unmatched_secondary_as_low_confidence_review_lines',
        'audioDownmix': ?_sharedDownmixDecision?.toJson(),
        if (merge.whisperLoops.isNotEmpty)
          whisperLoopArbitrationKey: merge.whisperLoops,
        'qwenRawJsonPath': qwenResult.rawJsonPath,
      },
    );

    _emit(
      TranscriptionStage.completed,
      1.0,
      [
        '最高质量识别完成',
        if (merge.secondaryOnlyLineIndices.isNotEmpty)
          '补入 ${merge.secondaryOnlyLineIndices.length} 行备用引擎独有歌词（列入建议复核）',
        if (merge.whisperLoops.isNotEmpty)
          '处理 ${merge.whisperLoops.length} 处 Whisper 跨行循环重复',
        if (merge.candidates.isNotEmpty)
          '发现 ${merge.candidates.length} 行需要重点校对',
        if (merge.candidates.isEmpty && merge.secondaryOnlyLineIndices.isEmpty)
          '两套引擎结果未发现明显分歧',
      ].join('；'),
    );

    return TranscriptionResult(
      lyrics: mergedDocument,
      normalizedAudioPath: whisperResult.normalizedAudioPath,
      rawJsonPath: whisperResult.rawJsonPath,
      detectedLanguage: whisperResult.detectedLanguage,
    );
  }

  _MergeResult _mergeWhisperPrimaryResults({
    required LyricDocument whisperPrimary,
    required LyricDocument qwenSecondOpinion,
    required TranscriptionConfig config,
  }) {
    // Loops that span several Whisper segments are resolved before the
    // row-by-row comparison, which only ever sees one Whisper row at a time.
    final loops = _loopArbiter.arbitrate(
      primary: whisperPrimary.lines,
      secondary: qwenSecondOpinion.lines,
    );
    final whisperLines = loops.lines;
    final loopRows = {for (final row in loops.reviewRows) row.lineIndex};
    final lines = List<LyricLine>.from(whisperLines);
    final candidates = <_RankedCandidate>[
      for (final data in _loopReviewCandidates(loops))
        _RankedCandidate(priority: _loopReviewPriority, data: data),
    ];
    final matchedSecondaryIndices = <int>{};
    final matching = _matchSecondaryLines(
      whisperLines,
      qwenSecondOpinion.lines,
    );

    for (var index = 0; index < whisperLines.length; index++) {
      final whisperLine = whisperLines[index];
      final correspondingIndices = matching.byPrimary[index];
      final hasSharedSecondary = correspondingIndices.any(
        matching.shared.contains,
      );
      matchedSecondaryIndices.addAll(correspondingIndices);
      // Already queued with the loop decision that produced it.
      if (loopRows.contains(index)) continue;
      final qwenLines = [
        for (final secondaryIndex in correspondingIndices)
          qwenSecondOpinion.lines[secondaryIndex],
      ];

      if (qwenLines.isEmpty) {
        if (_isPrimarySuspicious(whisperLine, config)) {
          candidates.add(
            _RankedCandidate(
              priority: 100 - whisperLine.confidence,
              data: {
                'lineIndex': index,
                'startMs': whisperLine.startTime.inMilliseconds,
                'endMs': whisperLine.endTime.inMilliseconds,
                'primaryEngine': 'whisper',
                'primaryText': whisperLine.text,
                'primaryConfidence': whisperLine.confidence,
                'whisperText': whisperLine.text,
                'whisperConfidence': whisperLine.confidence,
                'selected': 'whisper',
                'reason':
                    _overlappingLineIndices(
                      whisperLine,
                      qwenSecondOpinion.lines,
                    ).isEmpty
                    ? 'qwen_no_overlap'
                    : 'qwen_no_corresponding_line',
              },
            ),
          );
        }
        continue;
      }

      final qwenText = _joinFallbackLines(qwenLines);
      final qwenConfidence = _averageConfidence(qwenLines);
      final qwenConfidenceSource = _aggregateConfidenceSource(qwenLines);
      final similarity = _textSimilarity(whisperLine.text, qwenText);
      final durationRatio = _durationRatio(whisperLine, qwenLines);

      final suspicious =
          hasSharedSecondary ||
          _isPrimarySuspicious(whisperLine, config) ||
          similarity < _reviewDisagreementThreshold;
      if (!suspicious) continue;

      final decision = hasSharedSecondary
          ? _AlternativeDecision(
              useAlternative: false,
              outputConfidence: whisperLine.confidence,
              reason: 'shared_secondary_spans_multiple_primary_lines',
            )
          : _decideWhisperPrimaryCandidate(
              whisperLine: whisperLine,
              qwenText: qwenText,
              qwenConfidence: qwenConfidence,
              qwenConfidenceSource: qwenConfidenceSource,
              similarity: similarity,
              durationRatio: durationRatio,
            );

      candidates.add(
        _RankedCandidate(
          priority: _candidatePriority(
            qwenLine: whisperLine,
            similarity: similarity,
          ),
          data: {
            'lineIndex': index,
            'startMs': whisperLine.startTime.inMilliseconds,
            'endMs': whisperLine.endTime.inMilliseconds,
            'primaryEngine': 'whisper',
            'primaryText': whisperLine.text,
            'primaryConfidence': whisperLine.confidence,
            'alternativeEngine': 'qwen',
            'alternativeText': qwenText,
            'secondarySegments': _secondarySegmentEvidence(
              qwenSecondOpinion.lines,
              correspondingIndices,
            ),
            if (hasSharedSecondary) 'sharedSecondaryAcrossPrimaryLines': true,
            'alternativeConfidence': qwenConfidence,
            'whisperText': whisperLine.text,
            'whisperConfidence': whisperLine.confidence,
            'qwenText': qwenText,
            'qwenConfidence': qwenConfidence,
            'similarity': double.parse(similarity.toStringAsFixed(3)),
            'durationRatio': double.parse(durationRatio.toStringAsFixed(3)),
            'selected': decision.useAlternative ? 'qwen' : 'whisper',
            'reason': decision.reason,
          },
          alternativeDecision: decision,
        ),
      );
    }

    candidates.sort((a, b) => b.priority.compareTo(a.priority));
    var appliedCount = 0;
    for (final candidate in candidates) {
      final decision = candidate.alternativeDecision;
      if (decision == null || !decision.useAlternative) continue;

      final index = candidate.data['lineIndex'] as int;
      final qwenText = candidate.data['qwenText'] as String;
      lines[index] = lines[index].copyWith(
        text: qwenText,
        confidence: decision.outputConfidence,
        // The fused score is this service's policy, not the engine's number.
        confidenceSource: LyricConfidenceSource.heuristic,
      );
      appliedCount++;
    }

    final timeline = _mergeUnmatchedSecondaryLines(
      primaryLines: lines,
      secondaryLines: qwenSecondOpinion.lines,
      matchedSecondaryIndices: matchedSecondaryIndices,
      secondaryEngine: TranscriptionModelIdentity.qwenAsrEngine(
        config.qwenModelPath,
      ),
    );
    final remappedCandidates = _remapCandidateIndices(
      candidates.map((candidate) => candidate.data).toList(growable: false),
      timeline.primaryIndexToMergedIndex,
    );

    return _MergeResult(
      lines: timeline.lines,
      candidates: remappedCandidates,
      appliedCount: appliedCount,
      secondaryOnlyLineIndices: timeline.secondaryOnlyLineIndices,
      suggestions: timeline.suggestions,
      segmentationOnlySecondary: timeline.segmentationOnly,
      timingEvidence: _fusionTimingEvidence(timeline, whisperLines),
      whisperLoops: loops.toMetadata(),
    );
  }

  /// Review candidates for the rows a loop decision inserted, kept under
  /// doubt or flagged. The looped Whisper text is the primary text, so the
  /// review queue shows what Whisper repeated next to what now stands there.
  List<Map<String, dynamic>> _loopReviewCandidates(
    WhisperLoopArbitration loops,
  ) => [
    for (final row in loops.reviewRows)
      {
        'lineIndex': row.lineIndex,
        'startMs': loops.lines[row.lineIndex].startTime.inMilliseconds,
        'endMs': loops.lines[row.lineIndex].endTime.inMilliseconds,
        'primaryEngine': 'whisper',
        'primaryText': row.loopedText,
        'primaryConfidence': loops.lines[row.lineIndex].confidence,
        'whisperText': row.loopedText,
        if (row.fromSecondary) ...{
          'alternativeEngine': 'qwen',
          'alternativeText': loops.lines[row.lineIndex].text,
          'qwenText': loops.lines[row.lineIndex].text,
        },
        'selected': row.fromSecondary ? 'qwen' : 'whisper',
        'reason': row.decision.reason,
        'whisperLoop': {
          'kind': row.decision.loop.kind.name,
          'repeats': row.decision.loop.repeats,
          'blockRows': row.decision.loop.blockRows,
          'verdict': row.decision.verdict.name,
        },
      },
  ];

  Map<String, dynamic> _loopMetadata(
    WhisperLoopArbitration loops,
    List<Map<String, dynamic>> candidates,
  ) => {
    if (loops.decisions.isNotEmpty)
      whisperLoopArbitrationKey: loops.toMetadata(),
    if (candidates.isNotEmpty) 'fallbackCandidates': candidates,
  };

  _AlternativeDecision _decideWhisperPrimaryCandidate({
    required LyricLine whisperLine,
    required String qwenText,
    required int qwenConfidence,
    required LyricConfidenceSource qwenConfidenceSource,
    required double similarity,
    required double durationRatio,
  }) {
    final whisperSuspicious = _hasSuspiciousRepetition(whisperLine.text);
    final qwenSuspicious = _hasSuspiciousRepetition(qwenText);
    final timingCompatible = durationRatio >= 0.55 && durationRatio <= 1.80;
    final hasUsableQwenText = qwenText.trim().isNotEmpty;
    final qwenHasModelConfidence =
        qwenConfidenceSource == LyricConfidenceSource.model;
    final qwenCanRescueUnscored =
        qwenConfidenceSource == LyricConfidenceSource.unscored ||
        (qwenConfidenceSource == LyricConfidenceSource.heuristic &&
            qwenConfidence <= 0);

    // qwen3-asr-rs normally returns unscored lines (no calibrated token
    // probabilities). Do not block Qwen from rescuing a clearly looping or
    // low-confidence model-scored Whisper segment just because Qwen lacks a
    // model score; keep heuristic-scored fallbacks gated as before, and mark
    // rescued rows heuristic (65) so they stay visible for review.
    if (whisperLine.confidenceSource == LyricConfidenceSource.model &&
        timingCompatible &&
        whisperSuspicious &&
        !qwenSuspicious &&
        hasUsableQwenText &&
        similarity < 0.82 &&
        (qwenCanRescueUnscored ||
            (qwenHasModelConfidence && qwenConfidence >= 55))) {
      return _AlternativeDecision(
        useAlternative: true,
        outputConfidence: qwenHasModelConfidence
            ? qwenConfidence.clamp(55, 85).toInt()
            : 65,
        reason: 'whisper_repetition',
      );
    }

    if (whisperLine.confidenceSource == LyricConfidenceSource.model &&
        timingCompatible &&
        whisperLine.confidence <= 45 &&
        !qwenSuspicious &&
        hasUsableQwenText &&
        similarity < 0.75 &&
        (qwenCanRescueUnscored ||
            (qwenHasModelConfidence &&
                qwenConfidence >= whisperLine.confidence + 12))) {
      return _AlternativeDecision(
        useAlternative: true,
        outputConfidence: qwenHasModelConfidence
            ? qwenConfidence.clamp(50, 85).toInt()
            : 65,
        reason: 'qwen_materially_stronger',
      );
    }

    return _AlternativeDecision(
      useAlternative: false,
      outputConfidence: whisperLine.confidence,
      reason: similarity < _reviewDisagreementThreshold
          ? 'engine_disagreement_review'
          : 'keep_whisper_primary',
    );
  }

  /// Whether an engine failure is about the engine rather than the audio.
  ///
  /// Input problems (missing, unreadable or unsupported audio) are engine
  /// independent: Whisper would fail the same way, so surfacing the original
  /// error is more useful than running the second engine to collect an
  /// identical complaint. Cancellation is never a reason to keep working.
  static bool _canDegradeToWhisper(TranscriptionException error) {
    return error.kind != TranscriptionFailureKind.cancelled &&
        error.kind != TranscriptionFailureKind.input;
  }

  /// Produces a Whisper draft when the second engine cannot contribute.
  ///
  /// Used both when Qwen is absent from the configuration and when it fails at
  /// run time. The reason travels with the document so the editor and project
  /// panel can state it plainly; presenting a single-engine draft as
  /// "highest quality" is exactly the kind of silent downgrade users read as
  /// "the app got worse".
  Future<TranscriptionResult> _runDegradedToWhisper(
    TranscriptionRequest request, {
    required TranscriptionDegradationReason reason,
    required String detail,
  }) async {
    // Serial residency: a failed primary may still hold its runtime; free
    // it before the degraded engine loads.
    await _releaseEngine(primary);
    _throwIfCancelled();
    _emit(TranscriptionStage.fallback, 0.05, reason.message);

    final directory = Directory(
      '${request.outputDirectory}${Platform.pathSeparator}whisper_degraded',
    );
    await directory.create(recursive: true);
    _throwIfCancelled();

    final subscription = fallback.progressStream.listen((progress) {
      if (_cancelRequested) return;
      final mapped = 0.05 + progress.progress * 0.9;
      _emit(
        _nonTerminalStage(progress.stage),
        mapped.clamp(0.05, 0.97).toDouble(),
        'Whisper 降级识别 · ${progress.message}',
      );
    });

    TranscriptionResult result;
    try {
      result = await _runEngine(
        fallback,
        'degraded single engine',
        TranscriptionRequest(
          inputAudioPath: request.inputAudioPath,
          normalizedInputAudioPath: request.normalizedInputAudioPath,
          outputDirectory: directory.path,
          config: request.config.copyWith(mode: TranscriptionMode.whisperOnly),
          context: request.context,
          recognitionHints: request.recognitionHints,
        ),
      );
    } on TranscriptionException catch (error) {
      _throwIfCancelled();
      if (error.kind == TranscriptionFailureKind.cancelled) rethrow;
      // Whisper is the last engine standing. Report both failures so the user
      // sees the root cause, not just "the fallback failed too".
      throw TranscriptionException(
        '已降级为 Whisper 单引擎识别，但 Whisper 也失败了：${error.message}',
        details: [
          '降级原因：$detail',
          if (error.details != null && error.details!.trim().isNotEmpty)
            'Whisper：${error.details}',
        ].join('\n'),
        kind: error.kind,
      );
    } finally {
      await subscription.cancel();
    }

    _throwIfCancelled();
    _emit(TranscriptionStage.completed, 1.0, reason.message);

    // Whisper alone: a strong loop can only be cut down and flagged.
    final loops = _loopArbiter.arbitrate(primary: result.lyrics.lines);
    final loopCandidates = _loopReviewCandidates(loops);
    return TranscriptionResult(
      lyrics: result.lyrics.copyWith(
        lines: loops.lines,
        metadata: {
          ..._withoutIndependentEvidence(result.lyrics.metadata),
          ..._loopMetadata(loops, loopCandidates),
          'qualityMode': 'highestQuality',
          TranscriptionQualityMetadata.requestedModeKey: 'highestQuality',
          ...TranscriptionQualityMetadata.degradedFields(
            reason,
            detail: detail,
          ),
          'primaryEngine': TranscriptionModelIdentity.whisperEngine(
            request.config.modelPath,
          ),
          'alignmentEngine': 'whisper-segment-timestamps',
          'fallbackStatus': 'degraded',
          'fallbackCandidateCount': loopCandidates.length,
          'fallbackAppliedCount': 0,
        },
      ),
      normalizedAudioPath: result.normalizedAudioPath,
      rawJsonPath: result.rawJsonPath,
      detectedLanguage: result.detectedLanguage,
    );
  }

  Map<String, dynamic> _withoutIndependentEvidence(
    Map<String, dynamic> metadata,
  ) => Map<String, dynamic>.from(metadata)
    ..remove(IndependentAsrEvidence.metadataKey)
    ..remove(FusionTimingEvidence.metadataKey);

  Future<String?> _tryHashSource(String path) async {
    try {
      return await hashAsrAudioFile(path, onChunk: _throwIfCancelled);
    } on AsrAudioChangedDuringHashException {
      return null;
    } on FileSystemException {
      // Recognition may still be possible, but provenance remains unverified.
      return null;
    }
  }

  Future<String?> _verifiedSourceHash({
    required String sourcePath,
    required String? initialSourceHash,
    required String normalizedPath,
    required String? initialNormalizedHash,
  }) async {
    if (initialSourceHash == null || initialNormalizedHash == null) return null;
    final normalizedAfter = await _tryHashSource(normalizedPath);
    if (normalizedAfter != initialNormalizedHash) return null;
    final sourceAfter = await _tryHashSource(sourcePath);
    return sourceAfter == initialSourceHash ? initialSourceHash : null;
  }

  Map<String, dynamic>? _captureIndependentEvidence({
    required String? sourceAudioSha256,
    required LyricDocument primary,
    required String primaryEngine,
    required LyricDocument secondary,
    required String secondaryEngine,
  }) {
    final json = IndependentAsrEvidence(
      capturedAt: DateTime.now().toUtc(),
      sourceAudioSha256: sourceAudioSha256,
      primary: IndependentAsrTranscript(
        engine: primaryEngine,
        document: primary,
      ),
      secondary: IndependentAsrTranscript(
        engine: secondaryEngine,
        document: secondary,
      ),
    ).toJson();
    // Do not publish partial or invalid transcripts as comparison evidence.
    return IndependentAsrEvidence.tryParse(json) == null ? null : json;
  }

  Future<TranscriptionResult> _runPrimary(TranscriptionRequest request) async {
    final subscription = primary.progressStream.listen((progress) {
      if (_cancelRequested) return;
      final mapped = 0.02 + progress.progress * 0.70;
      _emit(
        _nonTerminalStage(progress.stage),
        mapped.clamp(0.02, 0.72).toDouble(),
        progress.message,
      );
    });

    try {
      return await _runEngine(primary, 'primary', request);
    } finally {
      await subscription.cancel();
    }
  }

  Future<TranscriptionResult> _runFallbackFullSong(
    TranscriptionRequest request,
  ) async {
    final subscription = fallback.progressStream.listen((progress) {
      if (_cancelRequested) return;

      final mapped = 0.76 + progress.progress * 0.18;
      _emit(
        TranscriptionStage.fallback,
        mapped.clamp(0.76, 0.94).toDouble(),
        'Whisper 第二意见 · ${progress.message}',
      );
    });

    try {
      return await _runEngine(fallback, 'full-song second opinion', request);
    } finally {
      await subscription.cancel();
    }
  }

  Future<TranscriptionResult> _runWhisperOnly(
    TranscriptionRequest request,
  ) async {
    final subscription = fallback.progressStream.listen((progress) {
      if (_cancelRequested) return;
      _emit(progress.stage, progress.progress, progress.message);
    });

    try {
      return await _runEngine(fallback, 'whisper-only', request);
    } finally {
      await subscription.cancel();
    }
  }

  _MergeResult _mergeIndependentResults({
    required LyricDocument primary,
    required LyricDocument fallback,
    required TranscriptionConfig config,
  }) {
    final lines = List<LyricLine>.from(primary.lines);
    final candidates = <_RankedCandidate>[];
    final matchedSecondaryIndices = <int>{};
    final matching = _matchSecondaryLines(primary.lines, fallback.lines);

    for (var index = 0; index < primary.lines.length; index++) {
      final qwenLine = primary.lines[index];
      final correspondingIndices = matching.byPrimary[index];
      final hasSharedSecondary = correspondingIndices.any(
        matching.shared.contains,
      );
      matchedSecondaryIndices.addAll(correspondingIndices);
      final whisperLines = [
        for (final secondaryIndex in correspondingIndices)
          fallback.lines[secondaryIndex],
      ];
      if (whisperLines.isEmpty) {
        if (_isPrimarySuspicious(qwenLine, config)) {
          candidates.add(
            _RankedCandidate(
              priority: 100 - qwenLine.confidence,
              data: {
                'lineIndex': index,
                'startMs': qwenLine.startTime.inMilliseconds,
                'endMs': qwenLine.endTime.inMilliseconds,
                'qwenText': qwenLine.text,
                'qwenConfidence': qwenLine.confidence,
                'selected': 'qwen',
                'reason':
                    _overlappingLineIndices(qwenLine, fallback.lines).isEmpty
                    ? 'whisper_no_overlap'
                    : 'whisper_no_corresponding_line',
              },
            ),
          );
        }
        continue;
      }

      final whisperText = _joinFallbackLines(whisperLines);
      final whisperConfidence = _averageConfidence(whisperLines);
      final whisperConfidenceSource = _aggregateConfidenceSource(whisperLines);
      final similarity = _textSimilarity(qwenLine.text, whisperText);
      final durationRatio = _durationRatio(qwenLine, whisperLines);

      final suspicious =
          hasSharedSecondary ||
          _isPrimarySuspicious(qwenLine, config) ||
          similarity < _reviewDisagreementThreshold;
      if (!suspicious) continue;

      final decision = hasSharedSecondary
          ? _CandidateDecision(
              useWhisper: false,
              outputConfidence: qwenLine.confidence,
              reason: 'shared_secondary_spans_multiple_primary_lines',
            )
          : _decideCandidate(
              qwenLine: qwenLine,
              whisperText: whisperText,
              whisperConfidence: whisperConfidence,
              whisperConfidenceSource: whisperConfidenceSource,
              similarity: similarity,
              durationRatio: durationRatio,
            );

      candidates.add(
        _RankedCandidate(
          priority: _candidatePriority(
            qwenLine: qwenLine,
            similarity: similarity,
          ),
          data: {
            'lineIndex': index,
            'startMs': qwenLine.startTime.inMilliseconds,
            'endMs': qwenLine.endTime.inMilliseconds,
            'primaryEngine': 'qwen',
            'primaryText': qwenLine.text,
            'primaryConfidence': qwenLine.confidence,
            'alternativeEngine': 'whisper',
            'alternativeText': whisperText,
            'secondarySegments': _secondarySegmentEvidence(
              fallback.lines,
              correspondingIndices,
            ),
            if (hasSharedSecondary) 'sharedSecondaryAcrossPrimaryLines': true,
            'alternativeConfidence': whisperConfidence,
            'qwenText': qwenLine.text,
            'qwenConfidence': qwenLine.confidence,
            'whisperText': whisperText,
            'whisperConfidence': whisperConfidence,
            'similarity': double.parse(similarity.toStringAsFixed(3)),
            'durationRatio': double.parse(durationRatio.toStringAsFixed(3)),
            'selected': decision.useWhisper ? 'whisper' : 'qwen',
            'reason': decision.reason,
          },
          decision: decision,
        ),
      );
    }

    candidates.sort((a, b) => b.priority.compareTo(a.priority));
    var appliedCount = 0;
    for (final candidate in candidates) {
      final decision = candidate.decision;
      if (decision == null || !decision.useWhisper) continue;

      final index = candidate.data['lineIndex'] as int;
      final whisperText = candidate.data['whisperText'] as String;
      lines[index] = lines[index].copyWith(
        text: whisperText,
        confidence: decision.outputConfidence,
        confidenceSource: LyricConfidenceSource.heuristic,
      );
      appliedCount++;
    }

    final timeline = _mergeUnmatchedSecondaryLines(
      primaryLines: lines,
      secondaryLines: fallback.lines,
      matchedSecondaryIndices: matchedSecondaryIndices,
      secondaryEngine: TranscriptionModelIdentity.whisperEngine(
        config.modelPath,
      ),
    );
    final remappedCandidates = _remapCandidateIndices(
      candidates.map((candidate) => candidate.data).toList(growable: false),
      timeline.primaryIndexToMergedIndex,
    );

    return _MergeResult(
      lines: timeline.lines,
      candidates: remappedCandidates,
      appliedCount: appliedCount,
      secondaryOnlyLineIndices: timeline.secondaryOnlyLineIndices,
      suggestions: timeline.suggestions,
      segmentationOnlySecondary: timeline.segmentationOnly,
      timingEvidence: _fusionTimingEvidence(timeline, primary.lines),
    );
  }

  Map<String, dynamic> _fusionTimingEvidence(
    _MergedTimeline timeline,
    List<LyricLine> primaryLines,
  ) {
    final primaryByMerged = {
      for (final entry in timeline.primaryIndexToMergedIndex.entries)
        entry.value: entry.key,
    };
    return FusionTimingEvidence.wrap([
      for (var index = 0; index < timeline.lines.length; index++)
        FusionTimingEvidence.entry(
          lineIndex: index,
          result: timeline.lines[index],
          timedText: primaryByMerged.containsKey(index)
              ? primaryLines[primaryByMerged[index]!].text
              : timeline.lines[index].text,
          secondaryOnly: !primaryByMerged.containsKey(index),
        ),
    ]);
  }

  bool _isPrimarySuspicious(LyricLine line, TranscriptionConfig config) {
    return line.confidence < config.fallbackConfidenceThreshold ||
        _hasSuspiciousRepetition(line.text) ||
        _looksTimingSuspicious(line);
  }

  List<int> _overlappingLineIndices(
    LyricLine target,
    List<LyricLine> candidates,
  ) {
    final paddedStart = target.startTime - const Duration(milliseconds: 450);
    final paddedEnd = target.endTime + const Duration(milliseconds: 450);
    final result = <int>[];

    for (var index = 0; index < candidates.length; index++) {
      final line = candidates[index];
      final overlapStart = line.startTime > paddedStart
          ? line.startTime
          : paddedStart;
      final overlapEnd = line.endTime < paddedEnd ? line.endTime : paddedEnd;

      if (overlapEnd > overlapStart) result.add(index);
    }
    return result;
  }

  // These are the secondary engine's local segments, not the primary row's
  // timestamps. The index is meaningful only within this engine invocation.
  List<Map<String, Object>> _secondarySegmentEvidence(
    List<LyricLine> lines,
    List<int> indices,
  ) => [
    for (final index in indices)
      {
        'sourceIndex': index,
        'text': lines[index].text,
        'startMs': lines[index].startTime.inMilliseconds,
        'endMs': lines[index].endTime.inMilliseconds,
      },
  ];

  // Determine sharing before making any replacement decisions: a secondary
  // segment can correspond to several shorter primary rows.
  ({List<List<int>> byPrimary, Set<int> shared}) _matchSecondaryLines(
    List<LyricLine> primary,
    List<LyricLine> secondary,
  ) {
    final byPrimary = <List<int>>[];
    final counts = <int, int>{};
    for (final line in primary) {
      final matches = _correspondingSecondaryLineIndices(
        primaryLine: line,
        secondaryLines: secondary,
        overlappingIndices: _overlappingLineIndices(line, secondary),
      );
      byPrimary.add(matches);
      for (final index in matches) {
        counts[index] = (counts[index] ?? 0) + 1;
      }
    }
    return (
      byPrimary: byPrimary,
      shared: {
        for (final entry in counts.entries)
          if (entry.value > 1) entry.key,
      },
    );
  }

  /// Select secondary rows that plausibly describe the same lyric as the
  /// primary row. Timestamp overlap is only a search window: a distinct
  /// ad-lib or omitted line can occur inside a long primary segment.
  List<int> _correspondingSecondaryLineIndices({
    required LyricLine primaryLine,
    required List<LyricLine> secondaryLines,
    required List<int> overlappingIndices,
  }) {
    return [
      for (final index in overlappingIndices)
        if (_isLikelySameLyricLine(primaryLine, secondaryLines[index])) index,
    ];
  }

  bool _isLikelySameLyricLine(LyricLine primaryLine, LyricLine secondaryLine) {
    final primaryText = _normalizeForComparison(primaryLine.text);
    final secondaryText = _normalizeForComparison(secondaryLine.text);
    if (primaryText.isEmpty || secondaryText.isEmpty) return false;
    if (primaryText == secondaryText) return true;

    final primaryContainsSecondary = primaryText.contains(secondaryText);
    final secondaryContainsPrimary = secondaryText.contains(primaryText);
    if (primaryContainsSecondary || secondaryContainsPrimary) {
      // One row's text sits inside the other's. Whether that is the same lyric
      // re-segmented or a genuinely different row is decided by the timestamps.
      final fullLine = primaryContainsSecondary ? primaryLine : secondaryLine;
      final fragmentLine = primaryContainsSecondary
          ? secondaryLine
          : primaryLine;

      // A row whose text is already inside the other engine's line and whose
      // time span sits inside that same line is the same lyric, re-segmented.
      // Inserting it cannot add words the user cannot already read; it only
      // duplicates them. Text-position pacing is deliberately not consulted
      // here: singers hold notes and ASR timings are noisy, so the proportional
      // estimate below rejects genuine fragments and floods the document.
      if (_spanContains(fullLine, fragmentLine)) return true;

      final fullText = primaryContainsSecondary ? primaryText : secondaryText;
      final fragmentText = primaryContainsSecondary
          ? secondaryText
          : primaryText;
      return _containedFragmentMatchesTimeline(
        fullText: fullText,
        fragmentText: fragmentText,
        fullLine: fullLine,
        fragmentLine: fragmentLine,
      );
    }

    final primaryDuration =
        (primaryLine.endTime - primaryLine.startTime).inMilliseconds;
    final secondaryDuration =
        (secondaryLine.endTime - secondaryLine.startTime).inMilliseconds;
    if (primaryDuration <= 0 || secondaryDuration <= 0) return false;

    final overlapStart = primaryLine.startTime > secondaryLine.startTime
        ? primaryLine.startTime
        : secondaryLine.startTime;
    final overlapEnd = primaryLine.endTime < secondaryLine.endTime
        ? primaryLine.endTime
        : secondaryLine.endTime;
    final overlapMs = (overlapEnd - overlapStart).inMilliseconds;
    final shorterDuration = primaryDuration < secondaryDuration
        ? primaryDuration
        : secondaryDuration;
    final longerDuration = primaryDuration > secondaryDuration
        ? primaryDuration
        : secondaryDuration;
    final overlapRatio = overlapMs <= 0 ? 0.0 : overlapMs / shorterDuration;
    final similarity = _textSimilarity(primaryLine.text, secondaryLine.text);

    // Lexically similar alternatives must also describe comparable time spans;
    // a short nested line inside a long segment is not enough.
    if (similarity >= 0.55 &&
        overlapRatio >= 0.65 &&
        longerDuration / shorterDuration <= 2.0) {
      return true;
    }

    // A strong boundary match is enough to pair different hypotheses for the
    // same segment, but merely sitting inside another line is not.
    final startDelta = (primaryLine.startTime - secondaryLine.startTime)
        .inMilliseconds
        .abs();
    final endDelta = (primaryLine.endTime - secondaryLine.endTime)
        .inMilliseconds
        .abs();
    return startDelta <= 350 &&
        endDelta <= 350 &&
        longerDuration / shorterDuration <= 2.0;
  }

  /// True when [inner]'s time span lies inside [outer]'s span, allowing the
  /// boundary jitter that two recognizers always disagree about.
  bool _spanContains(LyricLine outer, LyricLine inner) {
    const tolerance = Duration(milliseconds: 400);
    return inner.startTime >= outer.startTime - tolerance &&
        inner.endTime <= outer.endTime + tolerance;
  }

  bool _containedFragmentMatchesTimeline({
    required String fullText,
    required String fragmentText,
    required LyricLine fullLine,
    required LyricLine fragmentLine,
  }) {
    final fullDuration = (fullLine.endTime - fullLine.startTime).inMilliseconds;
    if (fullDuration <= 0 || fullText.isEmpty) return false;

    final fragmentStart = fullText.indexOf(fragmentText);
    if (fragmentStart < 0) return false;
    final fragmentEnd = fragmentStart + fragmentText.length;
    final isPrefix = fragmentStart / fullText.length <= 0.10;
    final trailingLength = fullText.length - fragmentEnd;
    final isSuffix = trailingLength / fullText.length <= 0.10;
    final startDelta = (fragmentLine.startTime - fullLine.startTime)
        .inMilliseconds
        .abs();
    final endDelta = (fragmentLine.endTime - fullLine.endTime).inMilliseconds
        .abs();

    if (isPrefix && startDelta <= 450) return true;
    if (isSuffix && endDelta <= 450) return true;

    // For an internal fragment, compare its observed boundaries with a loose
    // text-position estimate. The tolerance accounts for uneven singing pace;
    // when timing does not fit, retain the fragment as a review-only extra row.
    final expectedStartMs = (fullDuration * fragmentStart / fullText.length)
        .round();
    final expectedEndMs = (fullDuration * fragmentEnd / fullText.length)
        .round();
    final proportionalTolerance = (fullDuration * 0.18).round();
    final toleranceMs = proportionalTolerance > 350
        ? proportionalTolerance
        : 350;
    final expectedStart =
        fullLine.startTime + Duration(milliseconds: expectedStartMs);
    final expectedEnd =
        fullLine.startTime + Duration(milliseconds: expectedEndMs);
    final positionedStartDelta = (fragmentLine.startTime - expectedStart)
        .inMilliseconds
        .abs();
    final positionedEndDelta = (fragmentLine.endTime - expectedEnd)
        .inMilliseconds
        .abs();

    return positionedStartDelta <= toleranceMs &&
        positionedEndDelta <= toleranceMs;
  }

  /// Retain useful lines found only by the secondary recognizer instead of
  /// silently discarding them. They are inserted on the time axis with a
  /// deliberately capped confidence so the editor forces human review.
  _MergedTimeline _mergeUnmatchedSecondaryLines({
    required List<LyricLine> primaryLines,
    required List<LyricLine> secondaryLines,
    required Set<int> matchedSecondaryIndices,
    String? secondaryEngine,
  }) {
    final entries = <_MergedTimelineEntry>[
      for (var index = 0; index < primaryLines.length; index++)
        _MergedTimelineEntry(
          line: primaryLines[index],
          primaryIndex: index,
          secondaryOnly: false,
        ),
    ];
    final segmentationOnly = <Map<String, dynamic>>[];

    for (var index = 0; index < secondaryLines.length; index++) {
      if (matchedSecondaryIndices.contains(index)) continue;
      final line = secondaryLines[index];
      if (line.text.trim().isEmpty ||
          line.startTime.isNegative ||
          line.endTime <= line.startTime) {
        continue;
      }
      final covering = _segmentationCoverage(line, primaryLines);
      if (covering != null) {
        // Every word of this row is already on screen, split across the
        // primary rows it straddles. Inserting it would show those words twice
        // (the "repeated line" users report), so it is recorded instead.
        segmentationOnly.add({
          'text': line.text,
          'startMs': line.startTime.inMilliseconds,
          'endMs': line.endTime.inMilliseconds,
          'coveredByPrimaryLineIndices': covering,
        });
        continue;
      }
      final fuzzyCovering = _fuzzyPrimaryDuplicateCoverage(line, primaryLines);
      if (fuzzyCovering != null) {
        segmentationOnly.add({
          'text': line.text,
          'startMs': line.startTime.inMilliseconds,
          'endMs': line.endTime.inMilliseconds,
          'coveredByPrimaryLineIndices': fuzzyCovering.indices,
          'reason': fuzzyCovering.reason,
        });
        continue;
      }
      final fittedLine = _fitSecondaryIntoFreeGap(line, primaryLines);
      if (fittedLine == null) {
        segmentationOnly.add({
          'text': line.text,
          'startMs': line.startTime.inMilliseconds,
          'endMs': line.endTime.inMilliseconds,
          'reason': 'subsumed_by_primary_span',
        });
        continue;
      }
      entries.add(
        _MergedTimelineEntry(
          line: fittedLine.copyWith(
            confidence: fittedLine.confidence.clamp(0, 60).toInt(),
            // The clamped value is this service's review policy, not the
            // engine's score, so it is labelled as a heuristic.
            confidenceSource: LyricConfidenceSource.heuristic,
          ),
          primaryIndex: null,
          secondaryOnly: true,
          engineConfidence: line.confidenceSource == LyricConfidenceSource.model
              ? line.confidence
              : null,
        ),
      );
    }

    entries.sort((left, right) {
      final byStart = left.line.startTime.compareTo(right.line.startTime);
      if (byStart != 0) return byStart;
      final byEnd = left.line.endTime.compareTo(right.line.endTime);
      if (byEnd != 0) return byEnd;
      // Preserve the primary row before a secondary suggestion at identical
      // times so existing lyric rows remain stable in tie cases.
      if (left.secondaryOnly != right.secondaryOnly) {
        return left.secondaryOnly ? 1 : -1;
      }
      return (left.primaryIndex ?? 0).compareTo(right.primaryIndex ?? 0);
    });

    final nonOverlappingEntries = _enforceNonOverlappingTimeline(
      entries,
      segmentationOnly: segmentationOnly,
    );

    final primaryIndexToMergedIndex = <int, int>{};
    final secondaryOnlyLineIndices = <int>[];
    final suggestions = <SecondaryOnlySuggestion>[];
    final mergedLines = <LyricLine>[];
    for (var index = 0; index < nonOverlappingEntries.length; index++) {
      final entry = nonOverlappingEntries[index];
      mergedLines.add(entry.line);
      final primaryIndex = entry.primaryIndex;
      if (primaryIndex != null) {
        primaryIndexToMergedIndex[primaryIndex] = index;
      }
      if (entry.secondaryOnly) {
        secondaryOnlyLineIndices.add(index);
        suggestions.add(
          SecondaryOnlySuggestion(
            text: entry.line.text,
            startMs: entry.line.startTime.inMilliseconds,
            endMs: entry.line.endTime.inMilliseconds,
            engine: secondaryEngine,
            engineConfidence: entry.engineConfidence,
          ),
        );
      }
    }

    return _MergedTimeline(
      lines: List.unmodifiable(mergedLines),
      primaryIndexToMergedIndex: Map.unmodifiable(primaryIndexToMergedIndex),
      secondaryOnlyLineIndices: List.unmodifiable(secondaryOnlyLineIndices),
      suggestions: List.unmodifiable(suggestions),
      segmentationOnly: List.unmodifiable(segmentationOnly),
    );
  }

  static const Duration _minSecondaryFreeGap = Duration(milliseconds: 150);

  /// Fits a secondary-only line into the largest uncovered time interval left
  /// by [primaryLines] inside `[secondary.startTime, secondary.endTime]`.
  ///
  /// When primary lines completely cover the secondary span:
  /// - If the secondary text substantially repeats overlapping primary words
  ///   (lexical containment >= 0.45), returns null so it is suppressed as a
  ///   re-segmentation duplicate instead of colliding on the timeline.
  /// - If the secondary text is genuinely novel (e.g. an ad-lib heard only by
  ///   the second engine), returns it unchanged so
  ///   [_enforceNonOverlappingTimeline] keeps it while resolving the overlap.
  LyricLine? _fitSecondaryIntoFreeGap(
    LyricLine secondary,
    List<LyricLine> primaryLines,
  ) {
    final secStart = secondary.startTime;
    final secEnd = secondary.endTime;
    var gaps = <(Duration, Duration)>[(secStart, secEnd)];
    final overlappingPrimary = <LyricLine>[];

    for (final primary in primaryLines) {
      if (primary.endTime <= secStart || primary.startTime >= secEnd) continue;
      overlappingPrimary.add(primary);
      final nextGaps = <(Duration, Duration)>[];
      for (final (gStart, gEnd) in gaps) {
        if (primary.endTime <= gStart || primary.startTime >= gEnd) {
          nextGaps.add((gStart, gEnd));
          continue;
        }
        if (primary.startTime > gStart) {
          nextGaps.add((gStart, primary.startTime));
        }
        if (primary.endTime < gEnd) {
          nextGaps.add((primary.endTime, gEnd));
        }
      }
      gaps = nextGaps;
    }

    if (overlappingPrimary.isEmpty) return secondary;

    if (gaps.isNotEmpty) {
      var bestStart = gaps.first.$1;
      var bestEnd = gaps.first.$2;
      var bestDur = bestEnd - bestStart;
      for (var i = 1; i < gaps.length; i++) {
        final (s, e) = gaps[i];
        final d = e - s;
        if (d > bestDur) {
          bestStart = s;
          bestEnd = e;
          bestDur = d;
        }
      }
      if (bestDur >= _minSecondaryFreeGap) {
        if (bestStart == secStart && bestEnd == secEnd) return secondary;
        return _clampLineToSpan(secondary, bestStart, bestEnd);
      }
    }

    // No free gap left: drop only if this row duplicates overlapping primary
    // words; preserve genuinely novel secondary-only lyrics (ad-libs).
    final secTokens = _comparisonTokens(secondary.text);
    final priTokens = _comparisonTokens(
      [for (final p in overlappingPrimary) p.text].join(' '),
    );
    if (secTokens.isNotEmpty &&
        priTokens.isNotEmpty &&
        _fuzzyTokenContainment(secTokens, priTokens) >= 0.45) {
      return null;
    }
    return secondary;
  }

  /// Ensures adjacent merged entries never overlap on the timeline while
  /// preserving every surviving row.
  static List<_MergedTimelineEntry> _enforceNonOverlappingTimeline(
    List<_MergedTimelineEntry> sortedEntries, {
    required List<Map<String, dynamic>> segmentationOnly,
  }) {
    if (sortedEntries.length <= 1) return sortedEntries;
    final result = <_MergedTimelineEntry>[];
    for (final entry in sortedEntries) {
      if (result.isEmpty) {
        result.add(entry);
        continue;
      }
      final prev = result.last;
      if (entry.line.startTime >= prev.line.endTime) {
        result.add(entry);
        continue;
      }
      if (entry.secondaryOnly) {
        // If this secondary row has enough room after prev.endTime, trim its
        // start; otherwise trim prev.endTime to entry.startTime (keeping both
        // rows non-overlapping in order).
        final afterPrevDur = entry.line.endTime - prev.line.endTime;
        if (afterPrevDur >= _minSecondaryFreeGap) {
          result.add(
            _MergedTimelineEntry(
              line: _clampLineToSpan(
                entry.line,
                prev.line.endTime,
                entry.line.endTime,
              ),
              primaryIndex: entry.primaryIndex,
              secondaryOnly: true,
              engineConfidence: entry.engineConfidence,
            ),
          );
        } else if (entry.line.startTime >
            prev.line.startTime + _minSecondaryFreeGap) {
          result[result.length - 1] = _MergedTimelineEntry(
            line: _clampLineToSpan(
              prev.line,
              prev.line.startTime,
              entry.line.startTime,
            ),
            primaryIndex: prev.primaryIndex,
            secondaryOnly: prev.secondaryOnly,
            engineConfidence: prev.engineConfidence,
          );
          result.add(entry);
        } else {
          // Both start at virtually the same instant: place the secondary row
          // immediately after prev so neither overlaps nor disappears.
          final origDur = entry.line.endTime - entry.line.startTime;
          final slotDur = origDur >= _minSecondaryFreeGap
              ? origDur
              : _minSecondaryFreeGap;
          result.add(
            _MergedTimelineEntry(
              line: _clampLineToSpan(
                entry.line,
                prev.line.endTime,
                prev.line.endTime + slotDur,
              ),
              primaryIndex: entry.primaryIndex,
              secondaryOnly: true,
              engineConfidence: entry.engineConfidence,
            ),
          );
        }
      } else if (prev.secondaryOnly) {
        final newEnd = entry.line.startTime;
        final newStart = prev.line.startTime;
        if (newEnd - newStart < _minSecondaryFreeGap) {
          segmentationOnly.add({
            'text': prev.line.text,
            'startMs': prev.line.startTime.inMilliseconds,
            'endMs': prev.line.endTime.inMilliseconds,
            'reason': 'collapsed_by_primary_overlap',
          });
          result.removeLast();
        } else {
          result[result.length - 1] = _MergedTimelineEntry(
            line: _clampLineToSpan(prev.line, newStart, newEnd),
            primaryIndex: prev.primaryIndex,
            secondaryOnly: true,
            engineConfidence: prev.engineConfidence,
          );
        }
        result.add(entry);
      } else {
        // Both rows belong to the primary engine; preserve primary timing
        // verbatim so fusion never mutates untouched primary timestamps.
        result.add(entry);
      }
    }
    return result;
  }

  static LyricLine _clampLineToSpan(
    LyricLine line,
    Duration start,
    Duration end,
  ) {
    final clampedWords = line.words.isEmpty
        ? line.words
        : [
            for (final w in line.words)
              LyricWordTiming(
                text: w.text,
                start: w.start < start
                    ? start
                    : (w.start > end ? end : w.start),
                end: w.end < start ? start : (w.end > end ? end : w.end),
              ),
          ];
    return line.copyWith(startTime: start, endTime: end, words: clampedWords);
  }

  /// Returns the primary row indices whose concatenated text contains the
  /// whole secondary row, when that row straddles a primary line boundary.
  ///
  /// Two recognisers often cut the same sung phrase at different places:
  /// primary "I walk the line | under neon light", secondary "the line under
  /// neon". The secondary row adds no words, yet it overlaps no single primary
  /// row closely enough to be paired. Only a contiguous run of at least two
  /// primary rows qualifies, the secondary span must lie inside their union,
  /// and the full normalised text must appear in their joined text — a novel
  /// word, an ad-lib or a harmony line fails that test and stays a suggestion.
  List<int>? _segmentationCoverage(
    LyricLine secondary,
    List<LyricLine> primaryLines,
  ) {
    const tolerance = Duration(milliseconds: 400);
    final fragment = _normalizeForComparison(secondary.text);
    // Very short fragments ("oh", "yeah") are too easy to find by accident.
    if (fragment.runes.length < 4) return null;
    final overlapping = <int>[
      for (var index = 0; index < primaryLines.length; index++)
        if (primaryLines[index].endTime > secondary.startTime &&
            primaryLines[index].startTime < secondary.endTime)
          index,
    ];
    if (overlapping.length < 2) return null;
    for (var index = 1; index < overlapping.length; index++) {
      if (overlapping[index] != overlapping[index - 1] + 1) return null;
    }
    final first = primaryLines[overlapping.first];
    final last = primaryLines[overlapping.last];
    if (secondary.startTime < first.startTime - tolerance ||
        secondary.endTime > last.endTime + tolerance) {
      return null;
    }
    // It must really straddle the boundary: a row that sits almost entirely
    // inside one primary row and grazes the next is a different situation
    // (handled by the containment rules), not a re-segmentation.
    final secondaryMs =
        (secondary.endTime - secondary.startTime).inMilliseconds;
    int overlapMs(LyricLine primary) {
      final start = primary.startTime > secondary.startTime
          ? primary.startTime
          : secondary.startTime;
      final end = primary.endTime < secondary.endTime
          ? primary.endTime
          : secondary.endTime;
      return (end - start).inMilliseconds;
    }

    if (overlapMs(first) < secondaryMs * 0.15 ||
        overlapMs(last) < secondaryMs * 0.15) {
      return null;
    }
    // Normalisation drops spaces and punctuation, so joining the rows directly
    // reproduces the phrase across the boundary.
    final joined = [
      for (final index in overlapping)
        _normalizeForComparison(primaryLines[index].text),
    ].join();
    return joined.contains(fragment) ? List.unmodifiable(overlapping) : null;
  }

  /// Suppresses secondary-only rows that are tiny overlapping fragments (e.g.
  /// `"I'm"`, `"on"`, `"Oh"`) or fuzzy duplicates of temporally overlapping
  /// primary rows (e.g. Qwen `"Now my love is crazy She screams like a bird"`
  /// overlapping Whisper `"Now our love is crazy"` + `"she screams like a bird"`).
  ///
  /// Genuine missing lines sitting in empty gaps with low lexical overlap are
  /// untouched and remain as secondary-only review suggestions.
  ({List<int> indices, String reason})? _fuzzyPrimaryDuplicateCoverage(
    LyricLine secondary,
    List<LyricLine> primaryLines,
  ) {
    final norm = _normalizeForComparison(secondary.text);
    if (norm.isEmpty) return null;

    // Require genuine temporal overlap (never swallow a missing chorus line
    // sitting in an empty gap between verses).
    final overlapping = <int>[
      for (var i = 0; i < primaryLines.length; i++)
        if (primaryLines[i].endTime > secondary.startTime &&
            primaryLines[i].startTime < secondary.endTime)
          i,
    ];
    if (overlapping.isEmpty) return null;

    final secMs = (secondary.endTime - secondary.startTime).inMilliseconds;
    if (secMs <= 0) return null;

    // Tiny stub fragments ("I'm", "on", "Oh") are suppressed only when wholly
    // contained inside a single overlapping primary row's normalized text
    // (preserving cross-boundary contract tests like "wo" in "now|oh").
    if (norm.runes.length < 4) {
      for (final idx in overlapping) {
        final priNorm = _normalizeForComparison(primaryLines[idx].text);
        if (priNorm.contains(norm)) {
          return (indices: [idx], reason: 'tiny_overlapping_fragment');
        }
      }
      return null;
    }

    // Only apply fuzzy multi-row duplicate suppression to substantial rows
    // (>= 5 tokens or >= 16 runes), so short grazing/re-cut review tests
    // ("seven eight", "the line beneath neon") remain protected.
    final secTokens = _comparisonTokens(secondary.text);
    final isSubstantial = secTokens.length >= 5 || norm.runes.length >= 16;
    if (!isSubstantial) return null;

    // Require meaningful overlap across the matched span (>= 35% of secondary
    // duration).
    final overlapMsTotal = _unionOverlapMs(
      secondary,
      primaryLines,
      overlapping,
    );
    if (overlapMsTotal < secMs * 0.35) return null;

    final joinedPrimaryText = [
      for (final idx in overlapping) primaryLines[idx].text,
    ].join(' ');
    final priTokens = _comparisonTokens(joinedPrimaryText);
    if (secTokens.isEmpty || priTokens.isEmpty) return null;

    final tokenContainment = _fuzzyTokenContainment(secTokens, priTokens);
    if (tokenContainment >= 0.78) {
      return (
        indices: List.unmodifiable(overlapping),
        reason: 'fuzzy_overlapping_duplicate',
      );
    }

    // For spaceless scripts (CJK), check normalized character bigram coverage.
    if (_isMostlySpaceless(norm) && norm.runes.length >= 8) {
      final priNorm = _normalizeForComparison(joinedPrimaryText);
      final bigramContainment = _bigramContainment(norm, priNorm);
      if (bigramContainment >= 0.78) {
        return (
          indices: List.unmodifiable(overlapping),
          reason: 'fuzzy_overlapping_duplicate',
        );
      }
    }
    return null;
  }

  static int _unionOverlapMs(
    LyricLine secondary,
    List<LyricLine> primaryLines,
    List<int> indices,
  ) {
    final s = secondary.startTime.inMilliseconds;
    final e = secondary.endTime.inMilliseconds;
    final spans = <(int, int)>[];
    for (final i in indices) {
      final start = primaryLines[i].startTime.inMilliseconds;
      final end = primaryLines[i].endTime.inMilliseconds;
      final os = start > s ? start : s;
      final oe = end < e ? end : e;
      if (oe > os) spans.add((os, oe));
    }
    if (spans.isEmpty) return 0;
    spans.sort((a, b) => a.$1.compareTo(b.$1));
    var total = 0;
    var curS = spans.first.$1;
    var curE = spans.first.$2;
    for (var i = 1; i < spans.length; i++) {
      final (ns, ne) = spans[i];
      if (ns <= curE) {
        if (ne > curE) curE = ne;
      } else {
        total += curE - curS;
        curS = ns;
        curE = ne;
      }
    }
    total += curE - curS;
    return total;
  }

  static List<String> _comparisonTokens(String text) {
    final lower = text.toLowerCase();
    final tokens = <String>[];
    final wordMatches = RegExp(
      r"[a-z0-9\u00C0-\u024F\u0400-\u04FF]+|[\u3040-\u30FF\u3400-\u9FFF\uAC00-\uD7AF]",
    ).allMatches(lower);
    for (final m in wordMatches) {
      final token = m.group(0);
      if (token != null && token.isNotEmpty) tokens.add(token);
    }
    return tokens;
  }

  static double _fuzzyTokenContainment(
    List<String> secondary,
    List<String> primary,
  ) {
    final remaining = List<String>.of(primary);
    var matched = 0;
    for (final sec in secondary) {
      var foundAt = -1;
      for (var i = 0; i < remaining.length; i++) {
        final pri = remaining[i];
        if (sec == pri) {
          foundAt = i;
          break;
        }
        if (sec.length >= 4 &&
            pri.length >= 4 &&
            (sec.length - pri.length).abs() <= 1 &&
            _isEditDistanceAtMostOne(sec, pri)) {
          foundAt = i;
          break;
        }
      }
      if (foundAt >= 0) {
        matched++;
        remaining.removeAt(foundAt);
      }
    }
    return matched / secondary.length;
  }

  static bool _isEditDistanceAtMostOne(String a, String b) {
    if (a == b) return true;
    final lenDiff = a.length - b.length;
    if (lenDiff.abs() > 1) return false;
    var i = 0;
    var j = 0;
    var edits = 0;
    while (i < a.length && j < b.length) {
      if (a.codeUnitAt(i) == b.codeUnitAt(j)) {
        i++;
        j++;
        continue;
      }
      edits++;
      if (edits > 1) return false;
      if (a.length > b.length) {
        i++;
      } else if (b.length > a.length) {
        j++;
      } else {
        i++;
        j++;
      }
    }
    if (i < a.length || j < b.length) edits++;
    return edits <= 1;
  }

  static bool _isMostlySpaceless(String normalized) {
    var cjk = 0;
    var total = 0;
    for (final rune in normalized.runes) {
      total++;
      if ((rune >= 0x3040 && rune <= 0x30FF) ||
          (rune >= 0x3400 && rune <= 0x9FFF) ||
          (rune >= 0xAC00 && rune <= 0xD7AF)) {
        cjk++;
      }
    }
    return total > 0 && cjk / total >= 0.5;
  }

  static double _bigramContainment(String secondary, String primary) {
    final secRunes = secondary.runes.toList(growable: false);
    final priRunes = primary.runes.toList(growable: false);
    if (secRunes.length < 2 || priRunes.length < 2) return 0;
    final priBigrams = <String>{};
    for (var i = 0; i < priRunes.length - 1; i++) {
      priBigrams.add('${priRunes[i]}:${priRunes[i + 1]}');
    }
    var hits = 0;
    final total = secRunes.length - 1;
    for (var i = 0; i < total; i++) {
      if (priBigrams.contains('${secRunes[i]}:${secRunes[i + 1]}')) hits++;
    }
    return hits / total;
  }

  List<Map<String, dynamic>> _remapCandidateIndices(
    List<Map<String, dynamic>> candidates,
    Map<int, int> primaryIndexToMergedIndex,
  ) {
    return [
      for (final candidate in candidates)
        () {
          final remapped = Map<String, dynamic>.from(candidate);
          final index = remapped['lineIndex'];
          if (index is num) {
            remapped['lineIndex'] =
                primaryIndexToMergedIndex[index.toInt()] ?? index.toInt();
          }
          return remapped;
        }(),
    ];
  }

  double _durationRatio(LyricLine qwenLine, List<LyricLine> whisperLines) {
    if (whisperLines.isEmpty) return 0.0;

    final qwenDuration = (qwenLine.endTime - qwenLine.startTime).inMilliseconds;
    final whisperStart = whisperLines
        .map((line) => line.startTime)
        .reduce((a, b) => a < b ? a : b);
    final whisperEnd = whisperLines
        .map((line) => line.endTime)
        .reduce((a, b) => a > b ? a : b);
    final whisperDuration = (whisperEnd - whisperStart).inMilliseconds;

    if (qwenDuration <= 0 || whisperDuration <= 0) return 0.0;
    return whisperDuration / qwenDuration;
  }

  int _candidatePriority({
    required LyricLine qwenLine,
    required double similarity,
  }) {
    final confidenceRisk = 100 - qwenLine.confidence;
    final disagreementRisk = ((1.0 - similarity) * 100).round();
    final repetitionRisk = _hasSuspiciousRepetition(qwenLine.text) ? 35 : 0;
    return confidenceRisk + disagreementRisk + repetitionRisk;
  }

  _CandidateDecision _decideCandidate({
    required LyricLine qwenLine,
    required String whisperText,
    required int whisperConfidence,
    required LyricConfidenceSource whisperConfidenceSource,
    required double similarity,
    required double durationRatio,
  }) {
    final qwenSuspicious = _hasSuspiciousRepetition(qwenLine.text);
    final whisperSuspicious = _hasSuspiciousRepetition(whisperText);

    final timingCompatible = durationRatio >= 0.55 && durationRatio <= 1.80;
    final modelConfidenceComparable =
        qwenLine.confidenceSource == LyricConfidenceSource.model &&
        whisperConfidenceSource == LyricConfidenceSource.model;

    if (modelConfidenceComparable &&
        timingCompatible &&
        qwenSuspicious &&
        !whisperSuspicious &&
        whisperConfidence >= 55 &&
        similarity < 0.82) {
      return _CandidateDecision(
        useWhisper: true,
        outputConfidence: whisperConfidence.clamp(55, 85).toInt(),
        reason: 'qwen_repetition',
      );
    }

    if (modelConfidenceComparable &&
        timingCompatible &&
        qwenLine.confidence <= 45 &&
        !whisperSuspicious &&
        whisperConfidence >= qwenLine.confidence + 12 &&
        similarity < 0.75) {
      return _CandidateDecision(
        useWhisper: true,
        outputConfidence: whisperConfidence.clamp(50, 85).toInt(),
        reason: 'whisper_materially_stronger',
      );
    }

    return _CandidateDecision(
      useWhisper: false,
      outputConfidence: qwenLine.confidence,
      reason: similarity < _reviewDisagreementThreshold
          ? 'engine_disagreement_review'
          : 'keep_qwen_primary',
    );
  }

  bool _looksTimingSuspicious(LyricLine line) {
    final duration = line.endTime - line.startTime;
    if (duration > const Duration(seconds: 10)) return true;
    if (duration < const Duration(milliseconds: 300) &&
        line.text.trim().length > 8) {
      return true;
    }
    return false;
  }

  String _joinFallbackLines(List<LyricLine> lines) {
    final parts = lines
        .map((line) => line.text.trim())
        .where((text) => text.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '';

    final combined = parts.join();
    final containsCjk = RegExp(
      r'[\u3400-\u9fff\u3040-\u30ff]',
    ).hasMatch(combined);
    return parts.join(containsCjk ? '' : ' ').trim();
  }

  LyricConfidenceSource _aggregateConfidenceSource(List<LyricLine> lines) {
    if (lines.isEmpty ||
        lines.any(
          (line) => line.confidenceSource == LyricConfidenceSource.unscored,
        )) {
      return LyricConfidenceSource.unscored;
    }
    if (lines.any(
      (line) => line.confidenceSource == LyricConfidenceSource.heuristic,
    )) {
      return LyricConfidenceSource.heuristic;
    }
    return LyricConfidenceSource.model;
  }

  int _averageConfidence(List<LyricLine> lines) {
    if (lines.isEmpty) return 0;
    final total = lines.fold<int>(0, (sum, line) => sum + line.confidence);
    return (total / lines.length).round().clamp(0, 100).toInt();
  }

  double _textSimilarity(String left, String right) {
    return _textComparison.similarity(left, right);
  }

  String _normalizeForComparison(String value) {
    return _textComparison.normalize(value);
  }

  bool _hasSuspiciousRepetition(String text) {
    return _textComparison.hasSuspiciousRepetition(text);
  }

  // Child terminal events describe one engine, not the overall operation.
  TranscriptionStage _nonTerminalStage(TranscriptionStage stage) {
    switch (stage) {
      case TranscriptionStage.completed:
      case TranscriptionStage.failed:
      case TranscriptionStage.cancelled:
        return TranscriptionStage.transcribing;
      default:
        return stage;
    }
  }

  void _emit(TranscriptionStage stage, double progress, String message) {
    if (_progressController.isClosed) return;
    _progressController.add(
      TranscriptionProgress(
        stage: stage,
        progress: progress.clamp(0.0, 1.0).toDouble(),
        message: message,
      ),
    );
  }

  void _throwIfCancelled() {
    if (_cancelRequested) {
      throw const _HighQualityCancelledException();
    }
  }

  @override
  Future<void> cancel() async {
    if (!_running) return;
    _cancelRequested = true;
    final process = _sharedNormalizationProcess;
    if (process != null) await _processSupervisor.terminate(process);
    await Future.wait([primary.cancel(), fallback.cancel()]);
  }

  @override
  Future<void> dispose() async {
    _cancelRequested = true;
    final process = _sharedNormalizationProcess;
    if (process != null) await _processSupervisor.terminate(process);
    await primary.dispose();
    await fallback.dispose();
    await _progressController.close();
  }
}

class _MergeResult {
  final List<LyricLine> lines;
  final List<Map<String, dynamic>> candidates;
  final int appliedCount;
  final List<int> secondaryOnlyLineIndices;
  final List<SecondaryOnlySuggestion> suggestions;
  final List<Map<String, dynamic>> segmentationOnlySecondary;
  final Map<String, dynamic> timingEvidence;

  /// What the fusion step did with each Whisper loop (empty when none).
  final List<Map<String, dynamic>> whisperLoops;

  const _MergeResult({
    required this.lines,
    required this.candidates,
    required this.appliedCount,
    required this.timingEvidence,
    this.secondaryOnlyLineIndices = const [],
    this.suggestions = const [],
    this.segmentationOnlySecondary = const [],
    this.whisperLoops = const [],
  });
}

class _MergedTimeline {
  final List<LyricLine> lines;
  final Map<int, int> primaryIndexToMergedIndex;
  final List<int> secondaryOnlyLineIndices;
  final List<SecondaryOnlySuggestion> suggestions;
  final List<Map<String, dynamic>> segmentationOnly;

  const _MergedTimeline({
    required this.lines,
    required this.primaryIndexToMergedIndex,
    required this.secondaryOnlyLineIndices,
    required this.suggestions,
    required this.segmentationOnly,
  });
}

class _MergedTimelineEntry {
  final LyricLine line;
  final int? primaryIndex;
  final bool secondaryOnly;
  final int? engineConfidence;

  const _MergedTimelineEntry({
    required this.line,
    required this.primaryIndex,
    required this.secondaryOnly,
    this.engineConfidence,
  });
}

class _RankedCandidate {
  final int priority;
  final Map<String, dynamic> data;
  final _CandidateDecision? decision;
  final _AlternativeDecision? alternativeDecision;

  const _RankedCandidate({
    required this.priority,
    required this.data,
    this.decision,
    this.alternativeDecision,
  });
}

class _AlternativeDecision {
  final bool useAlternative;
  final int outputConfidence;
  final String reason;

  const _AlternativeDecision({
    required this.useAlternative,
    required this.outputConfidence,
    required this.reason,
  });
}

class _CandidateDecision {
  final bool useWhisper;
  final int outputConfidence;
  final String reason;

  const _CandidateDecision({
    required this.useWhisper,
    required this.outputConfidence,
    required this.reason,
  });
}

class _HighQualityCancelledException implements Exception {
  const _HighQualityCancelledException();
}
