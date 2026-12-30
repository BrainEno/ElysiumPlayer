import 'dart:io';

import 'package:lyric_forge_ktv/features/player/domain/services/album_cover_search_service.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/album_cover_search_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAlbumCoverSearchService extends AlbumCoverSearchService {
  final AlbumCoverSearchResult fakeResult;
  final String fakeDownloadPath;
  final List<String> searchedQueries = [];

  _FakeAlbumCoverSearchService({
    required this.fakeResult,
    required this.fakeDownloadPath,
  });

  @override
  Future<AlbumCoverSearchResult> search(
    String query, {
    Set<AlbumCoverSource> sources = const {
      AlbumCoverSource.douban,
      AlbumCoverSource.itunes,
      AlbumCoverSource.musicBrainz,
    },
  }) async {
    searchedQueries.add(query);
    return fakeResult;
  }

  @override
  Future<String> downloadCover(
    AlbumCoverCandidate candidate, {
    Directory? targetDirectory,
  }) async {
    return fakeDownloadPath;
  }
}

void main() {
  testWidgets(
    'runs initial search, filters by source, shows partial failure, and returns downloaded path',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeService = _FakeAlbumCoverSearchService(
        fakeDownloadPath: r'C:\tmp\selected_cover.jpg',
        fakeResult: const AlbumCoverSearchResult(
          candidates: [
            AlbumCoverCandidate(
              id: 'douban:1',
              source: AlbumCoverSource.douban,
              title: '范特西',
              artist: '周杰伦',
              imageUrl: 'https://example.invalid/douban.jpg',
              previewUrl: '',
            ),
            AlbumCoverCandidate(
              id: 'itunes:2',
              source: AlbumCoverSource.itunes,
              title: 'Fantasy',
              artist: 'Jay Chou',
              imageUrl: 'https://example.invalid/itunes.jpg',
              previewUrl: '',
              width: 1000,
              height: 1000,
            ),
          ],
          failedSources: {AlbumCoverSource.musicBrainz: 'timeout'},
        ),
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
                    albumTitle: '范特西',
                    artistName: '周杰伦',
                    searchService: fakeService,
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

      expect(returnedPath, r'C:\tmp\selected_cover.jpg');
    },
  );
}
