import '../../player/domain/repositories/local_media_library_repository.dart';
import '../../player/domain/services/playback_session_service.dart';
import '../domain/services/open_audio_discovery_service.dart';

class OpenAudioDiscoverDependencies {
  final OpenAudioDiscoveryService discoveryService;
  final LocalMediaLibraryRepository localLibrary;
  final PlaybackSessionService playbackSession;

  const OpenAudioDiscoverDependencies({
    required this.discoveryService,
    required this.localLibrary,
    required this.playbackSession,
  });
}
