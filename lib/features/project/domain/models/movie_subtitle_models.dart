/// Domain models for the desktop-only movie/long-video subtitle workflow (#626).
library;

/// Video container extensions supported by the desktop movie subtitle importer.
const List<String> kSupportedMovieVideoExtensions = <String>[
  'mkv',
  'mp4',
  'mov',
  'avi',
  'ts',
  'm4v',
  'webm',
  'mpg',
  'mpeg',
  'flv',
  'wmv',
];

/// Export layout for generated movie subtitle files.
enum MovieSubtitleExportMode {
  /// Chinese (or target language) translation on top, original dialogue below.
  bilingualTranslatedTop,

  /// Original dialogue on top, translation below.
  bilingualOriginalTop,

  /// Translated text only (falls back to original text if untranslated).
  translatedOnly,

  /// Source dialogue only.
  originalOnly,
}

extension MovieSubtitleExportModeX on MovieSubtitleExportMode {
  String get wireValue => switch (this) {
    MovieSubtitleExportMode.bilingualTranslatedTop =>
      'bilingual_translated_top',
    MovieSubtitleExportMode.bilingualOriginalTop => 'bilingual_original_top',
    MovieSubtitleExportMode.translatedOnly => 'translated_only',
    MovieSubtitleExportMode.originalOnly => 'original_only',
  };

  String get displayLabel => switch (this) {
    MovieSubtitleExportMode.bilingualTranslatedTop => '中上外下双语',
    MovieSubtitleExportMode.bilingualOriginalTop => '外上中下双语',
    MovieSubtitleExportMode.translatedOnly => '仅译文（纯中文）',
    MovieSubtitleExportMode.originalOnly => '仅原文',
  };

  String fileSuffix(String targetLanguage) {
    final lang = targetLanguage.trim().isEmpty
        ? 'zh'
        : targetLanguage.trim().toLowerCase();
    return switch (this) {
      MovieSubtitleExportMode.bilingualTranslatedTop => '$lang-bilingual',
      MovieSubtitleExportMode.bilingualOriginalTop => '$lang-bilingual',
      MovieSubtitleExportMode.translatedOnly => lang,
      MovieSubtitleExportMode.originalOnly => 'orig',
    };
  }

  static MovieSubtitleExportMode fromWireValue(String? value) {
    final normalized = value?.trim().toLowerCase();
    return switch (normalized) {
      'bilingual_translated_top' ||
      'bilingual' => MovieSubtitleExportMode.bilingualTranslatedTop,
      'bilingual_original_top' => MovieSubtitleExportMode.bilingualOriginalTop,
      'translated_only' ||
      'translated' ||
      'zh' => MovieSubtitleExportMode.translatedOnly,
      'original_only' || 'original' => MovieSubtitleExportMode.originalOnly,
      _ => MovieSubtitleExportMode.bilingualTranslatedTop,
    };
  }
}

/// One audio stream discovered inside a video container by `ffprobe`.
class VideoAudioTrack {
  const VideoAudioTrack({
    required this.streamIndex,
    required this.audioTrackOrder,
    required this.codecName,
    this.language,
    this.title,
    this.channels,
    this.sampleRate,
    this.duration,
    this.isDefault = false,
  });

  /// Global stream index inside the container (used with `-map 0:<streamIndex>`).
  final int streamIndex;

  /// 0-based order among audio streams (`0:a:0`, `0:a:1`, ...).
  final int audioTrackOrder;

  final String codecName;

  /// Normalized ISO 639-1 language code when known (e.g. `cs`, `fr`, `en`).
  final String? language;

  final String? title;
  final int? channels;
  final int? sampleRate;
  final Duration? duration;
  final bool isDefault;

  String get displayLabel {
    final parts = <String>['音轨 #${audioTrackOrder + 1}'];
    if (language != null && language!.isNotEmpty) {
      parts.add(language!.toUpperCase());
    }
    if (title != null && title!.trim().isNotEmpty) {
      parts.add(title!.trim());
    }
    final tech = <String>[
      if (codecName.isNotEmpty) codecName.toUpperCase(),
      if (channels != null && channels! > 0) '${channels}ch',
      if (sampleRate != null && sampleRate! > 0)
        '${(sampleRate! / 1000).toStringAsFixed(sampleRate! % 1000 == 0 ? 0 : 1)}kHz',
    ];
    if (tech.isNotEmpty) {
      parts.add('(${tech.join(' · ')})');
    }
    if (isDefault) {
      parts.add('[默认]');
    }
    return parts.join(' ');
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'streamIndex': streamIndex,
    'audioTrackOrder': audioTrackOrder,
    'codecName': codecName,
    if (language != null) 'language': language,
    if (title != null) 'title': title,
    if (channels != null) 'channels': channels,
    if (sampleRate != null) 'sampleRate': sampleRate,
    if (duration != null) 'durationMs': duration!.inMilliseconds,
    'isDefault': isDefault,
  };
}

/// Result of probing a movie/video file for duration and audio streams.
class VideoProbeResult {
  const VideoProbeResult({
    required this.videoPath,
    required this.audioTracks,
    this.duration,
    this.formatName,
  });

  final String videoPath;
  final List<VideoAudioTrack> audioTracks;
  final Duration? duration;
  final String? formatName;

  VideoAudioTrack? get preferredTrack {
    if (audioTracks.isEmpty) return null;
    for (final track in audioTracks) {
      if (track.isDefault) return track;
    }
    return audioTracks.first;
  }
}

/// Film metadata and terminology glossary shared across translation batches.
class SubtitleGlossary {
  const SubtitleGlossary({
    this.filmTitle,
    this.director,
    this.year,
    this.terms = const <String, String>{},
    this.styleNotes,
  });

  final String? filmTitle;
  final String? director;
  final String? year;

  /// Source term / character name -> target translation mapping.
  final Map<String, String> terms;

  /// Tone, register, era, or subtitle formatting guidance.
  final String? styleNotes;

  bool get isEmpty =>
      (filmTitle == null || filmTitle!.trim().isEmpty) &&
      (director == null || director!.trim().isEmpty) &&
      (year == null || year!.trim().isEmpty) &&
      terms.isEmpty &&
      (styleNotes == null || styleNotes!.trim().isEmpty);

  SubtitleGlossary copyWith({
    String? filmTitle,
    String? director,
    String? year,
    Map<String, String>? terms,
    String? styleNotes,
  }) {
    return SubtitleGlossary(
      filmTitle: filmTitle ?? this.filmTitle,
      director: director ?? this.director,
      year: year ?? this.year,
      terms: terms ?? this.terms,
      styleNotes: styleNotes ?? this.styleNotes,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (filmTitle != null && filmTitle!.trim().isNotEmpty)
      'filmTitle': filmTitle!.trim(),
    if (director != null && director!.trim().isNotEmpty)
      'director': director!.trim(),
    if (year != null && year!.trim().isNotEmpty) 'year': year!.trim(),
    if (terms.isNotEmpty) 'glossary': terms,
    if (styleNotes != null && styleNotes!.trim().isNotEmpty)
      'styleNotes': styleNotes!.trim(),
  };

  factory SubtitleGlossary.fromJson(Map<String, dynamic> json) {
    final rawTerms = json['glossary'] ?? json['terms'];
    final terms = <String, String>{};
    if (rawTerms is Map) {
      for (final entry in rawTerms.entries) {
        final key = entry.key.toString().trim();
        final value = entry.value?.toString().trim() ?? '';
        if (key.isNotEmpty && value.isNotEmpty) {
          terms[key] = value;
        }
      }
    }
    String? clean(Object? value) {
      final text = value?.toString().trim();
      return text == null || text.isEmpty ? null : text;
    }

    return SubtitleGlossary(
      filmTitle: clean(json['filmTitle']),
      director: clean(json['director']),
      year: clean(json['year']),
      terms: Map<String, String>.unmodifiable(terms),
      styleNotes: clean(json['styleNotes']),
    );
  }
}

/// Typed helper for reading/writing movie-subtitle metadata inside
/// `ProjectManifest.metadata['subtitle']`.
class MovieSubtitleProjectMetadata {
  const MovieSubtitleProjectMetadata({
    this.sourceVideoPath,
    this.audioTrackIndex,
    this.audioTrackLabel,
    this.sourceLanguage,
    this.targetLanguage = 'zh',
    this.glossary = const SubtitleGlossary(),
    this.lastExportPath,
  });

  static const String metadataKey = 'subtitle';
  static const String workflowKindKey = 'workflowKind';
  static const String movieSubtitleWorkflowKind = 'movie_subtitle';

  final String? sourceVideoPath;
  final int? audioTrackIndex;
  final String? audioTrackLabel;
  final String? sourceLanguage;
  final String targetLanguage;
  final SubtitleGlossary glossary;
  final String? lastExportPath;

  static bool isMovieSubtitleProject(Map<String, dynamic> projectMetadata) {
    return projectMetadata[workflowKindKey] == movieSubtitleWorkflowKind ||
        projectMetadata[metadataKey] is Map;
  }

  static MovieSubtitleProjectMetadata fromProjectMetadata(
    Map<String, dynamic> projectMetadata,
  ) {
    final raw = projectMetadata[metadataKey];
    if (raw is! Map) return const MovieSubtitleProjectMetadata();
    final map = Map<String, dynamic>.from(raw);
    String? clean(Object? value) {
      final text = value?.toString().trim();
      return text == null || text.isEmpty ? null : text;
    }

    return MovieSubtitleProjectMetadata(
      sourceVideoPath: clean(map['sourceVideoPath']),
      audioTrackIndex: map['audioTrackIndex'] is int
          ? map['audioTrackIndex'] as int
          : int.tryParse(map['audioTrackIndex']?.toString() ?? ''),
      audioTrackLabel: clean(map['audioTrackLabel']),
      sourceLanguage: clean(map['sourceLanguage']),
      targetLanguage: clean(map['targetLanguage']) ?? 'zh',
      glossary: SubtitleGlossary.fromJson(map),
      lastExportPath: clean(map['lastExportPath']),
    );
  }

  MovieSubtitleProjectMetadata copyWith({
    String? sourceVideoPath,
    int? audioTrackIndex,
    String? audioTrackLabel,
    String? sourceLanguage,
    String? targetLanguage,
    SubtitleGlossary? glossary,
    String? lastExportPath,
  }) {
    return MovieSubtitleProjectMetadata(
      sourceVideoPath: sourceVideoPath ?? this.sourceVideoPath,
      audioTrackIndex: audioTrackIndex ?? this.audioTrackIndex,
      audioTrackLabel: audioTrackLabel ?? this.audioTrackLabel,
      sourceLanguage: sourceLanguage ?? this.sourceLanguage,
      targetLanguage: targetLanguage ?? this.targetLanguage,
      glossary: glossary ?? this.glossary,
      lastExportPath: lastExportPath ?? this.lastExportPath,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (sourceVideoPath != null && sourceVideoPath!.trim().isNotEmpty)
      'sourceVideoPath': sourceVideoPath!.trim(),
    if (audioTrackIndex != null) 'audioTrackIndex': audioTrackIndex,
    if (audioTrackLabel != null && audioTrackLabel!.trim().isNotEmpty)
      'audioTrackLabel': audioTrackLabel!.trim(),
    if (sourceLanguage != null && sourceLanguage!.trim().isNotEmpty)
      'sourceLanguage': sourceLanguage!.trim(),
    'targetLanguage': targetLanguage,
    ...glossary.toJson(),
    if (lastExportPath != null && lastExportPath!.trim().isNotEmpty)
      'lastExportPath': lastExportPath!.trim(),
  };

  Map<String, dynamic> mergeIntoProjectMetadata(Map<String, dynamic> existing) {
    return <String, dynamic>{
      ...existing,
      workflowKindKey: movieSubtitleWorkflowKind,
      metadataKey: toJson(),
    };
  }
}
