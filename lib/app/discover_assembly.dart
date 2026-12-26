import '../features/discover/presentation/discover_dependencies.dart';
import 'app_services.dart';

OpenAudioDiscoverDependencies assembleOpenAudioDiscoverDependencies(
  AppServices services,
) {
  return OpenAudioDiscoverDependencies(
    discoveryService: services.openAudioDiscoveryService,
    localLibrary: services.localMediaLibraryRepository,
    playbackSession: services.playbackSessionService,
  );
}
