import '../models/open_audio_models.dart';
import 'music_resource_provider.dart';

typedef OpenAudioDownloadProgress = void Function(int received, int? total);

class MusicProviderSummary {
  final String providerId;
  final String displayName;
  final Set<MusicResourceKind> supportedKinds;

  const MusicProviderSummary({
    required this.providerId,
    required this.displayName,
    required this.supportedKinds,
  });
}

abstract class OpenAudioDiscoveryService {
  List<MusicProviderSummary> get availableProviders =>
      const <MusicProviderSummary>[
        MusicProviderSummary(
          providerId: 'internet_archive',
          displayName: 'Internet Archive',
          supportedKinds: <MusicResourceKind>{
            MusicResourceKind.album,
            MusicResourceKind.track,
            MusicResourceKind.compilation,
            MusicResourceKind.liveRecording,
            MusicResourceKind.demo,
            MusicResourceKind.radioRecording,
            MusicResourceKind.podcast,
          },
        ),
      ];

  /// Downloadable resource providers exposed for batch playlist auto-download.
  List<MusicResourceProvider> get downloadableProviders =>
      const <MusicResourceProvider>[];

  Future<List<OpenAudioRelease>> search({
    String query = '',
    OpenAudioPreset preset = OpenAudioPreset.experimentalNoise,
    int page = 1,
    int pageSize = 24,
  });

  /// Rich multi-provider search returning pagination metadata and per-provider
  /// partial failure diagnostics. Implementations with multiple providers
  /// override this; single-provider fakes inherit a compatible default.
  Future<MusicSearchPage> searchResources(
    MusicResourceSearchQuery query,
  ) async {
    final releases = await search(
      query: query.keyword,
      preset: query.preset,
      page: query.page,
      pageSize: query.pageSize,
    );
    return MusicSearchPage(
      releases: releases,
      page: query.page,
      hasMore: releases.length >= query.pageSize,
    );
  }

  Future<List<OpenAudioTrack>> fetchReleaseTracks(OpenAudioRelease release);

  Future<String> downloadTrack({
    required OpenAudioTrack track,
    OpenAudioDownloadProgress? onProgress,
  });

  Future<void> dispose();
}
