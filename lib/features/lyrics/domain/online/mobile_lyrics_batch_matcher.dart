import 'dart:async';

import 'local_track_fingerprint.dart';
import 'online_lyric_match_cache.dart';
import 'online_lyric_query.dart';
import 'song_lyrics_lookup.dart';
import 'song_tags.dart';

/// Descriptor of one local audio track queued for automatic online lyrics
/// matching on mobile.
class MobileBatchTrackInput {
  final String trackId;
  final String audioPath;
  final String title;
  final String? artist;
  final String? album;
  final Duration? duration;

  const MobileBatchTrackInput({
    required this.trackId,
    required this.audioPath,
    required this.title,
    this.artist,
    this.album,
    this.duration,
  });
}

/// Classification of what happened to one track during batch matching.
enum MobileBatchMatchDecision {
  /// High-confidence candidate found and persisted via `onAutoApply`.
  autoApplied,

  /// One or more plausible candidates exist, but confidence/timing requires
  /// user confirmation before saving.
  needsReview,

  /// Lyric sources answered cleanly with no usable match.
  notFound,

  /// Skipped because a fresh negative-miss cache entry existed for this track.
  skippedCachedMiss,

  /// Network/source/storage error prevented matching this track.
  failed,

  /// Batch was cancelled before this track completed.
  cancelled,
}

/// Result for one track in a batch online-lyrics run.
class MobileBatchTrackOutcome {
  final MobileBatchTrackInput track;
  final MobileBatchMatchDecision decision;
  final LocalTrackFingerprint fingerprint;
  final SongLyricsOption? bestOption;
  final List<SongLyricsOption> options;
  final TrackCandidateSimilarity? bestSimilarity;
  final bool fromCache;
  final Duration elapsed;
  final String? errorMessage;

  const MobileBatchTrackOutcome({
    required this.track,
    required this.decision,
    required this.fingerprint,
    this.bestOption,
    this.options = const [],
    this.bestSimilarity,
    this.fromCache = false,
    this.elapsed = Duration.zero,
    this.errorMessage,
  });
}

/// Immutable progress snapshot emitted by [MobileLyricsBatchMatcher].
class MobileBatchMatchProgress {
  final int total;
  final int completed;
  final int autoApplied;
  final int needsReview;
  final int notFound;
  final int skipped;
  final int failed;
  final String? currentTrackTitle;
  final bool isPaused;
  final bool isCancelled;
  final bool isFinished;
  final List<MobileBatchTrackOutcome> outcomes;

  const MobileBatchMatchProgress({
    required this.total,
    required this.completed,
    required this.autoApplied,
    required this.needsReview,
    required this.notFound,
    required this.skipped,
    required this.failed,
    required this.currentTrackTitle,
    required this.isPaused,
    required this.isCancelled,
    required this.isFinished,
    required this.outcomes,
  });

  double get fraction => total <= 0 ? 1.0 : (completed / total).clamp(0.0, 1.0);

  List<MobileBatchTrackOutcome> get reviewQueue => [
    for (final outcome in outcomes)
      if (outcome.decision == MobileBatchMatchDecision.needsReview) outcome,
  ];

  List<MobileBatchTrackOutcome> get failedOutcomes => [
    for (final outcome in outcomes)
      if (outcome.decision == MobileBatchMatchDecision.failed) outcome,
  ];
}

/// Policy knobs controlling how conservatively [MobileLyricsBatchMatcher]
/// auto-applies online lyrics versus queuing them for manual review.
class MobileBatchMatchConfig {
  /// Minimum [TrackCandidateSimilarity.overallScore] required for automatic
  /// application without user confirmation.
  final double autoApplyMinScore;

  /// When true, only timed (LRC) lyrics can be auto-applied; plain-text-only
  /// results are routed to [MobileBatchMatchDecision.needsReview].
  final bool requireTimedForAutoApply;

  /// Maximum duration mismatch tolerated for auto-application.
  final Duration maxDurationDeltaForAutoApply;

  /// Retry count when all sources fail transiently for a track.
  final int maxRetries;

  /// Delay before retrying a transiently failed track.
  final Duration retryBackoff;

  /// Polite pause between network-hitting tracks so mobile batch runs stay
  /// friendly to public lyric endpoints.
  final Duration interTrackDelay;

  /// When true, fresh negative-miss entries in [OnlineLyricMatchCache] skip
  /// network lookups immediately.
  final bool respectNegativeCache;

  const MobileBatchMatchConfig({
    this.autoApplyMinScore = 0.78,
    this.requireTimedForAutoApply = true,
    this.maxDurationDeltaForAutoApply = const Duration(seconds: 4),
    this.maxRetries = 1,
    this.retryBackoff = const Duration(milliseconds: 600),
    this.interTrackDelay = const Duration(milliseconds: 120),
    this.respectNegativeCache = true,
  });
}

/// Callback invoked when [MobileLyricsBatchMatcher] selects a high-confidence
/// match to persist for [track].
typedef MobileAutoApplyCallback =
    Future<void> Function(
      MobileBatchTrackInput track,
      SongLyricsOption selectedOption,
    );

/// Batch queue engine that automatically finds and pairs online lyrics for
/// local tracks on mobile.
class MobileLyricsBatchMatcher {
  final SongLyricsLookup lookup;
  final OnlineLyricMatchCache? cache;
  final SongTagReader? tagReader;
  final MobileBatchMatchConfig config;
  final Future<void> Function(Duration) _delay;
  final DateTime Function() _clock;

  bool _paused = false;
  bool _cancelled = false;
  Completer<void>? _pauseGate;

  MobileLyricsBatchMatcher({
    required this.lookup,
    this.cache,
    this.tagReader,
    this.config = const MobileBatchMatchConfig(),
    Future<void> Function(Duration)? delay,
    DateTime Function()? clock,
  }) : _delay = delay ?? Future<void>.delayed,
       _clock = clock ?? DateTime.now;

  bool get isPaused => _paused;
  bool get isCancelled => _cancelled;

  void pause() {
    if (_paused || _cancelled) return;
    _paused = true;
    _pauseGate = Completer<void>();
  }

  void resume() {
    if (!_paused) return;
    _paused = false;
    final gate = _pauseGate;
    _pauseGate = null;
    if (gate != null && !gate.isCompleted) {
      gate.complete();
    }
  }

  void cancel() {
    _cancelled = true;
    resume();
  }

  /// Prioritizes tracks with richer metadata (artist + duration + non-placeholder
  /// title) so high-probability matches finish first.
  static List<MobileBatchTrackInput> prioritizeTracks(
    List<MobileBatchTrackInput> tracks,
  ) {
    final indexed = <(int, int, MobileBatchTrackInput)>[];
    for (var i = 0; i < tracks.length; i++) {
      final track = tracks[i];
      var priority = 0;
      if (!OnlineLyricQuery.isPlaceholderName(track.title)) priority += 4;
      if (track.artist != null && track.artist!.trim().isNotEmpty) {
        priority += 2;
      }
      if (track.duration != null && track.duration! > Duration.zero) {
        priority += 1;
      }
      indexed.add((priority, i, track));
    }
    indexed.sort((a, b) {
      final byPriority = b.$1.compareTo(a.$1);
      if (byPriority != 0) return byPriority;
      return a.$2.compareTo(b.$2);
    });
    return [for (final item in indexed) item.$3];
  }

  /// Runs a batch auto-matching pass over [tracks], emitting progress snapshots
  /// on the returned stream.
  Stream<MobileBatchMatchProgress> run(
    List<MobileBatchTrackInput> tracks, {
    required MobileAutoApplyCallback onAutoApply,
    bool prioritize = true,
  }) async* {
    _paused = false;
    _cancelled = false;
    _pauseGate = null;

    final queue = prioritize ? prioritizeTracks(tracks) : [...tracks];
    final outcomes = <MobileBatchTrackOutcome>[];
    var autoApplied = 0;
    var needsReview = 0;
    var notFound = 0;
    var skipped = 0;
    var failed = 0;

    MobileBatchMatchProgress snapshot({
      String? currentTitle,
      required bool finished,
    }) {
      return MobileBatchMatchProgress(
        total: queue.length,
        completed: outcomes.length,
        autoApplied: autoApplied,
        needsReview: needsReview,
        notFound: notFound,
        skipped: skipped,
        failed: failed,
        currentTrackTitle: currentTitle,
        isPaused: _paused,
        isCancelled: _cancelled,
        isFinished: finished,
        outcomes: List.unmodifiable(outcomes),
      );
    }

    if (queue.isEmpty) {
      yield snapshot(currentTitle: null, finished: true);
      return;
    }

    for (var i = 0; i < queue.length; i++) {
      if (_cancelled) break;
      if (_paused) {
        yield snapshot(currentTitle: queue[i].title, finished: false);
        await _waitWhilePaused();
        if (_cancelled) break;
      }

      final track = queue[i];
      yield snapshot(currentTitle: track.title, finished: false);

      final outcome = await _processOne(track, onAutoApply: onAutoApply);
      if (_cancelled &&
          outcome.decision == MobileBatchMatchDecision.cancelled) {
        break;
      }

      outcomes.add(outcome);
      switch (outcome.decision) {
        case MobileBatchMatchDecision.autoApplied:
          autoApplied++;
        case MobileBatchMatchDecision.needsReview:
          needsReview++;
        case MobileBatchMatchDecision.notFound:
          notFound++;
        case MobileBatchMatchDecision.skippedCachedMiss:
          skipped++;
        case MobileBatchMatchDecision.failed:
          failed++;
        case MobileBatchMatchDecision.cancelled:
          break;
      }

      yield snapshot(
        currentTitle: i + 1 < queue.length ? queue[i + 1].title : null,
        finished: false,
      );

      if (!_cancelled &&
          !outcome.fromCache &&
          outcome.decision != MobileBatchMatchDecision.skippedCachedMiss &&
          i + 1 < queue.length &&
          config.interTrackDelay > Duration.zero) {
        await _delay(config.interTrackDelay);
      }
    }

    yield snapshot(currentTitle: null, finished: true);
  }

  Future<void> _waitWhilePaused() async {
    while (_paused && !_cancelled) {
      final gate = _pauseGate;
      if (gate == null) break;
      await gate.future;
    }
  }

  Future<MobileBatchTrackOutcome> _processOne(
    MobileBatchTrackInput track, {
    required MobileAutoApplyCallback onAutoApply,
  }) async {
    final startedAt = _clock().toUtc();
    final tags = await readSongTagsSafely(tagReader, track.audioPath);
    if (_cancelled) {
      return MobileBatchTrackOutcome(
        track: track,
        decision: MobileBatchMatchDecision.cancelled,
        fingerprint: LocalTrackFingerprint.fromTrack(
          title: track.title,
          artist: track.artist,
          duration: track.duration,
        ),
        elapsed: _elapsedSince(startedAt),
      );
    }

    final queries = OnlineLyricQuery.candidatesFor(
      name: track.title,
      artist: track.artist,
      duration: track.duration,
      tags: tags,
    );
    final effectiveDuration =
        (track.duration != null && track.duration! > Duration.zero)
        ? track.duration
        : tags?.duration;
    final fingerprint = queries.isNotEmpty
        ? LocalTrackFingerprint.fromQuery(queries.first)
        : LocalTrackFingerprint.fromTrack(
            title: track.title,
            artist: track.artist ?? tags?.artist,
            duration: effectiveDuration,
          );

    if (queries.isEmpty || !fingerprint.isValid) {
      return MobileBatchTrackOutcome(
        track: track,
        decision: MobileBatchMatchDecision.notFound,
        fingerprint: fingerprint,
        elapsed: _elapsedSince(startedAt),
      );
    }

    final cacheStore = cache;
    if (cacheStore != null) {
      final cached = await cacheStore.get(fingerprint.cacheKey);
      if (cached.isNegativeHit && config.respectNegativeCache) {
        return MobileBatchTrackOutcome(
          track: track,
          decision: MobileBatchMatchDecision.skippedCachedMiss,
          fingerprint: fingerprint,
          fromCache: true,
          elapsed: _elapsedSince(startedAt),
        );
      }
      if (cached.isHit && cached.entry!.candidates.isNotEmpty) {
        final ranked = lookup.rank(cached.entry!.candidates, queries.first);
        return _decideAndApply(
          track: track,
          fingerprint: fingerprint,
          options: ranked,
          fromCache: true,
          startedAt: startedAt,
          onAutoApply: onAutoApply,
        );
      }
    }

    SongLyricsLookupResult? lastResult;
    Object? lastError;
    for (final query in queries) {
      if (_cancelled) {
        return MobileBatchTrackOutcome(
          track: track,
          decision: MobileBatchMatchDecision.cancelled,
          fingerprint: fingerprint,
          elapsed: _elapsedSince(startedAt),
        );
      }
      var attempt = 0;
      while (attempt <= config.maxRetries) {
        try {
          final result = await lookup.find(query);
          lastResult = result;
          lastError = null;
          if (result.options.isNotEmpty) break;
          if (!result.allSourcesFailed) break;
        } on Object catch (error) {
          lastError = error;
        }
        attempt++;
        if (attempt <= config.maxRetries && !_cancelled) {
          await _delay(config.retryBackoff * attempt);
        }
      }
      if (lastResult != null && lastResult.options.isNotEmpty) {
        break;
      }
    }

    if (lastError != null || (lastResult?.allSourcesFailed ?? false)) {
      final failureSummary = lastError != null
          ? '$lastError'
          : lastResult!.failures.values.join('；');
      return MobileBatchTrackOutcome(
        track: track,
        decision: MobileBatchMatchDecision.failed,
        fingerprint: fingerprint,
        elapsed: _elapsedSince(startedAt),
        errorMessage: failureSummary.isEmpty ? '联网搜索失败' : failureSummary,
      );
    }

    final options = lastResult?.options ?? const <SongLyricsOption>[];
    if (options.isEmpty) {
      if (cacheStore != null) {
        await cacheStore.putNegative(
          cacheKey: fingerprint.cacheKey,
          query: queries.first,
        );
      }
      return MobileBatchTrackOutcome(
        track: track,
        decision: MobileBatchMatchDecision.notFound,
        fingerprint: fingerprint,
        elapsed: _elapsedSince(startedAt),
      );
    }

    if (cacheStore != null) {
      await cacheStore.putPositive(
        cacheKey: fingerprint.cacheKey,
        query: queries.first,
        candidates: [for (final opt in options) opt.candidate],
      );
    }

    return _decideAndApply(
      track: track,
      fingerprint: fingerprint,
      options: options,
      fromCache: false,
      startedAt: startedAt,
      onAutoApply: onAutoApply,
    );
  }

  Future<MobileBatchTrackOutcome> _decideAndApply({
    required MobileBatchTrackInput track,
    required LocalTrackFingerprint fingerprint,
    required List<SongLyricsOption> options,
    required bool fromCache,
    required DateTime startedAt,
    required MobileAutoApplyCallback onAutoApply,
  }) async {
    if (options.isEmpty) {
      return MobileBatchTrackOutcome(
        track: track,
        decision: MobileBatchMatchDecision.notFound,
        fingerprint: fingerprint,
        fromCache: fromCache,
        elapsed: _elapsedSince(startedAt),
      );
    }

    SongLyricsOption? bestOption;
    TrackCandidateSimilarity? bestSimilarity;
    for (final option in options) {
      final sim = fingerprint.similarityTo(
        option.candidate,
        autoApplyMaxDurationDelta: config.maxDurationDeltaForAutoApply,
        autoApplyMinScore: config.autoApplyMinScore,
      );
      if (bestSimilarity == null ||
          sim.overallScore > bestSimilarity.overallScore ||
          (sim.overallScore == bestSimilarity.overallScore &&
              option.hasTiming &&
              !(bestOption?.hasTiming ?? false))) {
        bestOption = option;
        bestSimilarity = sim;
      }
    }

    final chosen = bestOption!;
    final similarity = bestSimilarity!;
    final timingAcceptable =
        !config.requireTimedForAutoApply || chosen.hasTiming;
    final canAutoApply =
        similarity.isHighConfidenceAutoMatch &&
        timingAcceptable &&
        !chosen.durationMismatch;

    if (!canAutoApply) {
      return MobileBatchTrackOutcome(
        track: track,
        decision: MobileBatchMatchDecision.needsReview,
        fingerprint: fingerprint,
        bestOption: chosen,
        options: List.unmodifiable(options),
        bestSimilarity: similarity,
        fromCache: fromCache,
        elapsed: _elapsedSince(startedAt),
      );
    }

    try {
      await onAutoApply(track, chosen);
    } on Object catch (error) {
      return MobileBatchTrackOutcome(
        track: track,
        decision: MobileBatchMatchDecision.failed,
        fingerprint: fingerprint,
        bestOption: chosen,
        options: List.unmodifiable(options),
        bestSimilarity: similarity,
        fromCache: fromCache,
        elapsed: _elapsedSince(startedAt),
        errorMessage: '保存歌词失败：$error',
      );
    }

    return MobileBatchTrackOutcome(
      track: track,
      decision: MobileBatchMatchDecision.autoApplied,
      fingerprint: fingerprint,
      bestOption: chosen,
      options: List.unmodifiable(options),
      bestSimilarity: similarity,
      fromCache: fromCache,
      elapsed: _elapsedSince(startedAt),
    );
  }

  Duration _elapsedSince(DateTime startedAt) {
    final diff = _clock().toUtc().difference(startedAt);
    return diff.isNegative ? Duration.zero : diff;
  }
}
