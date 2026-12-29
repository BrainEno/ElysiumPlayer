import '../models/watched_folder_models.dart';

/// Cancellation token for long-running folder synchronization scans.
class WatchedSyncCancellationToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

/// Snapshot returned by [WatchedFolderFileScanner.scanRoot].
class WatchedRootScanSnapshot {
  final bool rootExists;
  final List<WatchedFileSnapshot> files;
  final int skippedExcludedDirs;

  const WatchedRootScanSnapshot({
    required this.rootExists,
    this.files = const <WatchedFileSnapshot>[],
    this.skippedExcludedDirs = 0,
  });
}

/// Domain-layer filesystem scanning boundary implemented in the data layer
/// (and faked in unit tests without touching real OS filesystems).
abstract class WatchedFolderFileScanner {
  Future<WatchedRootScanSnapshot> scanRoot({
    required WatchedRootConfig root,
    required WatchedRootSyncPolicy policy,
    WatchedSyncCancellationToken? cancellationToken,
  });
}

/// Persistent storage boundary for watched folders, sync policies, and
/// bounded sync history.
abstract class WatchedRootsStore {
  Future<List<WatchedRootConfig>> loadRoots();

  Future<void> saveRoots(List<WatchedRootConfig> roots);

  Future<WatchedRootConfig> upsertRoot(WatchedRootConfig root);

  Future<void> removeRoot(String rootId);

  Future<WatchedRootSyncPolicy> loadPolicy();

  Future<void> savePolicy(WatchedRootSyncPolicy policy);

  Future<List<LibrarySyncReport>> loadSyncHistory({int limit = 20});

  Future<void> recordSyncReport(LibrarySyncReport report);
}
