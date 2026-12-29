import 'dart:async';

import '../../../../core/audio/audio_file_integrity_validator.dart';
import '../../../player/domain/models/local_media_library_entry.dart';
import '../../../player/domain/repositories/local_media_library_repository.dart';
import '../models/collector_wishlist_models.dart';
import '../models/open_audio_models.dart';
import 'collector_wishlist_matcher.dart';
import 'music_resource_provider.dart';
import 'niche_music_query_expander.dart';
import 'playlist_import_parser.dart';

/// Cooperative cancellation token for long-running playlist download jobs.
class PlaylistDownloadCancellationToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

enum PlaylistDownloadItemStatus {
  alreadyOwned,
  downloaded,
  needsReview,
  unmatchedWishlist,
  failed,
  cancelled,
}

class ScoredTrackCandidate {
  final MusicResourceProvider provider;
  final OpenAudioRelease release;
  final OpenAudioTrack track;
  final double score;
  final bool artistMatched;
  final bool editionMismatch;

  const ScoredTrackCandidate({
    required this.provider,
    required this.release,
    required this.track,
    required this.score,
    required this.artistMatched,
    required this.editionMismatch,
  });
}

class PlaylistDownloadItemResult {
  final PlaylistTrackSpec spec;
  final PlaylistDownloadItemStatus status;
  final String? localPath;
  final String? usedProviderId;
  final List<ScoredTrackCandidate> candidates;
  final List<String> failedProviders;
  final CollectorWishlistItem? wishlistFallback;
  final String? reason;

  PlaylistDownloadItemResult({
    required this.spec,
    required this.status,
    this.localPath,
    this.usedProviderId,
    List<ScoredTrackCandidate> candidates = const <ScoredTrackCandidate>[],
    List<String> failedProviders = const <String>[],
    this.wishlistFallback,
    this.reason,
  }) : candidates = List<ScoredTrackCandidate>.unmodifiable(candidates),
       failedProviders = List<String>.unmodifiable(failedProviders);
}

class PlaylistAutoDownloadProgress {
  final int completed;
  final int total;
  final PlaylistDownloadItemResult latestItem;

  const PlaylistAutoDownloadProgress({
    required this.completed,
    required this.total,
    required this.latestItem,
  });
}

class PlaylistAutoDownloadReport {
  final String playlistName;
  final List<PlaylistDownloadItemResult> items;
  final bool cancelled;

  PlaylistAutoDownloadReport({
    required this.playlistName,
    required List<PlaylistDownloadItemResult> items,
    required this.cancelled,
  }) : items = List<PlaylistDownloadItemResult>.unmodifiable(items);

  int get alreadyOwnedCount => items
      .where((i) => i.status == PlaylistDownloadItemStatus.alreadyOwned)
      .length;
  int get downloadedCount => items
      .where((i) => i.status == PlaylistDownloadItemStatus.downloaded)
      .length;
  int get needsReviewCount => items
      .where((i) => i.status == PlaylistDownloadItemStatus.needsReview)
      .length;
  int get wishlistCount => items
      .where((i) => i.status == PlaylistDownloadItemStatus.unmatchedWishlist)
      .length;
  int get failedCount =>
      items.where((i) => i.status == PlaylistDownloadItemStatus.failed).length;
}

/// Long-running playlist auto-download orchestrator inspired by MusicFree's
/// decoupled multi-source protocol while preserving ElysiumPlayer's strict
/// legal open-archive & precision-first collector invariants:
///
/// 1. Deduplicates against the user's local library first (zero redundant I/O).
/// 2. Expands niche/underground cross-script artist aliases (`非常階段` <->
///    `Hijokaidan`, `裸のラリーズ` <-> `Les Rallizes Dénudés`, etc.).
/// 3. Enforces strict Artist + Title dual-anchor scoring (blocks false matches
///    on short band names like `Can`, `Wire`, `Phew` and routes edition
///    mismatches to `needsReview` instead of blindly downloading).
/// 4. Supports multi-source fallback ("换源") on download errors, bounded
///    concurrency (anti-429), and cooperative cancellation.
/// 5. Routes unmatched obscure tracks to `CollectorWishlistItem` so nothing in
///    the user's playlist is ever lost.
class PlaylistAutoDownloadService {
  final List<MusicResourceProvider> providers;
  final NicheMusicQueryExpander queryExpander;
  final AudioFileIntegrityValidator? fileValidator;
  final LocalMediaLibraryRepository? localLibraryRepository;
  final Future<void> Function(String path)? deleteInvalidFile;
  final int maxConcurrency;
  final double autoDownloadMinScore;
  final double reviewMinScore;
  final Duration providerTimeout;

  PlaylistAutoDownloadService({
    required List<MusicResourceProvider> providers,
    NicheMusicQueryExpander? queryExpander,
    this.fileValidator,
    this.localLibraryRepository,
    this.deleteInvalidFile,
    this.maxConcurrency = 2,
    this.autoDownloadMinScore = 0.78,
    this.reviewMinScore = 0.50,
    this.providerTimeout = const Duration(seconds: 25),
  }) : providers = List<MusicResourceProvider>.unmodifiable(providers),
       queryExpander = queryExpander ?? NicheMusicQueryExpander();

  Future<PlaylistAutoDownloadReport> run({
    required ImportedPlaylist playlist,
    List<LocalMediaLibraryEntry> localLibrary =
        const <LocalMediaLibraryEntry>[],
    PlaylistDownloadCancellationToken? cancellationToken,
    void Function(PlaylistAutoDownloadProgress progress)? onProgress,
  }) async {
    final total = playlist.tracks.length;
    if (total == 0) {
      return PlaylistAutoDownloadReport(
        playlistName: playlist.name,
        items: const <PlaylistDownloadItemResult>[],
        cancelled: false,
      );
    }

    final results = List<PlaylistDownloadItemResult?>.filled(total, null);
    var nextIndex = 0;
    var completed = 0;
    final workerCount = maxConcurrency < 1
        ? 1
        : (maxConcurrency > total ? total : maxConcurrency);

    Future<void> worker() async {
      while (true) {
        if (cancellationToken?.isCancelled == true) return;
        final idx = nextIndex++;
        if (idx >= total) return;
        final spec = playlist.tracks[idx];
        final itemResult = await _processTrack(
          spec,
          localLibrary: localLibrary,
          cancellationToken: cancellationToken,
        );
        results[idx] = itemResult;
        completed++;
        onProgress?.call(
          PlaylistAutoDownloadProgress(
            completed: completed,
            total: total,
            latestItem: itemResult,
          ),
        );
      }
    }

    await Future.wait(List.generate(workerCount, (_) => worker()));

    final finalized = <PlaylistDownloadItemResult>[];
    for (var i = 0; i < total; i++) {
      final res = results[i];
      if (res != null) {
        finalized.add(res);
      } else {
        finalized.add(
          PlaylistDownloadItemResult(
            spec: playlist.tracks[i],
            status: PlaylistDownloadItemStatus.cancelled,
            reason: '任务已取消',
          ),
        );
      }
    }

    return PlaylistAutoDownloadReport(
      playlistName: playlist.name,
      items: finalized,
      cancelled: cancellationToken?.isCancelled == true,
    );
  }

  Future<PlaylistDownloadItemResult> _processTrack(
    PlaylistTrackSpec spec, {
    required List<LocalMediaLibraryEntry> localLibrary,
    PlaylistDownloadCancellationToken? cancellationToken,
  }) async {
    if (cancellationToken?.isCancelled == true) {
      return PlaylistDownloadItemResult(
        spec: spec,
        status: PlaylistDownloadItemStatus.cancelled,
        reason: '任务已取消',
      );
    }

    // 1. Pre-download local library deduplication via CollectorWishlistMatcher.
    if (localLibrary.isNotEmpty) {
      final probeItem = CollectorWishlistItem(
        id: spec.dedupKey,
        title: spec.title,
        artist: spec.artist ?? '',
        album: spec.album ?? '',
        year: spec.year ?? '',
        edition: spec.edition ?? '',
        addedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      );
      final matchSummary = CollectorWishlistMatcher.matchAgainstLibrary(
        items: <CollectorWishlistItem>[probeItem],
        libraryEntries: localLibrary,
      );
      final matched = matchSummary.items.first;
      if (matched.isOwned) {
        return PlaylistDownloadItemResult(
          spec: spec,
          status: PlaylistDownloadItemStatus.alreadyOwned,
          localPath: matched.matchedLocalPath,
          reason: '本地曲库已收录，跳过重复下载',
        );
      }
    }

    // 2. Multi-stage niche query expansion across all configured providers.
    final candidates = await _searchAndScoreCandidates(
      spec,
      cancellationToken: cancellationToken,
    );

    if (cancellationToken?.isCancelled == true) {
      return PlaylistDownloadItemResult(
        spec: spec,
        status: PlaylistDownloadItemStatus.cancelled,
        candidates: candidates,
        reason: '任务已取消',
      );
    }

    if (candidates.isEmpty || candidates.first.score < reviewMinScore) {
      return PlaylistDownloadItemResult(
        spec: spec,
        status: PlaylistDownloadItemStatus.unmatchedWishlist,
        candidates: candidates,
        wishlistFallback: CollectorWishlistItem(
          id: spec.dedupKey,
          title: spec.title,
          artist: spec.artist ?? '',
          album: spec.album ?? '',
          year: spec.year ?? '',
          edition: spec.edition ?? '',
          addedAt: DateTime.now().toUtc(),
          source: 'playlist-auto-download',
        ),
        reason: '所有开放源均未找到高置信匹配，已转入待补源 Wishlist',
      );
    }

    // 3. Precision gate: require verified artist match (when artist is given)
    //    and no edition conflict for automatic download.
    final downloadable = candidates
        .where(
          (c) =>
              c.score >= autoDownloadMinScore &&
              (spec.artist == null || c.artistMatched) &&
              !c.editionMismatch,
        )
        .toList(growable: false);

    if (downloadable.isEmpty) {
      return PlaylistDownloadItemResult(
        spec: spec,
        status: PlaylistDownloadItemStatus.needsReview,
        candidates: candidates.take(5).toList(growable: false),
        reason: candidates.first.editionMismatch
            ? '命中曲目存在版本差异（Live/Demo/Remaster），等待人工确认'
            : '候选置信度中等或艺人未严格匹配，等待人工确认',
      );
    }

    // 4. Multi-source fallback ("换源") download loop.
    final failedProviders = <String>[];
    for (final candidate in downloadable) {
      if (cancellationToken?.isCancelled == true) {
        return PlaylistDownloadItemResult(
          spec: spec,
          status: PlaylistDownloadItemStatus.cancelled,
          candidates: downloadable,
          failedProviders: failedProviders,
          reason: '任务已取消',
        );
      }
      try {
        final localPath = await candidate.provider
            .downloadTrack(track: candidate.track)
            .timeout(providerTimeout);
        if (cancellationToken?.isCancelled == true) {
          if (deleteInvalidFile != null) {
            try {
              await deleteInvalidFile!(localPath);
            } catch (_) {
              // Best-effort cleanup of late cancelled file.
            }
          }
          return PlaylistDownloadItemResult(
            spec: spec,
            status: PlaylistDownloadItemStatus.cancelled,
            candidates: downloadable,
            failedProviders: failedProviders,
            reason: '任务已取消，已放弃未校验的延迟写入',
          );
        }
        if (fileValidator != null) {
          final verification = await fileValidator!.verify(localPath);
          if (!verification.isValid) {
            if (deleteInvalidFile != null) {
              try {
                await deleteInvalidFile!(localPath);
              } catch (_) {
                // Best-effort cleanup of corrupt/HTML file.
              }
            }
            throw StateError('音频校验失败：${verification.failureReason}');
          }
        }
        if (localLibraryRepository != null) {
          await localLibraryRepository!.addPaths(<String>[localPath]);
        }
        return PlaylistDownloadItemResult(
          spec: spec,
          status: PlaylistDownloadItemStatus.downloaded,
          localPath: localPath,
          usedProviderId: candidate.provider.providerId,
          candidates: downloadable,
          failedProviders: failedProviders,
        );
      } catch (err) {
        failedProviders.add('${candidate.provider.providerId}: $err');
      }
    }

    return PlaylistDownloadItemResult(
      spec: spec,
      status: PlaylistDownloadItemStatus.failed,
      candidates: downloadable,
      failedProviders: failedProviders,
      reason: '所有高置信音源下载失败',
    );
  }

  Future<List<ScoredTrackCandidate>> _searchAndScoreCandidates(
    PlaylistTrackSpec spec, {
    PlaylistDownloadCancellationToken? cancellationToken,
  }) async {
    final queries = queryExpander.expandQueries(
      title: spec.title,
      artist: spec.artist,
      album: spec.album,
    );
    final scored = <ScoredTrackCandidate>[];
    final seenTrackIds = <String>{};

    for (final query in queries) {
      if (cancellationToken?.isCancelled == true) break;
      var foundAutoDownload = false;

      for (final provider in providers) {
        if (cancellationToken?.isCancelled == true) break;
        try {
          final page = await provider
              .searchResources(query)
              .timeout(providerTimeout);
          for (final release in page.releases.take(4)) {
            final tracks = await provider
                .fetchReleaseTracks(release)
                .timeout(providerTimeout);
            for (final track in tracks) {
              if (!seenTrackIds.add('${provider.providerId}:${track.id}')) {
                continue;
              }
              final candidate = _scoreCandidate(
                spec: spec,
                provider: provider,
                release: release,
                track: track,
              );
              scored.add(candidate);
              if (candidate.score >= autoDownloadMinScore &&
                  (spec.artist == null || candidate.artistMatched) &&
                  !candidate.editionMismatch) {
                foundAutoDownload = true;
              }
            }
          }
        } catch (_) {
          // Per-provider failure is isolated so other sources still succeed.
        }
      }

      if (foundAutoDownload) break;
    }

    scored.sort((a, b) => b.score.compareTo(a.score));
    return scored;
  }

  ScoredTrackCandidate _scoreCandidate({
    required PlaylistTrackSpec spec,
    required MusicResourceProvider provider,
    required OpenAudioRelease release,
    required OpenAudioTrack track,
  }) {
    final candidateArtist = track.artist ?? release.creator;
    final artistMatched = spec.artist == null
        ? true
        : queryExpander.artistsMatch(spec.artist, candidateArtist);

    final expectedTitle = NicheMusicQueryExpander.normalizeToken(
      NicheMusicQueryExpander.stripEditionAnnotations(spec.title),
    );
    final actualTitle = NicheMusicQueryExpander.normalizeToken(
      NicheMusicQueryExpander.stripEditionAnnotations(track.title),
    );
    final titleSim = _diceSimilarity(expectedTitle, actualTitle);

    final specEdition = spec.edition?.toLowerCase();
    final candEdition = _detectEdition('${track.title} ${release.title}');
    final editionMismatch =
        (specEdition != null &&
            candEdition != null &&
            specEdition != candEdition) ||
        (specEdition == null &&
            candEdition != null &&
            (candEdition == 'live' ||
                candEdition == 'remix' ||
                candEdition == 'demo'));

    final formatBonus = _formatQualityBonus(track.format);

    double score;
    if (spec.artist != null) {
      score = (artistMatched ? 0.45 : 0.0) + (titleSim * 0.50) + formatBonus;
      if (!artistMatched) {
        // Hard cap when artist does not match so short-band-name false hits
        // never auto-download.
        score = score > 0.48 ? 0.48 : score;
      }
    } else {
      score = (titleSim * 0.90) + formatBonus;
    }
    if (editionMismatch) {
      score -= 0.15;
    }
    if (score > 1.0) score = 1.0;
    if (score < 0.0) score = 0.0;

    return ScoredTrackCandidate(
      provider: provider,
      release: release,
      track: track,
      score: score,
      artistMatched: artistMatched,
      editionMismatch: editionMismatch,
    );
  }

  static double _formatQualityBonus(String format) {
    final f = format.trim().toLowerCase();
    if (f.contains('flac') || f.contains('wav') || f.contains('alac')) {
      return 0.05;
    }
    if (f.contains('ogg') || f.contains('opus') || f.contains('m4a')) {
      return 0.03;
    }
    return 0.01;
  }

  static String? _detectEdition(String text) {
    final lower = text.toLowerCase();
    if (RegExp(r'\b(live|concert|bootleg)\b|现场|ライブ').hasMatch(lower)) {
      return 'live';
    }
    if (RegExp(r'\b(demo|rough mix)\b|デモ').hasMatch(lower)) return 'demo';
    if (RegExp(r'\b(remix|dub)\b|混音').hasMatch(lower)) return 'remix';
    return null;
  }

  static double _diceSimilarity(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0;
    if (a == b) return 1.0;
    if (a.length < 2 || b.length < 2) {
      return a == b ? 1.0 : 0.0;
    }
    final aBigrams = <String, int>{};
    for (var i = 0; i < a.length - 1; i++) {
      final bg = a.substring(i, i + 2);
      aBigrams[bg] = (aBigrams[bg] ?? 0) + 1;
    }
    var intersection = 0;
    for (var i = 0; i < b.length - 1; i++) {
      final bg = b.substring(i, i + 2);
      final count = aBigrams[bg] ?? 0;
      if (count > 0) {
        intersection++;
        aBigrams[bg] = count - 1;
      }
    }
    return (2.0 * intersection) / ((a.length - 1) + (b.length - 1));
  }
}
