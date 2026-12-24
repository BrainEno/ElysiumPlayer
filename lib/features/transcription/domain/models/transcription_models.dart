import '../../../lyrics/domain/models/chinese_script_preference.dart';
import '../../../lyrics/domain/text/chinese_script_converter.dart';
import '../../../project/domain/models/lyric_document.dart';
import 'vocal_gap_fill_models.dart';
import 'vocal_separation_models.dart';
import 'whisper_decoding_policy.dart';

export 'vocal_gap_fill_models.dart' show VocalGapFillPreference;
export 'vocal_separation_models.dart'
    show VocalSeparationPreference, VocalSeparationProvider;
export 'whisper_decoding_policy.dart'
    show RecognitionHints, WhisperDecodingProfile, WhisperDecodingProfileId;

enum TranscriptionStage {
  validating,
  preprocessing,
  loadingModel,
  transcribing,
  aligning,
  fallback,
  parsing,
  completed,
  cancelled,
  failed,
}

enum TranscriptionMode { highestQuality, whisperOnly }

enum TranscriptionProfilePreference {
  automatic,
  rtx5080HighQuality,
  intelMacHighQuality,
  custom,
}

enum TranscriptionEngineOrder { qwenPrimary, whisperPrimary }

class TranscriptionHardwareInfo {
  final String operatingSystem;
  final String architecture;
  final String? cpuName;
  final String? gpuName;
  final int? gpuMemoryMb;
  final int? systemMemoryMb;

  const TranscriptionHardwareInfo({
    required this.operatingSystem,
    required this.architecture,
    this.cpuName,
    this.gpuName,
    this.gpuMemoryMb,
    this.systemMemoryMb,
  });

  bool get isIntelMac =>
      operatingSystem == 'macos' &&
      (architecture == 'x86_64' || architecture == 'amd64');

  bool get isWindowsNvidia =>
      operatingSystem == 'windows' &&
      (gpuName?.toLowerCase().contains('nvidia') == true ||
          gpuName?.toLowerCase().contains('geforce') == true);

  bool get isRtx5080 =>
      isWindowsNvidia && gpuName?.toLowerCase().contains('rtx 5080') == true;
}

class ResolvedTranscriptionProfile {
  final TranscriptionProfilePreference profile;
  final String label;
  final String description;
  final TranscriptionHardwareInfo hardware;
  final TranscriptionConfig config;

  const ResolvedTranscriptionProfile({
    required this.profile,
    required this.label,
    required this.description,
    required this.hardware,
    required this.config,
  });
}

class TranscriptionConfig {
  final TranscriptionMode mode;
  final TranscriptionProfilePreference profilePreference;
  final TranscriptionEngineOrder engineOrder;

  // Qwen3-ASR native runtime
  final String qwenExecutable;
  final String qwenModelPath;
  final String qwenAlignerModelPath;
  final String qwenDevice;
  final String qwenDtype;

  // Whisper runtime
  final String whisperExecutable;
  final String modelPath;

  /// whisper.cpp decoding profile. [WhisperDecodingProfile.lyrics] only adds
  /// flags the runtime advertises and falls back to the standard command line
  /// otherwise; see `WhisperDecodingPolicy`.
  final WhisperDecodingProfile whisperDecodingProfile;

  // Shared processing
  final String ffmpegExecutable;
  final String language;
  final String downloadProxy;

  // Highest-quality review policy
  final int fallbackConfidenceThreshold;
  final int maxFallbackSegments;

  /// Simplified/traditional handling for Chinese drafts. Applied once, when a
  /// new recognition draft is written; see `ChineseScriptUnificationService`.
  final ChineseScriptPreference chineseScriptPreference;

  /// Whether recognition first separates the lead vocal from the song
  /// (D-043). Only takes effect where a separator bundle exists (Windows
  /// x64) and the project has no vocal stem the user imported.
  final VocalSeparationPreference vocalSeparation;

  /// Execution provider for `lyricforge-separator` (`auto` tries DirectML
  /// first with automatic CPU fallback; `cpu` pins CPU directly).
  final VocalSeparationProvider vocalSeparationProvider;

  /// Whether recognition ends by recognising the stretches the vocal check
  /// found singing but no row in, and inserting what it hears (D-047). Only
  /// takes effect when the vocal check ran on a vocal stem.
  final VocalGapFillPreference vocalGapFill;

  const TranscriptionConfig({
    this.mode = TranscriptionMode.highestQuality,
    this.profilePreference = TranscriptionProfilePreference.automatic,
    this.engineOrder = TranscriptionEngineOrder.qwenPrimary,
    this.qwenExecutable = '',
    this.qwenModelPath = 'Qwen/Qwen3-ASR-1.7B',
    this.qwenAlignerModelPath = 'Qwen/Qwen3-ForcedAligner-0.6B',
    this.qwenDevice = 'cuda',
    this.qwenDtype = 'bf16',
    required this.whisperExecutable,
    required this.modelPath,
    this.whisperDecodingProfile = WhisperDecodingProfile.lyrics,
    this.ffmpegExecutable = 'ffmpeg',
    this.language = 'auto',
    this.downloadProxy = '',
    this.fallbackConfidenceThreshold = 70,
    this.maxFallbackSegments = 20,
    this.chineseScriptPreference = ChineseScriptPreference.auto,
    this.vocalSeparation = VocalSeparationPreference.automatic,
    this.vocalSeparationProvider = VocalSeparationProvider.auto,
    this.vocalGapFill = VocalGapFillPreference.automatic,
  });

  /// The script Chinese output should end up in, when one is known: the
  /// explicit preference, else the script the language tag implies
  /// (`zh-TW`, `zh-Hans`). Null means "whatever the engines produce".
  ChineseScriptTarget? get chineseScriptOutputTarget =>
      chineseScriptPreference.explicitTarget ??
      (chineseScriptPreference == ChineseScriptPreference.keep
          ? null
          : ChineseLanguageTag.impliedTarget(language));

  bool get isWhisperConfigured =>
      whisperExecutable.trim().isNotEmpty && modelPath.trim().isNotEmpty;

  bool get isQwenConfigured =>
      qwenExecutable.trim().isNotEmpty &&
      qwenModelPath.trim().isNotEmpty &&
      qwenAlignerModelPath.trim().isNotEmpty;

  /// Whether both engines are wired up, i.e. a highest-quality run will really
  /// compare two opinions.
  bool get isHighQualityConfigured => isQwenConfigured && isWhisperConfigured;

  /// Whether this configuration can produce lyrics at all.
  ///
  /// Whisper is the baseline every local setup can reach, so a highest-quality
  /// configuration is usable without Qwen: the run degrades to Whisper and
  /// records why. Treating the missing second engine as a configuration error
  /// meant one driver update or a moved model file left the user with "no song
  /// can be recognised", even though Whisper was fine all along.
  bool get isConfigured => isWhisperConfigured;

  /// True when this request will actually run two engines.
  bool get runsDualEngine =>
      mode == TranscriptionMode.highestQuality && isHighQualityConfigured;

  /// True when the request asks for two engines but will be downgraded.
  bool get willDegradeToWhisper =>
      mode == TranscriptionMode.highestQuality &&
      isWhisperConfigured &&
      !isQwenConfigured;

  TranscriptionConfig copyWith({
    TranscriptionMode? mode,
    TranscriptionProfilePreference? profilePreference,
    TranscriptionEngineOrder? engineOrder,
    String? qwenExecutable,
    String? qwenModelPath,
    String? qwenAlignerModelPath,
    String? qwenDevice,
    String? qwenDtype,
    String? whisperExecutable,
    String? modelPath,
    WhisperDecodingProfile? whisperDecodingProfile,
    String? ffmpegExecutable,
    String? language,
    String? downloadProxy,
    int? fallbackConfidenceThreshold,
    int? maxFallbackSegments,
    ChineseScriptPreference? chineseScriptPreference,
    VocalSeparationPreference? vocalSeparation,
    VocalSeparationProvider? vocalSeparationProvider,
    VocalGapFillPreference? vocalGapFill,
  }) {
    return TranscriptionConfig(
      mode: mode ?? this.mode,
      profilePreference: profilePreference ?? this.profilePreference,
      engineOrder: engineOrder ?? this.engineOrder,
      qwenExecutable: qwenExecutable ?? this.qwenExecutable,
      qwenModelPath: qwenModelPath ?? this.qwenModelPath,
      qwenAlignerModelPath: qwenAlignerModelPath ?? this.qwenAlignerModelPath,
      qwenDevice: qwenDevice ?? this.qwenDevice,
      qwenDtype: qwenDtype ?? this.qwenDtype,
      whisperExecutable: whisperExecutable ?? this.whisperExecutable,
      modelPath: modelPath ?? this.modelPath,
      whisperDecodingProfile:
          whisperDecodingProfile ?? this.whisperDecodingProfile,
      ffmpegExecutable: ffmpegExecutable ?? this.ffmpegExecutable,
      language: language ?? this.language,
      downloadProxy: downloadProxy ?? this.downloadProxy,
      fallbackConfidenceThreshold:
          fallbackConfidenceThreshold ?? this.fallbackConfidenceThreshold,
      maxFallbackSegments: maxFallbackSegments ?? this.maxFallbackSegments,
      chineseScriptPreference:
          chineseScriptPreference ?? this.chineseScriptPreference,
      vocalSeparation: vocalSeparation ?? this.vocalSeparation,
      vocalSeparationProvider:
          vocalSeparationProvider ?? this.vocalSeparationProvider,
      vocalGapFill: vocalGapFill ?? this.vocalGapFill,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'mode': mode.name,
      'profilePreference': profilePreference.name,
      'engineOrder': engineOrder.name,
      'qwenExecutable': qwenExecutable,
      'qwenModelPath': qwenModelPath,
      'qwenAlignerModelPath': qwenAlignerModelPath,
      'qwenDevice': qwenDevice,
      'qwenDtype': qwenDtype,
      'whisperExecutable': whisperExecutable,
      'modelPath': modelPath,
      'whisperDecodingProfile': whisperDecodingProfile.name,
      'ffmpegExecutable': ffmpegExecutable,
      'language': language,
      'downloadProxy': downloadProxy,
      'fallbackConfidenceThreshold': fallbackConfidenceThreshold,
      'maxFallbackSegments': maxFallbackSegments,
      'chineseScriptPreference': chineseScriptPreference.name,
      'vocalSeparation': vocalSeparation.name,
      'vocalSeparationProvider': vocalSeparationProvider.name,
      'vocalGapFill': vocalGapFill.name,
    };
  }

  factory TranscriptionConfig.fromJson(Map<String, dynamic> json) {
    final modeName = json['mode'] as String?;
    final mode = modeName == null
        ? TranscriptionMode.whisperOnly
        : TranscriptionMode.values.asNameMap()[modeName] ??
              TranscriptionMode.whisperOnly;

    final profileName = json['profilePreference'] as String?;
    final profilePreference = profileName == null
        ? mode == TranscriptionMode.highestQuality
              ? TranscriptionProfilePreference.automatic
              : TranscriptionProfilePreference.custom
        : TranscriptionProfilePreference.values.asNameMap()[profileName] ??
              TranscriptionProfilePreference.custom;

    final orderName = json['engineOrder'] as String?;
    final engineOrder = orderName == null
        ? TranscriptionEngineOrder.qwenPrimary
        : TranscriptionEngineOrder.values.asNameMap()[orderName] ??
              TranscriptionEngineOrder.qwenPrimary;

    return TranscriptionConfig(
      mode: mode,
      profilePreference: profilePreference,
      engineOrder: engineOrder,
      qwenExecutable: json['qwenExecutable'] as String? ?? '',
      qwenModelPath: json['qwenModelPath'] as String? ?? 'Qwen/Qwen3-ASR-1.7B',
      qwenAlignerModelPath:
          json['qwenAlignerModelPath'] as String? ??
          'Qwen/Qwen3-ForcedAligner-0.6B',
      qwenDevice: json['qwenDevice'] as String? ?? 'cuda',
      qwenDtype: json['qwenDtype'] as String? ?? 'bf16',
      whisperExecutable: json['whisperExecutable'] as String? ?? '',
      modelPath: json['modelPath'] as String? ?? '',
      // Unknown or missing values keep the default lyric profile; it already
      // degrades to the standard command line on runtimes without the flags.
      whisperDecodingProfile:
          WhisperDecodingProfile.values
              .asNameMap()[json['whisperDecodingProfile']] ??
          WhisperDecodingProfile.lyrics,
      ffmpegExecutable: json['ffmpegExecutable'] as String? ?? 'ffmpeg',
      language: json['language'] as String? ?? 'auto',
      downloadProxy: json['downloadProxy'] as String? ?? '',
      fallbackConfidenceThreshold:
          (json['fallbackConfidenceThreshold'] as num?)?.toInt() ?? 70,
      maxFallbackSegments: (json['maxFallbackSegments'] as num?)?.toInt() ?? 20,
      chineseScriptPreference: ChineseScriptPreference.fromName(
        json['chineseScriptPreference'],
      ),
      vocalSeparation: VocalSeparationPreference.fromName(
        json['vocalSeparation'],
      ),
      vocalSeparationProvider: VocalSeparationProvider.fromName(
        json['vocalSeparationProvider'],
      ),
      vocalGapFill: VocalGapFillPreference.fromName(json['vocalGapFill']),
    );
  }
}

class TranscriptionRequest {
  final String inputAudioPath;

  /// Optional canonical 16 kHz mono PCM WAV prepared by a parent workflow.
  /// Adapters must validate and consume it without running FFmpeg again.
  final String? normalizedInputAudioPath;

  final String outputDirectory;
  final TranscriptionConfig config;

  /// Free-form context for adapters that accept one. The project workflows
  /// leave it empty: Qwen3-ASR builds its context from [recognitionHints]
  /// terms only, because it copies title and artist into the transcript over
  /// instrumental parts (D-024).
  final String context;

  /// Structured song metadata for decoding hints. Never contains lyric text.
  final RecognitionHints recognitionHints;

  const TranscriptionRequest({
    required this.inputAudioPath,
    required this.outputDirectory,
    required this.config,
    this.normalizedInputAudioPath,
    this.context = '',
    this.recognitionHints = RecognitionHints.none,
  });
}

class TranscriptionProgress {
  final TranscriptionStage stage;

  /// Progress of the step that reported it, from 0 to 1. Each step of a
  /// project run (separation, recognition, gap filling) starts again at 0.
  final double progress;
  final String message;

  /// The step of a whole project run this event belongs to; set by the
  /// project workflow, null for a bare engine (D-049).
  final TranscriptionRunStep? step;

  /// Progress of the whole project run, from 0 to 1, never going back;
  /// set by the project workflow together with [step].
  final double? overall;

  const TranscriptionProgress({
    required this.stage,
    required this.progress,
    required this.message,
    this.step,
    this.overall,
  });

  /// This event as part of [step] of a project run at [overall].
  TranscriptionProgress inRun(TranscriptionRunStep step, double overall) {
    return TranscriptionProgress(
      stage: stage,
      progress: progress,
      message: message,
      step: step,
      overall: overall,
    );
  }

  /// [overall] when a project workflow set it, otherwise [progress].
  double get displayFraction =>
      (overall ?? progress).clamp(0.0, 1.0).toDouble();
}

/// The steps of recognising a project, in order (D-049).
///
/// The engines report their own progress, each from 0 to 100%; shown one
/// after another, the bar ran backwards between separation, recognition and
/// gap filling and sat still for minutes while a model ran. The project
/// workflow names the step each event belongs to and turns it into the
/// progress of the whole run.
enum TranscriptionRunStep {
  /// Checking the environment, reading the project, backing up lyrics.
  preparing,

  /// Separating the lead vocal (D-043), including a first-time download of
  /// the separator.
  separating,

  /// Recognising the song with one or both engines and aligning the words.
  recognizing,

  /// Checking the draft against the vocal stem (D-044).
  checking,

  /// Recognising the stretches of singing without a row (D-047).
  fillingGaps,

  /// Writing the draft into the project.
  saving,
}

class TranscriptionResult {
  final LyricDocument lyrics;
  final String normalizedAudioPath;
  final String rawJsonPath;
  final String detectedLanguage;

  const TranscriptionResult({
    required this.lyrics,
    required this.normalizedAudioPath,
    required this.rawJsonPath,
    required this.detectedLanguage,
  });
}

enum TranscriptionFailureKind { unknown, environment, input, cancelled, busy }

class TranscriptionException implements Exception {
  final String message;
  final String? details;
  final TranscriptionFailureKind kind;

  const TranscriptionException(
    this.message, {
    this.details,
    this.kind = TranscriptionFailureKind.unknown,
  });

  const TranscriptionException.environment(this.message, {this.details})
    : kind = TranscriptionFailureKind.environment;

  const TranscriptionException.input(this.message, {this.details})
    : kind = TranscriptionFailureKind.input;

  const TranscriptionException.cancelled(this.message, {this.details})
    : kind = TranscriptionFailureKind.cancelled;

  const TranscriptionException.busy(this.message, {this.details})
    : kind = TranscriptionFailureKind.busy;

  bool get blocksQueue => kind == TranscriptionFailureKind.environment;

  TranscriptionException withKind(TranscriptionFailureKind nextKind) {
    if (kind == nextKind) return this;
    return TranscriptionException(message, details: details, kind: nextKind);
  }

  @override
  String toString() {
    if (details == null || details!.trim().isEmpty) return message;
    return '$message: ${details!}';
  }
}
