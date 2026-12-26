/// Unified music resource kinds supported across built-in providers,
/// user-imported links/manifests, local audio, and BitTorrent metadata.
enum MusicResourceKind {
  track('track', '单曲'),
  album('album', '专辑'),
  compilation('compilation', '合辑'),
  liveRecording('live_recording', '现场录音'),
  demo('demo', 'Demo'),
  radioRecording('radio_recording', '广播 / 电台'),
  podcast('podcast', '播客'),
  audioFile('audio_file', '音频文件'),
  userLink('user_link', '用户链接'),
  torrent('torrent', '种子文件'),
  magnet('magnet', 'Magnet 链接'),
  networkShare('network_share', '网络共享');

  final String id;
  final String label;

  const MusicResourceKind(this.id, this.label);

  static MusicResourceKind? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    for (final value in values) {
      if (value.id == raw || value.name == raw) return value;
    }
    return null;
  }
}

/// Curated open-audio discovery presets for niche, independent, experimental,
/// free jazz, tape collage, and live-archive collectors.
enum OpenAudioPreset {
  experimentalNoise(
    id: 'experimental_noise',
    label: '实验噪音',
    queryExpression:
        '(subject:"experimental" OR subject:"noise" OR subject:"harsh noise" OR subject:"industrial" OR subject:"drone")',
  ),
  freeJazz(
    id: 'free_jazz',
    label: '自由爵士',
    queryExpression:
        '(subject:"free jazz" OR subject:"avant-garde jazz" OR subject:"free improvisation" OR subject:"improvisation")',
  ),
  netlabels(
    id: 'netlabels',
    label: '独立网络厂牌',
    queryExpression: 'collection:netlabels',
  ),
  tapeAvantGarde(
    id: 'tape_avant_garde',
    label: '磁带拼贴 / 前卫',
    queryExpression:
        '(subject:"tape music" OR subject:"musique concrete" OR subject:"sound collage" OR subject:"avant-garde")',
  ),
  krautNoWave(
    id: 'kraut_no_wave',
    label: '迷幻 / No Wave',
    queryExpression:
        '(subject:"krautrock" OR subject:"no wave" OR subject:"post-punk" OR subject:"psychedelic")',
  ),
  liveArchive(
    id: 'live_archive',
    label: '现场档案',
    queryExpression: 'collection:etree',
  ),
  radioBroadcasts(
    id: 'radio_broadcasts',
    label: '独立电台 / 广播',
    queryExpression:
        '(collection:radio OR subject:"radio" OR subject:"broadcast" OR subject:"underground radio")',
  ),
  all(id: 'all', label: '全部音频', queryExpression: '');

  final String id;
  final String label;
  final String queryExpression;

  const OpenAudioPreset({
    required this.id,
    required this.label,
    required this.queryExpression,
  });

  static OpenAudioPreset fromId(String? id) {
    if (id == null || id.isEmpty) return OpenAudioPreset.experimentalNoise;
    for (final value in values) {
      if (value.id == id || value.name == id) return value;
    }
    return OpenAudioPreset.experimentalNoise;
  }
}

class MusicResourceSearchQuery {
  final String keyword;
  final String? artist;
  final String? album;
  final String? track;
  final OpenAudioPreset preset;
  final MusicResourceKind? kind;
  final Set<String> providerIds;
  final int page;
  final int pageSize;

  const MusicResourceSearchQuery({
    this.keyword = '',
    this.artist,
    this.album,
    this.track,
    this.preset = OpenAudioPreset.experimentalNoise,
    this.kind,
    this.providerIds = const <String>{},
    this.page = 1,
    this.pageSize = 24,
  });

  bool get hasAdvancedFilters =>
      (artist?.trim().isNotEmpty ?? false) ||
      (album?.trim().isNotEmpty ?? false) ||
      (track?.trim().isNotEmpty ?? false) ||
      kind != null;

  String get displaySummary {
    final parts = <String>[
      if (keyword.trim().isNotEmpty) keyword.trim(),
      if (artist?.trim().isNotEmpty == true) '艺人:${artist!.trim()}',
      if (album?.trim().isNotEmpty == true) '专辑:${album!.trim()}',
      if (track?.trim().isNotEmpty == true) '曲目:${track!.trim()}',
      if (kind != null) kind!.label,
    ];
    if (parts.isEmpty) return preset.label;
    return parts.join(' · ');
  }

  MusicResourceSearchQuery copyWith({
    String? keyword,
    String? artist,
    String? album,
    String? track,
    OpenAudioPreset? preset,
    MusicResourceKind? kind,
    bool clearKind = false,
    Set<String>? providerIds,
    int? page,
    int? pageSize,
  }) {
    return MusicResourceSearchQuery(
      keyword: keyword ?? this.keyword,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      track: track ?? this.track,
      preset: preset ?? this.preset,
      kind: clearKind ? null : (kind ?? this.kind),
      providerIds: providerIds ?? this.providerIds,
      page: page ?? this.page,
      pageSize: pageSize ?? this.pageSize,
    );
  }
}

class MusicProviderIssue {
  final String providerId;
  final String providerName;
  final String message;

  const MusicProviderIssue({
    required this.providerId,
    required this.providerName,
    required this.message,
  });
}

class MusicSearchPage {
  final List<OpenAudioRelease> releases;
  final int page;
  final bool hasMore;
  final List<MusicProviderIssue> providerIssues;

  const MusicSearchPage({
    required this.releases,
    required this.page,
    required this.hasMore,
    this.providerIssues = const <MusicProviderIssue>[],
  });
}

class SavedSearchEntry {
  final String id;
  final String label;
  final String keyword;
  final String? artist;
  final String? album;
  final String? track;
  final String presetId;
  final String? kindId;
  final String? providerId;
  final DateTime createdAt;

  const SavedSearchEntry({
    required this.id,
    required this.label,
    this.keyword = '',
    this.artist,
    this.album,
    this.track,
    this.presetId = 'experimental_noise',
    this.kindId,
    this.providerId,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'label': label,
    'keyword': keyword,
    if (artist != null) 'artist': artist,
    if (album != null) 'album': album,
    if (track != null) 'track': track,
    'presetId': presetId,
    if (kindId != null) 'kindId': kindId,
    if (providerId != null) 'providerId': providerId,
    'createdAt': createdAt.toIso8601String(),
  };

  factory SavedSearchEntry.fromJson(Map<String, dynamic> json) {
    return SavedSearchEntry(
      id: (json['id'] as String?) ?? '',
      label: (json['label'] as String?) ?? '',
      keyword: (json['keyword'] as String?) ?? '',
      artist: json['artist'] as String?,
      album: json['album'] as String?,
      track: json['track'] as String?,
      presetId: (json['presetId'] as String?) ?? 'experimental_noise',
      kindId: json['kindId'] as String?,
      providerId: json['providerId'] as String?,
      createdAt:
          DateTime.tryParse((json['createdAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

class OpenAudioRelease {
  final String id;
  final String title;
  final String? creator;
  final String? year;
  final String? description;
  final int downloads;
  final String? licenseUrl;
  final Uri? artworkUri;
  final String sourceName;
  final String providerId;
  final MusicResourceKind kind;
  final Uri? sourceUrl;
  final Map<String, Object?> extraMetadata;

  const OpenAudioRelease({
    required this.id,
    required this.title,
    this.creator,
    this.year,
    this.description,
    this.downloads = 0,
    this.licenseUrl,
    this.artworkUri,
    this.sourceName = 'Internet Archive',
    this.providerId = 'internet_archive',
    this.kind = MusicResourceKind.album,
    this.sourceUrl,
    this.extraMetadata = const <String, Object?>{},
  });

  String get dedupKey => '$providerId:${id.trim().toLowerCase()}';
}

class OpenAudioTrack {
  final String releaseId;
  final String fileName;
  final String title;
  final String? artist;
  final String? album;
  final String format;
  final int? sizeBytes;
  final Duration? duration;
  final Uri downloadUri;
  final String providerId;
  final MusicResourceKind kind;
  final Uri? sourceUrl;
  final Map<String, Object?> extraMetadata;

  const OpenAudioTrack({
    required this.releaseId,
    required this.fileName,
    required this.title,
    this.artist,
    this.album,
    required this.format,
    this.sizeBytes,
    this.duration,
    required this.downloadUri,
    this.providerId = 'internet_archive',
    this.kind = MusicResourceKind.track,
    this.sourceUrl,
    this.extraMetadata = const <String, Object?>{},
  });

  String get id => '$providerId:$releaseId/$fileName';
}
