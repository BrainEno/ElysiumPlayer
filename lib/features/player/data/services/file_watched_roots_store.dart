import 'dart:convert';
import 'dart:io';

import '../../../../core/persistence/serial_write_queue.dart';
import '../../domain/models/watched_folder_models.dart';
import '../../domain/services/watched_roots_store.dart';

/// File-backed [WatchedRootsStore] serialized through [SerialWriteQueue]
/// with atomic temp-file swap to guarantee crash safety under concurrent
/// startup/resume/manual triggers.
class FileWatchedRootsStore implements WatchedRootsStore {
  static const int _schemaVersion = 1;
  static const int _maxHistoryEntries = 40;

  final File storageFile;
  final SerialWriteQueue _writeQueue = SerialWriteQueue();

  FileWatchedRootsStore(this.storageFile);

  Future<Map<String, Object?>> _readRawState() async {
    await _writeQueue.idle;
    if (!await storageFile.exists()) {
      return <String, Object?>{
        'schemaVersion': _schemaVersion,
        'roots': const <Object?>[],
        'policy': const WatchedRootSyncPolicy().toJson(),
        'history': const <Object?>[],
      };
    }
    try {
      final raw = await storageFile.readAsString();
      if (raw.trim().isEmpty) {
        return <String, Object?>{};
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.cast<String, Object?>();
      }
      return <String, Object?>{};
    } on FormatException {
      return <String, Object?>{};
    } on FileSystemException {
      return <String, Object?>{};
    }
  }

  Future<void> _writeRawState(Map<String, Object?> state) async {
    await storageFile.parent.create(recursive: true);
    final tempFile = File('${storageFile.path}.tmp.$pid');
    final payload = const JsonEncoder.withIndent('  ').convert(state);
    await tempFile.writeAsString(payload, flush: true);
    if (await storageFile.exists()) {
      await storageFile.delete();
    }
    await tempFile.rename(storageFile.path);
  }

  @override
  Future<List<WatchedRootConfig>> loadRoots() async {
    final state = await _readRawState();
    final rawRoots = state['roots'];
    if (rawRoots is! List) return const <WatchedRootConfig>[];
    return rawRoots
        .whereType<Map>()
        .map((m) => WatchedRootConfig.fromJson(m.cast<String, Object?>()))
        .where((r) => r.id.isNotEmpty && r.path.isNotEmpty)
        .toList(growable: false);
  }

  @override
  Future<void> saveRoots(List<WatchedRootConfig> roots) {
    return _writeQueue.run(() async {
      final state = await _readRawStateUnlocked();
      state['schemaVersion'] = _schemaVersion;
      state['roots'] = roots.map((r) => r.toJson()).toList(growable: false);
      await _writeRawState(state);
    });
  }

  @override
  Future<WatchedRootConfig> upsertRoot(WatchedRootConfig root) {
    return _writeQueue.run(() async {
      final state = await _readRawStateUnlocked();
      final existing = _parseRoots(state);
      final idx = existing.indexWhere(
        (r) =>
            r.id == root.id ||
            r.normalizedPath.toLowerCase() == root.normalizedPath.toLowerCase(),
      );
      if (idx >= 0) {
        existing[idx] = root;
      } else {
        existing.add(root);
      }
      state['schemaVersion'] = _schemaVersion;
      state['roots'] = existing.map((r) => r.toJson()).toList(growable: false);
      await _writeRawState(state);
      return root;
    });
  }

  @override
  Future<void> removeRoot(String rootId) {
    return _writeQueue.run(() async {
      final state = await _readRawStateUnlocked();
      final existing = _parseRoots(state)..removeWhere((r) => r.id == rootId);
      state['schemaVersion'] = _schemaVersion;
      state['roots'] = existing.map((r) => r.toJson()).toList(growable: false);
      await _writeRawState(state);
    });
  }

  @override
  Future<WatchedRootSyncPolicy> loadPolicy() async {
    final state = await _readRawState();
    final rawPolicy = state['policy'];
    if (rawPolicy is Map) {
      return WatchedRootSyncPolicy.fromJson(rawPolicy.cast<String, Object?>());
    }
    return const WatchedRootSyncPolicy();
  }

  @override
  Future<void> savePolicy(WatchedRootSyncPolicy policy) {
    return _writeQueue.run(() async {
      final state = await _readRawStateUnlocked();
      state['schemaVersion'] = _schemaVersion;
      state['policy'] = policy.toJson();
      await _writeRawState(state);
    });
  }

  @override
  Future<List<LibrarySyncReport>> loadSyncHistory({int limit = 20}) async {
    final state = await _readRawState();
    final rawHistory = state['history'];
    if (rawHistory is! List) return const <LibrarySyncReport>[];
    final parsed = rawHistory
        .whereType<Map>()
        .map((m) => LibrarySyncReport.fromJson(m.cast<String, Object?>()))
        .toList(growable: false);
    if (parsed.length <= limit) return parsed;
    return parsed.sublist(0, limit);
  }

  @override
  Future<void> recordSyncReport(LibrarySyncReport report) {
    return _writeQueue.run(() async {
      final state = await _readRawStateUnlocked();
      final rawHistory = state['history'];
      final history = <Map<String, Object?>>[report.toJson()];
      if (rawHistory is List) {
        for (final item in rawHistory) {
          if (history.length >= _maxHistoryEntries) break;
          if (item is Map) {
            history.add(item.cast<String, Object?>());
          }
        }
      }
      state['schemaVersion'] = _schemaVersion;
      state['history'] = history;
      await _writeRawState(state);
    });
  }

  Future<Map<String, Object?>> _readRawStateUnlocked() async {
    if (!await storageFile.exists()) {
      return <String, Object?>{
        'schemaVersion': _schemaVersion,
        'roots': const <Object?>[],
        'policy': const WatchedRootSyncPolicy().toJson(),
        'history': const <Object?>[],
      };
    }
    try {
      final raw = await storageFile.readAsString();
      if (raw.trim().isEmpty) return <String, Object?>{};
      final decoded = jsonDecode(raw);
      return decoded is Map
          ? decoded.cast<String, Object?>()
          : <String, Object?>{};
    } on FormatException {
      return <String, Object?>{};
    } on FileSystemException {
      return <String, Object?>{};
    }
  }

  List<WatchedRootConfig> _parseRoots(Map<String, Object?> state) {
    final rawRoots = state['roots'];
    if (rawRoots is! List) return <WatchedRootConfig>[];
    return rawRoots
        .whereType<Map>()
        .map((m) => WatchedRootConfig.fromJson(m.cast<String, Object?>()))
        .where((r) => r.id.isNotEmpty && r.path.isNotEmpty)
        .toList();
  }
}

/// Lazily resolves its storage file on first use so [AppServices.initialize]
/// can construct [WatchedFolderSyncEngine] synchronously without awaiting
/// `path_provider` before the first frame.
class LazyFileWatchedRootsStore implements WatchedRootsStore {
  final Future<File> Function() resolveFile;
  Future<FileWatchedRootsStore>? _delegateFuture;

  LazyFileWatchedRootsStore({required this.resolveFile});

  Future<FileWatchedRootsStore> _delegate() => _delegateFuture ??= resolveFile()
      .then((file) => FileWatchedRootsStore(file));

  @override
  Future<List<WatchedRootConfig>> loadRoots() async =>
      (await _delegate()).loadRoots();

  @override
  Future<void> saveRoots(List<WatchedRootConfig> roots) async =>
      (await _delegate()).saveRoots(roots);

  @override
  Future<WatchedRootConfig> upsertRoot(WatchedRootConfig root) async =>
      (await _delegate()).upsertRoot(root);

  @override
  Future<void> removeRoot(String rootId) async =>
      (await _delegate()).removeRoot(rootId);

  @override
  Future<WatchedRootSyncPolicy> loadPolicy() async =>
      (await _delegate()).loadPolicy();

  @override
  Future<void> savePolicy(WatchedRootSyncPolicy policy) async =>
      (await _delegate()).savePolicy(policy);

  @override
  Future<List<LibrarySyncReport>> loadSyncHistory({int limit = 20}) async =>
      (await _delegate()).loadSyncHistory(limit: limit);

  @override
  Future<void> recordSyncReport(LibrarySyncReport report) async =>
      (await _delegate()).recordSyncReport(report);
}

/// Real filesystem implementation of [WatchedFolderFileScanner] with depth
/// bounding, excluded directory pruning, symlink-cycle prevention, and
/// cooperative cancellation.
class IoWatchedFolderFileScanner implements WatchedFolderFileScanner {
  const IoWatchedFolderFileScanner();

  @override
  Future<WatchedRootScanSnapshot> scanRoot({
    required WatchedRootConfig root,
    required WatchedRootSyncPolicy policy,
    WatchedSyncCancellationToken? cancellationToken,
  }) async {
    final rootDir = Directory(root.path);
    if (!await rootDir.exists()) {
      return const WatchedRootScanSnapshot(rootExists: false);
    }

    final excludedLower = root.excludedFolderNames
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toSet();
    final allowedExts = policy.supportedExtensions
        .map((e) => e.trim().toLowerCase().replaceFirst('.', ''))
        .where((e) => e.isNotEmpty)
        .toSet();

    final discovered = <WatchedFileSnapshot>[];
    final visitedCanonicalDirs = <String>{};
    var skippedExcludedDirs = 0;

    Future<void> walk(Directory dir, int depth) async {
      if (cancellationToken?.isCancelled == true) return;
      if (discovered.length >= policy.maxFilesPerRoot) return;

      String canonicalDir;
      try {
        canonicalDir = await dir.resolveSymbolicLinks();
      } on FileSystemException {
        canonicalDir = dir.path;
      }
      if (!visitedCanonicalDirs.add(canonicalDir.toLowerCase())) {
        return;
      }

      List<FileSystemEntity> entities;
      try {
        entities = await dir.list(followLinks: false).toList();
      } on FileSystemException {
        return;
      }

      for (final entity in entities) {
        if (cancellationToken?.isCancelled == true) return;
        if (discovered.length >= policy.maxFilesPerRoot) return;

        if (entity is Directory) {
          final folderName = _basename(entity.path).toLowerCase();
          if (excludedLower.contains(folderName)) {
            skippedExcludedDirs++;
            continue;
          }
          if (root.includeSubdirectories && depth < root.maxDepth) {
            await walk(entity, depth + 1);
          }
        } else if (entity is File) {
          final ext = _extension(
            entity.path,
          ).toLowerCase().replaceFirst('.', '');
          if (!allowedExts.contains(ext)) continue;
          try {
            final stat = await entity.stat();
            discovered.add(
              WatchedFileSnapshot(
                path: entity.path,
                sizeBytes: stat.size,
                modifiedAt: stat.modified.toUtc(),
              ),
            );
          } on FileSystemException {
            // Skip transiently unreadable file without aborting the entire root.
          }
        }
      }
    }

    await walk(rootDir, 0);
    return WatchedRootScanSnapshot(
      rootExists: true,
      files: List<WatchedFileSnapshot>.unmodifiable(discovered),
      skippedExcludedDirs: skippedExcludedDirs,
    );
  }
}

String _basename(String filePath) {
  final normalized = filePath.replaceAll('\\', '/');
  final trimmed = normalized.endsWith('/') && normalized.length > 1
      ? normalized.substring(0, normalized.length - 1)
      : normalized;
  final idx = trimmed.lastIndexOf('/');
  return idx >= 0 ? trimmed.substring(idx + 1) : trimmed;
}

String _extension(String filePath) {
  final name = _basename(filePath);
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(dot) : '';
}
