import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_match_cache.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/song_lyrics_lookup.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/song_lyrics_preview_dialog.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_timing.dart';

const _sampleTtml = '''
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttp="http://www.w3.org/ns/ttml#parameter" ttp:timeBase="media" xml:lang="en">
  <body>
    <div>
      <p begin="00:00:01.000" end="00:00:04.000">
        <span begin="00:00:01.000" end="00:00:02.000">Hello </span>
        <span begin="00:00:02.000" end="00:00:04.000">world</span>
      </p>
      <p begin="00:00:05.000" end="00:00:08.000">
        <span begin="00:00:05.000" end="00:00:06.500">Good </span>
        <span begin="00:00:06.500" end="00:00:08.000">night</span>
      </p>
    </div>
  </body>
</tt>
''';

void main() {
  group('OnlineLyricCacheEntry bilingual & TTML persistence', () {
    test('round-trips translation, romanization, and TTML fields', () {
      final now = DateTime.utc(2026, 12, 28, 12, 0, 0);
      final entry = OnlineLyricCacheEntry(
        cacheKey: 'k1',
        queryTitle: 'Hello',
        queryArtist: 'Tester',
        queryDuration: const Duration(seconds: 210),
        candidates: const [
          OnlineLyricCandidate(
            source: OnlineLyricSourceKind.netease,
            sourceId: '1001',
            title: 'Hello',
            artist: 'Tester',
            duration: Duration(seconds: 210),
            lyricText: '[00:01.00]Hello world',
            translationLyricText: '[00:01.00]你好世界',
            romanizationLyricText: '[00:01.00]ni hao shi jie',
            ttmlLyricText: _sampleTtml,
          ),
        ],
        cachedAtUtc: now,
        expiresAtUtc: now.add(const Duration(days: 7)),
        lastAccessedAtUtc: now,
      );

      final parsed = OnlineLyricCacheEntry.tryFromJson(entry.toJson());
      expect(parsed, isNotNull);
      final candidate = parsed!.candidates.single;
      expect(candidate.translationLyricText, '[00:01.00]你好世界');
      expect(candidate.romanizationLyricText, '[00:01.00]ni hao shi jie');
      expect(candidate.ttmlLyricText, _sampleTtml);
    });

    test('remains backward-compatible when optional fields are absent', () {
      final now = DateTime.utc(2026, 12, 28, 12, 0, 0);
      final parsed = OnlineLyricCacheEntry.tryFromJson({
        'cacheKey': 'legacy',
        'queryTitle': 'Old',
        'queryArtist': 'Artist',
        'cachedAtUtc': now.toIso8601String(),
        'expiresAtUtc': now.add(const Duration(days: 1)).toIso8601String(),
        'lastAccessedAtUtc': now.toIso8601String(),
        'isNegativeMiss': false,
        'candidates': [
          {
            'source': 'lrclib',
            'sourceId': '42',
            'title': 'Old',
            'artist': 'Artist',
            'lyricText': '[00:01.00]Line',
          },
        ],
      });
      expect(parsed, isNotNull);
      expect(parsed!.candidates.single.translationLyricText, isNull);
      expect(parsed.candidates.single.ttmlLyricText, isNull);
    });
  });

  group('SongLyricsLookup TTML & bilingual merging', () {
    final lookup = SongLyricsLookup(
      search: OnlineLyricSearchService(sources: const []),
      importer: LocalLyricFileImportService(),
    );

    test('parses TTML word timings and tags option with 逐字', () {
      const candidate = OnlineLyricCandidate(
        source: OnlineLyricSourceKind.netease,
        sourceId: 'ttml-1',
        title: 'Hello',
        artist: 'Tester',
        duration: Duration(seconds: 210),
        lyricText: '[00:01.00]Hello world\n[00:05.00]Good night',
        ttmlLyricText: _sampleTtml,
      );
      const query = OnlineLyricQuery(
        title: 'Hello',
        artist: 'Tester',
        duration: Duration(seconds: 210),
      );

      final option = lookup.evaluate(candidate, query);
      expect(option, isNotNull);
      expect(option!.hasTiming, isTrue);
      expect(option.hasWordTimings, isTrue);
      expect(option.notes, contains('逐字'));
      expect(option.timed!.document.lines.first.words, hasLength(2));
    });

    test('merges translation track into bilingualTimed and bilingualPlain', () {
      const candidate = OnlineLyricCandidate(
        source: OnlineLyricSourceKind.netease,
        sourceId: 'bi-1',
        title: 'Hello',
        artist: 'Tester',
        duration: Duration(seconds: 210),
        lyricText: '[00:01.00]Hello world\n[00:05.00]Good night',
        translationLyricText: '[00:01.00]你好世界\n[00:05.00]晚安',
      );
      const query = OnlineLyricQuery(
        title: 'Hello',
        artist: 'Tester',
        duration: Duration(seconds: 210),
      );

      final option = lookup.evaluate(candidate, query);
      expect(option, isNotNull);
      expect(option!.hasTranslation, isTrue);
      expect(option.hasBilingual, isTrue);
      expect(option.notes, contains('含译文'));
      expect(option.bilingualTimed, isNotNull);
      expect(
        option.bilingualTimed!.document.lines.first.text,
        'Hello world\n你好世界',
      );
      expect(option.bilingualPlain!.document.isUntimed, isTrue);
      expect(option.bilingualPlain!.document.lines[1].text, 'Good night\n晚安');
    });
  });

  testWidgets('SongLyricsPreviewDialog toggles bilingual lyrics before save', (
    tester,
  ) async {
    const candidate = OnlineLyricCandidate(
      source: OnlineLyricSourceKind.netease,
      sourceId: 'bi-2',
      title: 'Hello',
      artist: 'Tester',
      duration: Duration(seconds: 210),
      lyricText: '[00:01.00]Hello world\n[00:05.00]Good night',
      translationLyricText: '[00:01.00]你好世界\n[00:05.00]晚安',
    );
    final lookup = SongLyricsLookup(
      search: OnlineLyricSearchService(
        sources: const [
          _StaticSource([candidate]),
        ],
      ),
      importer: LocalLyricFileImportService(),
    );

    SongLyricsChoice? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                saved = await showSongLyricsPreviewDialog(
                  context,
                  lookup: lookup,
                  query: const OnlineLyricQuery(
                    title: 'Hello',
                    artist: 'Tester',
                    duration: Duration(seconds: 210),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('song-lyrics-bilingual-toggle')),
      findsOneWidget,
    );
    expect(find.text('含译文'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('song-lyrics-bilingual-toggle')),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('song-lyrics-use-timed')));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved!.result.document.lines.first.text, 'Hello world\n你好世界');
  });
}

class _StaticSource implements OnlineLyricSource {
  final List<OnlineLyricCandidate> candidates;

  const _StaticSource(this.candidates);

  @override
  OnlineLyricSourceKind get kind => OnlineLyricSourceKind.netease;

  @override
  Future<List<OnlineLyricCandidate>> search(OnlineLyricQuery query) async =>
      candidates;
}
