/// Domain models for watched-folder auto-synchronization (#258).
///
/// Pure Dart value objects with deterministic JSON serialization and
/// normalized path comparison across Windows and POSIX filesystems.
enum LibrarySyncTrigger { appStartup, appResume, manual, folderAdded, periodic }

enum WatchedRootScanStatus {
  synced,
  rootUnavailable,
  skippedDisabled,
  skippedThrottled,
  cancelled,
  failed,
}

class WatchedRootConfig {
  static const List<String> defaultExcludedFolderNames = <String>[
    '.git',
    '.trash',
    '__MACOSX',
    'node_modules',
    '@eaDir',
    r'$RECYCLE.BIN',
    'System Volume Information',
  ];

  final String id;
  final String path;
  final String label;
  final bool enabled;
  final bool includeSubdirectories;
  final int maxDepth;
  final List<String> excludedFolderNames;
  final DateTime addedAt;
  final DateTime? lastSyncedAt;
  final int lastTrackCount;

  WatchedRootConfig({
    required this.id,
    required this.path,
    String? label,
    this.enabled = true,
    this.includeSubdirectories = true,
    this.maxDepth = 16,
    List<String> excludedFolderNames = defaultExcludedFolderNames,
    required this.addedAt,
    this.lastSyncedAt,
    this.lastTrackCount = 0,
  }) : label = (label == null || label.trim().isEmpty)
           ? _deriveLabel(path)
           : label.trim(),
       excludedFolderNames = List<String>.unmodifiable(excludedFolderNames);

  String get normalizedPath => normalizeFolderPath(path);

  WatchedRootConfig copyWith({
    String? id,
    String? path,
    String? label,
    bool? enabled,
    bool? includeSubdirectories,
    int? maxDepth,
    List<String>? excludedFolderNames,
    DateTime? addedAt,
    DateTime? lastSyncedAt,
    bool clearLastSyncedAt = false,
    int? lastTrackCount,
  }) {
    return WatchedRootConfig(
      id: id ?? this.id,
      path: path ?? this.path,
      label: label ?? this.label,
      enabled: enabled ?? this.enabled,
      includeSubdirectories:
          includeSubdirectories ?? this.includeSubdirectories,
      maxDepth: maxDepth ?? this.maxDepth,
      excludedFolderNames: excludedFolderNames ?? this.excludedFolderNames,
      addedAt: addedAt ?? this.addedAt,
      lastSyncedAt: clearLastSyncedAt
          ? null
          : (lastSyncedAt ?? this.lastSyncedAt),
      lastTrackCount: lastTrackCount ?? this.lastTrackCount,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'path': path,
    'label': label,
    'enabled': enabled,
    'includeSubdirectories': includeSubdirectories,
    'maxDepth': maxDepth,
    'excludedFolderNames': excludedFolderNames,
    'addedAt': addedAt.toUtc().toIso8601String(),
    'lastSyncedAt': lastSyncedAt?.toUtc().toIso8601String(),
    'lastTrackCount': lastTrackCount,
  };

  factory WatchedRootConfig.fromJson(Map<String, Object?> json) {
    final rawExcluded = json['excludedFolderNames'];
    final excluded = rawExcluded is List
        ? rawExcluded
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList(growable: false)
        : defaultExcludedFolderNames;
    final rawAddedAt = json['addedAt'];
    final rawLastSyncedAt = json['lastSyncedAt'];
    return WatchedRootConfig(
      id: '${json['id'] ?? ''}',
      path: '${json['path'] ?? ''}',
      label: json['label'] as String?,
      enabled: json['enabled'] as bool? ?? true,
      includeSubdirectories: json['includeSubdirectories'] as bool? ?? true,
      maxDepth: (json['maxDepth'] as num?)?.toInt() ?? 16,
      excludedFolderNames: excluded,
      addedAt: rawAddedAt is String
          ? (DateTime.tryParse(rawAddedAt)?.toUtc() ??
                DateTime.fromMillisecondsSinceEpoch(0, isUtc: true))
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      lastSyncedAt: rawLastSyncedAt is String
          ? DateTime.tryParse(rawLastSyncedAt)?.toUtc()
          : null,
      lastTrackCount: (json['lastTrackCount'] as num?)?.toInt() ?? 0,
    );
  }

  static String normalizeFolderPath(String rawPath) {
    var normalized = rawPath.trim().replaceAll('\\', '/');
    while (normalized.length > 1 && normalized.endsWith('/')) {
      if (normalized.length == 3 && normalized[1] == ':') {
        break;
      }
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  static String _deriveLabel(String rawPath) {
    final normalized = normalizeFolderPath(rawPath);
    if (normalized.isEmpty) return '未命名文件夹';
    final segments = normalized
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (segments.isEmpty) return normalized;
    return segments.last;
  }
}

class WatchedRootSyncPolicy {
  static const Set<String> defaultAudioExtensions = <String>{
    'flac',
    'wav',
    'alac',
    'aiff',
    'aif',
    'ape',
    'wv',
    'mp3',
    'm4a',
    'aac',
    'ogg',
    'opus',
    'wma',
    'dsf',
    'dff',
  };

  final Duration minAutoSyncInterval;
  final bool syncOnStartup;
  final bool syncOnResume;
  final bool protectUnavailableRoots;
  final Duration missingGracePeriod;
  final int maxFilesPerRoot;
  final Set<String> supportedExtensions;

  const WatchedRootSyncPolicy({
    this.minAutoSyncInterval = const Duration(minutes: 5),
    this.syncOnStartup = true,
    this.syncOnResume = true,
    this.protectUnavailableRoots = true,
    this.missingGracePeriod = const Duration(hours: 24),
    this.maxFilesPerRoot = 50000,
    this.supportedExtensions = defaultAudioExtensions,
  });

  WatchedRootSyncPolicy copyWith({
    Duration? minAutoSyncInterval,
    bool? syncOnStartup,
    bool? syncOnResume,
    bool? protectUnavailableRoots,
    Duration? missingGracePeriod,
    int? maxFilesPerRoot,
    Set<String>? supportedExtensions,
  }) {
    return WatchedRootSyncPolicy(
      minAutoSyncInterval: minAutoSyncInterval ?? this.minAutoSyncInterval,
      syncOnStartup: syncOnStartup ?? this.syncOnStartup,
      syncOnResume: syncOnResume ?? this.syncOnResume,
      protectUnavailableRoots:
          protectUnavailableRoots ?? this.protectUnavailableRoots,
      missingGracePeriod: missingGracePeriod ?? this.missingGracePeriod,
      maxFilesPerRoot: maxFilesPerRoot ?? this.maxFilesPerRoot,
      supportedExtensions: supportedExtensions ?? this.supportedExtensions,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'minAutoSyncIntervalSeconds': minAutoSyncInterval.inSeconds,
    'syncOnStartup': syncOnStartup,
    'syncOnResume': syncOnResume,
    'protectUnavailableRoots': protectUnavailableRoots,
    'missingGracePeriodHours': missingGracePeriod.inHours,
    'maxFilesPerRoot': maxFilesPerRoot,
    'supportedExtensions': supportedExtensions.toList()..sort(),
  };

  factory WatchedRootSyncPolicy.fromJson(Map<String, Object?> json) {
    final rawExts = json['supportedExtensions'];
    final exts = rawExts is List
        ? rawExts
              .whereType<String>()
              .map((e) => e.trim().toLowerCase().replaceFirst('.', ''))
              .where((e) => e.isNotEmpty)
              .toSet()
        : defaultAudioExtensions;
    return WatchedRootSyncPolicy(
      minAutoSyncInterval: Duration(
        seconds: (json['minAutoSyncIntervalSeconds'] as num?)?.toInt() ?? 300,
      ),
      syncOnStartup: json['syncOnStartup'] as bool? ?? true,
      syncOnResume: json['syncOnResume'] as bool? ?? true,
      protectUnavailableRoots: json['protectUnavailableRoots'] as bool? ?? true,
      missingGracePeriod: Duration(
        hours: (json['missingGracePeriodHours'] as num?)?.toInt() ?? 24,
      ),
      maxFilesPerRoot: (json['maxFilesPerRoot'] as num?)?.toInt() ?? 50000,
      supportedExtensions: exts.isEmpty ? defaultAudioExtensions : exts,
    );
  }
}

class WatchedFileSnapshot {
  final String path;
  final int sizeBytes;
  final DateTime modifiedAt;

  const WatchedFileSnapshot({
    required this.path,
    required this.sizeBytes,
    required this.modifiedAt,
  });
}

class WatchedRootScanOutcome {
  final String rootId;
  final String rootPath;
  final WatchedRootScanStatus status;
  final int discoveredCount;
  final List<String> addedPaths;
  final List<String> modifiedPaths;
  final List<String> missingPaths;
  final List<String> purgedPaths;
  final int skippedExcludedDirs;
  final int elapsedMs;
  final String? errorMessage;

  WatchedRootScanOutcome({
    required this.rootId,
    required this.rootPath,
    required this.status,
    this.discoveredCount = 0,
    List<String> addedPaths = const <String>[],
    List<String> modifiedPaths = const <String>[],
    List<String> missingPaths = const <String>[],
    List<String> purgedPaths = const <String>[],
    this.skippedExcludedDirs = 0,
    this.elapsedMs = 0,
    this.errorMessage,
  }) : addedPaths = List<String>.unmodifiable(addedPaths),
       modifiedPaths = List<String>.unmodifiable(modifiedPaths),
       missingPaths = List<String>.unmodifiable(missingPaths),
       purgedPaths = List<String>.unmodifiable(purgedPaths);

  Map<String, Object?> toJson() => <String, Object?>{
    'rootId': rootId,
    'rootPath': rootPath,
    'status': status.name,
    'discoveredCount': discoveredCount,
    'addedCount': addedPaths.length,
    'modifiedCount': modifiedPaths.length,
    'missingCount': missingPaths.length,
    'purgedCount': purgedPaths.length,
    'skippedExcludedDirs': skippedExcludedDirs,
    'elapsedMs': elapsedMs,
    'errorMessage': errorMessage,
  };

  factory WatchedRootScanOutcome.fromJson(Map<String, Object?> json) {
    final statusName = '${json['status'] ?? ''}';
    final status = WatchedRootScanStatus.values.firstWhere(
      (v) => v.name == statusName,
      orElse: () => WatchedRootScanStatus.failed,
    );
    return WatchedRootScanOutcome(
      rootId: '${json['rootId'] ?? ''}',
      rootPath: '${json['rootPath'] ?? ''}',
      status: status,
      discoveredCount: (json['discoveredCount'] as num?)?.toInt() ?? 0,
      skippedExcludedDirs: (json['skippedExcludedDirs'] as num?)?.toInt() ?? 0,
      elapsedMs: (json['elapsedMs'] as num?)?.toInt() ?? 0,
      errorMessage: json['errorMessage'] as String?,
    );
  }
}

class LibrarySyncReport {
  final DateTime startedAt;
  final DateTime finishedAt;
  final LibrarySyncTrigger trigger;
  final List<WatchedRootScanOutcome> outcomes;
  final bool cancelled;

  LibrarySyncReport({
    required this.startedAt,
    required this.finishedAt,
    required this.trigger,
    required List<WatchedRootScanOutcome> outcomes,
    this.cancelled = false,
  }) : outcomes = List<WatchedRootScanOutcome>.unmodifiable(outcomes);

  int get totalDiscovered =>
      outcomes.fold<int>(0, (sum, o) => sum + o.discoveredCount);
  int get totalAdded =>
      outcomes.fold<int>(0, (sum, o) => sum + o.addedPaths.length);
  int get totalModified =>
      outcomes.fold<int>(0, (sum, o) => sum + o.modifiedPaths.length);
  int get totalMissing =>
      outcomes.fold<int>(0, (sum, o) => sum + o.missingPaths.length);
  int get totalPurged =>
      outcomes.fold<int>(0, (sum, o) => sum + o.purgedPaths.length);
  List<String> get unavailableRoots => outcomes
      .where((o) => o.status == WatchedRootScanStatus.rootUnavailable)
      .map((o) => o.rootPath)
      .toList(growable: false);

  bool get hasChanges => totalAdded > 0 || totalModified > 0 || totalPurged > 0;

  Map<String, Object?> toJson() => <String, Object?>{
    'startedAt': startedAt.toUtc().toIso8601String(),
    'finishedAt': finishedAt.toUtc().toIso8601String(),
    'trigger': trigger.name,
    'cancelled': cancelled,
    'outcomes': outcomes.map((o) => o.toJson()).toList(growable: false),
  };

  factory LibrarySyncReport.fromJson(Map<String, Object?> json) {
    final triggerName = '${json['trigger'] ?? ''}';
    final trigger = LibrarySyncTrigger.values.firstWhere(
      (v) => v.name == triggerName,
      orElse: () => LibrarySyncTrigger.manual,
    );
    final rawOutcomes = json['outcomes'];
    final outcomes = rawOutcomes is List
        ? rawOutcomes
              .whereType<Map>()
              .map(
                (m) =>
                    WatchedRootScanOutcome.fromJson(m.cast<String, Object?>()),
              )
              .toList(growable: false)
        : const <WatchedRootScanOutcome>[];
    return LibrarySyncReport(
      startedAt:
          DateTime.tryParse('${json['startedAt'] ?? ''}')?.toUtc() ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      finishedAt:
          DateTime.tryParse('${json['finishedAt'] ?? ''}')?.toUtc() ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      trigger: trigger,
      outcomes: outcomes,
      cancelled: json['cancelled'] as bool? ?? false,
    );
  }
}
