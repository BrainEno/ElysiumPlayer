class TorrentFileEntry {
  static const Set<String> audioExtensions = <String>{
    'mp3',
    'flac',
    'ogg',
    'opus',
    'wav',
    'm4a',
    'aac',
    'aiff',
    'aif',
    'alac',
    'ape',
    'wv',
    'wma',
  };

  final int index;
  final String path;
  final int sizeBytes;

  const TorrentFileEntry({
    required this.index,
    required this.path,
    required this.sizeBytes,
  });

  String get fileName => path.split('/').last;

  String? get extension {
    final leaf = fileName;
    final dot = leaf.lastIndexOf('.');
    if (dot <= 0 || dot == leaf.length - 1) return null;
    return leaf.substring(dot + 1).toLowerCase();
  }

  bool get isAudio {
    final ext = extension;
    return ext != null && audioExtensions.contains(ext);
  }
}

class MagnetMetadata {
  final String infoHash;
  final bool isV2Hash;
  final String? displayName;
  final List<String> trackers;
  final int? exactLength;
  final List<Uri> webSeeds;
  final String rawUri;

  const MagnetMetadata({
    required this.infoHash,
    this.isV2Hash = false,
    this.displayName,
    this.trackers = const <String>[],
    this.exactLength,
    this.webSeeds = const <Uri>[],
    required this.rawUri,
  });

  String get title =>
      displayName?.trim().isNotEmpty == true ? displayName!.trim() : infoHash;
}

class TorrentMetadata {
  final String infoHash;
  final String name;
  final int totalBytes;
  final int pieceLength;
  final int pieceCount;
  final List<String> trackers;
  final List<Uri> webSeeds;
  final List<TorrentFileEntry> files;
  final String? comment;
  final String? createdBy;
  final DateTime? creationDate;
  final bool isPrivate;
  final String? sourceFilePath;

  const TorrentMetadata({
    required this.infoHash,
    required this.name,
    required this.totalBytes,
    required this.pieceLength,
    required this.pieceCount,
    this.trackers = const <String>[],
    this.webSeeds = const <Uri>[],
    this.files = const <TorrentFileEntry>[],
    this.comment,
    this.createdBy,
    this.creationDate,
    this.isPrivate = false,
    this.sourceFilePath,
  });

  List<TorrentFileEntry> get audioFiles =>
      files.where((f) => f.isAudio).toList(growable: false);

  bool get isMultiFile => files.length > 1;

  String get magnetUri {
    final parts = <String>['xt=urn:btih:$infoHash'];
    if (name.trim().isNotEmpty) {
      parts.add('dn=${Uri.encodeQueryComponent(name.trim())}');
    }
    for (final tracker in trackers) {
      parts.add('tr=${Uri.encodeQueryComponent(tracker)}');
    }
    for (final seed in webSeeds) {
      parts.add('ws=${Uri.encodeQueryComponent(seed.toString())}');
    }
    return 'magnet:?${parts.join('&')}';
  }
}
