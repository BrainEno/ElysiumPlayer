import '../models/unified_download_task.dart';

/// Unified local-first download task manager covering Internet Archive,
/// direct HTTP audio links, cloud share direct links, M3U entries, and
/// BitTorrent/Magnet tasks.
abstract class UnifiedDownloadManager {
  Stream<List<UnifiedDownloadTask>> get tasksStream;
  List<UnifiedDownloadTask> get tasks;
  int get maxConcurrentDownloads;

  Future<void> initialize();

  Future<UnifiedDownloadTask> enqueue(UnifiedDownloadRequest request);
  Future<List<UnifiedDownloadTask>> enqueueBatch(
    List<UnifiedDownloadRequest> requests,
  );

  Future<void> pause(String taskId);
  Future<void> resume(String taskId);
  Future<void> retry(String taskId);
  Future<void> cancel(String taskId, {bool deletePartial = true});

  Future<void> pauseAll();
  Future<void> resumeAll();
  Future<void> retryFailed();
  Future<void> clearFinished();
  Future<int> cleanupStaleTempFiles();

  Future<void> dispose();
}
