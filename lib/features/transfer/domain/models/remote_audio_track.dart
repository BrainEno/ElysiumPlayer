class RemoteAudioTrack {
  final String id;
  final String title;
  final String? artist;
  final String? album;
  final String format;
  final int byteLength;
  final Duration? duration;
  final String streamPath;
  final String downloadPath;
  final bool hasLyrics;
  final String? lyricsPath;
  final bool hasArtwork;
  final String? artworkPath;

  const RemoteAudioTrack({
    required this.id,
    required this.title,
    this.artist,
    this.album,
    required this.format,
    required this.byteLength,
    this.duration,
    required this.streamPath,
    required this.downloadPath,
    this.hasLyrics = false,
    this.lyricsPath,
    this.hasArtwork = false,
    this.artworkPath,
  });

  factory RemoteAudioTrack.fromJson(Map<String, dynamic> json) {
    final durationMs = json['durationMs'];
    return RemoteAudioTrack(
      id: json['id'] as String,
      title: json['title'] as String,
      artist: json['artist'] as String?,
      album: json['album'] as String?,
      format: json['format'] as String,
      byteLength: (json['byteLength'] as num).toInt(),
      duration: durationMs is num
          ? Duration(milliseconds: durationMs.toInt())
          : null,
      streamPath: json['streamPath'] as String,
      downloadPath: json['downloadPath'] as String,
      hasLyrics: json['hasLyrics'] as bool? ?? false,
      lyricsPath: json['lyricsPath'] as String?,
      hasArtwork: json['hasArtwork'] as bool? ?? false,
      artworkPath: json['artworkPath'] as String?,
    );
  }
}

/// Returns a collision-free filename suffix for a remote track ID.
///
/// Desktop library IDs have the form `library-<hex>`, so taking the first 8
/// characters truncates every song to `library-` and makes same-format tracks
/// collide on disk and during downloaded-file matching. Strip the `library-`
/// prefix so the unique hash portion is always preserved.
String remoteTrackIdFileSuffix(String rawId) {
  final sanitized = rawId.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  if (sanitized.isEmpty) return 'audio';
  if (sanitized.toLowerCase().startsWith('library-')) {
    final hash = sanitized.substring('library-'.length);
    if (hash.isNotEmpty) return hash;
  }
  return sanitized.length > 8 ? sanitized.substring(0, 8) : sanitized;
}
