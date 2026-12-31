import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../../player/domain/models/local_media_metadata.dart';
import '../../../player/domain/repositories/local_media_library_repository.dart';
import '../../../player/domain/repositories/local_media_metadata_repository.dart';
import '../../../project/domain/models/audio_asset.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../../project/domain/repositories/project_repository.dart';
import '../../domain/models/media_transfer_batch.dart';
import '../../domain/models/remote_audio_track.dart';
import '../../domain/services/media_hub_client_service.dart';
import '../../domain/services/media_transfer_service.dart';

class LocalMediaTransferService implements MediaTransferService {
  final MediaHubClientService client;
  final LocalMediaLibraryRepository libraryRepository;
  final LocalMediaMetadataRepository? metadataRepository;
  final ProjectRepository? projectRepository;
  final Directory? downloadDirectory;

  const LocalMediaTransferService({
    required this.client,
    required this.libraryRepository,
    this.metadataRepository,
    this.projectRepository,
    this.downloadDirectory,
  });

  @override
  Future<MediaTransferBatchResult> downloadRemoteTracks(
    List<RemoteAudioTrack> tracks, {
    MediaTransferProgressCallback? onProgress,
    bool includeLyrics = true,
    bool includeArtwork = true,
  }) async {
    if (tracks.isEmpty) return const MediaTransferBatchResult([]);

    final directory = await _resolveDownloadDirectory();
    await directory.create(recursive: true);

    final results = <MediaTransferItemResult>[];
    for (final track in tracks) {
      final destination = File(
        directory.path + Platform.pathSeparator + _fileNameFor(track),
      );

      onProgress?.call(
        MediaTransferItemProgress(
          id: track.id,
          title: track.title,
          direction: MediaTransferDirection.downloadFromDesktop,
          status: MediaTransferItemStatus.queued,
          totalBytes: track.byteLength > 0 ? track.byteLength : null,
          destinationPath: destination.path,
        ),
      );

      try {
        final reusable =
            await destination.exists() &&
            track.byteLength > 0 &&
            await destination.length() == track.byteLength;

        if (!reusable) {
          onProgress?.call(
            MediaTransferItemProgress(
              id: track.id,
              title: track.title,
              direction: MediaTransferDirection.downloadFromDesktop,
              status: MediaTransferItemStatus.transferring,
              totalBytes: track.byteLength > 0 ? track.byteLength : null,
              destinationPath: destination.path,
            ),
          );
          await client.downloadTrack(
            track: track,
            destinationPath: destination.path,
            onProgress: (transferred, total) {
              onProgress?.call(
                MediaTransferItemProgress(
                  id: track.id,
                  title: track.title,
                  direction: MediaTransferDirection.downloadFromDesktop,
                  status: MediaTransferItemStatus.transferring,
                  bytesTransferred: transferred,
                  totalBytes:
                      total ?? (track.byteLength > 0 ? track.byteLength : null),
                  destinationPath: destination.path,
                ),
              );
            },
          );
        }

        await libraryRepository.addPaths([destination.path]);
        await _persistDownloadedCompanions(
          track: track,
          audioPath: destination.path,
          downloadDir: directory,
          includeLyrics: includeLyrics,
          includeArtwork: includeArtwork,
        );
        final bytes = await destination.length();
        onProgress?.call(
          MediaTransferItemProgress(
            id: track.id,
            title: track.title,
            direction: MediaTransferDirection.downloadFromDesktop,
            status: MediaTransferItemStatus.completed,
            bytesTransferred: bytes,
            totalBytes: bytes,
            destinationPath: destination.path,
          ),
        );
        results.add(
          MediaTransferItemResult(
            id: track.id,
            title: track.title,
            direction: MediaTransferDirection.downloadFromDesktop,
            succeeded: true,
            destinationPath: destination.path,
          ),
        );
      } catch (error) {
        final message = error.toString();
        onProgress?.call(
          MediaTransferItemProgress(
            id: track.id,
            title: track.title,
            direction: MediaTransferDirection.downloadFromDesktop,
            status: MediaTransferItemStatus.failed,
            totalBytes: track.byteLength > 0 ? track.byteLength : null,
            destinationPath: destination.path,
            error: message,
          ),
        );
        results.add(
          MediaTransferItemResult(
            id: track.id,
            title: track.title,
            direction: MediaTransferDirection.downloadFromDesktop,
            succeeded: false,
            destinationPath: destination.path,
            error: message,
          ),
        );
      }
    }

    return MediaTransferBatchResult(List.unmodifiable(results));
  }

  @override
  Future<MediaTransferBatchResult> uploadLocalFiles(
    List<String> sourcePaths, {
    MediaTransferProgressCallback? onProgress,
  }) async {
    if (sourcePaths.isEmpty) return const MediaTransferBatchResult([]);

    final results = <MediaTransferItemResult>[];
    for (final rawPath in sourcePaths) {
      final file = File(rawPath);
      final path = file.absolute.path;
      final fileName = file.uri.pathSegments.isEmpty
          ? path
          : file.uri.pathSegments.last;
      final title = _titleFromFileName(fileName);

      if (!await file.exists()) {
        const error = '本地音频文件不存在';
        onProgress?.call(
          MediaTransferItemProgress(
            id: path,
            title: title,
            direction: MediaTransferDirection.uploadToDesktop,
            status: MediaTransferItemStatus.failed,
            error: error,
          ),
        );
        results.add(
          MediaTransferItemResult(
            id: path,
            title: title,
            direction: MediaTransferDirection.uploadToDesktop,
            succeeded: false,
            error: error,
          ),
        );
        continue;
      }

      final total = await file.length();
      onProgress?.call(
        MediaTransferItemProgress(
          id: path,
          title: title,
          direction: MediaTransferDirection.uploadToDesktop,
          status: MediaTransferItemStatus.queued,
          totalBytes: total,
        ),
      );

      try {
        onProgress?.call(
          MediaTransferItemProgress(
            id: path,
            title: title,
            direction: MediaTransferDirection.uploadToDesktop,
            status: MediaTransferItemStatus.transferring,
            totalBytes: total,
          ),
        );
        await client.uploadFile(
          sourcePath: path,
          remoteFileName: fileName,
          onProgress: (transferred, expected) {
            onProgress?.call(
              MediaTransferItemProgress(
                id: path,
                title: title,
                direction: MediaTransferDirection.uploadToDesktop,
                status: MediaTransferItemStatus.transferring,
                bytesTransferred: transferred,
                totalBytes: expected ?? total,
              ),
            );
          },
        );
        onProgress?.call(
          MediaTransferItemProgress(
            id: path,
            title: title,
            direction: MediaTransferDirection.uploadToDesktop,
            status: MediaTransferItemStatus.completed,
            bytesTransferred: total,
            totalBytes: total,
          ),
        );
        results.add(
          MediaTransferItemResult(
            id: path,
            title: title,
            direction: MediaTransferDirection.uploadToDesktop,
            succeeded: true,
          ),
        );
      } catch (error) {
        final message = error.toString();
        onProgress?.call(
          MediaTransferItemProgress(
            id: path,
            title: title,
            direction: MediaTransferDirection.uploadToDesktop,
            status: MediaTransferItemStatus.failed,
            totalBytes: total,
            error: message,
          ),
        );
        results.add(
          MediaTransferItemResult(
            id: path,
            title: title,
            direction: MediaTransferDirection.uploadToDesktop,
            succeeded: false,
            error: message,
          ),
        );
      }
    }

    return MediaTransferBatchResult(List.unmodifiable(results));
  }

  Future<void> _persistDownloadedCompanions({
    required RemoteAudioTrack track,
    required String audioPath,
    required Directory downloadDir,
    required bool includeLyrics,
    required bool includeArtwork,
  }) async {
    final metaRepo = metadataRepository;
    if (metaRepo == null) return;

    String? savedArtworkPath;
    if (includeArtwork && track.hasArtwork) {
      try {
        final bytes = await client.fetchArtwork(track);
        if (bytes.isNotEmpty) {
          final ext = _detectImageExtension(bytes);
          final artworkDir = Directory(
            '${downloadDir.path}${Platform.pathSeparator}.artwork',
          );
          await artworkDir.create(recursive: true);
          final suffix = _safeFileName(track.id);
          final artworkFile = File(
            '${artworkDir.path}${Platform.pathSeparator}$suffix.$ext',
          );
          await artworkFile.writeAsBytes(bytes, flush: true);
          savedArtworkPath = artworkFile.path;
        }
      } catch (_) {
        // Keep the downloaded audio even if artwork transfer fails.
      }
    }

    String? linkedProjectId;
    final projRepo = projectRepository;
    if (includeLyrics && track.hasLyrics && projRepo != null) {
      try {
        final lyrics = await client.fetchLyrics(track);
        if (lyrics != null && lyrics.lines.isNotEmpty) {
          final created = await projRepo.createProject(
            name: track.title.trim().isEmpty ? '已下载歌曲' : track.title.trim(),
            artist: track.artist,
            album: track.album,
          );
          final updated = created.copyWith(
            updatedAt: DateTime.now(),
            status: ProjectStatus.ready,
            currentStage: ProcessingStage.lyricsEdited,
            lyricDocument: lyrics,
            audioAsset: AudioAsset(
              originalPath: audioPath,
              format: track.format,
              duration: track.duration,
              thumbnailPath: savedArtworkPath,
            ),
          );
          await projRepo.updateProject(updated);
          linkedProjectId = updated.id;
        }
      } catch (_) {
        // Keep the downloaded audio even if lyrics transfer fails.
      }
    }

    try {
      final existing = await metaRepo.getForAudio(audioPath);
      final now = DateTime.now();
      final nextMetadata = <String, dynamic>{
        ...?existing?.metadata,
        'linkedProjectId': ?linkedProjectId,
        if (linkedProjectId != null) 'hasLyrics': true,
      };
      final title = track.title.trim().isNotEmpty ? track.title.trim() : null;
      final artist = track.artist?.trim().isNotEmpty == true
          ? track.artist!.trim()
          : null;
      final album = track.album?.trim().isNotEmpty == true
          ? track.album!.trim()
          : null;
      await metaRepo.save(
        LocalMediaMetadata(
          sourcePath: audioPath,
          updatedAt: now,
          title: title ?? existing?.title,
          artist: artist ?? existing?.artist,
          album: album ?? existing?.album,
          artworkPath: savedArtworkPath ?? existing?.artworkPath,
          metadata: nextMetadata,
        ),
      );
    } catch (_) {
      // Metadata override write failure must not discard the audio download.
    }
  }

  String _detectImageExtension(List<int> bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'png';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'webp';
    }
    return 'jpg';
  }

  Future<Directory> _resolveDownloadDirectory() async {
    final configured = downloadDirectory;
    if (configured != null) return configured;
    final documents = await getApplicationDocumentsDirectory();
    return Directory(
      '${documents.path}${Platform.pathSeparator}LyricForge${Platform.pathSeparator}Downloads',
    );
  }

  String _fileNameFor(RemoteAudioTrack track) {
    final title = _safeFileName(track.title);
    final suffix = remoteTrackIdFileSuffix(track.id);
    final format = track.format.trim().toLowerCase().isEmpty
        ? 'audio'
        : track.format.trim().toLowerCase();
    return '${title}_$suffix.$format';
  }

  String _titleFromFileName(String fileName) {
    final dot = fileName.lastIndexOf('.');
    return dot > 0 ? fileName.substring(0, dot) : fileName;
  }

  String _safeFileName(String value) {
    final sanitized = value.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    return sanitized.isEmpty ? 'audio' : sanitized;
  }
}
