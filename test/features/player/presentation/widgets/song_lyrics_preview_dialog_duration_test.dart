import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/song_lyrics_lookup.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/song_lyrics_preview_dialog.dart';

class _ScriptedSearch extends OnlineLyricSearchService {
  _ScriptedSearch(this.handler) : super(sources: const []);

  final List<OnlineLyricCandidate> Function(OnlineLyricQuery query) handler;
  final List<OnlineLyricQuery> seen = [];

  @override
  Future<OnlineLyricSearchResult> search(OnlineLyricQuery query) async {
    seen.add(query);
    return OnlineLyricSearchResult(
      candidates: handler(query),
      failures: const {},
    );
  }
}

void main() {
  testWidgets('时长不一致时自动重试备选查询并命中时长一致版本', (tester) async {
    final search = _ScriptedSearch((query) {
      if (query.title.contains('Official')) {
        return const [
          OnlineLyricCandidate(
            source: OnlineLyricSourceKind.lrclib,
            sourceId: 'bad-dur',
            title: 'Riders on the Storm',
            artist: 'The Doors',
            duration: Duration(minutes: 7, seconds: 14),
            lyricText:
                '[00:30.00]Riders on the storm\n[00:35.00]Into this house we are born\n',
          ),
        ];
      }
      return const [
        OnlineLyricCandidate(
          source: OnlineLyricSourceKind.lrclib,
          sourceId: 'good-dur',
          title: 'Riders on the Storm',
          artist: 'The Doors',
          duration: Duration(minutes: 4, seconds: 4),
          lyricText:
              '[00:10.00]Riders on the storm\n[00:15.00]Into this house we are born\n',
        ),
      ];
    });
    final lookup = SongLyricsLookup(
      search: search,
      importer: LocalLyricFileImportService(),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SongLyricsPreviewDialog(
            lookup: lookup,
            query: const OnlineLyricQuery(
              title: 'Riders on the Storm (Official Music Video)',
              artist: 'The Doors',
              duration: Duration(minutes: 4, seconds: 4),
            ),
            fallbackQueries: const [
              OnlineLyricQuery(
                title: 'Riders on the Storm',
                artist: 'The Doors',
                duration: Duration(minutes: 4, seconds: 4),
              ),
            ],
            canAlignToLocalTimeline: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(search.seen, hasLength(2));
    expect(
      find.byKey(const ValueKey('song-lyrics-duration-mismatch-banner')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('song-lyrics-action-align-local')),
      findsOneWidget,
    );
  });

  testWidgets('全部候选时长不一致时展示提示横幅并支持校对本地时间轴与改用本地识别', (tester) async {
    final search = _ScriptedSearch(
      (_) => const [
        OnlineLyricCandidate(
          source: OnlineLyricSourceKind.lrclib,
          sourceId: 'mismatch-only',
          title: 'Riders on the Storm',
          artist: 'The Doors',
          duration: Duration(minutes: 7, seconds: 14),
          lyricText:
              '[00:30.00]Riders on the storm\n[00:35.00]Into this house we are born\n',
        ),
      ],
    );
    final lookup = SongLyricsLookup(
      search: search,
      importer: LocalLyricFileImportService(),
    );
    SongLyricsChoice? chosen;
    var fallbackAsr = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                ElevatedButton(
                  onPressed: () async {
                    chosen = await showSongLyricsPreviewDialog(
                      context,
                      lookup: lookup,
                      query: const OnlineLyricQuery(
                        title: 'Riders on the Storm',
                        artist: 'The Doors',
                        duration: Duration(minutes: 4, seconds: 4),
                      ),
                      canAlignToLocalTimeline: true,
                      onFallbackToLocalAsr: () => fallbackAsr++,
                    );
                  },
                  child: const Text('打开搜词'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开搜词'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('song-lyrics-duration-mismatch-banner')),
      findsOneWidget,
    );
    expect(find.text('用这份词校对本地时间轴'), findsOneWidget);
    expect(find.text('改用本地模型识别'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('song-lyrics-align-local')));
    await tester.pumpAndSettle();
    expect(chosen?.mode, SongLyricsApplyMode.alignToLocalTimeline);
    expect(chosen?.result.document.lines, hasLength(2));

    await tester.tap(find.text('打开搜词'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('song-lyrics-fallback-asr')));
    await tester.pumpAndSettle();
    expect(fallbackAsr, 1);
  });
}
