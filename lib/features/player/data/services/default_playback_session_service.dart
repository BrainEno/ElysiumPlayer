import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../domain/models/local_media_metadata.dart';
import '../../domain/models/play_history.dart';
import '../../domain/models/playback_session_snapshot.dart';
import '../../domain/models/playback_state.dart';
import '../../domain/repositories/local_media_metadata_repository.dart';
import '../../domain/repositories/play_history_repository.dart';
import '../../domain/repositories/playback_session_store.dart';
import '../../domain/services/audio_player_service.dart';
import '../../domain/services/playback_session_service.dart';
import '../../domain/services/project_audio_source_update.dart';
import '../../../project/domain/models/audio_asset.dart';
import '../../../project/domain/models/automatic_accompaniment.dart';

class DefaultPlaybackSessionService
    implements
        PlaybackSessionService,
        ActiveProjectPlaybackSourceUpdater,
        QueueErgonomicsController {
  /// Upper bound on tracks restored from a persisted queue on startup
  /// (inspired by Finamp), preventing unbounded queues from stalling launch.
  static const int maxRestoredQueueLength = 500;

  final AudioPlayerService _audioPlayer;
  final PlayHistoryRepository? _playHistoryRepository;
  final LocalMediaMetadataRepository? _localMediaMetadataRepository;
  final PlaybackSessionStore? _sessionStore;
  final Random _random;
  final _stateController = StreamController<PlaybackSessionState>.broadcast();

  PlaybackSessionState _state = const PlaybackSessionState();
  StreamSubscription<PlaybackState>? _playbackSubscription;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<int>? _metadataSubscription;
  final Map<String, ({int length, int modifiedMs, String hash})>
  _fileHashCache = {};
  Timer? _sessionPersistTimer;
  Future<void>? _restoreFuture;
  bool _restoring = false;
  bool _disposed = false;
  bool _handledCompletion = false;
  bool _wasPlaying = false;
  Duration? _lastHistorySavedPosition;
  Duration? _lastSessionSavedPosition;
  Duration? _pendingResumePosition;
  String? _loadedItemId;
  List<String>? _unshuffledOrder;
  String? _playNextAnchorTrackId;
  int _playNextInsertedCount = 0;
  ({List<PlaybackItem> queue, int currentIndex, List<String>? unshuffledOrder})?
  _undoQueueSnapshot;

  DefaultPlaybackSessionService(
    this._audioPlayer, {
    PlayHistoryRepository? playHistoryRepository,
    LocalMediaMetadataRepository? localMediaMetadataRepository,
    PlaybackSessionStore? sessionStore,
    Random? random,
  }) : _playHistoryRepository = playHistoryRepository,
       _localMediaMetadataRepository = localMediaMetadataRepository,
       _sessionStore = sessionStore,
       _random = random ?? Random() {
    _playbackSubscription = _audioPlayer.stateStream.listen((playback) {
      if (_restoring || _disposed) return;
      final paused =
          _wasPlaying && !playback.isPlaying && !playback.isCompleted;
      _wasPlaying = playback.isPlaying;
      if (paused) {
        unawaited(_persistCurrentHistory());
        unawaited(_persistSessionNow());
      }

      if (!playback.isCompleted) {
        _handledCompletion = false;
        return;
      }
      if (_handledCompletion) return;
      _handledCompletion = true;
      unawaited(_handleCompletion());
    });

    _positionSubscription = _audioPlayer.positionStream.listen((position) {
      if (_restoring || _disposed || _state.currentItem == null) return;

      final previousSession = _lastSessionSavedPosition;
      if (previousSession == null ||
          (position.inSeconds - previousSession.inSeconds).abs() >= 10) {
        _lastSessionSavedPosition = position;
        unawaited(_persistSessionNow(position: position));
      }

      final item = _state.currentItem;
      if (item == null || item.projectId != null) return;
      final previous = _lastHistorySavedPosition;
      if (previous == null ||
          (position.inSeconds - previous.inSeconds).abs() >= 15) {
        _lastHistorySavedPosition = position;
        unawaited(_persistCurrentHistory(position: position));
      }
    });

    if (_localMediaMetadataRepository != null) {
      _metadataSubscription = localMediaMetadataChangesOf(
        _localMediaMetadataRepository,
      ).listen((_) => unawaited(_refreshQueueMetadata()));
    }

    _restoreFuture = _restorePersistedSession();
  }

  Future<void> _refreshQueueMetadata() async {
    if (_restoring || _disposed || _state.queue.isEmpty) return;
    var changed = false;
    final nextQueue = <PlaybackItem>[];
    for (final item in _state.queue) {
      if (item.isRemoteStream) {
        nextQueue.add(item);
        continue;
      }
      final updated = await _withLocalMediaMetadata(item);
      if (updated.title != item.title ||
          updated.artist != item.artist ||
          updated.artworkPath != item.artworkPath ||
          updated.hasLyrics != item.hasLyrics) {
        changed = true;
      }
      nextQueue.add(updated);
    }
    if (!changed || _disposed) return;
    _emit(_state.copyWith(queue: List<PlaybackItem>.unmodifiable(nextQueue)));
    _scheduleSessionPersist();
  }

  String _canonicalLocalPath(String rawPath) {
    final trimmed = rawPath.trim();
    final uri = Uri.tryParse(trimmed);
    final path = (uri != null && uri.scheme == 'file')
        ? uri.toFilePath()
        : trimmed;
    final absolute = File(path).absolute.path;
    return Platform.isWindows ? absolute.toLowerCase() : absolute;
  }

  Future<String?> _audioFileContentHash(PlaybackItem item) async {
    if (item.isRemoteStream) return null;
    final raw = item.audioAsset.originalPath.trim();
    if (raw.isEmpty || _isRemotePath(raw)) return null;
    final uri = Uri.tryParse(raw);
    final file = File(
      uri != null && uri.scheme == 'file' ? uri.toFilePath() : raw,
    );
    try {
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) return null;
      final key = _canonicalLocalPath(raw);
      final mtime = stat.modified.millisecondsSinceEpoch;
      final cached = _fileHashCache[key];
      if (cached != null &&
          cached.length == stat.size &&
          cached.modifiedMs == mtime) {
        return cached.hash;
      }
      final digest = await sha256.bind(file.openRead()).first;
      final hash = digest.toString();
      _fileHashCache[key] = (length: stat.size, modifiedMs: mtime, hash: hash);
      return hash;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _localContentDedupeKey(PlaybackItem item) async {
    if (item.isRemoteStream) return null;
    final raw = item.audioAsset.originalPath.trim();
    if (raw.isEmpty || _isRemotePath(raw)) return null;
    final projectPrefix = item.projectId?.trim().isNotEmpty == true
        ? 'project:${item.projectId!.trim()}:'
        : '';
    final hash = await _audioFileContentHash(item);
    if (hash != null) return '${projectPrefix}sha256:$hash';
    return '${projectPrefix}local:${_canonicalLocalPath(raw)}';
  }

  Future<int> _findMatchingQueueIndex(
    List<PlaybackItem> queue,
    PlaybackItem target,
  ) async {
    final idIndex = queue.indexWhere((entry) => entry.id == target.id);
    if (idIndex >= 0) return idIndex;
    final targetKey = await _localContentDedupeKey(target);
    if (targetKey == null) return -1;
    for (var i = 0; i < queue.length; i++) {
      if (await _localContentDedupeKey(queue[i]) == targetKey) {
        return i;
      }
    }
    return -1;
  }

  Future<({List<PlaybackItem> items, int startIndex})>
  _deduplicateLocalQueueItems(List<PlaybackItem> items, int startIndex) async {
    if (items.length < 2) {
      return (items: items, startIndex: startIndex);
    }
    final safeStart = startIndex.clamp(0, items.length - 1).toInt();
    final targetKey = await _localContentDedupeKey(items[safeStart]);
    final seenLocalKeys = <String, int>{};
    final result = <PlaybackItem>[];
    var nextStart = 0;
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final key = await _localContentDedupeKey(item);
      if (key == null) {
        if (i == safeStart) nextStart = result.length;
        result.add(item);
        continue;
      }
      final existingIdx = seenLocalKeys[key];
      if (existingIdx == null) {
        seenLocalKeys[key] = result.length;
        if (i == safeStart) nextStart = result.length;
        result.add(item);
      } else if (i == safeStart || (targetKey != null && key == targetKey)) {
        // Keep the preferred active item's metadata when deduplicating.
        if (i == safeStart) {
          result[existingIdx] = item;
          nextStart = existingIdx;
        }
      }
    }
    return (items: result, startIndex: nextStart);
  }

  @override
  Stream<PlaybackSessionState> get stateStream => _stateController.stream;

  @override
  PlaybackSessionState get currentState => _state;

  @override
  PlaybackState get playbackState => _audioPlayer.currentState;

  Future<void> _awaitRestore() async {
    final restore = _restoreFuture;
    if (restore != null) await restore;
  }

  bool _isRemotePath(String value) {
    final uri = Uri.tryParse(value);
    return uri != null && (uri.scheme == 'http' || uri.scheme == 'https');
  }

  Future<bool> _isRestorable(PlaybackItem item) async {
    if (item.isRemoteStream) return true;
    final path = item.audioAsset.originalPath.trim();
    if (path.isEmpty) return false;
    if (_isRemotePath(path)) return true;
    final uri = Uri.tryParse(path);
    if (uri != null && uri.scheme == 'file') {
      return File(uri.toFilePath()).exists();
    }
    return File(path).exists();
  }

  Future<void> _restorePersistedSession() async {
    final store = _sessionStore;
    if (store == null) return;

    _restoring = true;
    try {
      final snapshot = await store.load();
      if (snapshot == null || snapshot.state.queue.isEmpty) return;

      final originalCurrentId = snapshot.state.currentItem?.id;
      final boundedQueue = _boundedRestorableSlice(
        snapshot.state.queue,
        snapshot.state.currentIndex,
      );
      final restoredRaw = <PlaybackItem>[];
      for (final item in boundedQueue) {
        if (!await _isRestorable(item)) continue;
        restoredRaw.add(await _withLocalMediaMetadata(item));
      }

      if (restoredRaw.isEmpty) {
        await store.clear();
        return;
      }

      var rawCurrentIndex = originalCurrentId == null
          ? snapshot.state.currentIndex.clamp(0, restoredRaw.length - 1).toInt()
          : restoredRaw.indexWhere((item) => item.id == originalCurrentId);
      var resumePosition = snapshot.position;
      if (rawCurrentIndex < 0) {
        rawCurrentIndex = snapshot.state.currentIndex
            .clamp(0, restoredRaw.length - 1)
            .toInt();
        resumePosition = Duration.zero;
      }

      final deduped = await _deduplicateLocalQueueItems(
        restoredRaw,
        rawCurrentIndex,
      );
      final restored = deduped.items;
      final currentIndex = deduped.startIndex;

      final restoredIds = restored.map((item) => item.id).toSet();
      final savedUnshuffled = snapshot.unshuffledOrder
          ?.where(restoredIds.contains)
          .toList(growable: true);
      _unshuffledOrder = snapshot.state.shuffleEnabled
          ? (savedUnshuffled == null || savedUnshuffled.isEmpty
                ? restored.map((item) => item.id).toList(growable: true)
                : savedUnshuffled)
          : null;
      _state = PlaybackSessionState(
        queue: List<PlaybackItem>.unmodifiable(restored),
        currentIndex: currentIndex,
        shuffleEnabled: snapshot.state.shuffleEnabled,
        repeatMode: snapshot.state.repeatMode,
      );
      _pendingResumePosition = resumePosition;
      _lastSessionSavedPosition = resumePosition;
      _stateController.add(_state);

      final current = _state.currentItem;
      if (current != null && !current.isRemoteStream) {
        try {
          await _loadCurrent(
            resumeFrom: resumePosition,
            autoplay: false,
            persistHistory: false,
          );
        } catch (_) {
          _loadedItemId = null;
          _pendingResumePosition = resumePosition;
        }
      }
    } catch (_) {
      // A stale/corrupt session is recoverable state and must never block app
      // startup. The next normal playback mutation will overwrite it.
    } finally {
      _restoring = false;
    }
  }

  void _scheduleSessionPersist() {
    if (_sessionStore == null || _restoring || _disposed) return;
    _sessionPersistTimer?.cancel();
    _sessionPersistTimer = Timer(
      const Duration(milliseconds: 250),
      () => unawaited(_persistSessionNow()),
    );
  }

  Duration _sessionPosition() {
    final current = _state.currentItem;
    if (current == null) return Duration.zero;
    if (_loadedItemId == current.id) return _audioPlayer.currentState.position;
    return _pendingResumePosition ?? Duration.zero;
  }

  Future<void> _persistSessionNow({Duration? position}) async {
    final store = _sessionStore;
    if (store == null || _restoring) return;
    try {
      if (_state.queue.isEmpty || _state.currentItem == null) {
        await store.clear();
        return;
      }
      final resolvedPosition = position ?? _sessionPosition();
      _lastSessionSavedPosition = resolvedPosition;
      await store.save(
        PlaybackSessionSnapshot(
          state: _state,
          position: resolvedPosition < Duration.zero
              ? Duration.zero
              : resolvedPosition,
          unshuffledOrder: _unshuffledOrder == null
              ? null
              : List<String>.unmodifiable(_unshuffledOrder!),
          savedAt: DateTime.now(),
        ),
      );
    } catch (_) {
      // Session persistence is best-effort and must never interrupt playback.
    }
  }

  void _emit(PlaybackSessionState next) {
    final previousId = _state.currentItem?.id;
    _state = next;
    if (_state.currentItem?.id != previousId) {
      _lastHistorySavedPosition = null;
      _lastSessionSavedPosition = null;
      _pendingResumePosition = null;
      _loadedItemId = null;
      _wasPlaying = false;
    }
    _stateController.add(_state);
    _scheduleSessionPersist();
  }

  Future<PlaybackItem> _withLocalMediaMetadata(PlaybackItem item) async {
    final repository = _localMediaMetadataRepository;
    if (repository == null || item.projectId != null || item.isRemoteStream) {
      return item;
    }

    LocalMediaMetadata? metadata;
    try {
      metadata = await repository.getForAudio(item.audioAsset.originalPath);
    } catch (_) {
      return item;
    }
    if (metadata == null) return item;

    // Display overrides may be salvaged from a partial snapshot, but lyric
    // availability must not be inferred from an ambiguous association.
    LocalMediaMetadata? completeMetadata = metadata;
    if (repository is CompleteLocalMediaMetadataReader) {
      try {
        completeMetadata =
            await (repository as CompleteLocalMediaMetadataReader)
                .getCompleteForAudio(item.audioAsset.originalPath);
      } catch (_) {
        completeMetadata = null;
      }
    }
    final linkedProjectId = completeMetadata?.metadata['linkedProjectId'];
    final hasLinkedLyrics =
        linkedProjectId is String && linkedProjectId.trim().isNotEmpty;
    if (!metadata.hasOverrides && !hasLinkedLyrics) {
      return item;
    }

    return item.copyWith(
      title: metadata.resolvedTitle(item.title),
      artist: metadata.resolvedArtist(item.artist),
      artworkPath: metadata.resolvedArtwork(item.artworkPath),
      hasLyrics: hasLinkedLyrics || item.hasLyrics,
    );
  }

  Duration _historyPosition(PlaybackState playback, Duration position) {
    final duration = playback.duration;
    if (duration != null && duration > Duration.zero) {
      final remaining = duration - position;
      if (remaining <= const Duration(seconds: 3)) {
        return Duration.zero;
      }
    }
    return position < Duration.zero ? Duration.zero : position;
  }

  Future<void> _persistCurrentHistory({Duration? position}) async {
    final repository = _playHistoryRepository;
    final item = _state.currentItem;
    if (repository == null ||
        item == null ||
        item.projectId != null ||
        item.isRemoteStream) {
      return;
    }

    final playback = _audioPlayer.currentState;
    final resolvedPosition = _historyPosition(
      playback,
      position ?? playback.position,
    );
    _lastHistorySavedPosition = resolvedPosition;

    try {
      await repository.savePlayHistory(
        PlayHistory(
          id: item.id,
          name: item.title,
          artist: item.artist,
          filePath: item.audioAsset.originalPath,
          playedAt: DateTime.now(),
          lastPosition: resolvedPosition,
          duration: playback.duration,
          lastSource: playback.currentSource ?? item.preferredSource,
          artworkPath: item.localArtworkPath,
        ),
      );
    } catch (_) {
      // Playback must never fail because non-critical recent-play metadata could
      // not be persisted.
    }
  }

  Future<void> _loadCurrent({
    Duration? resumeFrom,
    bool autoplay = true,
    bool persistHistory = true,
  }) async {
    final item = _state.currentItem;
    if (item == null) return;

    if (item.streamUri != null) {
      await _audioPlayer.loadAudioUri(
        uri: item.streamUri!,
        source: item.preferredSource,
      );
    } else {
      await _audioPlayer.loadProjectAudio(
        audioAsset: item.audioAsset,
        preferredSource: item.preferredSource,
      );
    }
    _loadedItemId = item.id;

    final position = resumeFrom ?? _pendingResumePosition;
    if (position != null && position > Duration.zero) {
      final duration = _audioPlayer.currentState.duration;
      if (duration == null || position < duration) {
        await _audioPlayer.seek(position);
      }
    }
    _pendingResumePosition = null;

    if (autoplay) await _audioPlayer.play();
    if (persistHistory) await _persistCurrentHistory();
    _scheduleSessionPersist();
  }

  Future<void> _ensureCurrentLoaded() async {
    final current = _state.currentItem;
    if (current == null || _loadedItemId == current.id) return;
    await _loadCurrent(
      resumeFrom: _pendingResumePosition,
      autoplay: false,
      persistHistory: false,
    );
  }

  List<PlaybackItem> _shuffleUpcoming(
    List<PlaybackItem> queue,
    int currentIndex,
  ) {
    if (queue.length < 2) return queue;
    final split = (currentIndex + 1).clamp(0, queue.length).toInt();
    final prefix = queue.take(split).toList(growable: false);
    final upcoming = queue.skip(split).toList()..shuffle(_random);
    return <PlaybackItem>[...prefix, ...upcoming];
  }

  List<PlaybackItem> _restoreUnshuffledOrder(List<PlaybackItem> queue) {
    final order = _unshuffledOrder;
    if (order == null || order.isEmpty || queue.isEmpty) return queue;

    final byId = <String, PlaybackItem>{
      for (final item in queue) item.id: item,
    };
    final restored = <PlaybackItem>[];
    final seen = <String>{};
    for (final id in order) {
      final item = byId[id];
      if (item != null && seen.add(id)) restored.add(item);
    }
    for (final item in queue) {
      if (seen.add(item.id)) restored.add(item);
    }
    return restored;
  }

  void _removeFromUnshuffledOrder(String id) {
    _unshuffledOrder?.removeWhere((itemId) => itemId == id);
  }

  void _syncUnshuffledOrderToQueue(List<PlaybackItem> queue) {
    if (_state.shuffleEnabled) {
      _unshuffledOrder = queue.map((item) => item.id).toList(growable: true);
    }
  }

  Future<void> _playIndex(int index) async {
    await _persistCurrentHistory();
    final previous = _state;
    final wasPlaying = _audioPlayer.currentState.isPlaying;
    final position = _audioPlayer.currentState.position;
    _emit(_state.copyWith(currentIndex: index));
    _handledCompletion = false;
    await _loadNavigationTarget(
      previous: previous,
      wasPlaying: wasPlaying,
      position: position,
    );
  }

  /// Loads the current item after a navigation step. If the audio player
  /// rejects it, the queue goes back to [previous] and that song is loaded
  /// again at [position], so the queue and the audio never disagree.
  ///
  /// The player has already reported the failure through its error state,
  /// and keyboard shortcuts call navigation unawaited. Rethrowing here would
  /// surface as an uncaught error, so the failure is not rethrown.
  Future<void> _loadNavigationTarget({
    required PlaybackSessionState previous,
    required bool wasPlaying,
    required Duration position,
  }) async {
    try {
      await _loadCurrent();
      return;
    } catch (_) {
      // Roll back below.
    }
    if (_disposed) return;
    _emit(previous);
    _handledCompletion = false;
    try {
      await _loadCurrent(resumeFrom: position, autoplay: wasPlaying);
    } catch (_) {
      // The previous song also failed to load; its error is already in the
      // player state, so there is nothing further to report here.
    }
  }

  Future<void> _startNextShuffleCycle() async {
    if (_state.queue.isEmpty) return;
    final currentId = _state.currentItem?.id;
    final base = _restoreUnshuffledOrder(List<PlaybackItem>.from(_state.queue));
    final nextCycle = List<PlaybackItem>.from(base)..shuffle(_random);
    if (nextCycle.length > 1 && nextCycle.first.id == currentId) {
      final swapIndex = 1 + _random.nextInt(nextCycle.length - 1);
      final first = nextCycle.first;
      nextCycle[0] = nextCycle[swapIndex];
      nextCycle[swapIndex] = first;
    }
    await _persistCurrentHistory();
    final previous = _state;
    final wasPlaying = _audioPlayer.currentState.isPlaying;
    final position = _audioPlayer.currentState.position;
    _emit(
      _state.copyWith(
        queue: List<PlaybackItem>.unmodifiable(nextCycle),
        currentIndex: 0,
      ),
    );
    _handledCompletion = false;
    await _loadNavigationTarget(
      previous: previous,
      wasPlaying: wasPlaying,
      position: position,
    );
  }

  Future<void> _handleCompletion() async {
    await _awaitRestore();
    if (_restoring || _disposed) return;
    await _persistCurrentHistory();
    if (_state.currentItem == null) return;

    if (_state.repeatMode == PlaybackRepeatMode.one) {
      _handledCompletion = false;
      await _loadCurrent();
      return;
    }

    if (_state.currentIndex + 1 < _state.queue.length) {
      await _playIndex(_state.currentIndex + 1);
      return;
    }

    if (_state.repeatMode == PlaybackRepeatMode.all &&
        _state.queue.isNotEmpty) {
      if (_state.shuffleEnabled && _state.queue.length > 1) {
        await _startNextShuffleCycle();
      } else {
        await _playIndex(0);
      }
    }
  }

  @override
  Future<void> playItem(PlaybackItem item, {Duration? resumeFrom}) async {
    await _awaitRestore();
    if (_state.currentItem?.id != item.id) {
      await _persistCurrentHistory();
    }

    final resolved = await _withLocalMediaMetadata(item);
    final queue = List<PlaybackItem>.from(_state.queue);
    var index = await _findMatchingQueueIndex(queue, resolved);

    if (index >= 0) {
      final previousId = queue[index].id;
      queue[index] = resolved;
      if (_unshuffledOrder != null && previousId != resolved.id) {
        final pos = _unshuffledOrder!.indexOf(previousId);
        if (pos >= 0) _unshuffledOrder![pos] = resolved.id;
      }
    } else {
      queue.add(resolved);
      index = queue.length - 1;
      if (_state.shuffleEnabled) {
        _unshuffledOrder ??= <String>[];
        if (!_unshuffledOrder!.contains(resolved.id)) {
          _unshuffledOrder!.add(resolved.id);
        }
      }
    }

    _emit(
      _state.copyWith(
        queue: List<PlaybackItem>.unmodifiable(queue),
        currentIndex: index,
      ),
    );
    _handledCompletion = false;
    await _loadCurrent(resumeFrom: resumeFrom);
  }

  @override
  Future<void> setQueue(List<PlaybackItem> items, {int startIndex = 0}) async {
    await _awaitRestore();
    await _persistCurrentHistory();
    if (items.isEmpty) {
      _unshuffledOrder = _state.shuffleEnabled ? <String>[] : null;
      _emit(_state.copyWith(queue: const [], currentIndex: -1));
      await _audioPlayer.stop();
      _loadedItemId = null;
      _pendingResumePosition = null;
      await _persistSessionNow();
      return;
    }

    final resolvedRaw = await Future.wait(items.map(_withLocalMediaMetadata));
    final deduped = await _deduplicateLocalQueueItems(resolvedRaw, startIndex);
    final resolvedItems = deduped.items;
    final safeIndex = deduped.startIndex
        .clamp(0, resolvedItems.length - 1)
        .toInt();
    var queue = List<PlaybackItem>.from(resolvedItems);
    if (_state.shuffleEnabled) {
      _unshuffledOrder = queue.map((item) => item.id).toList(growable: true);
      queue = _shuffleUpcoming(queue, safeIndex);
    } else {
      _unshuffledOrder = null;
    }
    final currentId = resolvedItems[safeIndex].id;
    final shuffledIndex = queue.indexWhere((item) => item.id == currentId);
    _resetPlayNextCursor();
    _emit(
      _state.copyWith(
        queue: List<PlaybackItem>.unmodifiable(queue),
        currentIndex: shuffledIndex,
      ),
    );
    _handledCompletion = false;
    await _loadCurrent();
  }

  static List<PlaybackItem> _boundedRestorableSlice(
    List<PlaybackItem> queue,
    int currentIndex,
  ) {
    if (queue.length <= maxRestoredQueueLength) return queue;
    final clampedIndex = currentIndex.clamp(0, queue.length - 1).toInt();
    final half = maxRestoredQueueLength ~/ 2;
    var start = clampedIndex - half;
    if (start < 0) start = 0;
    var end = start + maxRestoredQueueLength;
    if (end > queue.length) {
      end = queue.length;
      start = end - maxRestoredQueueLength;
    }
    return queue.sublist(start, end);
  }

  void _resetPlayNextCursor() {
    _playNextAnchorTrackId = null;
    _playNextInsertedCount = 0;
  }

  void _captureUndoSnapshot() {
    if (_state.queue.isEmpty) return;
    _undoQueueSnapshot = (
      queue: List<PlaybackItem>.unmodifiable(_state.queue),
      currentIndex: _state.currentIndex,
      unshuffledOrder: _unshuffledOrder == null
          ? null
          : List<String>.unmodifiable(_unshuffledOrder!),
    );
  }

  @override
  bool get canUndoQueueChange => _undoQueueSnapshot != null;

  @override
  Future<bool> undoLastQueueChange() async {
    await _awaitRestore();
    final snapshot = _undoQueueSnapshot;
    if (snapshot == null) return false;
    _undoQueueSnapshot = null;
    _resetPlayNextCursor();
    final previousCurrentId = _state.currentItem?.id;
    _unshuffledOrder = snapshot.unshuffledOrder == null
        ? null
        : List<String>.from(snapshot.unshuffledOrder!);
    _emit(
      _state.copyWith(
        queue: snapshot.queue,
        currentIndex: snapshot.currentIndex,
      ),
    );
    final restoredCurrent = _state.currentItem;
    if (restoredCurrent != null && restoredCurrent.id != previousCurrentId) {
      _handledCompletion = false;
      await _loadCurrent(autoplay: false);
    }
    _scheduleSessionPersist();
    return true;
  }

  @override
  Future<int> deduplicateQueue() async {
    await _awaitRestore();
    final duplicateIndices = findDuplicateQueueIndices(_state);
    if (duplicateIndices.isEmpty) return 0;

    _captureUndoSnapshot();
    _resetPlayNextCursor();

    final duplicateSet = duplicateIndices.toSet();
    final nextQueue = <PlaybackItem>[];
    for (var index = 0; index < _state.queue.length; index++) {
      if (!duplicateSet.contains(index)) {
        nextQueue.add(_state.queue[index]);
      }
    }

    final removedBeforeCurrent = _state.currentIndex < 0
        ? 0
        : duplicateIndices.where((index) => index < _state.currentIndex).length;
    final nextCurrentIndex = _state.currentIndex < 0
        ? -1
        : (_state.currentIndex - removedBeforeCurrent)
              .clamp(0, nextQueue.length - 1)
              .toInt();

    if (_unshuffledOrder != null) {
      final remainingCounts = <String, int>{};
      for (final item in nextQueue) {
        remainingCounts[item.id] = (remainingCounts[item.id] ?? 0) + 1;
      }
      final filteredOrder = <String>[];
      for (final id in _unshuffledOrder!) {
        final count = remainingCounts[id] ?? 0;
        if (count > 0) {
          filteredOrder.add(id);
          remainingCounts[id] = count - 1;
        }
      }
      _unshuffledOrder = filteredOrder;
    }

    _emit(
      _state.copyWith(
        queue: List<PlaybackItem>.unmodifiable(nextQueue),
        currentIndex: nextCurrentIndex,
      ),
    );
    _scheduleSessionPersist();
    return duplicateIndices.length;
  }

  @override
  Future<void> playNext(PlaybackItem item) async {
    await _awaitRestore();
    final resolved = await _withLocalMediaMetadata(item);
    final queue = List<PlaybackItem>.from(_state.queue);
    if (queue.isEmpty || _state.currentIndex < 0) {
      _resetPlayNextCursor();
      await playItem(resolved);
      return;
    }

    final currentItem = _state.currentItem!;
    if (resolved.id == currentItem.id) return;

    if (_playNextAnchorTrackId != currentItem.id) {
      _playNextAnchorTrackId = currentItem.id;
      _playNextInsertedCount = 0;
    }

    final existingIndex = await _findMatchingQueueIndex(queue, resolved);
    if (existingIndex == _state.currentIndex) return;
    var currentIndex = _state.currentIndex;
    if (existingIndex >= 0) {
      final removedId = queue[existingIndex].id;
      queue.removeAt(existingIndex);
      _unshuffledOrder?.remove(removedId);
      if (existingIndex < currentIndex) {
        currentIndex--;
      } else if (existingIndex > currentIndex &&
          existingIndex <= currentIndex + _playNextInsertedCount) {
        _playNextInsertedCount = (_playNextInsertedCount - 1).clamp(
          0,
          queue.length,
        );
      }
    }

    final insertIndex = (currentIndex + 1 + _playNextInsertedCount).clamp(
      0,
      queue.length,
    );
    queue.insert(insertIndex, resolved);
    _playNextInsertedCount++;

    if (_state.shuffleEnabled) {
      _unshuffledOrder ??= _state.queue.map((entry) => entry.id).toList();
      _unshuffledOrder!.remove(resolved.id);
      final anchorPos = _unshuffledOrder!.indexOf(currentItem.id);
      final unshuffledInsert = anchorPos < 0
          ? _unshuffledOrder!.length
          : (anchorPos + _playNextInsertedCount).clamp(
              0,
              _unshuffledOrder!.length,
            );
      _unshuffledOrder!.insert(unshuffledInsert, resolved.id);
    }

    _emit(
      _state.copyWith(
        queue: List<PlaybackItem>.unmodifiable(queue),
        currentIndex: currentIndex,
      ),
    );
    _scheduleSessionPersist();
  }

  @override
  Future<void> enqueue(PlaybackItem item) async {
    await _awaitRestore();
    final resolved = await _withLocalMediaMetadata(item);
    final queue = List<PlaybackItem>.from(_state.queue);
    final existingIndex = await _findMatchingQueueIndex(queue, resolved);
    if (existingIndex < 0) {
      queue.add(resolved);
      if (_state.shuffleEnabled) {
        _unshuffledOrder ??= _state.queue.map((entry) => entry.id).toList();
        if (!_unshuffledOrder!.contains(resolved.id)) {
          _unshuffledOrder!.add(resolved.id);
        }
        final currentId = _state.currentItem?.id;
        final shuffled = _shuffleUpcoming(queue, _state.currentIndex);
        final nextIndex = currentId == null
            ? _state.currentIndex
            : shuffled.indexWhere((entry) => entry.id == currentId);
        _emit(
          _state.copyWith(
            queue: List<PlaybackItem>.unmodifiable(shuffled),
            currentIndex: nextIndex,
          ),
        );
        return;
      }
      _emit(_state.copyWith(queue: List<PlaybackItem>.unmodifiable(queue)));
    }
  }

  /// Queue-local [metadata] with the separated-accompaniment marker of
  /// [replacement] (D-060), so 进入 KTV can tell what kind of 纯伴奏 it offers.
  static Map<String, dynamic> _withAccompanimentMarkerOf(
    AudioAsset replacement,
    Map<String, dynamic> metadata,
  ) {
    const key = AutomaticAccompaniment.metadataKey;
    final marker = replacement.metadata[key];
    final next = Map<String, dynamic>.of(metadata)..remove(key);
    if (marker != null) next[key] = marker;
    return next;
  }

  @override
  Future<bool> updateActiveProjectSources({
    required String projectId,
    required AudioAsset expected,
    required AudioAsset replacement,
  }) async {
    await _awaitRestore();
    final item = _state.currentItem;
    if (_disposed ||
        item == null ||
        item.isRemoteStream ||
        item.projectId != projectId ||
        _loadedItemId != item.id) {
      return false;
    }
    final current = item.audioAsset;
    if (current.originalPath != expected.originalPath ||
        current.vocalPath != expected.vocalPath ||
        current.instrumentalPath != expected.instrumentalPath ||
        replacement.originalPath != expected.originalPath) {
      return false;
    }
    final player = _audioPlayer;
    if (player is! ActiveProjectAudioSourceUpdater) return false;
    // Replace only switchable paths; keep queue-local metadata and allow an
    // inactive path to be cleared (AudioAsset.copyWith cannot clear nulls).
    final nextAsset = AudioAsset(
      originalPath: current.originalPath,
      normalizedPath: current.normalizedPath,
      vocalPath: replacement.vocalPath,
      instrumentalPath: replacement.instrumentalPath,
      thumbnailPath: current.thumbnailPath,
      format: current.format,
      sampleRate: current.sampleRate,
      bitDepth: current.bitDepth,
      duration: current.duration,
      metadata: _withAccompanimentMarkerOf(replacement, current.metadata),
    );

    // No await between the session check, player guard and queue update: another
    // session mutation cannot interleave and redirect this update to a new song.
    final updated = (player as ActiveProjectAudioSourceUpdater)
        .updateActiveProjectAudioSources(
          expected: current,
          replacement: nextAsset,
        );
    if (!updated) return false;
    final queue = List<PlaybackItem>.from(_state.queue);
    queue[_state.currentIndex] = item.copyWith(audioAsset: nextAsset);
    _emit(_state.copyWith(queue: List<PlaybackItem>.unmodifiable(queue)));
    return true;
  }

  @override
  Future<void> updateItem(PlaybackItem item) async {
    await _awaitRestore();
    final index = _state.queue.indexWhere((entry) => entry.id == item.id);
    if (index < 0) return;

    final queue = List<PlaybackItem>.from(_state.queue);
    queue[index] = item;
    _emit(_state.copyWith(queue: List<PlaybackItem>.unmodifiable(queue)));
    if (index == _state.currentIndex) {
      await _persistCurrentHistory();
    }
  }

  @override
  Future<void> playAt(int index) async {
    await _awaitRestore();
    if (index < 0 || index >= _state.queue.length) return;
    if (index == _state.currentIndex) {
      if (!_audioPlayer.currentState.isPlaying) {
        await _ensureCurrentLoaded();
        await _audioPlayer.play();
      }
      return;
    }
    await _playIndex(index);
  }

  @override
  Future<void> removeAt(int index) async {
    await _awaitRestore();
    if (index < 0 || index >= _state.queue.length) return;

    _captureUndoSnapshot();
    _resetPlayNextCursor();
    final queue = List<PlaybackItem>.from(_state.queue);
    final removed = queue[index];
    final removingCurrent = index == _state.currentIndex;
    final removingBeforeCurrent = index < _state.currentIndex;
    if (removingCurrent) {
      await _persistCurrentHistory();
    }
    queue.removeAt(index);
    if (_state.shuffleEnabled) _removeFromUnshuffledOrder(removed.id);

    if (queue.isEmpty) {
      _emit(_state.copyWith(queue: const [], currentIndex: -1));
      _handledCompletion = false;
      _loadedItemId = null;
      _pendingResumePosition = null;
      await _audioPlayer.stop();
      await _persistSessionNow();
      return;
    }

    if (removingCurrent) {
      final nextIndex = index < queue.length ? index : queue.length - 1;
      _emit(
        _state.copyWith(
          queue: List<PlaybackItem>.unmodifiable(queue),
          currentIndex: nextIndex,
        ),
      );
      _handledCompletion = false;
      await _loadCurrent();
      return;
    }

    final nextCurrentIndex = removingBeforeCurrent
        ? _state.currentIndex - 1
        : _state.currentIndex;
    _emit(
      _state.copyWith(
        queue: List<PlaybackItem>.unmodifiable(queue),
        currentIndex: nextCurrentIndex,
      ),
    );
  }

  @override
  Future<void> moveItem(int oldIndex, int newIndex) async {
    await _awaitRestore();
    final length = _state.queue.length;
    if (oldIndex < 0 ||
        oldIndex >= length ||
        newIndex < 0 ||
        newIndex >= length) {
      return;
    }
    if (oldIndex == newIndex) return;

    final currentId = _state.currentItem?.id;
    final queue = List<PlaybackItem>.from(_state.queue);
    final item = queue.removeAt(oldIndex);
    queue.insert(newIndex, item);

    final currentIndex = currentId == null
        ? -1
        : queue.indexWhere((entry) => entry.id == currentId);
    _emit(
      _state.copyWith(
        queue: List<PlaybackItem>.unmodifiable(queue),
        currentIndex: currentIndex,
      ),
    );
    _syncUnshuffledOrderToQueue(queue);
    _scheduleSessionPersist();
  }

  @override
  Future<void> clearQueue({bool keepCurrent = true}) async {
    await _awaitRestore();
    _captureUndoSnapshot();
    _resetPlayNextCursor();
    final current = _state.currentItem;
    if (keepCurrent && current != null) {
      if (_state.shuffleEnabled) _unshuffledOrder = <String>[current.id];
      _emit(
        _state.copyWith(
          queue: List<PlaybackItem>.unmodifiable([current]),
          currentIndex: 0,
        ),
      );
      return;
    }

    await _persistCurrentHistory();
    _unshuffledOrder = _state.shuffleEnabled ? <String>[] : null;
    _emit(_state.copyWith(queue: const [], currentIndex: -1));
    _handledCompletion = false;
    _loadedItemId = null;
    _pendingResumePosition = null;
    await _audioPlayer.stop();
    await _persistSessionNow();
  }

  @override
  Future<void> setShuffleEnabled(bool enabled) async {
    await _awaitRestore();
    if (_state.shuffleEnabled == enabled) return;
    final currentId = _state.currentItem?.id;
    var queue = List<PlaybackItem>.from(_state.queue);

    if (enabled) {
      _unshuffledOrder = queue.map((item) => item.id).toList(growable: true);
      queue = _shuffleUpcoming(queue, _state.currentIndex);
    } else {
      queue = _restoreUnshuffledOrder(queue);
      _unshuffledOrder = null;
    }

    final nextIndex = currentId == null
        ? -1
        : queue.indexWhere((item) => item.id == currentId);
    _emit(
      _state.copyWith(
        queue: List<PlaybackItem>.unmodifiable(queue),
        currentIndex: nextIndex,
        shuffleEnabled: enabled,
      ),
    );
  }

  @override
  Future<void> setRepeatMode(PlaybackRepeatMode mode) async {
    await _awaitRestore();
    if (_state.repeatMode == mode) return;
    _emit(_state.copyWith(repeatMode: mode));
  }

  @override
  Future<void> skipPrevious() async {
    await _awaitRestore();
    if (_state.currentItem == null) return;

    final position = _loadedItemId == _state.currentItem?.id
        ? _audioPlayer.currentState.position
        : (_pendingResumePosition ?? Duration.zero);
    if (position > const Duration(seconds: 3)) {
      if (_loadedItemId == _state.currentItem?.id) {
        await _audioPlayer.seek(Duration.zero);
      } else {
        _pendingResumePosition = Duration.zero;
      }
      await _persistCurrentHistory(position: Duration.zero);
      await _persistSessionNow(position: Duration.zero);
      return;
    }

    if (_state.currentIndex <= 0) {
      if (_state.repeatMode == PlaybackRepeatMode.all &&
          _state.queue.isNotEmpty) {
        await _playIndex(_state.queue.length - 1);
      } else if (_loadedItemId == _state.currentItem?.id) {
        await _audioPlayer.seek(Duration.zero);
        await _persistCurrentHistory(position: Duration.zero);
        await _persistSessionNow(position: Duration.zero);
      } else {
        _pendingResumePosition = Duration.zero;
        await _persistSessionNow(position: Duration.zero);
      }
      return;
    }

    await _playIndex(_state.currentIndex - 1);
  }

  @override
  Future<void> skipNext() async {
    await _awaitRestore();
    if (_state.currentItem == null) return;
    if (_state.currentIndex + 1 < _state.queue.length) {
      await _playIndex(_state.currentIndex + 1);
      return;
    }

    if (_state.repeatMode == PlaybackRepeatMode.all &&
        _state.queue.isNotEmpty) {
      if (_state.shuffleEnabled && _state.queue.length > 1) {
        await _startNextShuffleCycle();
      } else {
        await _playIndex(0);
      }
    }
  }

  @override
  Future<void> togglePlayPause() async {
    await _awaitRestore();
    if (_state.currentItem == null) return;
    if (_audioPlayer.currentState.isPlaying) {
      await _audioPlayer.pause();
      await _persistSessionNow();
    } else {
      await _ensureCurrentLoaded();
      await _audioPlayer.play();
      _scheduleSessionPersist();
    }
  }

  @override
  Future<void> seek(Duration position) async {
    await _awaitRestore();
    _lastHistorySavedPosition = position;
    _lastSessionSavedPosition = position;
    if (_state.currentItem == null) return;
    if (_loadedItemId == _state.currentItem?.id) {
      await _audioPlayer.seek(position);
      await _persistCurrentHistory(position: position);
    } else {
      _pendingResumePosition = position;
    }
    await _persistSessionNow(position: position);
  }

  @override
  Future<void> dispose() async {
    await _awaitRestore();
    _sessionPersistTimer?.cancel();
    await _persistCurrentHistory();
    await _persistSessionNow();
    _disposed = true;
    await _metadataSubscription?.cancel();
    await _positionSubscription?.cancel();
    await _playbackSubscription?.cancel();
    await _stateController.close();
  }
}
