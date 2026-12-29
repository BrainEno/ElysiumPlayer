import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/file_smart_playlist_and_history_store.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_library_entry.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/smart_playlist_models.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_library_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/library_health_auditor.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/listening_analytics_engine.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/smart_playlist_evaluator.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/smart_playlist_workbench_sheet.dart';

class _StaticLibraryRepo implements LocalMediaLibraryRepository {
  final List<LocalMediaLibraryEntry> _entries;
  _StaticLibraryRepo(this._entries);

  @override
  Future<List<LocalMediaLibraryEntry>> getAll() async => _entries;
  @override
  Future<LocalMediaLibraryEntry?> getByPath(String sourcePath) async => null;
  @override
  Future<List<LocalMediaLibraryEntry>> addPaths(Iterable<String> paths) async =>
      _entries;
  @override
  Future<List<String>> getRoots() async => const <String>[];
  @override
  Future<void> addRoot(String rootPath) async {}
  @override
  Future<List<LocalMediaLibraryEntry>> refreshAvailability() async => _entries;
  @override
  Future<List<LocalMediaLibraryEntry>> refreshFromRoots(
    Iterable<String> supportedExtensions,
  ) async => _entries;
  @override
  Future<List<LocalMediaLibraryEntry>> refreshMetadata({
    bool force = false,
  }) async => _entries;
  @override
  Future<void> remove(String sourcePath) async {}
  @override
  Future<void> removeMissing() async {}
}

LocalMediaLibraryEntry _entry({
  required String path,
  String format = 'flac',
  DateTime? addedAt,
  bool isMissing = false,
  String? title,
  String? artist,
  String? album,
  String? artwork,
  List<String> genres = const <String>[],
  int? year,
  int? durationMs,
  int? sizeBytes,
}) {
  final ts = addedAt ?? DateTime.utc(2026, 12, 20);
  return LocalMediaLibraryEntry(
    sourcePath: path,
    format: format,
    addedAt: ts,
    lastSeenAt: ts,
    isMissing: isMissing,
    embeddedTitle: title,
    embeddedArtist: artist,
    embeddedAlbum: album,
    embeddedArtworkPath: artwork,
    embeddedGenres: genres,
    embeddedYear: year,
    durationMs: durationMs,
    sourceSizeBytes: sizeBytes,
  );
}

void main() {
  group('SmartPlaylistEvaluator', () {
    final now = DateTime.utc(2026, 12, 29);
    final entries = <LocalMediaLibraryEntry>[
      _entry(
        path: '/music/PSF/rallizes_night.flac',
        format: 'flac',
        addedAt: DateTime.utc(2026, 12, 25),
        title: 'Night of the Assassins',
        artist: 'Les Rallizes Dénudés',
        album: "'77 Live",
        artwork: '/art/77live.jpg',
        genres: const <String>['Psychedelic Rock', 'Noise'],
        year: 1977,
        durationMs: 620000,
        sizeBytes: 68000000,
      ),
      _entry(
        path: '/music/krautrock/can_halleluwah.flac',
        format: 'flac',
        addedAt: DateTime.utc(2026, 10, 1),
        title: 'Halleluwah',
        artist: 'Can',
        album: 'Tago Mago',
        artwork: '/art/tago.jpg',
        genres: const <String>['Krautrock'],
        year: 1971,
        durationMs: 1112000,
        sizeBytes: 120000000,
      ),
      _entry(
        path: '/music/pop/random_mp3.mp3',
        format: 'mp3',
        addedAt: DateTime.utc(2026, 12, 28),
        title: 'Short Clip',
        artist: '',
        album: '',
        genres: const <String>['Pop'],
        year: 2024,
        durationMs: 180000,
        sizeBytes: 1800000,
      ),
      _entry(
        path: '/music/missing/ghost.flac',
        format: 'flac',
        isMissing: true,
        title: 'Ghost',
        artist: 'Wire',
        genres: const <String>['Post-Punk'],
        year: 1978,
      ),
    ];

    test('evaluates all 6 built-in collector presets accurately', () {
      final evaluator = SmartPlaylistEvaluator(clock: () => now);
      final presets = {
        for (final p in SmartPlaylistDefinition.builtInPresets()) p.id: p,
      };
      final stats = <String, TrackListeningStats>{
        '/music/PSF/rallizes_night.flac': TrackListeningStats(
          sourcePath: '/music/PSF/rallizes_night.flac',
          title: 'Night of the Assassins',
          artist: 'Les Rallizes Dénudés',
          playCount: 5,
          skipCount: 0,
          totalPlayedMs: 3100000,
          lastPlayedAt: DateTime.utc(2026, 12, 28),
        ),
      };

      final lossless = evaluator.evaluate(
        definition: presets['preset_lossless_gems']!,
        entries: entries,
        statsByPath: stats,
      );
      expect(lossless.matches.length, 2);

      final underground = evaluator.evaluate(
        definition: presets['preset_underground_and_experimental']!,
        entries: entries,
        statsByPath: stats,
      );
      expect(underground.matches.map((e) => e.embeddedArtist), <String>[
        'Can',
        'Les Rallizes Dénudés',
      ]);

      final epic = evaluator.evaluate(
        definition: presets['preset_epic_long_tracks']!,
        entries: entries,
        statsByPath: stats,
      );
      expect(epic.matches.first.embeddedTitle, 'Halleluwah');
      expect(epic.matches.length, 2);

      final unplayed = evaluator.evaluate(
        definition: presets['preset_unplayed_vault']!,
        entries: entries,
        statsByPath: stats,
        randomSeed: 42,
      );
      expect(
        unplayed.matches.any(
          (e) => e.sourcePath == '/music/PSF/rallizes_night.flac',
        ),
        isFalse,
      );
      expect(unplayed.matches.length, 2);

      final cleanup = evaluator.evaluate(
        definition: presets['preset_needs_metadata_cleanup']!,
        entries: entries,
        statsByPath: stats,
      );
      expect(cleanup.matches.single.sourcePath, '/music/pop/random_mp3.mp3');
    });

    test(
      'handles malformed regex safely and enforces max nesting depth guard',
      () {
        final evaluator = SmartPlaylistEvaluator(clock: () => now);
        final badRegexDef = SmartPlaylistDefinition(
          id: 'bad-regex',
          name: 'Bad Regex',
          createdAt: now,
          updatedAt: now,
          rootGroup: SmartPlaylistRuleGroup(
            conditions: <SmartPlaylistCondition>[
              SmartPlaylistCondition(
                field: SmartPlaylistField.title,
                operator: SmartPlaylistOperator.matchesRegex,
                stringValue: '[unclosed_group(',
              ),
            ],
          ),
        );
        final badRes = evaluator.evaluate(
          definition: badRegexDef,
          entries: entries,
        );
        expect(badRes.matches, isEmpty);

        // Build depth 7 (> maxNestingDepth 5)
        var deepGroup = SmartPlaylistRuleGroup(
          conditions: <SmartPlaylistCondition>[
            SmartPlaylistCondition(
              field: SmartPlaylistField.isLossless,
              operator: SmartPlaylistOperator.isTrue,
            ),
          ],
        );
        for (var i = 0; i < 7; i++) {
          deepGroup = SmartPlaylistRuleGroup(
            subgroups: <SmartPlaylistRuleGroup>[deepGroup],
          );
        }
        final deepRes = evaluator.evaluate(
          definition: SmartPlaylistDefinition(
            id: 'deep',
            name: 'Deep',
            createdAt: now,
            updatedAt: now,
            rootGroup: deepGroup,
          ),
          entries: entries,
        );
        expect(deepRes.matches, isEmpty);
      },
    );
  });

  group('LibraryHealthAuditor', () {
    test(
      'detects metadata gaps, low bitrate, and clusters duplicates keeping lossless copy',
      () {
        final auditor = const LibraryHealthAuditor(
          lowBitrateThresholdKbps: 128,
        );
        final report = auditor.audit(<LocalMediaLibraryEntry>[
          _entry(
            path: '/music/lossless/wire_12xu.flac',
            format: 'flac',
            title: '12XU',
            artist: 'Wire',
            album: 'Pink Flag',
            artwork: '/art/pinkflag.jpg',
            year: 1977,
            durationMs: 115000,
            sizeBytes: 15000000,
          ),
          _entry(
            path: '/music/lossy/wire_12xu.mp3',
            format: 'mp3',
            title: '12XU',
            artist: 'Wire',
            album: 'Pink Flag',
            year: 1977,
            durationMs: 115000,
            sizeBytes: 1400000, // ~97 kbps -> low bitrate
          ),
          _entry(
            path: '/music/missing/lost.flac',
            format: 'flac',
            isMissing: true,
          ),
        ]);

        expect(report.totalTracks, 3);
        expect(report.availableTracks, 2);
        expect(report.losslessTracks, 1);
        expect(report.losslessRatio, closeTo(0.5, 0.001));
        expect(
          report.issueCounts[LibraryHealthIssueKind.lowBitrateEstimate],
          1,
        );
        expect(report.issueCounts[LibraryHealthIssueKind.missingFile], 1);
        expect(report.duplicateClusters.length, 1);
        expect(
          report.duplicateClusters.single.recommendedKeep.sourcePath,
          '/music/lossless/wire_12xu.flac',
        );
        expect(report.totalReclaimableDuplicateBytes, 1400000);
        expect(report.healthScore, inInclusiveRange(0, 100));
      },
    );
  });

  group('ListeningAnalyticsEngine & File Stores', () {
    test(
      'computes streaks, lossless share, skip vs full play, and Shannon artist diversity',
      () {
        final now = DateTime.utc(2026, 12, 29, 20, 0);
        final engine = ListeningAnalyticsEngine(clock: () => now);
        final report = engine.analyze(<PlaySessionEvent>[
          PlaySessionEvent(
            sourcePath: '/a.flac',
            title: 'Night',
            artist: 'Les Rallizes Dénudés',
            genres: const <String>['Noise'],
            format: 'flac',
            playedAt: DateTime.utc(2026, 12, 27, 22, 0),
            playedMs: 300000,
            durationMs: 320000,
          ),
          PlaySessionEvent(
            sourcePath: '/b.flac',
            title: 'Paperhouse',
            artist: 'Can',
            genres: const <String>['Krautrock'],
            format: 'flac',
            playedAt: DateTime.utc(2026, 12, 28, 22, 0),
            playedMs: 350000,
            durationMs: 400000,
          ),
          PlaySessionEvent(
            sourcePath: '/c.mp3',
            title: 'Skip Track',
            artist: 'Other',
            format: 'mp3',
            playedAt: DateTime.utc(2026, 12, 29, 10, 0),
            playedMs: 5000,
            durationMs: 200000, // 2.5% -> skip
          ),
          PlaySessionEvent(
            sourcePath: '/d.flac',
            title: 'Signal',
            artist: 'Phew',
            genres: const <String>['Post-Punk'],
            format: 'flac',
            playedAt: DateTime.utc(2026, 12, 29, 14, 0),
            playedMs: 210000,
            durationMs: 220000,
          ),
        ]);

        expect(report.totalFullPlays, 3);
        expect(report.totalSkips, 1);
        expect(report.currentStreakDays, 3);
        expect(report.longestStreakDays, 3);
        expect(report.losslessPlayShare, closeTo(1.0, 0.001));
        // 3 artists with 1 play each -> uniform distribution -> diversity == 1.0
        expect(report.artistDiversityIndex, closeTo(1.0, 0.001));
        expect(report.hourlyDistribution[22], 2);
        expect(report.hourlyDistribution[14], 1);
      },
    );

    test(
      'FileSmartPlaylistStore & FileListeningHistoryStore persist atomically under concurrency',
      () async {
        final dir = await Directory.systemTemp.createTemp('smart_store_test_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        final playlistStore = FileSmartPlaylistStore(
          File('${dir.path}/smart_playlists.json'),
        );
        final historyStore = FileListeningHistoryStore(
          File('${dir.path}/history.json'),
          maxEvents: 5,
        );

        final now = DateTime.utc(2026, 12, 29);
        await Future.wait(<Future<void>>[
          for (var i = 0; i < 4; i++)
            playlistStore.saveCustomPlaylist(
              SmartPlaylistDefinition(
                id: 'custom_$i',
                name: 'Custom $i',
                rootGroup: SmartPlaylistRuleGroup(),
                createdAt: now,
                updatedAt: now,
              ),
            ),
        ]);
        expect((await playlistStore.loadCustomPlaylists()).length, 4);

        for (var i = 0; i < 8; i++) {
          await historyStore.recordEvent(
            PlaySessionEvent(
              sourcePath: '/track_$i.flac',
              title: 'Track $i',
              playedAt: now.add(Duration(minutes: i)),
              playedMs: 60000,
              durationMs: 100000,
            ),
          );
        }
        final kept = await historyStore.loadEvents();
        expect(kept.length, 5);
        expect(kept.first.sourcePath, '/track_3.flac');
      },
    );

    testWidgets(
      'SmartPlaylistWorkbenchSheet renders 3 tabs and dispatches play callback',
      (tester) async {
        List<LocalMediaLibraryEntry>? played;
        final repo = _StaticLibraryRepo(<LocalMediaLibraryEntry>[
          _entry(
            path: '/music/can_paperhouse.flac',
            format: 'flac',
            title: 'Paperhouse',
            artist: 'Can',
            album: 'Tago Mago',
            artwork: '/art/tago.jpg',
            genres: const <String>['Krautrock'],
            year: 1971,
            durationMs: 448000,
            sizeBytes: 50000000,
          ),
        ]);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SmartPlaylistWorkbenchSheet(
                localLibrary: repo,
                onPlaySmartPlaylist: (tracks) => played = tracks,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('曲库智能工作台'), findsOneWidget);
        expect(find.text('无损母带收藏'), findsOneWidget);

        await tester.tap(find.text('曲库体检'));
        await tester.pumpAndSettle();
        expect(find.text('曲库健康评分'), findsOneWidget);

        await tester.tap(find.text('听歌洞察'));
        await tester.pumpAndSettle();
        expect(find.text('常听艺人'), findsOneWidget);

        await tester.tap(find.text('智能歌单'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('播放').first);
        await tester.pumpAndSettle();
        expect(played, isNotNull);
        expect(played!.length, 1);
      },
    );
  });
}
