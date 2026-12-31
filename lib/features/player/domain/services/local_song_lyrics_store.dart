import '../../../lyrics/domain/services/lyric_file_import_service.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../models/local_media_metadata.dart';
import '../repositories/local_media_metadata_repository.dart';
import 'audio_path_canonicalizer.dart';
import 'playback_session_service.dart';

/// Metadata key storing direct listening lyrics for a local song without
/// creating a lyric project in [ProjectRepository].
const String localLyricsMetadataKey = 'localLyrics';

/// Reads direct listening lyrics stored on [metadata], if any.
LyricDocument? localLyricsOf(LocalMediaMetadata? metadata) {
  final raw = metadata?.metadata[localLyricsMetadataKey];
  if (raw is! Map) return null;
  try {
    final document = LyricDocument.fromJson(Map<String, dynamic>.from(raw));
    return document.lines.isEmpty ? null : document;
  } on Object {
    // Corrupt or legacy metadata entry is treated as absent so playback stays safe.
    return null;
  }
}

/// Persists [result] directly onto the local song's [LocalMediaMetadata]
/// without creating a [ProjectManifest] in the lyric workbench.
///
/// Updates every matching queue item's `hasLyrics` flag so the player bar,
/// library and Now Playing immediately reflect the newly attached lyrics.
Future<LyricDocument> saveLocalSongLyrics({
  required String audioPath,
  required LyricImportResult result,
  required LocalMediaMetadataRepository metadataRepository,
  required PlaybackSessionService playbackSession,
  required AudioPathCanonicalizer pathCanonicalizer,
  String source = 'online-lyrics',
  DateTime? now,
}) async {
  if (audioPath.trim().isEmpty) {
    throw ArgumentError('Audio path must not be empty.');
  }

  final timestamp = now ?? DateTime.now();
  final importedAt = timestamp.toIso8601String();
  final document = result.document.copyWith(
    metadata: {
      ...result.document.metadata,
      'lyricSource': source,
      'detectedEncoding': result.detectedEncoding,
      'importedAt': importedAt,
    },
  );

  final stored = await readCompleteLocalMediaMetadataForAudio(
    metadataRepository,
    audioPath,
  );
  final metadata =
      stored ?? LocalMediaMetadata(sourcePath: audioPath, updatedAt: timestamp);
  await metadataRepository.save(
    metadata.copyWith(
      updatedAt: timestamp,
      metadata: {
        ...metadata.metadata,
        localLyricsMetadataKey: document.toJson(),
        'hasLyrics': true,
      },
    ),
  );

  final normalizedAudioPath = pathCanonicalizer.canonicalize(audioPath);
  for (final item in playbackSession.currentState.queue) {
    if (item.isRemoteStream ||
        pathCanonicalizer.canonicalize(item.audioAsset.originalPath) !=
            normalizedAudioPath ||
        item.hasLyrics) {
      continue;
    }
    await playbackSession.updateItem(item.copyWith(hasLyrics: true));
  }

  return document;
}
