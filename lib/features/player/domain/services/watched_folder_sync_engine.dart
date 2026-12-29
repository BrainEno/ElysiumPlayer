import 'dart:async';

import '../models/local_media_library_entry.dart';
import '../models/watched_folder_models.dart';
import '../repositories/local_media_library_repository.dart';
import 'watched_roots_store.dart';

typedef WatchedSyncProgressCallback =
    void Function(WatchedFolderSyncProgress progress);

class WatchedFolderSyncProgress {
  final int completedRoots;
  final int totalRoots;
  final String? activeRootPath;
  final int discoveredSoFar;

  const WatchedFolderSyncProgress({
    required this.completedRoots,
    required this.totalRoots,
    this.activeRootPath,
    this.discoveredSoFar = 0,
  });

  double get fraction => totalRoots == 0 ? 1.0 : completedRoots / totalRoots;
}

/// Redesigned watched-root auto-synchronization engine built cleanly on top
/// of [LocalMediaLibraryRepository] (#258).
///
/// Key guarantees:
/// - **Single-flight concurrency lock**: overlapping startup/resume/manual
///   triggers never corrupt library state or duplicate scans.
/// - **Throttled auto-sync**: startup/resume/periodic triggers respect
///   [WatchedRootSyncPolicy.minAutoSyncInterval] per root while manual or
///   folder-added triggers bypass throttling.
/// - **External drive disconnect protection**: when a watched root directory
///   is unreachable (e.g., unplugged USB/NAS drive) and
///   [WatchedRootSyncPolicy.protectUnavailableRoots] is enabled, existing
///   entries under that root are preserved intact instead of purged.
/// - **Missing grace period**: vanished files under a reachable root are
///   flagged missing first and only purged after [missingGracePeriod] elapses.
class WatchedFolderSyncEngine {
  final WatchedRootsStore store;
  final LocalMediaLibraryRepository localLibrary;
  final WatchedFolderFileScanner scanner;
  final DateTime Function() clock;

  Future<LibrarySyncReport>? _inFlightSync;

  WatchedFolderSyncEngine({
    required this.store,
    required this.localLibrary,
    required this.scanner,
    DateTime Function()? clock,
  }) : clock = clock ?? _defaultUtcClock;

  static DateTime _defaultUtcClock() => DateTime.now().toUtc();

  bool get isSyncing => _inFlightSync != null;

  /// Adds (or re-enables) a watched folder and optionally triggers an
  /// immediate targeted sync for it.
  Future<WatchedRootConfig> addWatchedFolder({
    required String path,
    String? label,
    bool includeSubdirectories = true,
    int maxDepth = 16,
    List<String> excludedFolderNames =
        WatchedRootConfig.defaultExcludedFolderNames,
  }) async {
    final normalized = WatchedRootConfig.normalizeFolderPath(path);
    if (normalized.isEmpty) {
      throw ArgumentError.value(path, 'path', 'Watched folder path is empty.');
    }
    final existing = await store.loadRoots();
    for (final root in existing) {
      if (root.normalizedPath.toLowerCase() == normalized.toLowerCase()) {
        final updated = root.copyWith(
          label: label ?? root.label,
          enabled: true,
          includeSubdirectories: includeSubdirectories,
          maxDepth: maxDepth,
          excludedFolderNames: excludedFolderNames,
        );
        await store.upsertRoot(updated);
        await localLibrary.addRoot(updated.path);
        return updated;
      }
    }

    final now = clock();
    final created = WatchedRootConfig(
      id: 'root_${now.microsecondsSinceEpoch}_${normalized.hashCode.abs()}',
      path: path.trim(),
      label: label,
      enabled: true,
      includeSubdirectories: includeSubdirectories,
      maxDepth: maxDepth,
      excludedFolderNames: excludedFolderNames,
      addedAt: now,
    );
    await store.upsertRoot(created);
    await localLibrary.addRoot(created.path);
    return created;
  }

  /// Synchronizes all configured watched folders according to [trigger] and
  /// persisted [WatchedRootSyncPolicy].
  ///
  /// If a sync is already running, callers share the in-flight future to
  /// prevent overlapping disk scans.
  Future<LibrarySyncReport> sync({
    LibrarySyncTrigger trigger = LibrarySyncTrigger.manual,
    bool force = false,
    String? onlyRootId,
    WatchedSyncCancellationToken? cancellationToken,
    WatchedSyncProgressCallback? onProgress,
  }) {
    final existing = _inFlightSync;
    if (existing != null) {
      return existing;
    }

    final future = _runSync(
      trigger: trigger,
      force: force,
      onlyRootId: onlyRootId,
      cancellationToken: cancellationToken,
      onProgress: onProgress,
    );
    _inFlightSync = future;
    future.whenComplete(() {
      if (identical(_inFlightSync, future)) {
        _inFlightSync = null;
      }
    });
    return future;
  }

  Future<LibrarySyncReport> _runSync({
    required LibrarySyncTrigger trigger,
    required bool force,
    required String? onlyRootId,
    required WatchedSyncCancellationToken? cancellationToken,
    required WatchedSyncProgressCallback? onProgress,
  }) async {
    final startedAt = clock();
    final policy = await store.loadPolicy();

    if (!force &&
        ((trigger == LibrarySyncTrigger.appStartup && !policy.syncOnStartup) ||
            (trigger == LibrarySyncTrigger.appResume &&
                !policy.syncOnResume))) {
      return LibrarySyncReport(
        startedAt: startedAt,
        finishedAt: clock(),
        trigger: trigger,
        outcomes: const <WatchedRootScanOutcome>[],
      );
    }

    final allRoots = await store.loadRoots();
    final targetRoots = onlyRootId == null
        ? allRoots
        : allRoots.where((r) => r.id == onlyRootId).toList(growable: false);

    if (targetRoots.isEmpty) {
      return LibrarySyncReport(
        startedAt: startedAt,
        finishedAt: clock(),
        trigger: trigger,
        outcomes: const <WatchedRootScanOutcome>[],
      );
    }

    final libraryEntries = await localLibrary.getAll();
    final entriesByNormalizedPath = <String, LocalMediaLibraryEntry>{
      for (final entry in libraryEntries)
        _canonicalKey(entry.sourcePath): entry,
    };

    final outcomes = <WatchedRootScanOutcome>[];
    final updatedRoots = List<WatchedRootConfig>.of(allRoots);
    final pathsToAddOrRefresh = <String>[];
    final pathsToPurge = <String>[];
    var discoveredSoFar = 0;

    for (var i = 0; i < targetRoots.length; i++) {
      final root = targetRoots[i];
      onProgress?.call(
        WatchedFolderSyncProgress(
          completedRoots: i,
          totalRoots: targetRoots.length,
          activeRootPath: root.path,
          discoveredSoFar: discoveredSoFar,
        ),
      );

      if (cancellationToken?.isCancelled == true) {
        outcomes.add(
          WatchedRootScanOutcome(
            rootId: root.id,
            rootPath: root.path,
            status: WatchedRootScanStatus.cancelled,
          ),
        );
        continue;
      }

      if (!root.enabled) {
        outcomes.add(
          WatchedRootScanOutcome(
            rootId: root.id,
            rootPath: root.path,
            status: WatchedRootScanStatus.skippedDisabled,
          ),
        );
        continue;
      }

      final isAutoTrigger =
          trigger == LibrarySyncTrigger.appStartup ||
          trigger == LibrarySyncTrigger.appResume ||
          trigger == LibrarySyncTrigger.periodic;
      if (!force && isAutoTrigger && root.lastSyncedAt != null) {
        final elapsedSinceLast = clock().difference(root.lastSyncedAt!);
        if (elapsedSinceLast < policy.minAutoSyncInterval) {
          outcomes.add(
            WatchedRootScanOutcome(
              rootId: root.id,
              rootPath: root.path,
              status: WatchedRootScanStatus.skippedThrottled,
            ),
          );
          continue;
        }
      }

      final rootStart = clock();
      try {
        final snapshot = await scanner.scanRoot(
          root: root,
          policy: policy,
          cancellationToken: cancellationToken,
        );

        if (cancellationToken?.isCancelled == true) {
          outcomes.add(
            WatchedRootScanOutcome(
              rootId: root.id,
              rootPath: root.path,
              status: WatchedRootScanStatus.cancelled,
              elapsedMs: clock().difference(rootStart).inMilliseconds,
            ),
          );
          continue;
        }

        if (!snapshot.rootExists) {
          outcomes.add(
            WatchedRootScanOutcome(
              rootId: root.id,
              rootPath: root.path,
              status: WatchedRootScanStatus.rootUnavailable,
              elapsedMs: clock().difference(rootStart).inMilliseconds,
              errorMessage: policy.protectUnavailableRoots
                  ? '根目录当前不可访问（外接存储未连接或路径不存在），已保护现有曲库条目'
                  : '根目录不可访问',
            ),
          );
          continue;
        }

        final discoveredKeys = <String>{};
        final addedPaths = <String>[];
        final modifiedPaths = <String>[];

        for (final file in snapshot.files) {
          final key = _canonicalKey(file.path);
          if (!discoveredKeys.add(key)) continue;
          final existingEntry = entriesByNormalizedPath[key];
          if (existingEntry == null) {
            addedPaths.add(file.path);
            pathsToAddOrRefresh.add(file.path);
          } else if (_isFileModified(existingEntry, file)) {
            modifiedPaths.add(file.path);
            pathsToAddOrRefresh.add(file.path);
          }
        }

        final missingPaths = <String>[];
        final rootPurgedPaths = <String>[];
        final now = clock();

        for (final entry in libraryEntries) {
          if (!_isUnderRoot(entry.sourcePath, root.normalizedPath)) continue;
          final key = _canonicalKey(entry.sourcePath);
          if (discoveredKeys.contains(key)) continue;

          missingPaths.add(entry.sourcePath);
          final missingDuration = now.difference(entry.lastSeenAt);
          if (missingDuration >= policy.missingGracePeriod) {
            rootPurgedPaths.add(entry.sourcePath);
            pathsToPurge.add(entry.sourcePath);
          }
        }

        discoveredSoFar += discoveredKeys.length;
        final syncedAt = clock();
        final idxInAll = updatedRoots.indexWhere((r) => r.id == root.id);
        if (idxInAll >= 0) {
          updatedRoots[idxInAll] = updatedRoots[idxInAll].copyWith(
            lastSyncedAt: syncedAt,
            lastTrackCount: discoveredKeys.length,
          );
        }

        outcomes.add(
          WatchedRootScanOutcome(
            rootId: root.id,
            rootPath: root.path,
            status: WatchedRootScanStatus.synced,
            discoveredCount: discoveredKeys.length,
            addedPaths: addedPaths,
            modifiedPaths: modifiedPaths,
            missingPaths: missingPaths,
            purgedPaths: rootPurgedPaths,
            skippedExcludedDirs: snapshot.skippedExcludedDirs,
            elapsedMs: syncedAt.difference(rootStart).inMilliseconds,
          ),
        );
      } catch (error) {
        outcomes.add(
          WatchedRootScanOutcome(
            rootId: root.id,
            rootPath: root.path,
            status: WatchedRootScanStatus.failed,
            elapsedMs: clock().difference(rootStart).inMilliseconds,
            errorMessage: '$error',
          ),
        );
      }
    }

    if (pathsToAddOrRefresh.isNotEmpty) {
      await localLibrary.addPaths(pathsToAddOrRefresh);
    }
    for (final purgePath in pathsToPurge) {
      await localLibrary.remove(purgePath);
    }
    if (outcomes.any((o) => o.status == WatchedRootScanStatus.synced)) {
      await store.saveRoots(updatedRoots);
    }

    onProgress?.call(
      WatchedFolderSyncProgress(
        completedRoots: targetRoots.length,
        totalRoots: targetRoots.length,
        discoveredSoFar: discoveredSoFar,
      ),
    );

    final report = LibrarySyncReport(
      startedAt: startedAt,
      finishedAt: clock(),
      trigger: trigger,
      outcomes: outcomes,
      cancelled: cancellationToken?.isCancelled == true,
    );
    await store.recordSyncReport(report);
    return report;
  }

  static bool _isFileModified(
    LocalMediaLibraryEntry entry,
    WatchedFileSnapshot file,
  ) {
    if (entry.isMissing) return true;
    if (entry.sourceSizeBytes != null &&
        entry.sourceSizeBytes != file.sizeBytes) {
      return true;
    }
    if (entry.sourceModifiedAt != null) {
      final delta = file.modifiedAt
          .toUtc()
          .difference(entry.sourceModifiedAt!.toUtc())
          .abs();
      if (delta >= const Duration(seconds: 2)) {
        return true;
      }
    }
    return false;
  }

  static String _canonicalKey(String rawPath) =>
      WatchedRootConfig.normalizeFolderPath(rawPath).toLowerCase();

  static bool _isUnderRoot(String filePath, String normalizedRoot) {
    final normFile = WatchedRootConfig.normalizeFolderPath(
      filePath,
    ).toLowerCase();
    final normRoot = normalizedRoot.toLowerCase();
    if (normFile == normRoot) return true;
    final prefix = normRoot.endsWith('/') ? normRoot : '$normRoot/';
    return normFile.startsWith(prefix);
  }
}
