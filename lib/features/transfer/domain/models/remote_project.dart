/// Client-side view of one remote KTV project offered by a Media Hub
/// session (Slice F of the Media Hub plan). Built from the same wire JSON
/// as the server's `SharedProjectSummary`; no desktop file paths appear.
class RemoteProject {
  final String id;
  final String name;
  final String? artist;
  final DateTime updatedAt;
  final int lyricLineCount;
  final int takeCount;
  final Map<String, RemoteProjectComponent> components;

  const RemoteProject({
    required this.id,
    required this.name,
    this.artist,
    required this.updatedAt,
    required this.lyricLineCount,
    this.takeCount = 0,
    required this.components,
  });

  factory RemoteProject.fromJson(Map<String, dynamic> json) {
    final rawComponents =
        (json['components'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    return RemoteProject(
      id: json['id'] as String,
      name: json['name'] as String? ?? '',
      artist: json['artist'] as String?,
      updatedAt:
          DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      lyricLineCount: (json['lyricLineCount'] as num?)?.toInt() ?? 0,
      takeCount: (json['takeCount'] as num?)?.toInt() ?? 0,
      components: {
        for (final entry in rawComponents.entries)
          if (entry.value is Map)
            entry.key: RemoteProjectComponent.fromJson(
              (entry.value as Map).cast<String, dynamic>(),
            ),
      },
    );
  }
}

class RemoteProjectComponent {
  final String kind;
  final String format;
  final int byteLength;

  const RemoteProjectComponent({
    required this.kind,
    required this.format,
    required this.byteLength,
  });

  factory RemoteProjectComponent.fromJson(Map<String, dynamic> json) {
    return RemoteProjectComponent(
      kind: json['kind'] as String? ?? '',
      format: json['format'] as String? ?? '',
      byteLength: (json['byteLength'] as num?)?.toInt() ?? 0,
    );
  }
}

/// The full transferable description of one remote project: the sanitized
/// manifest JSON, its lyrics document and the downloadable components.
class RemoteProjectDetail {
  final RemoteProject project;
  final Map<String, dynamic> manifestJson;
  final Map<String, dynamic> lyricsJson;

  const RemoteProjectDetail({
    required this.project,
    required this.manifestJson,
    required this.lyricsJson,
  });
}

/// One remote KTV recording take: its transferable files by name.
class RemoteProjectTake {
  final String name;
  final List<RemoteProjectTakeFile> files;

  const RemoteProjectTake({required this.name, required this.files});

  factory RemoteProjectTake.fromJson(Map<String, dynamic> json) {
    final rawFiles = json['files'];
    return RemoteProjectTake(
      name: json['name'] as String? ?? '',
      files: [
        if (rawFiles is List)
          for (final item in rawFiles)
            if (item is Map)
              RemoteProjectTakeFile.fromJson(item.cast<String, dynamic>()),
      ],
    );
  }
}

class RemoteProjectTakeFile {
  final String name;
  final String format;
  final int byteLength;

  const RemoteProjectTakeFile({
    required this.name,
    required this.format,
    required this.byteLength,
  });

  factory RemoteProjectTakeFile.fromJson(Map<String, dynamic> json) {
    return RemoteProjectTakeFile(
      name: json['name'] as String? ?? '',
      format: json['format'] as String? ?? '',
      byteLength: (json['byteLength'] as num?)?.toInt() ?? 0,
    );
  }
}
