import '../models/open_audio_models.dart';
import 'open_audio_discovery_service.dart';

/// Extensible contract for an individual music resource source
/// (e.g., Internet Archive, Radio Browser, future catalog adapters).
///
/// Each provider owns its search query translation, pagination, track detail
/// resolution, download URL resolution, preview metadata, and source
/// provenance without leaking provider-specific logic into UI screens.
abstract class MusicResourceProvider {
  String get providerId;
  String get displayName;
  Set<MusicResourceKind> get supportedKinds;

  Future<MusicSearchPage> searchResources(MusicResourceSearchQuery query);

  Future<List<OpenAudioTrack>> fetchReleaseTracks(OpenAudioRelease release);

  Uri resolveDownloadUri(OpenAudioTrack track) => track.downloadUri;

  Future<String> downloadTrack({
    required OpenAudioTrack track,
    OpenAudioDownloadProgress? onProgress,
  });

  Future<void> dispose();
}
