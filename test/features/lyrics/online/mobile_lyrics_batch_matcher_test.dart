import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/mobile_lyrics_batch_matcher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_match_cache.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/song_lyrics_lookup.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/song_tags.dart';

class _FakeLyricSource implements OnlineLyricSource {
  @override
  final OnlineLyricSourceKind kind;
  final Future<List<OnlineLyricCandidate>> Function(OnlineLyricQuery) handler;
  int calls = 0;

  _FakeLyricSource(this.kind, this.handler);

  @override
  Future<List<OnlineLyricCandidate>> search(OnlineLyricQuery query) {
    calls++;
    return handler(query);
  }
}

void main() {
  const timedLrc =
      '[00:10.00] Keep your eyes on the road\n'
      '[00:14.00] Your hands upon the wheel\n';
  const plainText = 'Keep your eyes on the road\nYour hands upon the wheel\n';

  SongLyricsLookup buildLookup(OnlineLyricSource source) {
    return SongLyricsLookup(
      search: OnlineLyricSearchService(sources: [source]),
      importer: LocalLyricFileImportService(),
    );
  }

  group('MobileLyricsBatchMatcher', () {
    test('prioritizes rich metadata tracks before bare/placeholder names', () {
      const tracks = [
        MobileBatchTrackInput(
          trackId: '1',
          audioPath: '/a/recording_01.m4a',
          title: 'Recording 01',
        ),
        MobileBatchTrackInput(
          trackId: '2',
          audioPath: '/a/only_title.mp3',
          title: 'Moonlight Drive',
        ),
        MobileBatchTrackInput(
          trackId: '3',
          audioPath: '/a/full.flac',
          title: 'Roadhouse Blues',
          artist: 'The Doors',
          duration: Duration(minutes: 4, seconds: 4),
        ),
      ];

      final ordered = MobileLyricsBatchMatcher.prioritizeTracks(tracks);
      expect(ordered.map((t) => t.trackId).toList(), ['3', '2', '1']);
    });

    test(
      'auto-applies high-confidence timed matches, routes plain/live to review, caches misses',
      () async {
        final source = _FakeLyricSource(OnlineLyricSourceKind.lrclib, (
          q,
        ) async {
          if (q.title.toLowerCase().contains('roadhouse')) {
            return const [
              OnlineLyricCandidate(
                source: OnlineLyricSourceKind.lrclib,
                sourceId: 'rh-1',
                title: 'Roadhouse Blues',
                artist: 'The Doors',
                duration: Duration(minutes: 4, seconds: 4),
                lyricText: timedLrc,
              ),
            ];
          }
          if (q.title.toLowerCase().contains('plain')) {
            return const [
              OnlineLyricCandidate(
                source: OnlineLyricSourceKind.netease,
                sourceId: 'pl-1',
                title: 'Plain Song',
                artist: 'The Cure',
                duration: Duration(minutes: 5, seconds: 12),
                lyricText: plainText,
              ),
            ];
          }
          return const [];
        });

        final cache = InMemoryOnlineLyricMatchCache();
        final applied = <String>[];
        final matcher = MobileLyricsBatchMatcher(
          lookup: buildLookup(source),
          cache: cache,
          config: const MobileBatchMatchConfig(
            interTrackDelay: Duration.zero,
            retryBackoff: Duration.zero,
          ),
          delay: (_) async {},
        );

        const tracks = [
          MobileBatchTrackInput(
            trackId: 't1',
            audioPath: '/music/roadhouse.flac',
            title: 'Roadhouse Blues',
            artist: 'The Doors',
            duration: Duration(minutes: 4, seconds: 4),
          ),
          MobileBatchTrackInput(
            trackId: 't2',
            audioPath: '/music/plain.flac',
            title: 'Plain Song',
            artist: 'The Cure',
            duration: Duration(minutes: 5, seconds: 12),
          ),
          MobileBatchTrackInput(
            trackId: 't3',
            audioPath: '/music/unknown.mp3',
            title: 'Totally Unknown Track XYZ',
            artist: 'Nobody',
          ),
        ];

        final snapshots = await matcher
            .run(
              tracks,
              onAutoApply: (track, option) async {
                applied.add('${track.trackId}:${option.candidate.sourceId}');
              },
            )
            .toList();

        final last = snapshots.last;
        expect(last.isFinished, isTrue);
        expect(last.total, 3);
        expect(last.completed, 3);
        expect(last.autoApplied, 1);
        expect(last.needsReview, 1);
        expect(last.notFound, 1);
        expect(applied, ['t1:rh-1']);
        expect(source.calls, 3);

        // Second pass hits positive & negative cache with zero network calls!
        final secondPass = await matcher
            .run(tracks, onAutoApply: (_, _) async {})
            .last;
        expect(source.calls, 3);
        expect(secondPass.autoApplied, 1);
        expect(secondPass.needsReview, 1);
        expect(secondPass.skipped, 1);
        expect(secondPass.outcomes.every((o) => o.fromCache), isTrue);
      },
    );

    test('falls back to audio tags for placeholder filenames', () async {
      final source = _FakeLyricSource(OnlineLyricSourceKind.lrclib, (q) async {
        if (q.title == 'Moonlight Drive') {
          return const [
            OnlineLyricCandidate(
              source: OnlineLyricSourceKind.lrclib,
              sourceId: 'md-1',
              title: 'Moonlight Drive',
              artist: 'The Doors',
              duration: Duration(minutes: 3, seconds: 4),
              lyricText: timedLrc,
            ),
          ];
        }
        return const [];
      });

      final matcher = MobileLyricsBatchMatcher(
        lookup: buildLookup(source),
        tagReader: (_) async => const SongTags(
          title: 'Moonlight Drive',
          artist: 'The Doors',
          duration: Duration(minutes: 3, seconds: 4),
        ),
        delay: (_) async {},
      );

      final result = await matcher.run(const [
        MobileBatchTrackInput(
          trackId: 'rec',
          audioPath: '/music/Track 01.flac',
          title: 'Track 01',
        ),
      ], onAutoApply: (_, _) async {}).last;

      expect(result.autoApplied, 1);
      expect(result.outcomes.single.bestOption!.candidate.sourceId, 'md-1');
    });

    test('supports cooperative pause, resume, and cancel', () async {
      final firstGate = Completer<void>();
      final source = _FakeLyricSource(OnlineLyricSourceKind.lrclib, (q) async {
        if (q.title == 'Song A') {
          await firstGate.future;
        }
        return [
          OnlineLyricCandidate(
            source: OnlineLyricSourceKind.lrclib,
            sourceId: q.title,
            title: q.title,
            artist: q.artist,
            duration: q.duration,
            lyricText: timedLrc,
          ),
        ];
      });

      final matcher = MobileLyricsBatchMatcher(
        lookup: buildLookup(source),
        delay: (_) async {},
      );

      const tracks = [
        MobileBatchTrackInput(
          trackId: '1',
          audioPath: '/1.mp3',
          title: 'Song A',
          artist: 'Artist',
          duration: Duration(minutes: 3),
        ),
        MobileBatchTrackInput(
          trackId: '2',
          audioPath: '/2.mp3',
          title: 'Song B',
          artist: 'Artist',
          duration: Duration(minutes: 3),
        ),
      ];

      final events = <MobileBatchMatchProgress>[];
      final done = Completer<void>();
      matcher
          .run(tracks, onAutoApply: (_, _) async {}, prioritize: false)
          .listen((event) {
            events.add(event);
            if (event.completed == 1 && !matcher.isCancelled) {
              matcher.cancel();
            }
          }, onDone: done.complete);

      firstGate.complete();
      await done.future;

      expect(events.last.isFinished, isTrue);
      expect(events.last.isCancelled, isTrue);
      expect(events.last.completed, 1);
    });

    test(
      'retries transient all-source failures and reports persistent failures',
      () async {
        var attempts = 0;
        final source = _FakeLyricSource(OnlineLyricSourceKind.lrclib, (
          _,
        ) async {
          attempts++;
          throw Exception('socket closed');
        });

        final matcher = MobileLyricsBatchMatcher(
          lookup: buildLookup(source),
          config: const MobileBatchMatchConfig(
            maxRetries: 1,
            retryBackoff: Duration.zero,
            interTrackDelay: Duration.zero,
          ),
          delay: (_) async {},
        );

        final result = await matcher.run(const [
          MobileBatchTrackInput(
            trackId: 'f1',
            audioPath: '/f1.mp3',
            title: 'Offline Song',
            artist: 'Artist',
          ),
        ], onAutoApply: (_, _) async {}).last;

        expect(attempts, 2);
        expect(result.failed, 1);
        expect(
          result.failedOutcomes.single.errorMessage,
          contains('socket closed'),
        );
      },
    );
  });
}
