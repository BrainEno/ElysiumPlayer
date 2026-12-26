import 'dart:io';

import '../../../player/domain/repositories/local_media_library_repository.dart';
import '../../../player/domain/services/embedded_audio_metadata_reader.dart';
import '../../domain/services/album_archive_import_service.dart';
import 'pure_dart_zip_reader.dart';

/// Default local `.zip` album archive importer (Bandcamp / OTOTOY / Qobuz /
/// Boomkat lossless or MP3 ZIP bundles).
///
/// Enforces Zip-Slip path safety, skips macOS `__MACOSX` resource forks,
/// extracts audio + companion cover art, reads embedded tags via
/// [EmbeddedAudioMetadataReader] with Bandcamp/OTOTOY filename fallback, and
/// registers extracted tracks into [LocalMediaLibraryRepository].
class DefaultAlbumArchiveImportService implements AlbumArchiveImportService {
  static const Set<String> _audioExtensions = <String>{
    'flac',
    'wav',
    'mp3',
    'm4a',
    'aac',
    'ogg',
    'opus',
    'alac',
    'aiff',
    'aif',
    'wv',
    'ape',
  };

  static const Set<String> _imageExtensions = <String>{
    'jpg',
    'jpeg',
    'png',
    'webp',
  };

  static const Set<String> _preferredCoverStems = <String>{
    'cover',
    'folder',
    'front',
    'artwork',
    'albumart',
    'album',
  };

  final Future<String> Function() _extractRootResolver;
  final LocalMediaLibraryRepository _localLibrary;
  final EmbeddedAudioMetadataReader? _metadataReader;

  DefaultAlbumArchiveImportService({
    required Future<String> Function() extractRootResolver,
    required LocalMediaLibraryRepository localLibrary,
    EmbeddedAudioMetadataReader? metadataReader,
  }) : _extractRootResolver = extractRootResolver,
       _localLibrary = localLibrary,
       _metadataReader = metadataReader;

  @override
  Future<AlbumArchiveImportReport> importZipArchive(String zipFilePath) async {
    final zipFile = File(zipFilePath);
    if (!await zipFile.exists()) {
      throw FileSystemException('专辑压缩包不存在', zipFilePath);
    }

    final zipBytes = await zipFile.readAsBytes();
    final entries = PureDartZipReader.decodeBytes(zipBytes);

    final archiveStem = _stripExtension(_baseName(zipFilePath));
    final parsedArchiveName = parseArtistAlbumFromName(archiveStem);

    final rootPath = await _extractRootResolver();
    final safeFolderName = _sanitizeSegment(archiveStem);
    final outputDir = Directory('$rootPath/$safeFolderName');
    await outputDir.create(recursive: true);

    final tracks = <ImportedArchiveTrack>[];
    final warnings = <String>[];
    var skippedNonAudio = 0;
    var rejectedUnsafe = 0;
    String? coverImagePath;
    int coverPriority = -1;

    for (final entry in entries) {
      if (entry.isDirectory) {
        continue;
      }
      final normalizedName = entry.name.replaceAll('\\', '/').trim();
      if (!PureDartZipReader.isSafeRelativeEntryPath(normalizedName)) {
        rejectedUnsafe++;
        warnings.add('已拦截不安全压缩包路径：$normalizedName');
        continue;
      }

      // Skip macOS AppleDouble / metadata forks.
      final segments = normalizedName
          .split('/')
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      if (segments.isEmpty ||
          segments.contains('__MACOSX') ||
          segments.last.startsWith('._') ||
          segments.last == '.DS_Store') {
        skippedNonAudio++;
        continue;
      }

      final fileName = segments.last;
      final ext = _extensionOf(fileName);

      if (_imageExtensions.contains(ext)) {
        final stem = _stripExtension(fileName).toLowerCase();
        final priority = _preferredCoverStems.contains(stem) ? 2 : 1;
        if (entry.bytes.isNotEmpty && priority > coverPriority) {
          final coverDest = '${outputDir.path}/${_sanitizeSegment(fileName)}';
          await File(coverDest).writeAsBytes(entry.bytes, flush: true);
          coverImagePath = coverDest;
          coverPriority = priority;
        }
        skippedNonAudio++;
        continue;
      }

      if (!_audioExtensions.contains(ext)) {
        skippedNonAudio++;
        continue;
      }

      if (entry.bytes.isEmpty) {
        warnings.add('跳过空音频文件：$fileName');
        continue;
      }

      final safeFileName = _sanitizeSegment(fileName);
      final destPath = '${outputDir.path}/$safeFileName';
      await File(destPath).writeAsBytes(entry.bytes, flush: true);

      // Parse filename conventions (Bandcamp / OTOTOY) first as fallback.
      final fallback = parseTrackFilename(
        fileName,
        defaultArtist: parsedArchiveName.artist,
        defaultAlbum: parsedArchiveName.album,
      );

      var title = fallback.title;
      var artist = fallback.artist;
      var album = fallback.album;
      var hasEmbeddedMeta = false;
      var hasEmbeddedCover = false;

      if (_metadataReader != null) {
        try {
          final meta = await _metadataReader.read(destPath);
          if (meta.title != null && meta.title!.trim().isNotEmpty) {
            title = meta.title!.trim();
            hasEmbeddedMeta = true;
          }
          if (meta.artist != null && meta.artist!.trim().isNotEmpty) {
            artist = meta.artist!.trim();
            hasEmbeddedMeta = true;
          }
          if (meta.album != null && meta.album!.trim().isNotEmpty) {
            album = meta.album!.trim();
            hasEmbeddedMeta = true;
          }
          if (meta.artworkPath != null && meta.artworkPath!.trim().isNotEmpty) {
            hasEmbeddedCover = true;
          }
        } catch (_) {
          // Keep filename-derived fallback metadata when container lacks tags.
        }
      }

      tracks.add(
        ImportedArchiveTrack(
          filePath: destPath,
          fileName: safeFileName,
          format: ext,
          title: title,
          artist: artist,
          album: album,
          trackNumber: fallback.trackNumber,
          sizeBytes: entry.bytes.length,
          hasEmbeddedMetadata: hasEmbeddedMeta,
          hasEmbeddedCover: hasEmbeddedCover,
        ),
      );
    }

    if (tracks.isEmpty) {
      warnings.add('压缩包内未发现受支持的音频文件（FLAC/WAV/MP3/M4A/OGG/Opus 等）');
    } else {
      await _localLibrary.addPaths(tracks.map((t) => t.filePath));
    }

    final resolvedAlbum = tracks
        .map((t) => t.album)
        .firstWhere(
          (a) => a.trim().isNotEmpty,
          orElse: () => parsedArchiveName.album,
        );
    final resolvedArtist = tracks
        .map((t) => t.artist)
        .firstWhere(
          (a) => a.trim().isNotEmpty,
          orElse: () => parsedArchiveName.artist,
        );

    return AlbumArchiveImportReport(
      sourceZipPath: zipFilePath,
      outputDirectory: outputDir.path,
      albumTitle: resolvedAlbum.isEmpty ? archiveStem : resolvedAlbum,
      artistName: resolvedArtist,
      coverImagePath: coverImagePath,
      tracks: List<ImportedArchiveTrack>.unmodifiable(tracks),
      skippedNonAudioCount: skippedNonAudio,
      rejectedUnsafePathCount: rejectedUnsafe,
      warnings: List<String>.unmodifiable(warnings),
    );
  }

  /// Parses Bandcamp / OTOTOY archive names like `Artist - Album Title`.
  static ({String artist, String album}) parseArtistAlbumFromName(String stem) {
    final cleaned = stem.trim();
    final idx = cleaned.indexOf(' - ');
    if (idx > 0 && idx + 3 < cleaned.length) {
      return (
        artist: cleaned.substring(0, idx).trim(),
        album: cleaned.substring(idx + 3).trim(),
      );
    }
    return (artist: '', album: cleaned);
  }

  /// Parses track filenames from Bandcamp (`Artist - Album - 01 Track.flac`)
  /// or standard numbered releases (`01 - Track.flac` / `01. Track.mp3`).
  static ({String artist, String album, String title, int? trackNumber})
  parseTrackFilename(
    String fileName, {
    String defaultArtist = '',
    String defaultAlbum = '',
  }) {
    final stem = _stripExtension(fileName).trim();

    // Bandcamp pattern: "Artist - Album - 01 Track Name"
    final bcMatch = RegExp(
      r'^(.+?)\s+-\s+(.+?)\s+-\s+(\d{1,3})\s+(.+)$',
    ).firstMatch(stem);
    if (bcMatch != null) {
      return (
        artist: bcMatch.group(1)!.trim(),
        album: bcMatch.group(2)!.trim(),
        trackNumber: int.tryParse(bcMatch.group(3)!),
        title: bcMatch.group(4)!.trim(),
      );
    }

    // Standard numbered pattern: "01 - Track Name" or "01. Track Name"
    final numMatch = RegExp(r'^(\d{1,3})[\.\s_-]+(.+)$').firstMatch(stem);
    if (numMatch != null) {
      return (
        artist: defaultArtist,
        album: defaultAlbum,
        trackNumber: int.tryParse(numMatch.group(1)!),
        title: numMatch.group(2)!.trim(),
      );
    }

    return (
      artist: defaultArtist,
      album: defaultAlbum,
      trackNumber: null,
      title: stem,
    );
  }

  static String _baseName(String path) {
    final normalized = path.replaceAll('\\', '/');
    return normalized.split('/').last;
  }

  static String _extensionOf(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) {
      return '';
    }
    return name.substring(dot + 1).toLowerCase();
  }

  static String _stripExtension(String name) {
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  static String _sanitizeSegment(String input) {
    final cleaned = input
        .replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isEmpty ? 'imported_album' : cleaned;
  }
}
