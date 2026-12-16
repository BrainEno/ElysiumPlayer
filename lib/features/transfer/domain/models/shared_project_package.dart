import 'shared_project_summary.dart';

/// One project's transferable package as the sharing desktop resolves it.
///
/// [manifestJson] is already sanitized: the desktop's absolute file paths
/// are replaced by component kinds. [files] keeps the local paths — they
/// never go on the wire; the server only streams bytes through them.
class SharedProjectPackage {
  final SharedProjectSummary summary;

  /// Sanitized `ProjectManifest.toJson()` shape (paths removed).
  final Map<String, dynamic> manifestJson;

  /// `LyricDocument.toJson()` of the project's lyrics.
  final Map<String, dynamic> lyricsJson;

  /// Local file behind each transferable component kind.
  final Map<String, SharedProjectFile> files;

  const SharedProjectPackage({
    required this.summary,
    required this.manifestJson,
    required this.lyricsJson,
    required this.files,
  });
}

class SharedProjectFile {
  final String kind;

  /// Desktop-local path; used to stream bytes, never serialized.
  final String localPath;

  final String format;

  final int byteLength;

  const SharedProjectFile({
    required this.kind,
    required this.localPath,
    required this.format,
    required this.byteLength,
  });
}
