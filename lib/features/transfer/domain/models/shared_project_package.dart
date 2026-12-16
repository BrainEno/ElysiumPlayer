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

  /// KTV recording takes under `recordings/take_*`, newest first.
  final List<SharedProjectTake> takes;

  const SharedProjectPackage({
    required this.summary,
    required this.manifestJson,
    required this.lyricsJson,
    required this.files,
    this.takes = const [],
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

/// One KTV recording take (`recordings/take_*`): its transferable files
/// keyed by file name. `session.json` is served sanitized (see the share
/// catalog) — [SharedProjectTake.sessionJson] carries those bytes and its
/// listed size matches what goes on the wire.
class SharedProjectTake {
  final String name;
  final Map<String, SharedProjectFile> files;
  final String? sessionJson;

  const SharedProjectTake({
    required this.name,
    required this.files,
    this.sessionJson,
  });

  Map<String, dynamic> toJson() {
    return {
      'name': name,
      'files': [
        for (final file in files.values)
          SharedProjectTakeFile(
            name: file.kind,
            format: file.format,
            byteLength: file.byteLength,
          ).toJson(),
      ],
    };
  }
}

class SharedProjectTakeFile {
  final String name;
  final String format;
  final int byteLength;

  const SharedProjectTakeFile({
    required this.name,
    required this.format,
    required this.byteLength,
  });

  Map<String, dynamic> toJson() {
    return {'name': name, 'format': format, 'byteLength': byteLength};
  }
}
