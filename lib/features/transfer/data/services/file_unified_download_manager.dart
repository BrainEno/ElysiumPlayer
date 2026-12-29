import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../../../core/audio/audio_file_integrity_validator.dart';
import '../../../../core/network/http_range_downloader.dart';
import '../../domain/services/bittorrent_engine_adapter.dart';
import '../../../player/domain/repositories/local_media_library_repository.dart';
import '../../domain/models/unified_download_task.dart';
import '../../domain/services/unified_download_manager.dart';

/// Local JSON-backed [UnifiedDownloadManager] with restart recovery,
/// duplicate task detection, concurrency limiting, speed/ETA telemetry,
/// integrity verification, and `.part` temporary file cleanup.
class FileUnifiedDownloadManager implements UnifiedDownloadManager {
  final HttpClient _httpClient;
  final LocalMediaLibraryRepository? _localLibrary;
  final AudioFileIntegrityValidator? _fileValidator;
  final BitTorrentEngineAdapter _bitTorrentAdapter;
  final Future<File> Function()? _storeFileResolver;
  final Future<Directory> Function()? _downloadRootResolver;
  final DateTime Function() _clock;
  @override
  final int maxConcurrentDownloads;

  final StreamController<List<UnifiedDownloadTask>> _controller =
      StreamController<List<UnifiedDownloadTask>>.broadcast();
  final List<UnifiedDownloadTask> _tasks = <UnifiedDownloadTask>[];
  final Map<String, Map<String, String>> _headersByTaskId =
      <String, Map<String, String>>{};
  final Map<String, HttpRangeCancellationToken> _cancelTokens =
      <String, HttpRangeCancellationToken>{};
  final Set<String> _runningIds = <String>{};

  bool _initialized = false;
  bool _disposed = false;
  int _idCounter = 0;

  FileUnifiedDownloadManager({
    HttpClient? httpClient,
    LocalMediaLibraryRepository? localLibrary,
    AudioFileIntegrityValidator? fileValidator,
    BitTorrentEngineAdapter bitTorrentAdapter =
        const UnavailableBitTorrentEngineAdapter(),
    Future<File> Function()? storeFileResolver,
    Future<Directory> Function()? downloadRootResolver,
    DateTime Function()? clock,
    this.maxConcurrentDownloads = 2,
  }) : _httpClient = httpClient ?? HttpClient(),
       _localLibrary = localLibrary,
       _fileValidator = fileValidator,
       _bitTorrentAdapter = bitTorrentAdapter,
       _storeFileResolver = storeFileResolver,
       _downloadRootResolver = downloadRootResolver,
       _clock = clock ?? DateTime.now;

  @override
  Stream<List<UnifiedDownloadTask>> get tasksStream => _controller.stream;

  @override
  List<UnifiedDownloadTask> get tasks =>
      List<UnifiedDownloadTask>.unmodifiable(_tasks);

  Future<File> _resolveStoreFile() async {
    if (_storeFileResolver != null) return _storeFileResolver();
    final support = await getApplicationSupportDirectory();
    await support.create(recursive: true);
    return File(
      '${support.path}${Platform.pathSeparator}unified_download_tasks.json',
    );
  }

  Future<Directory> _resolveDownloadRoot() async {
    if (_downloadRootResolver != null) return _downloadRootResolver();
    final support = await getApplicationSupportDirectory();
    final dir = Directory(
      '${support.path}${Platform.pathSeparator}LyricForge${Platform.pathSeparator}OpenAudioDownloads',
    );
    await dir.create(recursive: true);
    return dir;
  }

  @override
  Future<void> initialize() async {
    if (_initialized || _disposed) return;
    _initialized = true;
    try {
      final file = await _resolveStoreFile();
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return;

      final now = _clock();
      _tasks.clear();
      for (final raw in decoded) {
        if (raw is! Map) continue;
        var task = UnifiedDownloadTask.fromJson(Map<String, dynamic>.from(raw));
        if (task.id.isEmpty) continue;

        // Recover interrupted in-flight tasks safely to paused so the user can
        // resume via verified HTTP Range without losing partial progress.
        if (task.status == UnifiedDownloadStatus.downloading ||
            task.status == UnifiedDownloadStatus.resolving ||
            task.status == UnifiedDownloadStatus.verifying) {
          final partial = HttpRangeDownloader.partialFileFor(
            task.destinationPath,
          );
          final partialBytes = await partial.exists()
              ? await partial.length()
              : task.downloadedBytes;
          task = task.copyWith(
            status: UnifiedDownloadStatus.paused,
            downloadedBytes: partialBytes,
            speedBytesPerSec: 0,
            clearEta: true,
            updatedAt: now,
          );
        }
        _tasks.add(task);
      }
      await _persist();
      _emit();
      _pumpQueue();
    } catch (_) {
      // Corrupt task store falls back cleanly to empty queue rather than
      // crashing app startup.
    }
  }

  @override
  Future<UnifiedDownloadTask> enqueue(UnifiedDownloadRequest request) async {
    if (!_initialized) await initialize();
    final dedupKey = request.effectiveDedupKey;

    // Duplicate task detection: return existing active/paused/completed task
    // instead of creating colliding writes to the same destination.
    for (final existing in _tasks) {
      if (existing.dedupKey == dedupKey &&
          existing.status != UnifiedDownloadStatus.cancelled &&
          existing.status != UnifiedDownloadStatus.failed) {
        if (existing.status == UnifiedDownloadStatus.completed &&
            !await File(existing.destinationPath).exists()) {
          // Previously completed file was manually removed; allow fresh task.
          break;
        }
        return existing;
      }
    }

    final now = _clock();
    final id = 'dl_${now.microsecondsSinceEpoch}_${++_idCounter}';
    final isPureTorrent =
        (request.sourceType == UnifiedDownloadSourceType.bitTorrent ||
            request.sourceType == UnifiedDownloadSourceType.magnet) &&
        request.sourceUri == null;

    final resolvedDestination = _resolveNonCollidingPath(
      request.destinationPath,
      dedupKey,
    );
    final task = UnifiedDownloadTask(
      id: id,
      dedupKey: dedupKey,
      resourceName: request.resourceName,
      sourceLabel: request.sourceLabel,
      sourceType: request.sourceType,
      sourceUri: request.sourceUri,
      destinationPath: resolvedDestination,
      totalBytes: request.totalBytes,
      status: UnifiedDownloadStatus.pending,
      createdAt: now,
      updatedAt: now,
      supportsResume: request.supportsResume && !isPureTorrent,
      canPause: !isPureTorrent,
      canResume: !isPureTorrent,
      torrentInfoHash: request.torrentInfoHash,
      selectedFileIndices: request.selectedFileIndices,
    );

    if (request.headers.isNotEmpty) {
      _headersByTaskId[id] = Map<String, String>.from(request.headers);
    }

    _tasks.insert(0, task);
    await _persist();
    _emit();
    _pumpQueue();
    return task;
  }

  @override
  Future<List<UnifiedDownloadTask>> enqueueBatch(
    List<UnifiedDownloadRequest> requests,
  ) async {
    final added = <UnifiedDownloadTask>[];
    for (final request in requests) {
      added.add(await enqueue(request));
    }
    return List<UnifiedDownloadTask>.unmodifiable(added);
  }

  @override
  Future<void> pause(String taskId) async {
    final idx = _indexOf(taskId);
    if (idx < 0) return;
    final task = _tasks[idx];
    if (!task.canPause) return;
    if (task.status == UnifiedDownloadStatus.downloading ||
        task.status == UnifiedDownloadStatus.resolving) {
      _cancelTokens[taskId]?.cancel(deletePartial: false);
      _updateTask(
        taskId,
        (t) => t.copyWith(
          status: UnifiedDownloadStatus.paused,
          speedBytesPerSec: 0,
          clearEta: true,
          updatedAt: _clock(),
        ),
      );
      await _persist();
    } else if (task.status == UnifiedDownloadStatus.pending) {
      _updateTask(
        taskId,
        (t) => t.copyWith(
          status: UnifiedDownloadStatus.paused,
          updatedAt: _clock(),
        ),
      );
      await _persist();
    }
  }

  @override
  Future<void> resume(String taskId) async {
    final idx = _indexOf(taskId);
    if (idx < 0) return;
    final task = _tasks[idx];
    if (task.status != UnifiedDownloadStatus.paused &&
        task.status != UnifiedDownloadStatus.failed) {
      return;
    }
    _updateTask(
      taskId,
      (t) => t.copyWith(
        status: UnifiedDownloadStatus.pending,
        clearError: true,
        updatedAt: _clock(),
      ),
    );
    await _persist();
    _pumpQueue();
  }

  @override
  Future<void> retry(String taskId) => resume(taskId);

  @override
  Future<void> cancel(String taskId, {bool deletePartial = true}) async {
    final idx = _indexOf(taskId);
    if (idx < 0) return;
    final task = _tasks[idx];
    _cancelTokens[taskId]?.cancel(deletePartial: deletePartial);
    if (deletePartial && task.destinationPath.isNotEmpty) {
      await HttpRangeDownloader.cleanupPartialFiles(task.destinationPath);
    }
    _updateTask(
      taskId,
      (t) => t.copyWith(
        status: UnifiedDownloadStatus.cancelled,
        speedBytesPerSec: 0,
        clearEta: true,
        updatedAt: _clock(),
      ),
    );
    await _persist();
    _pumpQueue();
  }

  @override
  Future<void> pauseAll() async {
    final activeIds = _tasks
        .where(
          (t) =>
              t.status == UnifiedDownloadStatus.pending ||
              t.status == UnifiedDownloadStatus.downloading ||
              t.status == UnifiedDownloadStatus.resolving,
        )
        .map((t) => t.id)
        .toList(growable: false);
    for (final id in activeIds) {
      await pause(id);
    }
  }

  @override
  Future<void> resumeAll() async {
    final pausedIds = _tasks
        .where((t) => t.status == UnifiedDownloadStatus.paused)
        .map((t) => t.id)
        .toList(growable: false);
    for (final id in pausedIds) {
      await resume(id);
    }
  }

  @override
  Future<void> retryFailed() async {
    final failedIds = _tasks
        .where((t) => t.status == UnifiedDownloadStatus.failed)
        .map((t) => t.id)
        .toList(growable: false);
    for (final id in failedIds) {
      await retry(id);
    }
  }

  @override
  Future<void> clearFinished() async {
    _tasks.removeWhere(
      (t) =>
          t.status == UnifiedDownloadStatus.completed ||
          t.status == UnifiedDownloadStatus.cancelled,
    );
    await _persist();
    _emit();
  }

  @override
  Future<int> cleanupStaleTempFiles() async {
    final root = await _resolveDownloadRoot();
    return HttpRangeDownloader.cleanupStalePartialsInDirectory(root);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final token in _cancelTokens.values) {
      token.cancel(deletePartial: false);
    }
    _cancelTokens.clear();
    _httpClient.close(force: true);
    await _controller.close();
  }

  void _pumpQueue() {
    if (_disposed) return;
    while (_runningIds.length < maxConcurrentDownloads) {
      UnifiedDownloadTask? next;
      for (final task in _tasks) {
        if (task.status == UnifiedDownloadStatus.pending &&
            !_runningIds.contains(task.id)) {
          next = task;
          break;
        }
      }
      if (next == null) break;
      _runningIds.add(next.id);
      unawaited(_executeTask(next.id));
    }
  }

  Future<void> _executeTask(String taskId) async {
    final token = HttpRangeCancellationToken();
    _cancelTokens[taskId] = token;

    try {
      final task = _findById(taskId);
      if (task == null || task.status != UnifiedDownloadStatus.pending) return;

      _updateTask(
        taskId,
        (t) => t.copyWith(
          status: UnifiedDownloadStatus.resolving,
          clearError: true,
          updatedAt: _clock(),
        ),
      );

      if ((task.sourceType == UnifiedDownloadSourceType.bitTorrent ||
              task.sourceType == UnifiedDownloadSourceType.magnet) &&
          task.sourceUri == null) {
        await _bitTorrentAdapter.startTorrentDownload(
          infoHash: task.torrentInfoHash ?? task.dedupKey,
          destinationDir: File(task.destinationPath).parent.path,
          selectedFileIndices: task.selectedFileIndices.toSet(),
        );
        return;
      }

      final uri = task.sourceUri;
      if (uri == null) {
        throw StateError('缺少可下载的音频地址');
      }

      _updateTask(
        taskId,
        (t) => t.copyWith(
          status: UnifiedDownloadStatus.downloading,
          updatedAt: _clock(),
        ),
      );

      final downloader = HttpRangeDownloader(httpClient: _httpClient);
      var lastSampleTime = _clock();
      var lastSampleBytes = task.downloadedBytes;

      final result = await downloader.download(
        uri: uri,
        destinationPath: task.destinationPath,
        headers: _headersByTaskId[taskId],
        expectedBytes: task.totalBytes,
        cancelToken: token,
        onProgress: (received, total) {
          final now = _clock();
          final elapsedMs = now.difference(lastSampleTime).inMilliseconds;
          double speed = 0;
          int? eta;
          if (elapsedMs >= 150) {
            final deltaBytes = received - lastSampleBytes;
            if (deltaBytes >= 0) {
              speed = deltaBytes * 1000.0 / elapsedMs;
            }
            if (speed > 0 && total != null && total > received) {
              eta = ((total - received) / speed).ceil();
            }
            lastSampleTime = now;
            lastSampleBytes = received;
            _updateTask(
              taskId,
              (t) => t.copyWith(
                downloadedBytes: received,
                totalBytes: total ?? t.totalBytes,
                speedBytesPerSec: speed,
                etaSeconds: eta,
                updatedAt: now,
              ),
            );
          } else {
            _updateTask(
              taskId,
              (t) => t.copyWith(
                downloadedBytes: received,
                totalBytes: total ?? t.totalBytes,
                updatedAt: now,
              ),
            );
          }
        },
      );

      _updateTask(
        taskId,
        (t) => t.copyWith(
          status: UnifiedDownloadStatus.verifying,
          downloadedBytes: result.bytes,
          totalBytes: result.bytes,
          speedBytesPerSec: 0,
          clearEta: true,
          updatedAt: _clock(),
        ),
      );

      if (token.isCancelled) {
        if (token.deletePartialOnCancel && await File(result.path).exists()) {
          await File(result.path).delete();
        }
        throw const HttpRangeDownloadException('下载已取消', isCancelled: true);
      }

      final destFile = File(result.path);
      if (!await destFile.exists() || await destFile.length() <= 0) {
        throw StateError('文件完整性校验失败：目标文件为空或不存在');
      }

      if (_fileValidator != null) {
        final verification = await _fileValidator.verify(result.path);
        if (!verification.isValid) {
          try {
            if (await destFile.exists()) await destFile.delete();
          } catch (_) {
            // Best-effort removal of corrupt/HTML payload.
          }
          throw StateError('音频文件完整性校验失败：${verification.failureReason}');
        }
      }

      if (_localLibrary != null) {
        await _localLibrary.addPaths(<String>[result.path]);
      }

      _updateTask(
        taskId,
        (t) => t.copyWith(
          status: UnifiedDownloadStatus.completed,
          downloadedBytes: result.bytes,
          totalBytes: result.bytes,
          speedBytesPerSec: 0,
          clearEta: true,
          clearError: true,
          updatedAt: _clock(),
        ),
      );
      await _persist();
    } on HttpRangeDownloadException catch (error) {
      if (error.isCancelled) {
        // Pause or cancel already updated the task state.
        await _persist();
      } else {
        _markFailed(taskId, error.message);
        await _persist();
      }
    } catch (error) {
      _markFailed(taskId, '$error');
      await _persist();
    } finally {
      _cancelTokens.remove(taskId);
      _runningIds.remove(taskId);
      _pumpQueue();
    }
  }

  void _markFailed(String taskId, String message) {
    final current = _findById(taskId);
    if (current == null ||
        current.status == UnifiedDownloadStatus.paused ||
        current.status == UnifiedDownloadStatus.cancelled) {
      return;
    }
    _updateTask(
      taskId,
      (t) => t.copyWith(
        status: UnifiedDownloadStatus.failed,
        errorMessage: message,
        speedBytesPerSec: 0,
        clearEta: true,
        updatedAt: _clock(),
      ),
    );
  }

  String _resolveNonCollidingPath(String requestedPath, String dedupKey) {
    if (requestedPath.trim().isEmpty) return requestedPath;
    final claimed = _tasks
        .where(
          (t) =>
              t.dedupKey != dedupKey &&
              t.status != UnifiedDownloadStatus.cancelled,
        )
        .map((t) => t.destinationPath.toLowerCase())
        .toSet();
    if (!claimed.contains(requestedPath.toLowerCase())) {
      return requestedPath;
    }
    final sep = requestedPath.lastIndexOf(RegExp(r'[/\\]'));
    final dir = sep >= 0 ? requestedPath.substring(0, sep + 1) : '';
    final fileName = sep >= 0
        ? requestedPath.substring(sep + 1)
        : requestedPath;
    final dot = fileName.lastIndexOf('.');
    final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
    final ext = dot > 0 ? fileName.substring(dot) : '';
    for (var i = 2; i < 1000; i++) {
      final candidate = '$dir$stem ($i)$ext';
      if (!claimed.contains(candidate.toLowerCase())) return candidate;
    }
    return '$dir${stem}_${DateTime.now().microsecondsSinceEpoch}$ext';
  }

  int _indexOf(String taskId) => _tasks.indexWhere((t) => t.id == taskId);

  UnifiedDownloadTask? _findById(String taskId) {
    final idx = _indexOf(taskId);
    return idx >= 0 ? _tasks[idx] : null;
  }

  void _updateTask(
    String taskId,
    UnifiedDownloadTask Function(UnifiedDownloadTask) transform,
  ) {
    final idx = _indexOf(taskId);
    if (idx < 0) return;
    _tasks[idx] = transform(_tasks[idx]);
    _emit();
  }

  void _emit() {
    if (_disposed || _controller.isClosed) return;
    _controller.add(List<UnifiedDownloadTask>.unmodifiable(_tasks));
  }

  Future<void> _persist() async {
    try {
      final file = await _resolveStoreFile();
      await file.parent.create(recursive: true);
      final encoded = jsonEncode(
        _tasks.map((t) => t.toJson()).toList(growable: false),
      );
      await file.writeAsString(encoded, flush: true);
    } catch (_) {
      // Best-effort local persistence; in-memory queue stays usable.
    }
  }
}
