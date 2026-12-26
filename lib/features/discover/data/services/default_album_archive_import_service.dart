import 'dart:io';

import '../../../player/domain/repositories/local_media_library_repository.dart';
import '../../../player/domain/services/embedded_audio_metadata_reader.dart';
import '../../domain/services/album_archive_import_service.dart';
import 'pure_dart_zip_reader.dart';

/// Default local `.zip` album archive importer (Bandcamp / OTOTOY / Qobuz /
/// Boomkat lossless or MP3 ZIP bundles).
///
/// Implements a transactional, bounded-memory streaming import pipeline:
/// 1. Pre-extraction EOCD + Central Directory inspection & ZIP bomb limits.
/// 2. Isolated staging directory extraction with 64 KiB streaming & CRC-32.
/// 3. Relative directory structure preservation + collision-safe naming.
/// 4. Embedded tag & cover art verification in staging.
/// 5. Non-overwriting final directory allocation + atomic rename commit.
/// 6. Local library registration with automatic rollback on failure.
/// 7. Guaranteed staging cleanup on any error or cancellation.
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

  static int _stagingCounter = 0;

  final Future<String> Function() _extractRootResolver;
  final LocalMediaLibraryRepository _localLibrary;
  final EmbeddedAudioMetadataReader? _metadataReader;
  final AlbumArchiveImportLimits limits;

  DefaultAlbumArchiveImportService({
    required Future<String> Function() extractRootResolver,
    required LocalMediaLibraryRepository localLibrary,
    EmbeddedAudioMetadataReader? metadataReader,
    this.limits = const AlbumArchiveImportLimits(),
  }) : _extractRootResolver = extractRootResolver,
       _localLibrary = localLibrary,
       _metadataReader = metadataReader;

  @override
  Future<AlbumArchiveImportReport> importZipArchive(
    String zipFilePath, {
    AlbumArchiveImportCancellationToken? cancelToken,
    AlbumArchiveImportProgress? onProgress,
  }) async {
    final zipFile = File(zipFilePath);
    if (!await zipFile.exists()) {
      throw AlbumArchiveImportException(
        AlbumArchiveImportErrorCode.fileNotFound,
        '专辑压缩包不存在：$zipFilePath',
      );
    }

    _throwIfCancelled(cancelToken);

    final zipLimits = ZipReadLimits(
      maxArchiveBytes: limits.maxArchiveBytes,
      maxEntryUncompressedBytes: limits.maxEntryUncompressedBytes,
      maxTotalUncompressedBytes: limits.maxTotalUncompressedBytes,
      maxEntryCount: limits.maxEntryCount,
      maxCompressionRatio: limits.maxCompressionRatio,
      compressionRatioThresholdBytes: limits.compressionRatioThresholdBytes,
      maxFileNameLength: limits.maxFileNameLength,
      maxDirectoryDepth: limits.maxDirectoryDepth,
    );

    RandomAccessFile? raf;
    Directory? stagingDir;

    try {
      raf = await zipFile.open(mode: FileMode.read);
      final inspection = await PureDartZipReader.inspectFile(
        raf,
        limits: zipLimits,
      );

      _throwIfCancelled(cancelToken);

      final archiveStem = _stripExtension(_baseName(zipFilePath));
      final parsedArchiveName = parseArtistAlbumFromName(archiveStem);

      final rootPath = await _extractRootResolver();
      final rootDir = Directory(rootPath);
      await rootDir.create(recursive: true);

      _stagingCounter++;
      stagingDir = Directory(
        '${rootDir.path}/.staging_import_${DateTime.now().microsecondsSinceEpoch}_$_stagingCounter',
      );
      await stagingDir.create(recursive: true);

      final stagedTracks = <_StagedTrack>[];
      final warnings = <String>[];
      final claimedRelativeLower = <String>{};
      var skippedNonAudio = 0;
      var rejectedUnsafe = 0;
      var rejectedSymlinks = 0;
      String? bestCoverRelativePath;
      var bestCoverPriority = -1;
      var processedEntries = 0;
      final totalEntries = inspection.entries.length;

      for (final entry in inspection.entries) {
        _throwIfCancelled(cancelToken);
        processedEntries++;
        onProgress?.call(processedEntries, totalEntries);

        if (entry.isDirectory) {
          continue;
        }
        if (entry.isSymlink) {
          rejectedSymlinks++;
          warnings.add('已拦截符号链接条目：${entry.name}');
          continue;
        }

        final normalizedName = entry.name.replaceAll('\\', '/').trim();
        if (!PureDartZipReader.isSafeRelativeEntryPath(
          normalizedName,
          maxFileNameLength: limits.maxFileNameLength,
          maxDirectoryDepth: limits.maxDirectoryDepth,
        )) {
          rejectedUnsafe++;
          warnings.add('已拦截不安全压缩包路径：$normalizedName');
          continue;
        }

        // Skip macOS AppleDouble / metadata forks.
        final rawSegments = normalizedName
            .split('/')
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
        if (rawSegments.isEmpty ||
            rawSegments.contains('__MACOSX') ||
            rawSegments.last.startsWith('._') ||
            rawSegments.last == '.DS_Store') {
          skippedNonAudio++;
          continue;
        }

        final fileName = rawSegments.last;
        final ext = _extensionOf(fileName);

        if (_imageExtensions.contains(ext)) {
          if (entry.uncompressedSize <= 0) {
            skippedNonAudio++;
            continue;
          }
          final relPath = _allocateUniqueRelativePath(
            rawSegments,
            claimedRelativeLower,
          );
          final coverFile = File('${stagingDir.path}/$relPath');
          await PureDartZipReader.extractEntryToFile(
            raf: raf,
            entry: entry,
            destination: coverFile,
            centralDirectoryOffset: inspection.centralDirectoryOffset,
            limits: zipLimits,
            isCancelled: () => cancelToken?.isCancelled ?? false,
          );

          final stem = _stripExtension(fileName).toLowerCase();
          final depthBonus = rawSegments.length == 1 ? 1 : 0;
          final priority =
              (_preferredCoverStems.contains(stem) ? 4 : 2) + depthBonus;
          if (priority > bestCoverPriority) {
            bestCoverRelativePath = relPath;
            bestCoverPriority = priority;
          }
          skippedNonAudio++;
          continue;
        }

        if (!_audioExtensions.contains(ext)) {
          skippedNonAudio++;
          continue;
        }

        if (entry.uncompressedSize <= 0) {
          warnings.add('跳过空音频文件：$normalizedName');
          continue;
        }

        final relPath = _allocateUniqueRelativePath(
          rawSegments,
          claimedRelativeLower,
        );
        final stagedFile = File('${stagingDir.path}/$relPath');
        final extractedBytes = await PureDartZipReader.extractEntryToFile(
          raf: raf,
          entry: entry,
          destination: stagedFile,
          centralDirectoryOffset: inspection.centralDirectoryOffset,
          limits: zipLimits,
          isCancelled: () => cancelToken?.isCancelled ?? false,
        );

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
            final meta = await _metadataReader.read(stagedFile.path);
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
            if (meta.artworkPath != null &&
                meta.artworkPath!.trim().isNotEmpty) {
              hasEmbeddedCover = true;
            }
          } catch (_) {
            // Keep filename-derived fallback metadata when container lacks tags.
          }
        }

        stagedTracks.add(
          _StagedTrack(
            relativePath: relPath,
            fileName: relPath.split('/').last,
            format: ext,
            title: title,
            artist: artist,
            album: album,
            trackNumber: fallback.trackNumber,
            sizeBytes: extractedBytes,
            hasEmbeddedMetadata: hasEmbeddedMeta,
            hasEmbeddedCover: hasEmbeddedCover,
          ),
        );
      }

      _throwIfCancelled(cancelToken);

      if (stagedTracks.isEmpty) {
        warnings.add('压缩包内未发现受支持的音频文件（FLAC/WAV/MP3/M4A/OGG/Opus 等）');
        // Clean up empty staging directory without creating a stray album dir.
        await _safeDeleteDirectory(stagingDir);
        stagingDir = null;
        return AlbumArchiveImportReport(
          sourceZipPath: zipFilePath,
          outputDirectory: rootDir.path,
          albumTitle: parsedArchiveName.album.isEmpty
              ? archiveStem
              : parsedArchiveName.album,
          artistName: parsedArchiveName.artist,
          coverImagePath: null,
          tracks: const <ImportedArchiveTrack>[],
          skippedNonAudioCount: skippedNonAudio,
          rejectedUnsafePathCount: rejectedUnsafe,
          rejectedSymlinkCount: rejectedSymlinks,
          warnings: List<String>.unmodifiable(warnings),
        );
      }

      // Close source handle before committing staging to final destination.
      await raf.close();
      raf = null;

      // Allocate a non-overwriting final output directory so repeat imports
      // never clobber existing user music files.
      final safeFolderName = _sanitizeSegment(archiveStem);
      final finalOutputDir = await _allocateNonOverwritingDirectory(
        rootDir.path,
        safeFolderName,
      );

      // Atomic commit from staging into final destination.
      await stagingDir.rename(finalOutputDir.path);
      stagingDir = null;

      final committedTracks = stagedTracks
          .map(
            (t) => ImportedArchiveTrack(
              filePath: '${finalOutputDir.path}/${t.relativePath}',
              fileName: t.fileName,
              relativePath: t.relativePath,
              format: t.format,
              title: t.title,
              artist: t.artist,
              album: t.album,
              trackNumber: t.trackNumber,
              sizeBytes: t.sizeBytes,
              hasEmbeddedMetadata: t.hasEmbeddedMetadata,
              hasEmbeddedCover: t.hasEmbeddedCover,
            ),
          )
          .toList(growable: false);

      final committedCoverPath = bestCoverRelativePath == null
          ? null
          : '${finalOutputDir.path}/$bestCoverRelativePath';

      // Register in local library; roll back committed directory if registration fails.
      try {
        await _localLibrary.addPaths(committedTracks.map((t) => t.filePath));
      } catch (error) {
        final rolledBack = await _safeDeleteDirectory(finalOutputDir);
        throw AlbumArchiveImportException(
          AlbumArchiveImportErrorCode.libraryRegistrationFailed,
          rolledBack
              ? '本地曲库注册失败，已自动回滚本次解压目录：$error'
              : '本地曲库注册失败，且自动清理解压目录失败（目录：${finalOutputDir.path}）：$error',
          cause: error,
          cleanupCompleted: rolledBack,
        );
      }

      final resolvedAlbum = committedTracks
          .map((t) => t.album)
          .firstWhere(
            (a) => a.trim().isNotEmpty,
            orElse: () => parsedArchiveName.album,
          );
      final resolvedArtist = committedTracks
          .map((t) => t.artist)
          .firstWhere(
            (a) => a.trim().isNotEmpty,
            orElse: () => parsedArchiveName.artist,
          );

      return AlbumArchiveImportReport(
        sourceZipPath: zipFilePath,
        outputDirectory: finalOutputDir.path,
        albumTitle: resolvedAlbum.isEmpty ? archiveStem : resolvedAlbum,
        artistName: resolvedArtist,
        coverImagePath: committedCoverPath,
        tracks: List<ImportedArchiveTrack>.unmodifiable(committedTracks),
        skippedNonAudioCount: skippedNonAudio,
        rejectedUnsafePathCount: rejectedUnsafe,
        rejectedSymlinkCount: rejectedSymlinks,
        warnings: List<String>.unmodifiable(warnings),
      );
    } on AlbumArchiveImportException {
      rethrow;
    } on ZipCancelledException catch (e) {
      throw AlbumArchiveImportException(
        AlbumArchiveImportErrorCode.cancelled,
        e.message,
        cause: e,
      );
    } on ZipEncryptedException catch (e) {
      throw AlbumArchiveImportException(
        AlbumArchiveImportErrorCode.encryptedArchive,
        e.message,
        cause: e,
      );
    } on ZipLimitException catch (e) {
      throw AlbumArchiveImportException(
        AlbumArchiveImportErrorCode.limitExceeded,
        e.message,
        cause: e,
      );
    } on UnsupportedError catch (e) {
      throw AlbumArchiveImportException(
        AlbumArchiveImportErrorCode.unsupportedFormat,
        '${e.message ?? e}',
        cause: e,
      );
    } on FormatException catch (e) {
      throw AlbumArchiveImportException(
        AlbumArchiveImportErrorCode.invalidArchive,
        e.message,
        cause: e,
      );
    } catch (e) {
      throw AlbumArchiveImportException(
        AlbumArchiveImportErrorCode.ioFailure,
        '导入专辑压缩包失败：$e',
        cause: e,
      );
    } finally {
      if (raf != null) {
        try {
          await raf.close();
        } catch (_) {
          // Ignore close failure in finally.
        }
      }
      if (stagingDir != null) {
        await _safeDeleteDirectory(stagingDir);
      }
    }
  }

  static void _throwIfCancelled(
    AlbumArchiveImportCancellationToken? cancelToken,
  ) {
    if (cancelToken?.isCancelled == true) {
      throw const AlbumArchiveImportException(
        AlbumArchiveImportErrorCode.cancelled,
        '专辑导入已取消',
      );
    }
  }

  static Future<Directory> _allocateNonOverwritingDirectory(
    String rootPath,
    String baseName,
  ) async {
    var candidate = Directory('$rootPath/$baseName');
    if (!await candidate.exists()) {
      return candidate;
    }
    for (var suffix = 2; suffix < 10000; suffix++) {
      candidate = Directory('$rootPath/$baseName ($suffix)');
      if (!await candidate.exists()) {
        return candidate;
      }
    }
    return Directory(
      '$rootPath/${baseName}_${DateTime.now().microsecondsSinceEpoch}',
    );
  }

  /// Preserves sanitized relative directory hierarchy and disambiguates
  /// case-insensitive collisions (`file (2).ext`) so entries never overwrite
  /// each other.
  static String _allocateUniqueRelativePath(
    List<String> rawSegments,
    Set<String> claimedLower,
  ) {
    final sanitizedDirs = rawSegments
        .sublist(0, rawSegments.length - 1)
        .map(_sanitizeSegment)
        .toList(growable: false);
    final sanitizedFile = _sanitizeSegment(rawSegments.last);

    final prefix = sanitizedDirs.isEmpty ? '' : '${sanitizedDirs.join('/')}/';
    final initial = '$prefix$sanitizedFile';
    if (claimedLower.add(initial.toLowerCase())) {
      return initial;
    }

    final ext = _extensionOf(sanitizedFile);
    final stem = _stripExtension(sanitizedFile);
    for (var idx = 2; idx < 10000; idx++) {
      final numbered = ext.isEmpty ? '$stem ($idx)' : '$stem ($idx).$ext';
      final candidate = '$prefix$numbered';
      if (claimedLower.add(candidate.toLowerCase())) {
        return candidate;
      }
    }
    final fallback =
        '$prefix${stem}_${DateTime.now().microsecondsSinceEpoch}${ext.isEmpty ? '' : '.$ext'}';
    claimedLower.add(fallback.toLowerCase());
    return fallback;
  }

  static Future<bool> _safeDeleteDirectory(Directory dir) async {
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      return true;
    } catch (_) {
      return false;
    }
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
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F\x7F]+'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .replaceAll(RegExp(r'\.+$'), '');
    return cleaned.isEmpty ? 'imported_album' : cleaned;
  }
}

class _StagedTrack {
  final String relativePath;
  final String fileName;
  final String format;
  final String title;
  final String artist;
  final String album;
  final int? trackNumber;
  final int sizeBytes;
  final bool hasEmbeddedMetadata;
  final bool hasEmbeddedCover;

  const _StagedTrack({
    required this.relativePath,
    required this.fileName,
    required this.format,
    required this.title,
    required this.artist,
    required this.album,
    required this.trackNumber,
    required this.sizeBytes,
    required this.hasEmbeddedMetadata,
    required this.hasEmbeddedCover,
  });
}
