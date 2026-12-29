import '../../../../core/network/http_range_downloader.dart';
import '../models/open_audio_models.dart';
import 'music_resource_provider.dart';
import 'open_audio_discovery_service.dart';

/// Granular capabilities that a [UnifiedMusicProvider] explicitly declares.
///
/// Search, streaming playback, and offline downloading are distinct
/// capabilities and must never be conflated.
enum MusicProviderCapability {
  searchTracks,
  searchAlbums,
  searchArtists,
  searchPlaylists,
  getTrackDetails,
  resolvePlaybackSource,
  downloadTrack,
  importPlaylist,
  getLyrics,
  authenticate,
  getCapabilities,
}

/// Standardized playback & download availability states.
enum TrackAvailability {
  playable,
  previewOnly,
  requiresAuth,
  requiresPurchase,
  regionRestricted,
  unavailable,
}

/// Standardized audio quality tiers for selection and automatic downgrade.
enum TrackAudioQuality {
  losslessFlac,
  losslessWav,
  highBitrate,
  standard,
  preview,
  unknown,
}

/// Explicit capability manifest returned by every [UnifiedMusicProvider].
class MusicProviderCapabilities {
  final String providerId;
  final String displayName;
  final Set<MusicProviderCapability> capabilities;
  final bool supportsOfflineDownload;
  final bool supportsLossless;
  final bool requiresAuthentication;
  final String complianceNote;
  final Uri? officialAppUri;

  const MusicProviderCapabilities({
    required this.providerId,
    required this.displayName,
    required this.capabilities,
    required this.supportsOfflineDownload,
    this.supportsLossless = false,
    this.requiresAuthentication = false,
    this.complianceNote = '',
    this.officialAppUri,
  });

  bool supports(MusicProviderCapability capability) =>
      capabilities.contains(capability);
}

/// Provider-namespaced, normalized track metadata returned across all sources.
class NormalizedTrackCandidate {
  final String providerId;
  final String nativeTrackId;
  final String title;
  final String artist;
  final String? album;
  final String? version;
  final Duration? duration;
  final String format;
  final TrackAudioQuality quality;
  final TrackAvailability playbackAvailability;
  final TrackAvailability downloadAvailability;
  final String licenseOrSourceInfo;
  final String? errorReason;
  final Uri? officialHandoffUri;
  final Uri? artworkUri;
  final OpenAudioTrack? legacyOpenAudioTrack;

  const NormalizedTrackCandidate({
    required this.providerId,
    required this.nativeTrackId,
    required this.title,
    required this.artist,
    this.album,
    this.version,
    this.duration,
    this.format = 'unknown',
    this.quality = TrackAudioQuality.unknown,
    required this.playbackAvailability,
    required this.downloadAvailability,
    required this.licenseOrSourceInfo,
    this.errorReason,
    this.officialHandoffUri,
    this.artworkUri,
    this.legacyOpenAudioTrack,
  });

  /// Globally unique ID namespaced by [providerId] to prevent cross-provider
  /// collisions.
  String get namespacedTrackId => '$providerId:$nativeTrackId';

  bool get canPlayFullTrack =>
      playbackAvailability == TrackAvailability.playable;

  bool get canDownloadLegally =>
      downloadAvailability == TrackAvailability.playable;
}

class NormalizedAlbumSummary {
  final String providerId;
  final String nativeAlbumId;
  final String title;
  final String artist;
  final String? year;
  final Uri? artworkUri;
  final Uri? officialHandoffUri;

  const NormalizedAlbumSummary({
    required this.providerId,
    required this.nativeAlbumId,
    required this.title,
    required this.artist,
    this.year,
    this.artworkUri,
    this.officialHandoffUri,
  });

  String get namespacedAlbumId => '$providerId:$nativeAlbumId';
}

class NormalizedArtistSummary {
  final String providerId;
  final String nativeArtistId;
  final String name;
  final Uri? officialHandoffUri;

  const NormalizedArtistSummary({
    required this.providerId,
    required this.nativeArtistId,
    required this.name,
    this.officialHandoffUri,
  });

  String get namespacedArtistId => '$providerId:$nativeArtistId';
}

class NormalizedPlaylistSummary {
  final String providerId;
  final String nativePlaylistId;
  final String name;
  final String? creator;
  final int? trackCount;
  final Uri? officialHandoffUri;

  const NormalizedPlaylistSummary({
    required this.providerId,
    required this.nativePlaylistId,
    required this.name,
    this.creator,
    this.trackCount,
    this.officialHandoffUri,
  });

  String get namespacedPlaylistId => '$providerId:$nativePlaylistId';
}

/// Resolved playback stream or local file with explicit expiry semantics.
///
/// Expiring remote URLs carry [expiresAt] and must never be cached forever.
class ResolvedPlaybackSource {
  final String providerId;
  final String namespacedTrackId;
  final Uri uri;
  final Map<String, String> headers;
  final String format;
  final TrackAudioQuality quality;
  final DateTime? expiresAt;
  final bool isPreviewOnly;
  final bool isLocalFile;

  const ResolvedPlaybackSource({
    required this.providerId,
    required this.namespacedTrackId,
    required this.uri,
    this.headers = const <String, String>{},
    required this.format,
    required this.quality,
    this.expiresAt,
    this.isPreviewOnly = false,
    this.isLocalFile = false,
  });

  bool isExpired([DateTime? now]) {
    if (isLocalFile || expiresAt == null) return false;
    final current = now ?? DateTime.now().toUtc();
    return !current.isBefore(expiresAt!);
  }
}

class ProviderAuthState {
  final String providerId;
  final bool isAuthenticated;
  final String? accountLabel;
  final String? message;

  const ProviderAuthState({
    required this.providerId,
    required this.isAuthenticated,
    this.accountLabel,
    this.message,
  });
}

class ProviderOperationException implements Exception {
  final String providerId;
  final TrackAvailability availability;
  final String message;
  final Uri? officialHandoffUri;

  const ProviderOperationException({
    required this.providerId,
    required this.availability,
    required this.message,
    this.officialHandoffUri,
  });

  @override
  String toString() => '[$providerId] $message';
}

/// Unified MusicFree-inspired, legal-first provider protocol.
abstract class UnifiedMusicProvider {
  String get providerId;
  String get displayName;

  MusicProviderCapabilities getCapabilities();

  Future<List<NormalizedTrackCandidate>> searchTracks(
    String query, {
    int page = 1,
    int pageSize = 20,
  });

  Future<List<NormalizedAlbumSummary>> searchAlbums(
    String query, {
    int page = 1,
    int pageSize = 20,
  }) async => const <NormalizedAlbumSummary>[];

  Future<List<NormalizedArtistSummary>> searchArtists(
    String query, {
    int page = 1,
    int pageSize = 20,
  }) async => const <NormalizedArtistSummary>[];

  Future<List<NormalizedPlaylistSummary>> searchPlaylists(
    String query, {
    int page = 1,
    int pageSize = 20,
  }) async => const <NormalizedPlaylistSummary>[];

  Future<NormalizedTrackCandidate?> getTrackDetails(String nativeTrackId);

  Future<ResolvedPlaybackSource> resolvePlaybackSource(
    NormalizedTrackCandidate track, {
    TrackAudioQuality preferredQuality = TrackAudioQuality.losslessFlac,
  });

  Future<String> downloadTrack({
    required NormalizedTrackCandidate track,
    HttpRangeCancellationToken? cancelToken,
    OpenAudioDownloadProgress? onProgress,
  });

  Future<List<NormalizedTrackCandidate>> importPlaylist(String source) async =>
      const <NormalizedTrackCandidate>[];

  Future<String?> getLyrics(NormalizedTrackCandidate track) async => null;

  Future<ProviderAuthState> authenticate({
    Map<String, String> credentials = const <String, String>{},
  }) async => ProviderAuthState(
    providerId: providerId,
    isAuthenticated: false,
    message: '该音源不需要登录授权或暂未开放官方 OAuth',
  );

  Future<void> dispose() async {}
}

/// Zero-breakage bridge adapting any legacy [MusicResourceProvider] (Internet
/// Archive, UbuWeb, Wikimedia Commons, Radio Browser) into
/// [UnifiedMusicProvider].
class MusicResourceProviderBridge extends UnifiedMusicProvider {
  final MusicResourceProvider legacyProvider;
  final bool allowOfflineDownload;
  final String complianceNote;

  MusicResourceProviderBridge({
    required this.legacyProvider,
    required this.allowOfflineDownload,
    this.complianceNote = '开放授权音乐档案源',
  });

  @override
  String get providerId => legacyProvider.providerId;

  @override
  String get displayName => legacyProvider.displayName;

  @override
  MusicProviderCapabilities getCapabilities() {
    final caps = <MusicProviderCapability>{
      MusicProviderCapability.getCapabilities,
      MusicProviderCapability.searchTracks,
      MusicProviderCapability.searchAlbums,
      MusicProviderCapability.getTrackDetails,
      MusicProviderCapability.resolvePlaybackSource,
      if (allowOfflineDownload) MusicProviderCapability.downloadTrack,
    };
    return MusicProviderCapabilities(
      providerId: providerId,
      displayName: displayName,
      capabilities: caps,
      supportsOfflineDownload: allowOfflineDownload,
      supportsLossless: allowOfflineDownload,
      requiresAuthentication: false,
      complianceNote: complianceNote,
    );
  }

  @override
  Future<List<NormalizedTrackCandidate>> searchTracks(
    String query, {
    int page = 1,
    int pageSize = 20,
  }) async {
    final searchPage = await legacyProvider.searchResources(
      MusicResourceSearchQuery(keyword: query, page: page, pageSize: pageSize),
    );
    final results = <NormalizedTrackCandidate>[];
    for (final release in searchPage.releases.take(6)) {
      final tracks = await legacyProvider.fetchReleaseTracks(release);
      for (final track in tracks) {
        results.add(_normalizeTrack(track, release));
        if (results.length >= pageSize) return results;
      }
    }
    return results;
  }

  @override
  Future<List<NormalizedAlbumSummary>> searchAlbums(
    String query, {
    int page = 1,
    int pageSize = 20,
  }) async {
    final searchPage = await legacyProvider.searchResources(
      MusicResourceSearchQuery(keyword: query, page: page, pageSize: pageSize),
    );
    return searchPage.releases
        .map(
          (r) => NormalizedAlbumSummary(
            providerId: providerId,
            nativeAlbumId: r.id,
            title: r.title,
            artist: r.creator ?? '',
            year: r.year,
            artworkUri: r.artworkUri,
            officialHandoffUri: r.sourceUrl,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<NormalizedTrackCandidate?> getTrackDetails(
    String nativeTrackId,
  ) async => null;

  @override
  Future<ResolvedPlaybackSource> resolvePlaybackSource(
    NormalizedTrackCandidate track, {
    TrackAudioQuality preferredQuality = TrackAudioQuality.losslessFlac,
  }) async {
    final legacy = track.legacyOpenAudioTrack;
    if (legacy == null) {
      throw ProviderOperationException(
        providerId: providerId,
        availability: TrackAvailability.unavailable,
        message: '缺少原始曲目元数据，无法解析播放地址',
      );
    }
    final uri = legacyProvider.resolveDownloadUri(legacy);
    return ResolvedPlaybackSource(
      providerId: providerId,
      namespacedTrackId: track.namespacedTrackId,
      uri: uri,
      format: track.format,
      quality: track.quality,
      // Open archive CDN redirect links can rotate; bound cache validity.
      expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 30)),
      isPreviewOnly: false,
      isLocalFile: false,
    );
  }

  @override
  Future<String> downloadTrack({
    required NormalizedTrackCandidate track,
    HttpRangeCancellationToken? cancelToken,
    OpenAudioDownloadProgress? onProgress,
  }) async {
    if (!allowOfflineDownload) {
      throw ProviderOperationException(
        providerId: providerId,
        availability: TrackAvailability.unavailable,
        message: '$displayName 仅支持在线流媒体播放，不支持离线下载',
      );
    }
    if (cancelToken?.isCancelled == true) {
      throw const HttpRangeDownloadException('下载已取消', isCancelled: true);
    }
    final legacy = track.legacyOpenAudioTrack;
    if (legacy == null) {
      throw ProviderOperationException(
        providerId: providerId,
        availability: TrackAvailability.unavailable,
        message: '缺少可下载曲目元数据',
      );
    }
    return legacyProvider.downloadTrack(track: legacy, onProgress: onProgress);
  }

  NormalizedTrackCandidate _normalizeTrack(
    OpenAudioTrack track,
    OpenAudioRelease release,
  ) {
    final fmt = track.format.toLowerCase();
    final quality = switch (fmt) {
      'flac' || 'alac' || 'ape' || 'wv' => TrackAudioQuality.losslessFlac,
      'wav' || 'aiff' || 'aif' => TrackAudioQuality.losslessWav,
      'mp3' || 'aac' || 'm4a' || 'ogg' || 'opus' => TrackAudioQuality.standard,
      _ => TrackAudioQuality.unknown,
    };
    return NormalizedTrackCandidate(
      providerId: providerId,
      nativeTrackId: track.id,
      title: track.title,
      artist: track.artist ?? release.creator ?? '',
      album: track.album ?? release.title,
      duration: track.duration,
      format: fmt,
      quality: quality,
      playbackAvailability: TrackAvailability.playable,
      downloadAvailability: allowOfflineDownload
          ? TrackAvailability.playable
          : TrackAvailability.unavailable,
      licenseOrSourceInfo: release.licenseUrl ?? complianceNote,
      officialHandoffUri: release.sourceUrl,
      artworkUri: release.artworkUri,
      legacyOpenAudioTrack: track,
    );
  }
}

/// Central registry of [UnifiedMusicProvider] adapters with capability
/// filtering and provider-namespaced lookup.
class UnifiedMusicProviderRegistry {
  final Map<String, UnifiedMusicProvider> _providers =
      <String, UnifiedMusicProvider>{};

  UnifiedMusicProviderRegistry([
    Iterable<UnifiedMusicProvider> initial = const <UnifiedMusicProvider>[],
  ]) {
    for (final provider in initial) {
      register(provider);
    }
  }

  void register(UnifiedMusicProvider provider) {
    _providers[provider.providerId] = provider;
  }

  void unregister(String providerId) {
    _providers.remove(providerId);
  }

  UnifiedMusicProvider? byId(String providerId) => _providers[providerId];

  List<UnifiedMusicProvider> get all =>
      List<UnifiedMusicProvider>.unmodifiable(_providers.values);

  List<UnifiedMusicProvider> supporting(MusicProviderCapability capability) =>
      _providers.values
          .where((p) => p.getCapabilities().supports(capability))
          .toList(growable: false);

  /// Resolves a provider from a namespaced ID (`providerId:nativeTrackId`).
  UnifiedMusicProvider? providerForNamespacedId(String namespacedId) {
    final sep = namespacedId.indexOf(':');
    if (sep <= 0) return null;
    return _providers[namespacedId.substring(0, sep)];
  }
}
