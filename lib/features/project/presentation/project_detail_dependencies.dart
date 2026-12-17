import 'package:flutter/widgets.dart';

import '../../player/domain/services/playback_session_service.dart';
import '../domain/models/lyric_review_overview.dart';
import '../domain/models/project_manifest.dart';
import '../domain/repositories/project_repository.dart';
import '../domain/services/project_deletion_service.dart';
import '../domain/services/project_accompaniment_importer.dart';
import '../domain/services/project_vocal_importer.dart';
import '../../transcription/data/services/independent_project_rerun_workflow.dart';
import '../../transcription/domain/services/asr_runtime_manager.dart';
import '../../transcription/domain/services/project_transcription_workflow.dart';
import '../../transcription/domain/services/transcription_settings_store.dart';
import '../../transcription/presentation/transcription_screen_dependencies.dart';

/// Runs the lyric export flow for the detail page's 导出歌词 (D-089).
///
/// Assembled in the app layer with the lyric editor's export coordinator
/// so the project feature does not import the lyrics feature (the feature
/// dependency graph ratchet forbids a project -> lyrics edge).
typedef ProjectLyricExporter =
    Future<void> Function(BuildContext context, ProjectManifest project);

/// Services required by the project detail and local transcription actions.
class ProjectDetailDependencies {
  final ProjectRepository projectRepository;
  final ProjectAccompanimentImporter accompanimentImporter;
  final ProjectVocalImporter vocalImporter;
  final ActiveProjectPlaybackSourceUpdater? playbackSourceUpdater;
  final ProjectTranscriptionWorkflow transcriptionWorkflow;
  final AsrRuntimeSetupDependencies asrRuntimeSetupDependencies;

  /// Offers 删除工程 when set (D-063).
  final ProjectDeletionService? deletionService;

  /// The editor's 建议复核 counts for the lyric card (D-069); null leaves
  /// them out.
  final ProjectLyricReviewCounter? reviewCounter;

  /// Runs 导出歌词 and records the exported stage (D-089); null hides the
  /// export action.
  final ProjectLyricExporter? exportLyrics;

  /// 重跑识别: runs one chosen engine and leaves a reviewable candidate
  /// (round 68); null hides the engine buttons.
  final IndependentProjectRerunWorkflow? independentRerun;

  TranscriptionSettingsStore get transcriptionSettingsStore =>
      asrRuntimeSetupDependencies.transcriptionSettingsStore;
  AsrRuntimeManager get asrRuntimeManager =>
      asrRuntimeSetupDependencies.asrRuntimeManager;

  const ProjectDetailDependencies({
    required this.projectRepository,
    required this.accompanimentImporter,
    required this.vocalImporter,
    this.playbackSourceUpdater,
    required this.transcriptionWorkflow,
    required this.asrRuntimeSetupDependencies,
    this.deletionService,
    this.reviewCounter,
    this.exportLyrics,
    this.independentRerun,
  });
}
