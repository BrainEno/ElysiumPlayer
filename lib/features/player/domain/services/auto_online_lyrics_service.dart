import '../../../lyrics/domain/online/online_lyric_query.dart';
import '../../../lyrics/domain/online/song_lyrics_lookup.dart';
import '../../../lyrics/domain/online/song_tags.dart';
import '../../../lyrics/domain/services/lyric_file_import_service.dart';
import '../../../project/domain/models/project_manifest.dart';
import 'imported_lyrics_project.dart';
import 'playback_lyrics_availability.dart';
import 'playback_lyrics_project_linker.dart';
import 'playback_session_service.dart';

/// Outcome of an automatic online lyrics lookup for one local song.
enum AutoOnlineLyricsOutcome {
  /// The song already had a paired lyric project; no network request ran.
  alreadyHasLyrics,

  /// A confident online match was found, saved, and linked to the song.
  matched,

  /// Online search ran, but no candidate passed the automatic confidence gate.
  noConfidentMatch,

  /// Every online source failed (likely offline or rate-limited).
  networkFailed,

  /// Skipped because the song is a remote stream, already has a project ID,
  /// or was already attempted in this session without a match.
  skipped,
}

/// Result of attempting automatic online lyrics matching for one local song.
class AutoOnlineLyricsResult {
  final AutoOnlineLyricsOutcome outcome;
  final String? projectId;
  final bool timed;
  final SongLyricsOption? matchedOption;

  const AutoOnlineLyricsResult({
    required this.outcome,
    this.projectId,
    this.timed = false,
    this.matchedOption,
  });

  bool get hasLyrics =>
      outcome == AutoOnlineLyricsOutcome.matched ||
      outcome == AutoOnlineLyricsOutcome.alreadyHasLyrics;
}

/// Progress snapshot emitted during a batch automatic lyrics lookup.
class AutoOnlineLyricsBatchProgress {
  final int completed;
  final int total;
  final int matched;
  final int failed;
  final String currentTitle;

  const AutoOnlineLyricsBatchProgress({
    required this.completed,
    required this.total,
    required this.matched,
    required this.failed,
    required this.currentTitle,
  });
}

/// Summary of a batch automatic online lyrics pass (e.g., on the phone's
/// 歌词 page for local songs missing lyrics).
class AutoOnlineLyricsBatchResult {
  final int total;
  final int matched;
  final int alreadyHadLyrics;
  final int noMatch;
  final int networkFailed;

  const AutoOnlineLyricsBatchResult({
    required this.total,
    required this.matched,
    required this.alreadyHadLyrics,
    required this.noMatch,
    required this.networkFailed,
  });

  int get unmatched => noMatch + networkFailed;
}

/// Automatically searches online lyric databases for local songs that have no
/// paired lyrics yet, saving and linking only high-confidence matches.
///
/// Designed especially for mobile local libraries (where on-device ASR is
/// unavailable), while remaining safe and non-destructive on every platform:
/// - Never overwrites an existing lyric project.
/// - Requires a strong title/score match and rejects duration-mismatched
///   candidates so wrong versions are never attached silently.
/// - Deduplicates in-flight and previously attempted misses per session so
///   replaying a rare song does not spam lyric servers.
class AutoOnlineLyricsService {
  /// Minimum [SongLyricsOption.score] required for unattended automatic saving.
  static const double defaultMinScore = 0.65;

  final SongLyricsLookup lookup;
  final PlaybackLyricsResolver lyricsResolver;
  final SongTagReader? tagReader;
  final double minScore;
  final bool allowUntimedFallback;
  final Duration batchRequestDelay;
  final DateTime Function() _clock;

  final Map<String, Future<AutoOnlineLyricsResult>> _inFlight = {};
  final Set<String> _attemptedMissKeys = {};

  AutoOnlineLyricsService({
    required this.lookup,
    required this.lyricsResolver,
    this.tagReader,
    this.minScore = defaultMinScore,
    this.allowUntimedFallback = true,
    this.batchRequestDelay = const Duration(milliseconds: 350),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// Clears session miss cache so previously unmatched songs can be retried
  /// (e.g., after the user reconnects to the network or edits song tags).
  void clearSessionCache() {
    _attemptedMissKeys.clear();
  }

  /// Attempts to automatically find and link online lyrics for [item].
  ///
  /// Set [forceRetry] to bypass the session miss cache (used for explicit
  /// batch runs triggered by the user).
  Future<AutoOnlineLyricsResult> fetchForItem(
    PlaybackItem item, {
    bool forceRetry = false,
  }) {
    if (item.isRemoteStream || item.projectId != null) {
      return Future.value(
        const AutoOnlineLyricsResult(outcome: AutoOnlineLyricsOutcome.skipped),
      );
    }
    final audioPath = item.audioAsset.originalPath.trim();
    if (audioPath.isEmpty) {
      return Future.value(
        const AutoOnlineLyricsResult(outcome: AutoOnlineLyricsOutcome.skipped),
      );
    }
    final cacheKey = lyricsResolver.pathCanonicalizer.canonicalize(audioPath);
    final existingCall = _inFlight[cacheKey];
    if (existingCall != null) return existingCall;
    if (!forceRetry && _attemptedMissKeys.contains(cacheKey)) {
      return Future.value(
        const AutoOnlineLyricsResult(outcome: AutoOnlineLyricsOutcome.skipped),
      );
    }

    final future = _fetchForItemInternal(item, cacheKey);
    _inFlight[cacheKey] = future;
    future.whenComplete(() => _inFlight.remove(cacheKey));
    return future;
  }

  /// Sequentially searches online lyrics for [items], pacing requests gently
  /// to respect community lyric servers (LRCLIB, NetEase, Kugou).
  Future<AutoOnlineLyricsBatchResult> fetchBatch(
    List<PlaybackItem> items, {
    void Function(AutoOnlineLyricsBatchProgress progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    var matched = 0;
    var alreadyHad = 0;
    var noMatch = 0;
    var networkFailed = 0;

    for (var i = 0; i < items.length; i++) {
      if (isCancelled?.call() == true) break;
      final item = items[i];
      onProgress?.call(
        AutoOnlineLyricsBatchProgress(
          completed: i,
          total: items.length,
          matched: matched,
          failed: noMatch + networkFailed,
          currentTitle: item.title,
        ),
      );

      final result = await fetchForItem(item, forceRetry: true);
      switch (result.outcome) {
        case AutoOnlineLyricsOutcome.matched:
          matched++;
        case AutoOnlineLyricsOutcome.alreadyHasLyrics:
          alreadyHad++;
        case AutoOnlineLyricsOutcome.networkFailed:
          networkFailed++;
        case AutoOnlineLyricsOutcome.noConfidentMatch:
        case AutoOnlineLyricsOutcome.skipped:
          noMatch++;
      }

      if (i + 1 < items.length &&
          batchRequestDelay > Duration.zero &&
          isCancelled?.call() != true) {
        await Future<void>.delayed(batchRequestDelay);
      }
    }

    onProgress?.call(
      AutoOnlineLyricsBatchProgress(
        completed: items.length,
        total: items.length,
        matched: matched,
        failed: noMatch + networkFailed,
        currentTitle: '',
      ),
    );

    return AutoOnlineLyricsBatchResult(
      total: items.length,
      matched: matched,
      alreadyHadLyrics: alreadyHad,
      noMatch: noMatch,
      networkFailed: networkFailed,
    );
  }

  Future<AutoOnlineLyricsResult> _fetchForItemInternal(
    PlaybackItem item,
    String cacheKey,
  ) async {
    try {
      final resolution = await lyricsResolver.resolveAndSync(item);
      if (resolution.hasLyrics && resolution.projectId != null) {
        return AutoOnlineLyricsResult(
          outcome: AutoOnlineLyricsOutcome.alreadyHasLyrics,
          projectId: resolution.projectId,
        );
      }
    } on Object {
      // Do not risk duplicating a project if local storage could not be read.
      return const AutoOnlineLyricsResult(
        outcome: AutoOnlineLyricsOutcome.skipped,
      );
    }

    final tags = await readSongTagsSafely(
      tagReader,
      item.audioAsset.originalPath,
    );
    final queries = OnlineLyricQuery.candidatesFor(
      name: item.title,
      artist: item.artist,
      duration: item.audioAsset.duration,
      tags: tags,
    );
    if (queries.isEmpty) {
      _attemptedMissKeys.add(cacheKey);
      return const AutoOnlineLyricsResult(
        outcome: AutoOnlineLyricsOutcome.noConfidentMatch,
      );
    }

    var allSourcesFailed = true;
    SongLyricsOption? bestOption;

    for (final query in queries) {
      final found = await lookup.find(query);
      if (!found.allSourcesFailed) {
        allSourcesFailed = false;
      }
      final picked = _pickConfidentOption(found.options);
      if (picked != null) {
        bestOption = picked;
        break;
      }
    }

    if (bestOption == null) {
      if (!allSourcesFailed) {
        _attemptedMissKeys.add(cacheKey);
      }
      return AutoOnlineLyricsResult(
        outcome: allSourcesFailed
            ? AutoOnlineLyricsOutcome.networkFailed
            : AutoOnlineLyricsOutcome.noConfidentMatch,
      );
    }

    final importResult = bestOption.timed ?? bestOption.plain;
    final savedProject = await _saveAndLink(item, importResult);
    _attemptedMissKeys.remove(cacheKey);

    return AutoOnlineLyricsResult(
      outcome: AutoOnlineLyricsOutcome.matched,
      projectId: savedProject.id,
      timed: bestOption.hasTiming,
      matchedOption: bestOption,
    );
  }

  /// Selects the top candidate that passes automatic quality gates:
  /// - No duration mismatch (within 5 seconds when both durations are known).
  /// - Score meets [minScore] and title matches (or score >= 0.78 with artist match).
  /// - Prefers timed lyrics over plain text.
  SongLyricsOption? _pickConfidentOption(List<SongLyricsOption> options) {
    SongLyricsOption? plainFallback;
    for (final option in options) {
      if (option.durationMismatch) continue;
      final strongMatch =
          (option.titleMatches && option.score >= minScore) ||
          (option.artistMatches && option.score >= 0.78);
      if (!strongMatch) continue;
      if (option.hasTiming) {
        return option;
      }
      if (allowUntimedFallback && plainFallback == null) {
        plainFallback = option;
      }
    }
    return plainFallback;
  }

  Future<ProjectManifest> _saveAndLink(
    PlaybackItem item,
    LyricImportResult importResult,
  ) async {
    final projectRepository = lyricsResolver.projectRepository;
    final created = await projectRepository.createProject(
      name: item.title,
      artist: item.artist ?? importResult.artist,
      album: importResult.album,
    );
    final updated = projectWithImportedLyrics(
      created,
      title: item.title,
      artist: item.artist,
      audioAsset: item.audioAsset,
      artworkPath: item.artworkPath,
      result: importResult,
      now: _clock(),
      source: onlineLyricsSource,
      automatic: true,
    );
    final saved = await projectRepository.updateProject(updated);
    await linkPlaybackLyricsProject(
      audioPath: item.audioAsset.originalPath,
      projectId: saved.id,
      metadataRepository: lyricsResolver.metadataRepository,
      playbackSession: lyricsResolver.playbackSession,
      pathCanonicalizer: lyricsResolver.pathCanonicalizer,
    );
    return saved;
  }
}
