/// Configurable safety and resource bounds for importing `.zip` album archives.
class AlbumArchiveImportLimits {
  /// Maximum raw `.zip` file size in bytes (default 512 MiB).
  final int maxArchiveBytes;

  /// Maximum uncompressed size of any single entry in bytes (default 256 MiB).
  final int maxEntryUncompressedBytes;

  /// Maximum cumulative uncompressed size across all entries (default 1 GiB).
  final int maxTotalUncompressedBytes;

  /// Maximum number of entries allowed in the archive (default 500).
  final int maxEntryCount;

  /// Maximum allowed uncompressed-to-compressed ratio for entries larger than
  /// [compressionRatioThresholdBytes] (default 100x).
  final double maxCompressionRatio;

  /// Minimum uncompressed size before [maxCompressionRatio] is enforced so
  /// tiny text/cue/metadata files do not trigger false positives (default 64 KiB).
  final int compressionRatioThresholdBytes;

  /// Maximum normalized entry path length in characters (default 255).
  final int maxFileNameLength;

  /// Maximum nested directory depth inside the archive (default 8).
  final int maxDirectoryDepth;

  const AlbumArchiveImportLimits({
    this.maxArchiveBytes = 512 * 1024 * 1024,
    this.maxEntryUncompressedBytes = 256 * 1024 * 1024,
    this.maxTotalUncompressedBytes = 1024 * 1024 * 1024,
    this.maxEntryCount = 500,
    this.maxCompressionRatio = 100.0,
    this.compressionRatioThresholdBytes = 64 * 1024,
    this.maxFileNameLength = 255,
    this.maxDirectoryDepth = 8,
  });
}

/// Cooperative cancellation token for long-running ZIP album imports.
class AlbumArchiveImportCancellationToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
  }
}

/// Structured error codes for album archive import failures.
enum AlbumArchiveImportErrorCode {
  fileNotFound,
  invalidArchive,
  limitExceeded,
  encryptedArchive,
  unsupportedFormat,
  cancelled,
  libraryRegistrationFailed,
  ioFailure,
}

/// Diagnostic exception thrown when an album `.zip` import fails or is aborted.
class AlbumArchiveImportException implements Exception {
  final AlbumArchiveImportErrorCode code;
  final String message;
  final Object? cause;
  final bool cleanupCompleted;

  const AlbumArchiveImportException(
    this.code,
    this.message, {
    this.cause,
    this.cleanupCompleted = true,
  });

  @override
  String toString() => message;
}

/// Progress callback reporting how many archive entries have been processed.
typedef AlbumArchiveImportProgress = void Function(int processed, int total);

/// One audio track extracted and verified from an imported `.zip` album archive.
class ImportedArchiveTrack {
  final String filePath;
  final String fileName;
  final String relativePath;
  final String format;
  final String title;
  final String artist;
  final String album;
  final int? trackNumber;
  final int sizeBytes;
  final bool hasEmbeddedMetadata;
  final bool hasEmbeddedCover;

  const ImportedArchiveTrack({
    required this.filePath,
    required this.fileName,
    this.relativePath = '',
    required this.format,
    required this.title,
    this.artist = '',
    this.album = '',
    this.trackNumber,
    required this.sizeBytes,
    this.hasEmbeddedMetadata = false,
    this.hasEmbeddedCover = false,
  });
}

/// Summary report returned after importing an album `.zip` archive (e.g.
/// downloaded from Bandcamp, OTOTOY, Boomkat, or Qobuz).
class AlbumArchiveImportReport {
  final String sourceZipPath;
  final String outputDirectory;
  final String albumTitle;
  final String artistName;
  final String? coverImagePath;
  final List<ImportedArchiveTrack> tracks;
  final int skippedNonAudioCount;
  final int rejectedUnsafePathCount;
  final int rejectedSymlinkCount;
  final List<String> warnings;

  const AlbumArchiveImportReport({
    required this.sourceZipPath,
    required this.outputDirectory,
    required this.albumTitle,
    this.artistName = '',
    this.coverImagePath,
    required this.tracks,
    this.skippedNonAudioCount = 0,
    this.rejectedUnsafePathCount = 0,
    this.rejectedSymlinkCount = 0,
    this.warnings = const <String>[],
  });
}

/// Service that unpacks local lossless/MP3 album `.zip` archives, verifies
/// audio files and embedded/filename tags, extracts companion cover art, and
/// registers the album into the local library.
abstract class AlbumArchiveImportService {
  Future<AlbumArchiveImportReport> importZipArchive(
    String zipFilePath, {
    AlbumArchiveImportCancellationToken? cancelToken,
    AlbumArchiveImportProgress? onProgress,
  });
}
