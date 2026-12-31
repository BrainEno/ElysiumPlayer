import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/album_cover_search_service.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/album_cover_search_dialog.dart';

class _ControllableAlbumCoverSearchService implements AlbumCoverSearchService {
  final Future<AlbumCoverSearchResult> Function(String query)? onSearch;
  final Future<String> Function(AlbumCoverCandidate candidate)? onDownload;
  final List<String> searchedQueries = [];
  final List<String> deletedTempPaths = [];

  _ControllableAlbumCoverSearchService({this.onSearch, this.onDownload});

  @override
  Future<AlbumCoverSearchResult> search(
    String query, {
    Set<AlbumCoverSource> sources = const {
      AlbumCoverSource.douban,
      AlbumCoverSource.itunes,
      AlbumCoverSource.musicBrainz,
    },
    String? artistHint,
    String? albumHint,
  }) async {
    searchedQueries.add(query);
    if (onSearch != null) return onSearch!(query);
    return const AlbumCoverSearchResult(candidates: []);
  }

  @override
  Future<String> downloadCover(
    AlbumCoverCandidate candidate, {
    String? targetDirectoryPath,
  }) async {
    if (onDownload != null) return onDownload!(candidate);
    return '/tmp/selected_cover.jpg';
  }

  @override
  Future<void> deleteTemporaryCover(String? filePath) async {
    if (filePath != null) deletedTempPaths.add(filePath);
  }

  @override
  void dispose() {}
}

void main() {
  testWidgets(
    'runs initial search, filters by source, shows partial failure, and returns downloaded path',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeService = _ControllableAlbumCoverSearchService(
        onSearch: (_) async => const AlbumCoverSearchResult(
          candidates: [
            AlbumCoverCandidate(
              id: 'douban:1',
              source: AlbumCoverSource.douban,
              title: '范特西',
              artist: '周杰伦',
              year: '2001',
              imageUrl: 'https://img1.doubanio.com/lpic/s1.jpg',
              previewUrl: '',
            ),
            AlbumCoverCandidate(
              id: 'itunes:2',
              source: AlbumCoverSource.itunes,
              title: 'Fantasy',
              artist: 'Jay Chou',
              imageUrl: 'https://is1-ssl.mzstatic.com/image/1000x1000bb.jpg',
              previewUrl: '',
              width: 1000,
              height: 1000,
            ),
          ],
          failedSources: {AlbumCoverSource.musicBrainz: 'timeout'},
        ),
        onDownload: (_) async => '/tmp/selected_cover.jpg',
      );

      String? returnedPath;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  returnedPath = await showAlbumCoverSearchDialog(
                    context,
                    searchService: fakeService,
                    albumTitle: '范特西',
                    artistName: '周杰伦',
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      expect(fakeService.searchedQueries, ['范特西 周杰伦']);
      expect(find.text('范特西'), findsOneWidget);
      expect(find.text('周杰伦 · 2001'), findsOneWidget);
      expect(find.text('Fantasy'), findsOneWidget);
      expect(find.textContaining('部分源暂时不可用：MusicBrainz'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('album-cover-source:itunes')));
      await tester.pumpAndSettle();

      expect(find.text('范特西'), findsNothing);
      expect(find.text('Fantasy'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('album-cover-candidate:itunes:2')),
      );
      await tester.pumpAndSettle();

      expect(returnedPath, '/tmp/selected_cover.jpg');
    },
  );

  testWidgets(
    'ignores stale search responses when a newer search completes first',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final firstSearch = Completer<AlbumCoverSearchResult>();
      final secondSearch = Completer<AlbumCoverSearchResult>();
      final fakeService = _ControllableAlbumCoverSearchService(
        onSearch: (query) {
          if (query == 'Old Album') return firstSearch.future;
          return secondSearch.future;
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  unawaited(
                    showAlbumCoverSearchDialog(
                      context,
                      searchService: fakeService,
                      albumTitle: 'Old Album',
                    ),
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pump();
      await tester.pump();

      // Trigger a second search while the first search is still pending.
      await tester.enterText(
        find.byKey(const ValueKey('album-cover-search-field')),
        'New Album',
      );
      await tester.tap(find.byKey(const ValueKey('album-cover-search-submit')));
      await tester.pump();

      // Second search completes first.
      secondSearch.complete(
        const AlbumCoverSearchResult(
          candidates: [
            AlbumCoverCandidate(
              id: 'itunes:new',
              source: AlbumCoverSource.itunes,
              title: 'New Album Cover',
              artist: 'New Artist',
              imageUrl: 'https://is1-ssl.mzstatic.com/image/1000x1000bb.jpg',
              previewUrl: '',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('New Album Cover'), findsOneWidget);

      // Stale first search completes later and must NOT overwrite UI.
      firstSearch.complete(
        const AlbumCoverSearchResult(
          candidates: [
            AlbumCoverCandidate(
              id: 'douban:old',
              source: AlbumCoverSource.douban,
              title: 'Stale Old Cover',
              artist: 'Old Artist',
              imageUrl: 'https://img1.doubanio.com/lpic/s_old.jpg',
              previewUrl: '',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('New Album Cover'), findsOneWidget);
      expect(find.text('Stale Old Cover'), findsNothing);
    },
  );

  testWidgets(
    'cleans up late temp cover safely when dialog is closed mid-download',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final downloadCompleter = Completer<String>();
      final fakeService = _ControllableAlbumCoverSearchService(
        onSearch: (_) async => const AlbumCoverSearchResult(
          candidates: [
            AlbumCoverCandidate(
              id: 'itunes:slow',
              source: AlbumCoverSource.itunes,
              title: 'Slow Cover',
              artist: 'Artist',
              imageUrl: 'https://is1-ssl.mzstatic.com/image/1000x1000bb.jpg',
              previewUrl: '',
            ),
          ],
        ),
        onDownload: (_) => downloadCompleter.future,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  unawaited(
                    showAlbumCoverSearchDialog(
                      context,
                      searchService: fakeService,
                      albumTitle: 'Slow Cover',
                    ),
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('album-cover-candidate:itunes:slow')),
      );
      await tester.pump();

      // Cancel and close dialog while download is still in-flight.
      await tester.tap(find.byKey(const ValueKey('album-cover-search-cancel')));
      await tester.pumpAndSettle();

      // Complete download after dialog is disposed: must not throw and must delete temp file.
      downloadCompleter.complete('/tmp/elysium_cover_cache/orphan.jpg');
      await tester.pump();

      expect(
        fakeService.deletedTempPaths,
        contains('/tmp/elysium_cover_cache/orphan.jpg'),
      );
    },
  );

  testWidgets(
    'distinguishes all-source failure from empty result and supports retry',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var attempt = 0;
      final fakeService = _ControllableAlbumCoverSearchService(
        onSearch: (_) async {
          attempt++;
          if (attempt == 1) {
            return const AlbumCoverSearchResult(
              candidates: [],
              failedSources: {
                AlbumCoverSource.douban: 'timeout',
                AlbumCoverSource.itunes: '429',
                AlbumCoverSource.musicBrainz: 'network',
              },
            );
          }
          return const AlbumCoverSearchResult(
            candidates: [
              AlbumCoverCandidate(
                id: 'itunes:recovered',
                source: AlbumCoverSource.itunes,
                title: 'Recovered Cover',
                artist: 'Artist',
                imageUrl: 'https://is1-ssl.mzstatic.com/image/1000x1000bb.jpg',
                previewUrl: '',
              ),
            ],
          );
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  unawaited(
                    showAlbumCoverSearchDialog(
                      context,
                      searchService: fakeService,
                      albumTitle: 'Retry Album',
                    ),
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      // Must show failure UI (not empty-result copy) with a retry button.
      expect(find.textContaining('所有封面源均请求失败'), findsOneWidget);
      expect(find.text('没有找到匹配的封面，可尝试简化关键词'), findsNothing);
      expect(
        find.byKey(const ValueKey('album-cover-search-retry')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('album-cover-search-retry')));
      await tester.pumpAndSettle();

      expect(attempt, 2);
      expect(find.text('Recovered Cover'), findsOneWidget);
    },
  );
}
