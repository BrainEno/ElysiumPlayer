import '../models/open_audio_models.dart';

typedef OpenAudioDownloadProgress = void Function(int received, int? total);

abstract class OpenAudioDiscoveryService {
  Future<List<OpenAudioRelease>> search({
    String query = '',
    OpenAudioPreset preset = OpenAudioPreset.experimentalNoise,
    int page = 1,
    int pageSize = 24,
  });

  Future<List<OpenAudioTrack>> fetchReleaseTracks(OpenAudioRelease release);

  Future<String> downloadTrack({
    required OpenAudioTrack track,
    OpenAudioDownloadProgress? onProgress,
  });

  Future<void> dispose();
}
