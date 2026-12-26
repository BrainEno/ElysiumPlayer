/// One audio track extracted and verified from an imported `.zip` album archive.
class ImportedArchiveTrack {
  final String filePath;
  final String fileName;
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
    this.warnings = const <String>[],
  });
}

/// Service that unpacks local lossless/MP3 album `.zip` archives, verifies
/// audio files and embedded/filename tags, extracts companion cover art, and
/// registers the album into the local library.
abstract class AlbumArchiveImportService {
  Future<AlbumArchiveImportReport> importZipArchive(String zipFilePath);
}
