import 'dart:math' as math;

import '../models/smart_playlist_models.dart';
import 'smart_playlist_evaluator.dart';

/// A single local listening session recorded when a track finishes or is
/// skipped. Pure Dart domain value object for offline-first analytics.
class PlaySessionEvent {
  final String sourcePath;
  final String title;
  final String artist;
  final String album;
  final List<String> genres;
  final String format;
  final DateTime playedAt;
  final int playedMs;
  final int durationMs;

  PlaySessionEvent({
    required this.sourcePath,
    required this.title,
    this.artist = '',
    this.album = '',
    List<String> genres = const <String>[],
    this.format = '',
    required this.playedAt,
    required this.playedMs,
    required this.durationMs,
  }) : genres = List<String>.unmodifiable(genres);

  double get completionRatio {
    if (durationMs <= 0) return playedMs >= 30000 ? 1.0 : 0.0;
    return (playedMs / durationMs).clamp(0.0, 1.0);
  }

  bool get countsAsFullPlay => completionRatio >= 0.6 || playedMs >= 30000;

  bool get countsAsSkip => !countsAsFullPlay && completionRatio < 0.2;

  Map<String, Object?> toJson() => <String, Object?>{
    'sourcePath': sourcePath,
    'title': title,
    'artist': artist,
    'album': album,
    'genres': genres,
    'format': format,
    'playedAt': playedAt.toUtc().toIso8601String(),
    'playedMs': playedMs,
    'durationMs': durationMs,
  };

  factory PlaySessionEvent.fromJson(Map<String, Object?> json) {
    final rawGenres = json['genres'];
    return PlaySessionEvent(
      sourcePath: '${json['sourcePath'] ?? ''}',
      title: '${json['title'] ?? ''}',
      artist: '${json['artist'] ?? ''}',
      album: '${json['album'] ?? ''}',
      genres: rawGenres is List
          ? rawGenres.whereType<String>().toList(growable: false)
          : const <String>[],
      format: '${json['format'] ?? ''}',
      playedAt:
          DateTime.tryParse('${json['playedAt'] ?? ''}')?.toUtc() ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      playedMs: (json['playedMs'] as num?)?.toInt() ?? 0,
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class TrackListeningStats {
  final String sourcePath;
  final String title;
  final String artist;
  final int playCount;
  final int skipCount;
  final int totalPlayedMs;
  final DateTime? lastPlayedAt;

  const TrackListeningStats({
    required this.sourcePath,
    required this.title,
    required this.artist,
    required this.playCount,
    required this.skipCount,
    required this.totalPlayedMs,
    required this.lastPlayedAt,
  });
}

class ArtistListeningSummary {
  final String artist;
  final int playCount;
  final int totalPlayedMs;
  final int distinctTracks;

  const ArtistListeningSummary({
    required this.artist,
    required this.playCount,
    required this.totalPlayedMs,
    required this.distinctTracks,
  });
}

class GenreListeningSummary {
  final String genre;
  final int playCount;
  final int totalPlayedMs;

  const GenreListeningSummary({
    required this.genre,
    required this.playCount,
    required this.totalPlayedMs,
  });
}

class ListeningAnalyticsReport {
  final int totalSessions;
  final int totalFullPlays;
  final int totalSkips;
  final int totalPlayedMs;
  final int distinctTracksPlayed;
  final int distinctArtistsPlayed;
  final int currentStreakDays;
  final int longestStreakDays;
  final double losslessPlayShare;
  final double artistDiversityIndex;
  final List<int> hourlyDistribution;
  final Map<String, TrackListeningStats> statsByPath;
  final List<TrackListeningStats> topTracks;
  final List<ArtistListeningSummary> topArtists;
  final List<GenreListeningSummary> topGenres;

  ListeningAnalyticsReport({
    required this.totalSessions,
    required this.totalFullPlays,
    required this.totalSkips,
    required this.totalPlayedMs,
    required this.distinctTracksPlayed,
    required this.distinctArtistsPlayed,
    required this.currentStreakDays,
    required this.longestStreakDays,
    required this.losslessPlayShare,
    required this.artistDiversityIndex,
    required List<int> hourlyDistribution,
    required Map<String, TrackListeningStats> statsByPath,
    required List<TrackListeningStats> topTracks,
    required List<ArtistListeningSummary> topArtists,
    required List<GenreListeningSummary> topGenres,
  }) : hourlyDistribution = List<int>.unmodifiable(hourlyDistribution),
       statsByPath = Map<String, TrackListeningStats>.unmodifiable(statsByPath),
       topTracks = List<TrackListeningStats>.unmodifiable(topTracks),
       topArtists = List<ArtistListeningSummary>.unmodifiable(topArtists),
       topGenres = List<GenreListeningSummary>.unmodifiable(topGenres);

  double get totalListeningHours => totalPlayedMs / 3600000.0;
}

abstract class SmartPlaylistStore {
  Future<List<SmartPlaylistDefinition>> loadCustomPlaylists();

  Future<void> saveCustomPlaylist(SmartPlaylistDefinition playlist);

  Future<void> deleteCustomPlaylist(String id);
}

abstract class ListeningHistoryStore {
  Future<List<PlaySessionEvent>> loadEvents({DateTime? since});

  Future<void> recordEvent(PlaySessionEvent event);

  Future<void> clearHistory();
}

/// Offline-first listening analytics engine computing play counts, skip rates,
/// listening streaks, 24-hour distribution, lossless share, and normalized
/// Shannon entropy artist diversity (0.0 – 1.0).
class ListeningAnalyticsEngine {
  final DateTime Function() clock;

  ListeningAnalyticsEngine({DateTime Function()? clock})
    : clock = clock ?? _defaultUtcClock;

  static DateTime _defaultUtcClock() => DateTime.now().toUtc();

  ListeningAnalyticsReport analyze(
    List<PlaySessionEvent> events, {
    int topLimit = 10,
  }) {
    if (events.isEmpty) {
      return ListeningAnalyticsReport(
        totalSessions: 0,
        totalFullPlays: 0,
        totalSkips: 0,
        totalPlayedMs: 0,
        distinctTracksPlayed: 0,
        distinctArtistsPlayed: 0,
        currentStreakDays: 0,
        longestStreakDays: 0,
        losslessPlayShare: 0.0,
        artistDiversityIndex: 0.0,
        hourlyDistribution: List<int>.filled(24, 0),
        statsByPath: const <String, TrackListeningStats>{},
        topTracks: const <TrackListeningStats>[],
        topArtists: const <ArtistListeningSummary>[],
        topGenres: const <GenreListeningSummary>[],
      );
    }

    var totalFullPlays = 0;
    var totalSkips = 0;
    var totalPlayedMs = 0;
    var losslessPlays = 0;
    final hourly = List<int>.filled(24, 0);
    final activeDays = <DateTime>{};

    final trackAgg = <String, _MutableTrackAgg>{};
    final artistAgg = <String, _MutableArtistAgg>{};
    final genreAgg = <String, _MutableGenreAgg>{};

    for (final e in events) {
      final clampedPlayedMs = e.playedMs < 0 ? 0 : e.playedMs;
      totalPlayedMs += clampedPlayedMs;
      final fullPlay = e.countsAsFullPlay;
      final skip = e.countsAsSkip;
      if (fullPlay) {
        totalFullPlays++;
        if (SmartPlaylistEvaluator.isLosslessFormat(e.format)) {
          losslessPlays++;
        }
        final utcTime = e.playedAt.toUtc();
        hourly[utcTime.hour]++;
        activeDays.add(DateTime.utc(utcTime.year, utcTime.month, utcTime.day));
      } else if (skip) {
        totalSkips++;
      }

      final t = trackAgg.putIfAbsent(
        e.sourcePath,
        () => _MutableTrackAgg(
          sourcePath: e.sourcePath,
          title: e.title,
          artist: e.artist,
        ),
      );
      if (fullPlay) t.playCount++;
      if (skip) t.skipCount++;
      t.totalPlayedMs += clampedPlayedMs;
      if (t.lastPlayedAt == null || e.playedAt.isAfter(t.lastPlayedAt!)) {
        t.lastPlayedAt = e.playedAt.toUtc();
      }

      final artistName = e.artist.trim();
      if (artistName.isNotEmpty && fullPlay) {
        final a = artistAgg.putIfAbsent(
          artistName,
          () => _MutableArtistAgg(artist: artistName),
        );
        a.playCount++;
        a.totalPlayedMs += clampedPlayedMs;
        a.tracks.add(e.sourcePath);
      }

      if (fullPlay) {
        for (final rawGenre in e.genres) {
          final genre = rawGenre.trim();
          if (genre.isEmpty) continue;
          final g = genreAgg.putIfAbsent(
            genre,
            () => _MutableGenreAgg(genre: genre),
          );
          g.playCount++;
          g.totalPlayedMs += clampedPlayedMs;
        }
      }
    }

    final statsByPath = <String, TrackListeningStats>{
      for (final kv in trackAgg.entries)
        kv.key: TrackListeningStats(
          sourcePath: kv.value.sourcePath,
          title: kv.value.title,
          artist: kv.value.artist,
          playCount: kv.value.playCount,
          skipCount: kv.value.skipCount,
          totalPlayedMs: kv.value.totalPlayedMs,
          lastPlayedAt: kv.value.lastPlayedAt,
        ),
    };

    final topTracks = statsByPath.values.where((t) => t.playCount > 0).toList()
      ..sort((a, b) {
        final c = b.playCount.compareTo(a.playCount);
        if (c != 0) return c;
        return b.totalPlayedMs.compareTo(a.totalPlayedMs);
      });

    final topArtists =
        artistAgg.values
            .map(
              (a) => ArtistListeningSummary(
                artist: a.artist,
                playCount: a.playCount,
                totalPlayedMs: a.totalPlayedMs,
                distinctTracks: a.tracks.length,
              ),
            )
            .toList()
          ..sort((a, b) {
            final c = b.playCount.compareTo(a.playCount);
            if (c != 0) return c;
            return b.totalPlayedMs.compareTo(a.totalPlayedMs);
          });

    final topGenres =
        genreAgg.values
            .map(
              (g) => GenreListeningSummary(
                genre: g.genre,
                playCount: g.playCount,
                totalPlayedMs: g.totalPlayedMs,
              ),
            )
            .toList()
          ..sort((a, b) {
            final c = b.playCount.compareTo(a.playCount);
            if (c != 0) return c;
            return b.totalPlayedMs.compareTo(a.totalPlayedMs);
          });

    final streaks = _computeStreaks(activeDays, clock().toUtc());
    final diversity = _computeNormalizedShannonEntropy(
      topArtists.map((a) => a.playCount).toList(growable: false),
    );

    return ListeningAnalyticsReport(
      totalSessions: events.length,
      totalFullPlays: totalFullPlays,
      totalSkips: totalSkips,
      totalPlayedMs: totalPlayedMs,
      distinctTracksPlayed: statsByPath.values
          .where((t) => t.playCount > 0)
          .length,
      distinctArtistsPlayed: topArtists.length,
      currentStreakDays: streaks.$1,
      longestStreakDays: streaks.$2,
      losslessPlayShare: totalFullPlays == 0
          ? 0.0
          : losslessPlays / totalFullPlays,
      artistDiversityIndex: diversity,
      hourlyDistribution: hourly,
      statsByPath: statsByPath,
      topTracks: topTracks.take(topLimit).toList(growable: false),
      topArtists: topArtists.take(topLimit).toList(growable: false),
      topGenres: topGenres.take(topLimit).toList(growable: false),
    );
  }

  static (int current, int longest) _computeStreaks(
    Set<DateTime> activeDays,
    DateTime nowUtc,
  ) {
    if (activeDays.isEmpty) return (0, 0);
    final sorted = activeDays.toList()..sort();
    var longest = 1;
    var run = 1;
    for (var i = 1; i < sorted.length; i++) {
      final diffDays = sorted[i].difference(sorted[i - 1]).inDays;
      if (diffDays == 1) {
        run++;
        if (run > longest) longest = run;
      } else if (diffDays > 1) {
        run = 1;
      }
    }

    final today = DateTime.utc(nowUtc.year, nowUtc.month, nowUtc.day);
    final yesterday = today.subtract(const Duration(days: 1));
    var current = 0;
    var cursor = activeDays.contains(today)
        ? today
        : (activeDays.contains(yesterday) ? yesterday : null);
    while (cursor != null && activeDays.contains(cursor)) {
      current++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    return (current, longest);
  }

  static double _computeNormalizedShannonEntropy(List<int> counts) {
    if (counts.length <= 1) return 0.0;
    final total = counts.fold<int>(0, (sum, c) => sum + c);
    if (total <= 0) return 0.0;
    var entropy = 0.0;
    for (final c in counts) {
      if (c <= 0) continue;
      final p = c / total;
      entropy -= p * math.log(p);
    }
    final maxEntropy = math.log(counts.length);
    if (maxEntropy <= 0) return 0.0;
    return (entropy / maxEntropy).clamp(0.0, 1.0);
  }
}

class _MutableTrackAgg {
  final String sourcePath;
  final String title;
  final String artist;
  int playCount = 0;
  int skipCount = 0;
  int totalPlayedMs = 0;
  DateTime? lastPlayedAt;

  _MutableTrackAgg({
    required this.sourcePath,
    required this.title,
    required this.artist,
  });
}

class _MutableArtistAgg {
  final String artist;
  int playCount = 0;
  int totalPlayedMs = 0;
  final Set<String> tracks = <String>{};

  _MutableArtistAgg({required this.artist});
}

class _MutableGenreAgg {
  final String genre;
  int playCount = 0;
  int totalPlayedMs = 0;

  _MutableGenreAgg({required this.genre});
}
