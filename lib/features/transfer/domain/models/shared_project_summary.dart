/// Wire model for one KTV project a Media Hub session exposes (Slice F of
/// the Media Hub plan): what the client may download and how big each
/// component is. Deliberately free of local file paths — the desktop's
/// absolute paths never leave the machine (the plan's tracks rule).
class SharedProjectSummary {
  final String id;
  final String name;
  final String? artist;
  final DateTime updatedAt;
  final int lyricLineCount;

  /// Transferable components keyed by kind (see [ProjectShareComponentKind]).
  final Map<String, SharedProjectComponent> components;

  /// KTV recording takes under the project's `recordings/` folder.
  final int takeCount;

  const SharedProjectSummary({
    required this.id,
    required this.name,
    this.artist,
    required this.updatedAt,
    required this.lyricLineCount,
    required this.components,
    this.takeCount = 0,
  });

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      if (artist != null) 'artist': artist,
      'updatedAt': updatedAt.toIso8601String(),
      'lyricLineCount': lyricLineCount,
      'takeCount': takeCount,
      'components': {
        for (final entry in components.entries) entry.key: entry.value.toJson(),
      },
    };
  }

  factory SharedProjectSummary.fromJson(Map<String, dynamic> json) {
    final rawComponents =
        (json['components'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    return SharedProjectSummary(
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
            entry.key: SharedProjectComponent.fromJson(
              (entry.value as Map).cast<String, dynamic>(),
            ),
      },
    );
  }
}

class SharedProjectComponent {
  /// See [ProjectShareComponentKind].
  final String kind;

  /// Lower-case file extension such as `mp3` or `png`.
  final String format;

  final int byteLength;

  const SharedProjectComponent({
    required this.kind,
    required this.format,
    required this.byteLength,
  });

  Map<String, dynamic> toJson() {
    return {'kind': kind, 'format': format, 'byteLength': byteLength};
  }

  factory SharedProjectComponent.fromJson(Map<String, dynamic> json) {
    return SharedProjectComponent(
      kind: json['kind'] as String? ?? '',
      format: json['format'] as String? ?? '',
      byteLength: (json['byteLength'] as num?)?.toInt() ?? 0,
    );
  }
}

/// The transferable pieces of a project package. `lyrics.json` and the
/// manifest travel as their own endpoints; these kinds cover the binary
/// files referenced by the manifest's audio asset.
abstract final class ProjectShareComponentKind {
  static const String original = 'original';
  static const String normalized = 'normalized';
  static const String instrumental = 'instrumental';
  static const String vocals = 'vocals';
  static const String cover = 'cover';

  static const Set<String> all = {
    original,
    normalized,
    instrumental,
    vocals,
    cover,
  };
}
