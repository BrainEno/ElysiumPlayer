/// Curated open-audio discovery presets for legal, open-licensed archives
/// (such as Internet Archive Netlabels, Experimental, and Free Jazz collections).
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
  all(id: 'all', label: '全部音频', queryExpression: '');

  final String id;
  final String label;
  final String queryExpression;

  const OpenAudioPreset({
    required this.id,
    required this.label,
    required this.queryExpression,
  });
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
  });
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
  });

  String get id => '$releaseId/$fileName';
}
