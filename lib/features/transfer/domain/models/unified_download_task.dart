enum UnifiedDownloadStatus {
  pending('等待中'),
  resolving('解析中'),
  downloading('下载中'),
  paused('已暂停'),
  verifying('校验中'),
  completed('已完成'),
  failed('失败'),
  cancelled('已取消');

  final String label;
  const UnifiedDownloadStatus(this.label);

  bool get isTerminal =>
      this == completed || this == failed || this == cancelled;

  bool get isActive =>
      this == pending ||
      this == resolving ||
      this == downloading ||
      this == verifying;

  static UnifiedDownloadStatus fromName(String? raw) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return UnifiedDownloadStatus.pending;
  }
}

enum UnifiedDownloadSourceType {
  internetArchive('Internet Archive'),
  httpDirect('音频直链'),
  cloudShare('网盘公开分享'),
  lanMediaHub('局域网 Media Hub'),
  bitTorrent('BitTorrent 种子'),
  magnet('Magnet 链接'),
  m3uPlaylist('M3U 播放列表');

  final String label;
  const UnifiedDownloadSourceType(this.label);

  static UnifiedDownloadSourceType fromName(String? raw) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return UnifiedDownloadSourceType.httpDirect;
  }
}

class UnifiedDownloadRequest {
  final String resourceName;
  final String sourceLabel;
  final UnifiedDownloadSourceType sourceType;
  final Uri? sourceUri;
  final String destinationPath;
  final int? totalBytes;
  final String? dedupKey;
  final Map<String, String> headers;
  final bool supportsResume;
  final String? torrentInfoHash;
  final List<int> selectedFileIndices;

  const UnifiedDownloadRequest({
    required this.resourceName,
    required this.sourceLabel,
    required this.sourceType,
    required this.destinationPath,
    this.sourceUri,
    this.totalBytes,
    this.dedupKey,
    this.headers = const <String, String>{},
    this.supportsResume = true,
    this.torrentInfoHash,
    this.selectedFileIndices = const <int>[],
  });

  String get effectiveDedupKey {
    if (dedupKey != null && dedupKey!.trim().isNotEmpty) {
      return dedupKey!.trim().toLowerCase();
    }
    if (torrentInfoHash != null && torrentInfoHash!.trim().isNotEmpty) {
      return 'bt:${torrentInfoHash!.trim().toLowerCase()}';
    }
    if (sourceUri != null) {
      return '${sourceType.name}:${sourceUri.toString().toLowerCase()}';
    }
    return 'dest:${destinationPath.replaceAll('\\', '/').toLowerCase()}';
  }
}

class UnifiedDownloadTask {
  final String id;
  final String dedupKey;
  final String resourceName;
  final String sourceLabel;
  final UnifiedDownloadSourceType sourceType;
  final Uri? sourceUri;
  final String destinationPath;
  final int? totalBytes;
  final int downloadedBytes;
  final double speedBytesPerSec;
  final int? etaSeconds;
  final UnifiedDownloadStatus status;
  final String? errorMessage;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool supportsResume;
  final bool canPause;
  final bool canResume;
  final String? torrentInfoHash;
  final List<int> selectedFileIndices;

  const UnifiedDownloadTask({
    required this.id,
    required this.dedupKey,
    required this.resourceName,
    required this.sourceLabel,
    required this.sourceType,
    required this.destinationPath,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.sourceUri,
    this.totalBytes,
    this.downloadedBytes = 0,
    this.speedBytesPerSec = 0,
    this.etaSeconds,
    this.errorMessage,
    this.supportsResume = true,
    this.canPause = true,
    this.canResume = true,
    this.torrentInfoHash,
    this.selectedFileIndices = const <int>[],
  });

  double? get progress {
    if (status == UnifiedDownloadStatus.completed) return 1.0;
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    return (downloadedBytes / total).clamp(0.0, 1.0).toDouble();
  }

  Duration? get etaDuration => etaSeconds != null && etaSeconds! >= 0
      ? Duration(seconds: etaSeconds!)
      : null;

  UnifiedDownloadTask copyWith({
    int? totalBytes,
    int? downloadedBytes,
    double? speedBytesPerSec,
    int? etaSeconds,
    bool clearEta = false,
    UnifiedDownloadStatus? status,
    String? errorMessage,
    bool clearError = false,
    DateTime? updatedAt,
    bool? supportsResume,
    bool? canPause,
    bool? canResume,
  }) {
    return UnifiedDownloadTask(
      id: id,
      dedupKey: dedupKey,
      resourceName: resourceName,
      sourceLabel: sourceLabel,
      sourceType: sourceType,
      sourceUri: sourceUri,
      destinationPath: destinationPath,
      totalBytes: totalBytes ?? this.totalBytes,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      speedBytesPerSec: speedBytesPerSec ?? this.speedBytesPerSec,
      etaSeconds: clearEta ? null : (etaSeconds ?? this.etaSeconds),
      status: status ?? this.status,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      supportsResume: supportsResume ?? this.supportsResume,
      canPause: canPause ?? this.canPause,
      canResume: canResume ?? this.canResume,
      torrentInfoHash: torrentInfoHash,
      selectedFileIndices: selectedFileIndices,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'dedupKey': dedupKey,
    'resourceName': resourceName,
    'sourceLabel': sourceLabel,
    'sourceType': sourceType.name,
    if (sourceUri != null) 'sourceUri': sourceUri.toString(),
    'destinationPath': destinationPath,
    if (totalBytes != null) 'totalBytes': totalBytes,
    'downloadedBytes': downloadedBytes,
    'status': status.name,
    if (errorMessage != null) 'errorMessage': errorMessage,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'supportsResume': supportsResume,
    'canPause': canPause,
    'canResume': canResume,
    if (torrentInfoHash != null) 'torrentInfoHash': torrentInfoHash,
    if (selectedFileIndices.isNotEmpty)
      'selectedFileIndices': selectedFileIndices,
  };

  factory UnifiedDownloadTask.fromJson(Map<String, dynamic> json) {
    final uriRaw = json['sourceUri'] as String?;
    return UnifiedDownloadTask(
      id: (json['id'] as String?) ?? '',
      dedupKey: (json['dedupKey'] as String?) ?? '',
      resourceName: (json['resourceName'] as String?) ?? '',
      sourceLabel: (json['sourceLabel'] as String?) ?? '',
      sourceType: UnifiedDownloadSourceType.fromName(
        json['sourceType'] as String?,
      ),
      sourceUri: uriRaw != null ? Uri.tryParse(uriRaw) : null,
      destinationPath: (json['destinationPath'] as String?) ?? '',
      totalBytes: json['totalBytes'] is int ? json['totalBytes'] as int : null,
      downloadedBytes: json['downloadedBytes'] is int
          ? json['downloadedBytes'] as int
          : 0,
      status: UnifiedDownloadStatus.fromName(json['status'] as String?),
      errorMessage: json['errorMessage'] as String?,
      createdAt:
          DateTime.tryParse((json['createdAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      updatedAt:
          DateTime.tryParse((json['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      supportsResume: (json['supportsResume'] as bool?) ?? true,
      canPause: (json['canPause'] as bool?) ?? true,
      canResume: (json['canResume'] as bool?) ?? true,
      torrentInfoHash: json['torrentInfoHash'] as String?,
      selectedFileIndices:
          (json['selectedFileIndices'] as List?)?.whereType<int>().toList(
            growable: false,
          ) ??
          const <int>[],
    );
  }
}
