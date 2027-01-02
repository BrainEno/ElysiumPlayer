import '../../lyrics/domain/proofreading/agent_mcp_service.dart';
import '../../project/domain/repositories/project_repository.dart';
import '../domain/services/transcription_profile_resolver.dart';
import '../domain/services/transcription_service.dart';
import '../domain/services/transcription_settings_store.dart';
import '../domain/services/video_subtitle_media_gateways.dart';

/// Dependencies injected into the Desktop-only Movie Subtitle Workshop (#626).
class MovieSubtitleWorkshopDependencies {
  const MovieSubtitleWorkshopDependencies({
    required this.projectRepository,
    required this.transcriptionService,
    required this.transcriptionSettingsStore,
    required this.transcriptionProfileResolver,
    required this.agentMcpService,
    required this.videoProbeService,
    required this.videoAudioExtractor,
  });

  final ProjectRepository projectRepository;
  final TranscriptionService transcriptionService;
  final TranscriptionSettingsStore transcriptionSettingsStore;
  final TranscriptionProfileResolver transcriptionProfileResolver;
  final AgentMcpService agentMcpService;
  final VideoAudioProbeGateway videoProbeService;
  final VideoAudioExtractorGateway videoAudioExtractor;
}
