import 'unified_music_provider.dart';
import '../../../project/domain/models/audio_asset.dart';
import '../../../player/domain/repositories/local_media_library_repository.dart';
import '../../../player/domain/services/playback_session_service.dart';

class PlaybackFailoverAttempt {
  final String providerId;
  final TrackAudioQuality requestedQuality;
  final bool succeeded;
  final String? error;

  const PlaybackFailoverAttempt({
    required this.providerId,
    required this.requestedQuality,
    required this.succeeded,
    this.error,
  });
}

class PlaybackFailoverResult {
  final bool succeeded;
  final ResolvedPlaybackSource? activeSource;
  final PlaybackItem? playbackItem;
  final List<PlaybackFailoverAttempt> attempts;
  final String? failureReason;

  PlaybackFailoverResult({
    required this.succeeded,
    this.activeSource,
    this.playbackItem,
    List<PlaybackFailoverAttempt> attempts = const <PlaybackFailoverAttempt>[],
    this.failureReason,
  }) : attempts = List<PlaybackFailoverAttempt>.unmodifiable(attempts);
}

/// Closes the end-to-end listening loop across local files and legal online
/// providers:
/// 1. Local-first: if a verified local file exists (or [offlineOnly] is true),
///    plays immediately from disk without touching the network.
/// 2. Expiry-aware: never reuses an expired remote [ResolvedPlaybackSource];
///    re-resolves fresh URLs when [ResolvedPlaybackSource.isExpired] is true.
/// 3. Automatic source failover ("播放失败自动换源"): iterates ordered legal
///    [NormalizedTrackCandidate]s across registered [UnifiedMusicProvider]s.
/// 4. Automatic quality downgrade: retries `losslessFlac -> highBitrate ->
///    standard` before moving to the next provider.
/// 5. Anti-bait-and-switch: strictly rejects `isPreviewOnly == true` sources
///    unless [allowPreviewFallback] is explicitly enabled.
class PlaybackSourceFailoverService {
  final UnifiedMusicProviderRegistry providerRegistry;
  final PlaybackSessionService playbackSession;
  final LocalMediaLibraryRepository? localLibrary;
  final Future<bool> Function(String path)? _fileExists;
  final DateTime Function() _clock;

  final Map<String, ResolvedPlaybackSource> _cachedSources =
      <String, ResolvedPlaybackSource>{};

  static const List<TrackAudioQuality> _defaultQualityLadder =
      <TrackAudioQuality>[
        TrackAudioQuality.losslessFlac,
        TrackAudioQuality.highBitrate,
        TrackAudioQuality.standard,
      ];

  PlaybackSourceFailoverService({
    required this.providerRegistry,
    required this.playbackSession,
    this.localLibrary,
    Future<bool> Function(String path)? fileExists,
    DateTime Function()? clock,
  }) : _fileExists = fileExists,
       _clock = clock ?? DateTime.now;

  /// Attempts to play a track from [localPath] (if present and readable on
  /// disk) or falls back across legal online [candidates].
  Future<PlaybackFailoverResult> playWithFailover({
    required List<NormalizedTrackCandidate> candidates,
    String? localPath,
    TrackAudioQuality preferredQuality = TrackAudioQuality.losslessFlac,
    bool offlineOnly = false,
    bool allowPreviewFallback = false,
    bool enqueueOnly = false,
  }) async {
    final attempts = <PlaybackFailoverAttempt>[];

    // 1. Local-first playback (works offline & across app restarts).
    final verifiedLocal = await _resolveExistingLocalPath(
      localPath,
      candidates,
    );
    if (verifiedLocal != null) {
      final primary = candidates.isNotEmpty ? candidates.first : null;
      final item = PlaybackItem(
        id: 'local:$verifiedLocal',
        title: primary?.title ?? _stemFromPath(verifiedLocal),
        artist: primary?.artist ?? '',
        audioAsset: AudioAsset(
          originalPath: verifiedLocal,
          format: _extensionFromPath(verifiedLocal),
          duration: primary?.duration,
        ),
      );
      try {
        await _dispatchToSession(item, enqueueOnly: enqueueOnly);
        final source = ResolvedPlaybackSource(
          providerId: 'local_library',
          namespacedTrackId: 'local_library:$verifiedLocal',
          uri: Uri.file(verifiedLocal),
          format: item.audioAsset.format,
          quality: TrackAudioQuality.losslessFlac,
          isLocalFile: true,
        );
        attempts.add(
          const PlaybackFailoverAttempt(
            providerId: 'local_library',
            requestedQuality: TrackAudioQuality.losslessFlac,
            succeeded: true,
          ),
        );
        return PlaybackFailoverResult(
          succeeded: true,
          activeSource: source,
          playbackItem: item,
          attempts: attempts,
        );
      } catch (error) {
        attempts.add(
          PlaybackFailoverAttempt(
            providerId: 'local_library',
            requestedQuality: TrackAudioQuality.losslessFlac,
            succeeded: false,
            error: '$error',
          ),
        );
        if (offlineOnly) {
          return PlaybackFailoverResult(
            succeeded: false,
            attempts: attempts,
            failureReason: '离线模式下本地音频播放失败：$error',
          );
        }
      }
    }

    if (offlineOnly) {
      return PlaybackFailoverResult(
        succeeded: false,
        attempts: attempts,
        failureReason: '当前处于离线模式且本地曲库未找到可播放文件',
      );
    }

    // 2. Online failover with automatic quality downgrade and expiry guard.
    final ladder = _qualityLadderFrom(preferredQuality);
    for (final candidate in candidates) {
      if (!candidate.canPlayFullTrack &&
          !(allowPreviewFallback &&
              candidate.playbackAvailability ==
                  TrackAvailability.previewOnly)) {
        attempts.add(
          PlaybackFailoverAttempt(
            providerId: candidate.providerId,
            requestedQuality: preferredQuality,
            succeeded: false,
            error: candidate.errorReason ?? '该来源当前不可直接播放完整曲目',
          ),
        );
        continue;
      }

      final provider = providerRegistry.byId(candidate.providerId);
      if (provider == null) {
        attempts.add(
          PlaybackFailoverAttempt(
            providerId: candidate.providerId,
            requestedQuality: preferredQuality,
            succeeded: false,
            error: '未注册该音源适配器',
          ),
        );
        continue;
      }

      for (final quality in ladder) {
        try {
          final source = await _resolveFreshSource(
            provider,
            candidate,
            quality,
          );
          if (source.isPreviewOnly && !allowPreviewFallback) {
            attempts.add(
              PlaybackFailoverAttempt(
                providerId: candidate.providerId,
                requestedQuality: quality,
                succeeded: false,
                error: '已拦截试听片段，拒绝冒充完整曲目播放',
              ),
            );
            break;
          }

          final item = PlaybackItem(
            id: 'stream:${candidate.namespacedTrackId}',
            title: candidate.title,
            artist: candidate.artist,
            streamUri: source.uri,
            audioAsset: AudioAsset(
              originalPath: source.uri.toString(),
              format: source.format,
              duration: candidate.duration,
              metadata: <String, dynamic>{
                'providerId': candidate.providerId,
                'namespacedTrackId': candidate.namespacedTrackId,
                if (candidate.album != null) 'album': candidate.album,
                if (candidate.artworkUri != null)
                  'remoteArtworkUri': candidate.artworkUri.toString(),
              },
            ),
          );
          await _dispatchToSession(item, enqueueOnly: enqueueOnly);
          attempts.add(
            PlaybackFailoverAttempt(
              providerId: candidate.providerId,
              requestedQuality: quality,
              succeeded: true,
            ),
          );
          return PlaybackFailoverResult(
            succeeded: true,
            activeSource: source,
            playbackItem: item,
            attempts: attempts,
          );
        } catch (error) {
          _cachedSources.remove(
            '${candidate.namespacedTrackId}@${quality.name}',
          );
          attempts.add(
            PlaybackFailoverAttempt(
              providerId: candidate.providerId,
              requestedQuality: quality,
              succeeded: false,
              error: '$error',
            ),
          );
        }
      }
    }

    return PlaybackFailoverResult(
      succeeded: false,
      attempts: attempts,
      failureReason: attempts.isEmpty
          ? '没有可用的合法播放来源'
          : '全部 ${attempts.length} 次音源/音质尝试均失败',
    );
  }

  Future<ResolvedPlaybackSource> _resolveFreshSource(
    UnifiedMusicProvider provider,
    NormalizedTrackCandidate candidate,
    TrackAudioQuality quality,
  ) async {
    final cacheKey = '${candidate.namespacedTrackId}@${quality.name}';
    final cached = _cachedSources[cacheKey];
    if (cached != null && !cached.isExpired(_clock().toUtc())) {
      return cached;
    }
    _cachedSources.remove(cacheKey);
    final fresh = await provider.resolvePlaybackSource(
      candidate,
      preferredQuality: quality,
    );
    if (!fresh.isExpired(_clock().toUtc())) {
      _cachedSources[cacheKey] = fresh;
    }
    return fresh;
  }

  Future<String?> _resolveExistingLocalPath(
    String? explicitLocalPath,
    List<NormalizedTrackCandidate> candidates,
  ) async {
    if (explicitLocalPath != null && explicitLocalPath.trim().isNotEmpty) {
      final exists =
          _fileExists == null || await _fileExists(explicitLocalPath);
      if (exists) return explicitLocalPath;
    }
    final library = localLibrary;
    if (library == null || candidates.isEmpty) return null;
    final primary = candidates.first;
    final entries = await library.getAll();
    final targetTitle = primary.title.trim().toLowerCase();
    for (final entry in entries) {
      if (entry.isMissing) continue;
      final candidateTitle =
          (entry.embeddedTitle ?? _stemFromPath(entry.sourcePath))
              .trim()
              .toLowerCase();
      final titleMatch = candidateTitle == targetTitle;
      if (titleMatch) {
        final exists =
            _fileExists == null || await _fileExists(entry.sourcePath);
        if (exists) return entry.sourcePath;
      }
    }
    return null;
  }

  Future<void> _dispatchToSession(
    PlaybackItem item, {
    required bool enqueueOnly,
  }) async {
    if (enqueueOnly) {
      await playbackSession.enqueue(item);
    } else {
      await playbackSession.playItem(item);
    }
  }

  List<TrackAudioQuality> _qualityLadderFrom(TrackAudioQuality preferred) {
    final startIdx = _defaultQualityLadder.indexOf(preferred);
    if (startIdx < 0) {
      return <TrackAudioQuality>[preferred, ..._defaultQualityLadder];
    }
    return _defaultQualityLadder.sublist(startIdx);
  }

  static String _stemFromPath(String path) {
    final leaf = path.replaceAll('\\', '/').split('/').last;
    final dot = leaf.lastIndexOf('.');
    return dot > 0 ? leaf.substring(0, dot) : leaf;
  }

  static String _extensionFromPath(String path) {
    final leaf = path.replaceAll('\\', '/').split('/').last;
    final dot = leaf.lastIndexOf('.');
    return dot > 0 ? leaf.substring(dot + 1).toLowerCase() : 'mp3';
  }
}
