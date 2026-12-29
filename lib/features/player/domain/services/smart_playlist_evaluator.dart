import 'dart:math' as math;

import '../models/local_media_library_entry.dart';
import '../models/smart_playlist_models.dart';
import 'listening_analytics_engine.dart';

class SmartPlaylistEvaluationResult {
  final SmartPlaylistDefinition definition;
  final List<LocalMediaLibraryEntry> matches;
  final int totalEvaluated;
  final int totalMatchedBeforeLimit;

  SmartPlaylistEvaluationResult({
    required this.definition,
    required List<LocalMediaLibraryEntry> matches,
    required this.totalEvaluated,
    required this.totalMatchedBeforeLimit,
  }) : matches = List<LocalMediaLibraryEntry>.unmodifiable(matches);
}

/// Evaluates nested [SmartPlaylistDefinition] rule trees against the local
/// media library and optional listening statistics.
///
/// Safety guarantees:
/// - Hard nesting depth cap ([maxNestingDepth]) prevents pathological recursion.
/// - Malformed user regular expressions degrade safely to non-match (`false`)
///   rather than crashing playlist evaluation.
/// - Deterministic seeded shuffle for reproducible random playlists.
class SmartPlaylistEvaluator {
  static const int maxNestingDepth = 5;
  static const Set<String> losslessFormats = <String>{
    'flac',
    'wav',
    'alac',
    'aiff',
    'aif',
    'ape',
    'wv',
    'dsf',
    'dff',
  };

  final DateTime Function() clock;

  SmartPlaylistEvaluator({DateTime Function()? clock})
    : clock = clock ?? _defaultUtcClock;

  static DateTime _defaultUtcClock() => DateTime.now().toUtc();

  static bool isLosslessFormat(String format) {
    final normalized = format.trim().toLowerCase().replaceFirst('.', '');
    return losslessFormats.contains(normalized);
  }

  SmartPlaylistEvaluationResult evaluate({
    required SmartPlaylistDefinition definition,
    required List<LocalMediaLibraryEntry> entries,
    Map<String, TrackListeningStats> statsByPath =
        const <String, TrackListeningStats>{},
    int? randomSeed,
  }) {
    final now = clock();
    final matched = <LocalMediaLibraryEntry>[];

    for (final entry in entries) {
      final stats = statsByPath[entry.sourcePath];
      if (_matchesGroup(
        group: definition.rootGroup,
        entry: entry,
        stats: stats,
        now: now,
        depth: 0,
      )) {
        matched.add(entry);
      }
    }

    final totalMatchedBeforeLimit = matched.length;
    _sortMatches(
      matches: matched,
      sortBy: definition.sortBy,
      descending: definition.descending,
      statsByPath: statsByPath,
      randomSeed: randomSeed ?? now.day + now.month * 31 + now.year * 372,
    );

    final limit = definition.limit;
    final limited = (limit != null && limit >= 0 && matched.length > limit)
        ? matched.sublist(0, limit)
        : matched;

    return SmartPlaylistEvaluationResult(
      definition: definition,
      matches: limited,
      totalEvaluated: entries.length,
      totalMatchedBeforeLimit: totalMatchedBeforeLimit,
    );
  }

  bool _matchesGroup({
    required SmartPlaylistRuleGroup group,
    required LocalMediaLibraryEntry entry,
    required TrackListeningStats? stats,
    required DateTime now,
    required int depth,
  }) {
    if (depth > maxNestingDepth) {
      return false;
    }
    if (group.isEmpty) {
      return true;
    }

    final results = <bool>[
      for (final cond in group.conditions)
        _matchesCondition(cond, entry, stats, now),
      for (final sub in group.subgroups)
        _matchesGroup(
          group: sub,
          entry: entry,
          stats: stats,
          now: now,
          depth: depth + 1,
        ),
    ];

    return switch (group.combinator) {
      SmartPlaylistCombinator.all => results.every((r) => r),
      SmartPlaylistCombinator.any => results.any((r) => r),
      SmartPlaylistCombinator.none => results.every((r) => !r),
    };
  }

  bool _matchesCondition(
    SmartPlaylistCondition condition,
    LocalMediaLibraryEntry entry,
    TrackListeningStats? stats,
    DateTime now,
  ) {
    switch (condition.field) {
      case SmartPlaylistField.title:
        return _evalString(entry.embeddedTitle ?? '', condition);
      case SmartPlaylistField.artist:
        return _evalString(entry.embeddedArtist ?? '', condition);
      case SmartPlaylistField.album:
        return _evalString(entry.embeddedAlbum ?? '', condition);
      case SmartPlaylistField.genre:
        return _evalStringList(entry.embeddedGenres, condition);
      case SmartPlaylistField.format:
        return _evalString(
          entry.format.trim().toLowerCase().replaceFirst('.', ''),
          condition,
        );
      case SmartPlaylistField.sourcePath:
        return _evalString(entry.sourcePath, condition);
      case SmartPlaylistField.year:
        return _evalNumber(entry.embeddedYear, condition);
      case SmartPlaylistField.durationSeconds:
        final ms = entry.durationMs;
        return _evalNumber(ms == null ? null : ms / 1000.0, condition);
      case SmartPlaylistField.fileSizeBytes:
        return _evalNumber(entry.sourceSizeBytes, condition);
      case SmartPlaylistField.playCount:
        return _evalNumber(stats?.playCount ?? 0, condition);
      case SmartPlaylistField.skipCount:
        return _evalNumber(stats?.skipCount ?? 0, condition);
      case SmartPlaylistField.daysSinceAdded:
        final days = now.difference(entry.addedAt.toUtc()).inHours / 24.0;
        return _evalNumber(days < 0 ? 0.0 : days, condition);
      case SmartPlaylistField.daysSinceLastPlayed:
        final lastPlayed = stats?.lastPlayedAt;
        if (lastPlayed == null) {
          return condition.operator == SmartPlaylistOperator.isEmpty;
        }
        final days = now.difference(lastPlayed.toUtc()).inHours / 24.0;
        return _evalNumber(days < 0 ? 0.0 : days, condition);
      case SmartPlaylistField.isLossless:
        return _evalBool(isLosslessFormat(entry.format), condition);
      case SmartPlaylistField.hasArtwork:
        return _evalBool(
          entry.embeddedArtworkPath?.trim().isNotEmpty == true,
          condition,
        );
      case SmartPlaylistField.isMissing:
        return _evalBool(entry.isMissing, condition);
    }
  }

  bool _evalBool(bool actual, SmartPlaylistCondition condition) {
    return switch (condition.operator) {
      SmartPlaylistOperator.isTrue => actual,
      SmartPlaylistOperator.isFalse => !actual,
      SmartPlaylistOperator.equals =>
        actual == (condition.stringValue?.toLowerCase() == 'true'),
      _ => false,
    };
  }

  bool _evalNumber(num? actual, SmartPlaylistCondition condition) {
    if (condition.operator == SmartPlaylistOperator.isEmpty) {
      return actual == null;
    }
    if (condition.operator == SmartPlaylistOperator.isNotEmpty) {
      return actual != null;
    }
    final target = condition.numberValue;
    if (actual == null || target == null) return false;
    return switch (condition.operator) {
      SmartPlaylistOperator.equals => actual == target,
      SmartPlaylistOperator.notEquals => actual != target,
      SmartPlaylistOperator.greaterThan => actual > target,
      SmartPlaylistOperator.greaterOrEqual => actual >= target,
      SmartPlaylistOperator.lessThan => actual < target,
      SmartPlaylistOperator.lessOrEqual => actual <= target,
      _ => false,
    };
  }

  bool _evalStringList(List<String> values, SmartPlaylistCondition condition) {
    final cleaned = values
        .map((v) => v.trim())
        .where((v) => v.isNotEmpty)
        .toList(growable: false);
    if (condition.operator == SmartPlaylistOperator.isEmpty) {
      return cleaned.isEmpty;
    }
    if (condition.operator == SmartPlaylistOperator.isNotEmpty) {
      return cleaned.isNotEmpty;
    }
    if (condition.operator == SmartPlaylistOperator.notContains ||
        condition.operator == SmartPlaylistOperator.notEquals) {
      return cleaned.every((v) => _evalString(v, condition));
    }
    return cleaned.any((v) => _evalString(v, condition));
  }

  bool _evalString(String rawActual, SmartPlaylistCondition condition) {
    final actual = rawActual.trim();
    if (condition.operator == SmartPlaylistOperator.isEmpty) {
      return actual.isEmpty;
    }
    if (condition.operator == SmartPlaylistOperator.isNotEmpty) {
      return actual.isNotEmpty;
    }

    final lowerActual = actual.toLowerCase();
    final lowerTarget = (condition.stringValue ?? '').trim().toLowerCase();

    switch (condition.operator) {
      case SmartPlaylistOperator.equals:
        return lowerActual == lowerTarget;
      case SmartPlaylistOperator.notEquals:
        return lowerActual != lowerTarget;
      case SmartPlaylistOperator.contains:
        return lowerTarget.isNotEmpty && lowerActual.contains(lowerTarget);
      case SmartPlaylistOperator.notContains:
        return lowerTarget.isEmpty || !lowerActual.contains(lowerTarget);
      case SmartPlaylistOperator.startsWith:
        return lowerTarget.isNotEmpty && lowerActual.startsWith(lowerTarget);
      case SmartPlaylistOperator.inList:
        return condition.listValues
            .map((e) => e.trim().toLowerCase())
            .contains(lowerActual);
      case SmartPlaylistOperator.matchesRegex:
        final pattern = condition.stringValue;
        if (pattern == null || pattern.isEmpty) return false;
        try {
          return RegExp(pattern, caseSensitive: false).hasMatch(actual);
        } on FormatException {
          return false;
        }
      default:
        return false;
    }
  }

  void _sortMatches({
    required List<LocalMediaLibraryEntry> matches,
    required SmartPlaylistSortField sortBy,
    required bool descending,
    required Map<String, TrackListeningStats> statsByPath,
    required int randomSeed,
  }) {
    if (sortBy == SmartPlaylistSortField.randomSeeded) {
      matches.sort((a, b) => a.sourcePath.compareTo(b.sourcePath));
      final rng = math.Random(randomSeed);
      for (var i = matches.length - 1; i > 0; i--) {
        final j = rng.nextInt(i + 1);
        final tmp = matches[i];
        matches[i] = matches[j];
        matches[j] = tmp;
      }
      return;
    }

    int compare(LocalMediaLibraryEntry a, LocalMediaLibraryEntry b) {
      int result;
      switch (sortBy) {
        case SmartPlaylistSortField.addedAt:
          result = a.addedAt.compareTo(b.addedAt);
        case SmartPlaylistSortField.lastPlayedAt:
          final la =
              statsByPath[a.sourcePath]?.lastPlayedAt ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
          final lb =
              statsByPath[b.sourcePath]?.lastPlayedAt ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
          result = la.compareTo(lb);
        case SmartPlaylistSortField.playCount:
          final pa = statsByPath[a.sourcePath]?.playCount ?? 0;
          final pb = statsByPath[b.sourcePath]?.playCount ?? 0;
          result = pa.compareTo(pb);
        case SmartPlaylistSortField.title:
          result = (a.embeddedTitle ?? a.sourcePath).toLowerCase().compareTo(
            (b.embeddedTitle ?? b.sourcePath).toLowerCase(),
          );
        case SmartPlaylistSortField.artist:
          result = (a.embeddedArtist ?? '').toLowerCase().compareTo(
            (b.embeddedArtist ?? '').toLowerCase(),
          );
        case SmartPlaylistSortField.year:
          result = (a.embeddedYear ?? 0).compareTo(b.embeddedYear ?? 0);
        case SmartPlaylistSortField.durationMs:
          result = (a.durationMs ?? 0).compareTo(b.durationMs ?? 0);
        case SmartPlaylistSortField.fileSizeBytes:
          result = (a.sourceSizeBytes ?? 0).compareTo(b.sourceSizeBytes ?? 0);
        case SmartPlaylistSortField.randomSeeded:
          result = 0;
      }
      if (result == 0) {
        return a.sourcePath.compareTo(b.sourcePath);
      }
      return descending ? -result : result;
    }

    matches.sort(compare);
  }
}
