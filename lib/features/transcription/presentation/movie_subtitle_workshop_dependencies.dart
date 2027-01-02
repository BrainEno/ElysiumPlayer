import '../../lyrics/domain/proofreading/agent_mcp_service.dart';
import '../../project/domain/repositories/project_repository.dart';
import '../data/services/desktop_video_audio_extractor.dart';
import '../data/services/video_audio_probe_service.dart';
import '../domain/services/transcription_profile_resolver.dart';
import '../domain/services/transcription_service.dart';
import '../domain/services/transcription_settings_store.dart';

/// Dependencies injected into the Desktop-only Movie Subtitle Workshop (#626).
class MovieSubtitleWorkshopDependencies {
  const MovieSubtitleWorkshopDependencies({
    required this.projectRepository,
    required this.transcriptionService,
    required this.transcriptionSettingsStore,
    required this.transcriptionProfileResolver,
    required this.agentMcpService,
    this.videoProbeService = const VideoAudioProbeService(),
    this.videoAudioExtractor = const DesktopVideoAudioExtractor(),
  });

  final ProjectRepository projectRepository;
  final TranscriptionService transcriptionService;
  final TranscriptionSettingsStore transcriptionSettingsStore;
  final TranscriptionProfileResolver transcriptionProfileResolver;
  final AgentMcpService agentMcpService;
  final VideoAudioProbeService videoProbeService;
  final DesktopVideoAudioExtractor videoAudioExtractor;
}
