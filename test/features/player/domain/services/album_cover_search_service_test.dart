import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/album_cover_search_service.dart';

void main() {
  group('AlbumCoverSearchService.buildInitialQuery', () {
    test('prefers album plus artist when both exist', () {
      expect(
        AlbumCoverSearchService.buildInitialQuery(
          album: '范特西',
          artist: '周杰伦',
          title: '爱在西元前',
        ),
        '范特西 周杰伦',
      );
    });

    test('falls back to title when album is blank', () {
      expect(
        AlbumCoverSearchService.buildInitialQuery(
          album: '  ',
          artist: '周杰伦',
          title: '七里香',
        ),
        '七里香 周杰伦',
      );
    });

    test('avoids duplicating artist already present in title', () {
      expect(
        AlbumCoverSearchService.buildInitialQuery(
          album: '',
          artist: 'The Doors',
          title: 'The Doors - Roadhouse Blues',
        ),
        'The Doors - Roadhouse Blues',
      );
    });
  });

  group('AlbumCoverSearchService URL & parsers', () {
    test('upgradeDoubanImageUrl promotes thumbnail paths to large cover', () {
      expect(
        AlbumCoverSearchService.upgradeDoubanImageUrl(
          'https://img1.doubanio.com/view/subject/s/public/s12345.jpg',
        ),
        'https://img1.doubanio.com/view/subject/l/public/s12345.jpg',
      );
      expect(
        AlbumCoverSearchService.upgradeDoubanImageUrl(
          'https://img1.doubanio.com/spic/s12345.jpg',
        ),
        'https://img1.doubanio.com/lpic/s12345.jpg',
      );
    });

    test(
      'parseDoubanResponse extracts candidates with anti-hotlink headers',
      () {
        final raw = jsonEncode([
          {
            'id': '1401967',
            'title': '范特西',
            'sub_title': '周杰伦',
            'img':
                'https://img1.doubanio.com/view/subject/s/public/s1401967.jpg',
          },
          {'id': 'skip', 'title': '无封面', 'img': ''},
        ]);

        final items = AlbumCoverSearchService.parseDoubanResponse(raw);
        expect(items, hasLength(1));
        final first = items.single;
        expect(first.id, 'douban:1401967');
        expect(first.source, AlbumCoverSource.douban);
        expect(first.title, '范特西');
        expect(first.artist, '周杰伦');
        expect(first.imageUrl, contains('/view/subject/l/public/'));
        expect(first.headers['Referer'], 'https://music.douban.com/');
      },
    );

    test('parseItunesResponse upgrades artwork to 1000x1000', () {
      final raw = jsonEncode({
        'results': [
          {
            'collectionId': 123456,
            'collectionName': 'OK Computer',
            'artistName': 'Radiohead',
            'artworkUrl100': 'https://is1-ssl.mzstatic.com/image/100x100bb.jpg',
          },
        ],
      });

      final items = AlbumCoverSearchService.parseItunesResponse(raw);
      expect(items, hasLength(1));
      expect(items.single.id, 'itunes:123456');
      expect(items.single.source, AlbumCoverSource.itunes);
      expect(items.single.imageUrl, endsWith('1000x1000bb.jpg'));
      expect(items.single.previewUrl, endsWith('400x400bb.jpg'));
      expect(items.single.resolutionLabel, '1000×1000');
    });

    test('parseMusicBrainzResponse builds Cover Art Archive URLs', () {
      final raw = jsonEncode({
        'releases': [
          {
            'id': 'abcd-1234',
            'title': 'Loveless',
            'artist-credit': [
              {'name': 'my bloody valentine'},
            ],
          },
        ],
      });

      final items = AlbumCoverSearchService.parseMusicBrainzResponse(raw);
      expect(items, hasLength(1));
      expect(items.single.id, 'mb:abcd-1234');
      expect(items.single.source, AlbumCoverSource.musicBrainz);
      expect(items.single.artist, 'my bloody valentine');
      expect(
        items.single.imageUrl,
        'https://coverartarchive.org/release/abcd-1234/front-500',
      );
      expect(items.single.resolutionLabel, '500×500');
    });
  });

  group('AlbumCoverSearchService search & download', () {
    test('keeps results from healthy sources when one source fails', () async {
      final service = AlbumCoverSearchService(
        httpGet: (uri, headers) async {
          if (uri.host == 'music.douban.com') {
            return const AlbumCoverHttpResponse(statusCode: 403, bodyBytes: []);
          }
          if (uri.host == 'itunes.apple.com') {
            return AlbumCoverHttpResponse(
              statusCode: 200,
              bodyBytes: utf8.encode(
                jsonEncode({
                  'results': [
                    {
                      'collectionId': 7,
                      'collectionName': '范特西',
                      'artistName': '周杰伦',
                      'artworkUrl100':
                          'https://is1-ssl.mzstatic.com/image/100x100bb.jpg',
                    },
                  ],
                }),
              ),
            );
          }
          return AlbumCoverHttpResponse(
            statusCode: 200,
            bodyBytes: utf8.encode(jsonEncode({'releases': []})),
          );
        },
      );

      final result = await service.search('范特西 周杰伦');

      expect(result.candidates, hasLength(1));
      expect(result.candidates.single.source, AlbumCoverSource.itunes);
      expect(result.failedSources.keys, contains(AlbumCoverSource.douban));
    });

    test('downloadCover sends Douban Referer header and writes file', () async {
      final tempDir = await Directory.systemTemp.createTemp('cover_dl_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      String? capturedReferer;
      final service = AlbumCoverSearchService(
        httpGet: (uri, headers) async {
          capturedReferer = headers['Referer'];
          return const AlbumCoverHttpResponse(
            statusCode: 200,
            bodyBytes: [0x89, 0x50, 0x4E, 0x47],
            contentType: 'image/png',
          );
        },
      );

      final savedPath = await service.downloadCover(
        const AlbumCoverCandidate(
          id: 'douban:42',
          source: AlbumCoverSource.douban,
          title: '范特西',
          artist: '周杰伦',
          imageUrl: 'https://img1.doubanio.com/view/subject/l/public/s42.jpg',
          previewUrl: 'https://img1.doubanio.com/view/subject/s/public/s42.jpg',
          headers: AlbumCoverSearchService.doubanHeaders,
        ),
        targetDirectory: tempDir,
      );

      expect(capturedReferer, 'https://music.douban.com/');
      expect(savedPath, endsWith('.png'));
      expect(await File(savedPath).readAsBytes(), const [
        0x89,
        0x50,
        0x4E,
        0x47,
      ]);
    });
  });
}
