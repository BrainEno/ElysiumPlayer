import 'dart:async';

import '../../domain/models/open_audio_models.dart';
import '../../domain/services/music_resource_provider.dart';
import '../../domain/services/open_audio_discovery_service.dart';

/// Aggregates multiple [MusicResourceProvider] instances behind a single
/// [OpenAudioDiscoveryService], isolating per-provider failures and timeouts
/// so one slow or unavailable catalog never breaks discovery across other
/// providers.
class CompositeMusicDiscoveryService implements OpenAudioDiscoveryService {
  final List<MusicResourceProvider> _providers;
  final Duration providerTimeout;

  CompositeMusicDiscoveryService({
    required List<MusicResourceProvider> providers,
    this.providerTimeout = const Duration(seconds: 25),
  }) : _providers = List<MusicResourceProvider>.unmodifiable(providers);

  List<MusicResourceProvider> get providers => _providers;

  @override
  List<MusicResourceProvider> get downloadableProviders => _providers
      .where((p) => p.providerId != 'radio_browser')
      .toList(growable: false);

  @override
  List<MusicProviderSummary> get availableProviders => _providers
      .map(
        (p) => MusicProviderSummary(
          providerId: p.providerId,
          displayName: p.displayName,
          supportedKinds: p.supportedKinds,
        ),
      )
      .toList(growable: false);

  @override
  Future<List<OpenAudioRelease>> search({
    String query = '',
    OpenAudioPreset preset = OpenAudioPreset.experimentalNoise,
    int page = 1,
    int pageSize = 24,
  }) async {
    final result = await searchResources(
      MusicResourceSearchQuery(
        keyword: query,
        preset: preset,
        page: page,
        pageSize: pageSize,
      ),
    );
    return result.releases;
  }

  @override
  Future<MusicSearchPage> searchResources(
    MusicResourceSearchQuery query,
  ) async {
    final activeProviders = _providers
        .where(
          (p) =>
              query.providerIds.isEmpty ||
              query.providerIds.contains(p.providerId),
        )
        .toList(growable: false);

    if (activeProviders.isEmpty) {
      return MusicSearchPage(
        releases: const <OpenAudioRelease>[],
        page: query.page,
        hasMore: false,
      );
    }

    final issues = <MusicProviderIssue>[];
    final pages = await Future.wait<MusicSearchPage?>(
      activeProviders.map((provider) async {
        try {
          return await provider.searchResources(query).timeout(providerTimeout);
        } catch (error) {
          issues.add(
            MusicProviderIssue(
              providerId: provider.providerId,
              providerName: provider.displayName,
              message: '$error',
            ),
          );
          return null;
        }
      }),
    );

    final seenKeys = <String>{};
    final merged = <OpenAudioRelease>[];
    var anyHasMore = false;

    for (final page in pages) {
      if (page == null) continue;
      if (page.hasMore) anyHasMore = true;
      for (final release in page.releases) {
        if (seenKeys.add(release.dedupKey)) {
          merged.add(release);
        }
      }
    }

    if (merged.isEmpty && issues.length == activeProviders.length) {
      throw StateError(
        issues.map((i) => '${i.providerName}: ${i.message}').join('；'),
      );
    }

    return MusicSearchPage(
      releases: List<OpenAudioRelease>.unmodifiable(merged),
      page: query.page,
      hasMore: anyHasMore,
      providerIssues: List<MusicProviderIssue>.unmodifiable(issues),
    );
  }

  MusicResourceProvider _providerFor(String providerId) {
    for (final provider in _providers) {
      if (provider.providerId == providerId) return provider;
    }
    if (_providers.isEmpty) {
      throw StateError('未注册任何音乐资源提供方');
    }
    throw StateError('未找到指定的音乐资源提供方：$providerId');
  }

  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(OpenAudioRelease release) {
    return _providerFor(release.providerId).fetchReleaseTracks(release);
  }

  @override
  Future<String> downloadTrack({
    required OpenAudioTrack track,
    OpenAudioDownloadProgress? onProgress,
  }) {
    return _providerFor(
      track.providerId,
    ).downloadTrack(track: track, onProgress: onProgress);
  }

  @override
  Future<void> dispose() async {
    for (final provider in _providers) {
      try {
        await provider.dispose();
      } catch (_) {
        // Ensure one provider's dispose failure does not block disposing others.
      }
    }
  }
}
