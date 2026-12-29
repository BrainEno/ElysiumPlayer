import '../models/local_media_library_entry.dart';
import 'smart_playlist_evaluator.dart';

enum LibraryHealthIssueKind {
  missingFile,
  missingTitle,
  missingArtist,
  missingAlbum,
  missingArtwork,
  missingYear,
  zeroOrInvalidDuration,
  lowBitrateEstimate,
}

class LibraryHealthIssue {
  final LibraryHealthIssueKind kind;
  final String sourcePath;
  final String message;

  const LibraryHealthIssue({
    required this.kind,
    required this.sourcePath,
    required this.message,
  });
}

class DuplicateTrackCluster {
  final String clusterKey;
  final String reason;
  final LocalMediaLibraryEntry recommendedKeep;
  final List<LocalMediaLibraryEntry> entries;

  DuplicateTrackCluster({
    required this.clusterKey,
    required this.reason,
    required this.recommendedKeep,
    required List<LocalMediaLibraryEntry> entries,
  }) : entries = List<LocalMediaLibraryEntry>.unmodifiable(entries);

  int get reclaimableBytes => entries
      .where((e) => e.sourcePath != recommendedKeep.sourcePath)
      .fold<int>(0, (sum, e) => sum + (e.sourceSizeBytes ?? 0));
}

class LibraryHealthReport {
  final int totalTracks;
  final int availableTracks;
  final int losslessTracks;
  final int healthScore;
  final Map<String, int> formatCounts;
  final Map<LibraryHealthIssueKind, int> issueCounts;
  final List<LibraryHealthIssue> issues;
  final List<DuplicateTrackCluster> duplicateClusters;

  LibraryHealthReport({
    required this.totalTracks,
    required this.availableTracks,
    required this.losslessTracks,
    required this.healthScore,
    required Map<String, int> formatCounts,
    required Map<LibraryHealthIssueKind, int> issueCounts,
    required List<LibraryHealthIssue> issues,
    required List<DuplicateTrackCluster> duplicateClusters,
  }) : formatCounts = Map<String, int>.unmodifiable(formatCounts),
       issueCounts = Map<LibraryHealthIssueKind, int>.unmodifiable(issueCounts),
       issues = List<LibraryHealthIssue>.unmodifiable(issues),
       duplicateClusters = List<DuplicateTrackCluster>.unmodifiable(
         duplicateClusters,
       );

  double get losslessRatio =>
      availableTracks == 0 ? 0.0 : losslessTracks / availableTracks;

  int get totalReclaimableDuplicateBytes => duplicateClusters.fold<int>(
    0,
    (sum, cluster) => sum + cluster.reclaimableBytes,
  );
}

/// Audits local music library metadata completeness, file integrity flags,
/// audio quality estimates, and multi-signal duplicate clusters with lossless-
/// first keeper recommendations.
class LibraryHealthAuditor {
  static final RegExp _nonWordPattern = RegExp(
    r'[^\p{L}\p{N}]+',
    unicode: true,
  );

  /// Minimum estimated kbps below which a lossy track is flagged low-bitrate.
  final int lowBitrateThresholdKbps;

  const LibraryHealthAuditor({this.lowBitrateThresholdKbps = 128});

  LibraryHealthReport audit(List<LocalMediaLibraryEntry> entries) {
    if (entries.isEmpty) {
      return LibraryHealthReport(
        totalTracks: 0,
        availableTracks: 0,
        losslessTracks: 0,
        healthScore: 100,
        formatCounts: const <String, int>{},
        issueCounts: const <LibraryHealthIssueKind, int>{},
        issues: const <LibraryHealthIssue>[],
        duplicateClusters: const <DuplicateTrackCluster>[],
      );
    }

    final formatCounts = <String, int>{};
    final issueCounts = <LibraryHealthIssueKind, int>{};
    final issues = <LibraryHealthIssue>[];
    var availableTracks = 0;
    var losslessTracks = 0;

    void recordIssue(
      LibraryHealthIssueKind kind,
      LocalMediaLibraryEntry entry,
      String message,
    ) {
      issueCounts[kind] = (issueCounts[kind] ?? 0) + 1;
      issues.add(
        LibraryHealthIssue(
          kind: kind,
          sourcePath: entry.sourcePath,
          message: message,
        ),
      );
    }

    for (final entry in entries) {
      final fmt = entry.format.trim().toLowerCase().replaceFirst('.', '');
      final normalizedFmt = fmt.isEmpty ? 'unknown' : fmt;
      formatCounts[normalizedFmt] = (formatCounts[normalizedFmt] ?? 0) + 1;

      if (entry.isMissing) {
        recordIssue(LibraryHealthIssueKind.missingFile, entry, '源文件丢失或路径不可达');
        continue;
      }

      availableTracks++;
      final isLossless = SmartPlaylistEvaluator.isLosslessFormat(normalizedFmt);
      if (isLossless) {
        losslessTracks++;
      }

      if (entry.embeddedTitle?.trim().isNotEmpty != true) {
        recordIssue(LibraryHealthIssueKind.missingTitle, entry, '缺少曲目标题标签');
      }
      if (entry.embeddedArtist?.trim().isNotEmpty != true) {
        recordIssue(LibraryHealthIssueKind.missingArtist, entry, '缺少艺人标签');
      }
      if (entry.embeddedAlbum?.trim().isNotEmpty != true) {
        recordIssue(LibraryHealthIssueKind.missingAlbum, entry, '缺少专辑标签');
      }
      if (entry.embeddedArtworkPath?.trim().isNotEmpty != true) {
        recordIssue(LibraryHealthIssueKind.missingArtwork, entry, '缺少内嵌封面');
      }
      if (entry.embeddedYear == null || entry.embeddedYear! < 1900) {
        recordIssue(LibraryHealthIssueKind.missingYear, entry, '缺少有效发行年份');
      }

      final durationMs = entry.durationMs;
      if (durationMs != null && durationMs <= 0) {
        recordIssue(
          LibraryHealthIssueKind.zeroOrInvalidDuration,
          entry,
          '曲目时长异常（≤ 0ms）',
        );
      } else if (!isLossless &&
          durationMs != null &&
          durationMs >= 10000 &&
          entry.sourceSizeBytes != null &&
          entry.sourceSizeBytes! > 0) {
        final estimatedKbps = (entry.sourceSizeBytes! * 8) / durationMs;
        if (estimatedKbps < lowBitrateThresholdKbps) {
          recordIssue(
            LibraryHealthIssueKind.lowBitrateEstimate,
            entry,
            '估算码率偏低（约 ${estimatedKbps.round()} kbps）',
          );
        }
      }
    }

    final duplicateClusters = _detectDuplicates(
      entries.where((e) => !e.isMissing).toList(growable: false),
    );

    final healthScore = _computeHealthScore(
      totalTracks: entries.length,
      issueCounts: issueCounts,
      duplicateExtraTracks: duplicateClusters.fold<int>(
        0,
        (sum, c) => sum + (c.entries.length - 1),
      ),
    );

    return LibraryHealthReport(
      totalTracks: entries.length,
      availableTracks: availableTracks,
      losslessTracks: losslessTracks,
      healthScore: healthScore,
      formatCounts: formatCounts,
      issueCounts: issueCounts,
      issues: issues,
      duplicateClusters: duplicateClusters,
    );
  }

  List<DuplicateTrackCluster> _detectDuplicates(
    List<LocalMediaLibraryEntry> available,
  ) {
    final byMetaKey = <String, List<LocalMediaLibraryEntry>>{};
    final byFingerprint = <String, List<LocalMediaLibraryEntry>>{};

    for (final entry in available) {
      final normArtist = _normalize(entry.embeddedArtist);
      final normTitle = _normalize(entry.embeddedTitle);
      if (normArtist.isNotEmpty && normTitle.isNotEmpty) {
        final metaKey = '$normArtist|$normTitle';
        byMetaKey
            .putIfAbsent(metaKey, () => <LocalMediaLibraryEntry>[])
            .add(entry);
      }

      if (entry.sourceSizeBytes != null &&
          entry.sourceSizeBytes! > 0 &&
          entry.durationMs != null &&
          entry.durationMs! > 0) {
        final fpKey = '${entry.sourceSizeBytes}|${entry.durationMs}';
        byFingerprint
            .putIfAbsent(fpKey, () => <LocalMediaLibraryEntry>[])
            .add(entry);
      }
    }

    final clusters = <DuplicateTrackCluster>[];
    final groupedPaths = <String>{};

    for (final kv in byMetaKey.entries) {
      if (kv.value.length < 2) continue;
      final sorted = _rankKeepOrder(kv.value);
      clusters.add(
        DuplicateTrackCluster(
          clusterKey: 'meta:${kv.key}',
          reason: '艺人 + 曲名标准化完全一致',
          recommendedKeep: sorted.first,
          entries: sorted,
        ),
      );
      groupedPaths.addAll(sorted.map((e) => e.sourcePath));
    }

    for (final kv in byFingerprint.entries) {
      if (kv.value.length < 2) continue;
      final ungrouped = kv.value
          .where((e) => !groupedPaths.contains(e.sourcePath))
          .toList(growable: false);
      if (ungrouped.length < 2) continue;
      final sorted = _rankKeepOrder(ungrouped);
      clusters.add(
        DuplicateTrackCluster(
          clusterKey: 'size_dur:${kv.key}',
          reason: '文件字节数与时长完全一致（疑似重复拷贝）',
          recommendedKeep: sorted.first,
          entries: sorted,
        ),
      );
    }

    clusters.sort((a, b) => b.reclaimableBytes.compareTo(a.reclaimableBytes));
    return clusters;
  }

  List<LocalMediaLibraryEntry> _rankKeepOrder(
    List<LocalMediaLibraryEntry> candidates,
  ) {
    final sorted = List<LocalMediaLibraryEntry>.of(candidates);
    sorted.sort((a, b) {
      final fmtCmp = _formatRank(b.format).compareTo(_formatRank(a.format));
      if (fmtCmp != 0) return fmtCmp;
      final metaCmp = _metadataCompleteness(
        b,
      ).compareTo(_metadataCompleteness(a));
      if (metaCmp != 0) return metaCmp;
      final sizeCmp = (b.sourceSizeBytes ?? 0).compareTo(
        a.sourceSizeBytes ?? 0,
      );
      if (sizeCmp != 0) return sizeCmp;
      return a.addedAt.compareTo(b.addedAt);
    });
    return sorted;
  }

  static int _formatRank(String format) {
    final f = format.trim().toLowerCase().replaceFirst('.', '');
    if (const <String>{'flac', 'wav', 'alac', 'aiff', 'aif'}.contains(f)) {
      return 4;
    }
    if (const <String>{'ape', 'wv', 'dsf', 'dff'}.contains(f)) return 3;
    if (const <String>{'opus', 'ogg', 'm4a', 'aac'}.contains(f)) return 2;
    return 1;
  }

  static int _metadataCompleteness(LocalMediaLibraryEntry e) {
    var score = 0;
    if (e.embeddedTitle?.trim().isNotEmpty == true) score++;
    if (e.embeddedArtist?.trim().isNotEmpty == true) score++;
    if (e.embeddedAlbum?.trim().isNotEmpty == true) score++;
    if (e.embeddedArtworkPath?.trim().isNotEmpty == true) score++;
    if (e.embeddedYear != null && e.embeddedYear! >= 1900) score++;
    if (e.embeddedGenres.isNotEmpty) score++;
    return score;
  }

  static int _computeHealthScore({
    required int totalTracks,
    required Map<LibraryHealthIssueKind, int> issueCounts,
    required int duplicateExtraTracks,
  }) {
    if (totalTracks <= 0) return 100;
    final missingRatio =
        (issueCounts[LibraryHealthIssueKind.missingFile] ?? 0) / totalTracks;
    final coreTagRatio =
        ((issueCounts[LibraryHealthIssueKind.missingTitle] ?? 0) +
            (issueCounts[LibraryHealthIssueKind.missingArtist] ?? 0)) /
        (totalTracks * 2);
    final secondaryTagRatio =
        ((issueCounts[LibraryHealthIssueKind.missingAlbum] ?? 0) +
            (issueCounts[LibraryHealthIssueKind.missingArtwork] ?? 0) +
            (issueCounts[LibraryHealthIssueKind.missingYear] ?? 0)) /
        (totalTracks * 3);
    final qualityRatio =
        ((issueCounts[LibraryHealthIssueKind.zeroOrInvalidDuration] ?? 0) +
            (issueCounts[LibraryHealthIssueKind.lowBitrateEstimate] ?? 0)) /
        totalTracks;
    final duplicateRatio = duplicateExtraTracks / totalTracks;

    final penalty =
        (missingRatio * 35) +
        (coreTagRatio * 25) +
        (secondaryTagRatio * 15) +
        (qualityRatio * 15) +
        (duplicateRatio * 10);
    return (100 - penalty).round().clamp(0, 100);
  }

  static String _normalize(String? value) {
    if (value == null) return '';
    return value.trim().toLowerCase().replaceAll(_nonWordPattern, '');
  }
}
