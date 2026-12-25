import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../lyrics/domain/online/mobile_lyrics_batch_matcher.dart';
import '../../../lyrics/domain/online/online_lyric_match_cache.dart';
import '../../../lyrics/domain/online/song_lyrics_lookup.dart';
import '../../domain/services/imported_lyrics_project.dart';
import '../../domain/services/playback_lyrics_project_linker.dart';
import '../../domain/services/playback_session_service.dart';
import '../local_library_dependencies.dart';

/// UI-facing lifecycle phase of [MobileBatchLyricsController].
enum MobileBatchLyricsPhase { idle, running, paused, completed }

/// Coordinates automatic online-lyrics batch matching on [MobileLyricsScreen].
///
/// Pure presentation controller depending strictly on domain contracts via
/// [LyricsImportDependencies] and [MobileLyricsBatchMatcher].
class MobileBatchLyricsController extends ChangeNotifier {
  final LyricsImportDependencies dependencies;
  final OnlineLyricMatchCache? cache;
  final MobileBatchMatchConfig config;
  final Future<void> Function(Duration)? _delay;
  final DateTime Function() _clock;
  final VoidCallback? onLibraryChanged;

  MobileBatchLyricsPhase _phase = MobileBatchLyricsPhase.idle;
  MobileBatchMatchProgress? _progress;
  MobileLyricsBatchMatcher? _activeMatcher;
  StreamSubscription<MobileBatchMatchProgress>? _subscription;
  final Map<String, MobileBatchTrackOutcome> _outcomesByPath = {};
  final Map<String, PlaybackItem> _itemsByPath = {};
  bool _disposed = false;

  MobileBatchLyricsController({
    required this.dependencies,
    this.cache,
    this.config = const MobileBatchMatchConfig(),
    Future<void> Function(Duration)? delay,
    DateTime Function()? clock,
    this.onLibraryChanged,
  }) : _delay = delay,
       _clock = clock ?? DateTime.now;

  bool get isAvailable => dependencies.songLyricsLookup != null;
  MobileBatchLyricsPhase get phase => _phase;
  MobileBatchMatchProgress? get progress => _progress;
  bool get isRunning =>
      _phase == MobileBatchLyricsPhase.running ||
      _phase == MobileBatchLyricsPhase.paused;
  bool get isPaused => _phase == MobileBatchLyricsPhase.paused;

  /// Latest outcome for a local track path, if processed in the current or
  /// most recent batch run.
  MobileBatchTrackOutcome? outcomeForPath(String audioPath) =>
      _outcomesByPath[audioPath];

  /// Starts matching [items] (local songs currently missing lyrics).
  Future<void> startBatch(List<PlaybackItem> items) async {
    final lookup = dependencies.songLyricsLookup;
    if (lookup == null || items.isEmpty || isRunning) return;

    await _subscription?.cancel();
    _outcomesByPath.clear();
    _itemsByPath
      ..clear()
      ..addEntries([
        for (final item in items) MapEntry(item.audioAsset.originalPath, item),
      ]);

    final inputs = [
      for (final item in items)
        MobileBatchTrackInput(
          trackId: item.id,
          audioPath: item.audioAsset.originalPath,
          title: item.title,
          artist: item.artist,
          duration: item.audioAsset.duration,
        ),
    ];

    final matcher = MobileLyricsBatchMatcher(
      lookup: lookup,
      cache: cache,
      tagReader: dependencies.songTagReader,
      config: config,
      delay: _delay,
      clock: _clock,
    );
    _activeMatcher = matcher;
    _phase = MobileBatchLyricsPhase.running;
    _progress = MobileBatchMatchProgress(
      total: inputs.length,
      completed: 0,
      autoApplied: 0,
      needsReview: 0,
      notFound: 0,
      skipped: 0,
      failed: 0,
      currentTrackTitle: inputs.first.title,
      isPaused: false,
      isCancelled: false,
      isFinished: false,
      outcomes: const [],
    );
    _notifySafe();

    final completer = Completer<void>();
    _subscription = matcher
        .run(inputs, onAutoApply: _persistAutoMatchedLyrics)
        .listen(
          (snapshot) {
            _progress = snapshot;
            for (final outcome in snapshot.outcomes) {
              _outcomesByPath[outcome.track.audioPath] = outcome;
            }
            if (snapshot.isFinished) {
              _phase = MobileBatchLyricsPhase.completed;
              _activeMatcher = null;
              if (snapshot.autoApplied > 0) {
                onLibraryChanged?.call();
              }
            } else if (snapshot.isPaused) {
              _phase = MobileBatchLyricsPhase.paused;
            } else {
              _phase = MobileBatchLyricsPhase.running;
            }
            _notifySafe();
          },
          onError: (Object _) {
            _phase = MobileBatchLyricsPhase.completed;
            _activeMatcher = null;
            _notifySafe();
            if (!completer.isCompleted) completer.complete();
          },
          onDone: () {
            if (_phase == MobileBatchLyricsPhase.running ||
                _phase == MobileBatchLyricsPhase.paused) {
              _phase = MobileBatchLyricsPhase.completed;
              _activeMatcher = null;
              _notifySafe();
            }
            if (!completer.isCompleted) completer.complete();
          },
        );
    await completer.future;
  }

  /// Pauses the active batch run after the current song finishes.
  void pause() {
    if (_phase != MobileBatchLyricsPhase.running) return;
    _activeMatcher?.pause();
    _phase = MobileBatchLyricsPhase.paused;
    _notifySafe();
  }

  /// Resumes a paused batch run.
  void resume() {
    if (_phase != MobileBatchLyricsPhase.paused) return;
    _activeMatcher?.resume();
    _phase = MobileBatchLyricsPhase.running;
    _notifySafe();
  }

  /// Cancels the active batch run.
  void cancel() {
    if (!isRunning) return;
    _activeMatcher?.cancel();
    _notifySafe();
  }

  /// Re-runs only tracks that failed in the previous batch run.
  Future<void> retryFailed() async {
    final current = _progress;
    if (current == null || isRunning) return;
    final failedItems = <PlaybackItem>[];
    for (final outcome in current.failedOutcomes) {
      final item = _itemsByPath[outcome.track.audioPath];
      if (item != null) failedItems.add(item);
    }
    if (failedItems.isEmpty) return;
    await startBatch(failedItems);
  }

  /// Clears completed summary state and returns the banner to idle.
  void dismissSummary() {
    if (isRunning) return;
    _phase = MobileBatchLyricsPhase.idle;
    _progress = null;
    _outcomesByPath.clear();
    _notifySafe();
  }

  Future<void> _persistAutoMatchedLyrics(
    MobileBatchTrackInput track,
    SongLyricsOption option,
  ) async {
    final item = _itemsByPath[track.audioPath];
    if (item == null) {
      throw StateError('Missing playback item for ${track.audioPath}');
    }
    final importResult = option.timed ?? option.plain;
    final resolver = dependencies.lyricsResolver;
    final projectRepository = resolver.projectRepository;
    final resolution = await resolver.resolveAndSync(item);
    final existingProject = resolution.projectId == null
        ? null
        : await projectRepository.getProjectById(resolution.projectId!);
    final target =
        existingProject ??
        await projectRepository.createProject(
          name: item.title,
          artist: item.artist ?? importResult.artist,
          album: importResult.album,
        );
    final updated = projectWithImportedLyrics(
      target,
      title: item.title,
      artist: item.artist,
      audioAsset: item.audioAsset,
      artworkPath: item.artworkPath,
      result: importResult,
      now: _clock(),
      source: onlineLyricsSource,
    );
    final savedProject = await projectRepository.updateProject(updated);
    await linkPlaybackLyricsProject(
      audioPath: item.audioAsset.originalPath,
      projectId: savedProject.id,
      metadataRepository: resolver.metadataRepository,
      playbackSession: resolver.playbackSession,
      pathCanonicalizer: resolver.pathCanonicalizer,
    );
  }

  void _notifySafe() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _activeMatcher?.cancel();
    unawaited(_subscription?.cancel());
    super.dispose();
  }
}
