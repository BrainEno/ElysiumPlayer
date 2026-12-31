import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/album_cover_search_service.dart';

/// Minimal valid 1x1 PNG (signature + IHDR + IDAT + IEND).
List<int> validPngBytes() => const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // signature
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR len + type
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, // 1x1
  0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE, // IHDR rest + CRC
  0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41, 0x54, // IDAT len (12) + type
  0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x00, 0x03, 0x01, 0x01, 0x00,
  0x18, 0xDD, 0x8D, 0xB0, // IDAT CRC
  0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
];

/// Minimal structurally valid 1x1 JPEG (SOI + APP0 JFIF + SOF0 + EOI).
List<int> validJpegBytes() => const [
  0xFF, 0xD8, // SOI
  0xFF, 0xE0, 0x00, 0x10, // APP0 len 16
  0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00,
  0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
  0xFF, 0xC0, 0x00, 0x0B, // SOF0 len 11
  0x08, 0x00, 0x01, 0x00, 0x01, 0x01, 0x01, 0x11, 0x00, // 8-bit 1x1
  0xFF, 0xD9, // EOI
];

/// Minimal structurally valid 1x1 WebP (RIFF + size + WEBP + VP8L).
List<int> validWebpBytes() => const [
  0x52, 0x49, 0x46, 0x46, 0x16, 0x00, 0x00, 0x00, // RIFF + size 22 (total 30)
  0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x4C, // WEBP + VP8L
  0x0A, 0x00, 0x00, 0x00, // VP8L chunk size 10
  0x2F, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // 0x2F + 1x1
];

/// Minimal structurally valid GIF89a (1x1 + trailer).
List<int> validGifBytes() => const [
  0x47, 0x49, 0x46, 0x38, 0x39, 0x61, // GIF89a
  0x01, 0x00, 0x01, 0x00, // 1x1
  0x80, 0x00, 0x00, 0x3B, // flags + trailer
];

void main() {
  group('AlbumCoverSearchPolicy.buildInitialQuery', () {
    test('prefers album plus artist when both exist', () {
      expect(
        AlbumCoverSearchPolicy.buildInitialQuery(
          album: '范特西',
          artist: '周杰伦',
          title: '爱在西元前',
        ),
        '范特西 周杰伦',
      );
    });

    test('falls back to title when album is blank', () {
      expect(
        AlbumCoverSearchPolicy.buildInitialQuery(
          album: '  ',
          artist: '周杰伦',
          title: '七里香',
        ),
        '七里香 周杰伦',
      );
    });

    test('avoids duplicating artist already present in title', () {
      expect(
        AlbumCoverSearchPolicy.buildInitialQuery(
          album: '',
          artist: 'The Doors',
          title: 'The Doors - Roadhouse Blues',
        ),
        'The Doors - Roadhouse Blues',
      );
    });
  });

  group('AlbumCoverSearchPolicy URL & header security', () {
    test('accepts allowlisted HTTPS search and image hosts on port 443', () {
      expect(
        AlbumCoverSearchPolicy.validateUri(
          Uri.parse('https://music.douban.com/j/subject_suggest?q=test'),
          isImageRequest: false,
        ).host,
        'music.douban.com',
      );
      expect(
        AlbumCoverSearchPolicy.validateUri(
          Uri.parse('https://img1.doubanio.com/view/subject/l/public/s1.jpg'),
          isImageRequest: true,
        ).host,
        'img1.doubanio.com',
      );
      expect(
        AlbumCoverSearchPolicy.validateUri(
          Uri.parse('https://ia801.us.archive.org/12/items/mbid/cover.jpg'),
          isImageRequest: true,
        ).host,
        'ia801.us.archive.org',
      );
    });

    test('rejects non-HTTPS, non-443 ports, userinfo, and unknown hosts', () {
      expect(
        () => AlbumCoverSearchPolicy.validateUri(
          Uri.parse('http://img1.doubanio.com/s1.jpg'),
          isImageRequest: true,
        ),
        throwsA(
          isA<AlbumCoverSearchException>().having(
            (e) => e.kind,
            'kind',
            AlbumCoverErrorKind.invalidUrl,
          ),
        ),
      );
      expect(
        () => AlbumCoverSearchPolicy.validateUri(
          Uri.parse('https://img1.doubanio.com:8443/s1.jpg'),
          isImageRequest: true,
        ),
        throwsA(
          isA<AlbumCoverSearchException>().having(
            (e) => e.kind,
            'kind',
            AlbumCoverErrorKind.invalidUrl,
          ),
        ),
      );
      expect(
        () => AlbumCoverSearchPolicy.validateUri(
          Uri.parse('https://evil.example.com/cover.jpg'),
          isImageRequest: true,
        ),
        throwsA(
          isA<AlbumCoverSearchException>().having(
            (e) => e.kind,
            'kind',
            AlbumCoverErrorKind.disallowedHost,
          ),
        ),
      );
      expect(
        () => AlbumCoverSearchPolicy.validateUri(
          Uri.parse('https://127.0.0.1/cover.jpg'),
          isImageRequest: true,
        ),
        throwsA(
          isA<AlbumCoverSearchException>().having(
            (e) => e.kind,
            'kind',
            AlbumCoverErrorKind.disallowedHost,
          ),
        ),
      );
    });

    test('scopes Douban Referer strictly to Douban hosts', () {
      final douban = AlbumCoverSearchPolicy.headersForUri(
        Uri.parse('https://img1.doubanio.com/lpic/s1.jpg'),
      );
      final itunes = AlbumCoverSearchPolicy.headersForUri(
        Uri.parse('https://is1-ssl.mzstatic.com/image/1000x1000bb.jpg'),
      );
      final archive = AlbumCoverSearchPolicy.headersForUri(
        Uri.parse('https://ia801.us.archive.org/items/cover.jpg'),
      );

      expect(douban['Referer'], 'https://music.douban.com/');
      expect(itunes.containsKey('Referer'), isFalse);
      expect(archive.containsKey('Referer'), isFalse);
    });
  });

  group('AlbumCoverSearchPolicy image validation', () {
    test('accepts valid PNG, JPEG, WebP, and GIF payloads', () {
      expect(
        AlbumCoverSearchPolicy.detectValidatedImageFormat(
          validPngBytes(),
          contentType: 'image/png',
        ),
        ValidatedImageFormat.png,
      );
      expect(
        AlbumCoverSearchPolicy.detectValidatedImageFormat(
          validJpegBytes(),
          contentType: 'image/jpeg; charset=binary',
        ),
        ValidatedImageFormat.jpeg,
      );
      expect(
        AlbumCoverSearchPolicy.detectValidatedImageFormat(
          validWebpBytes(),
          contentType: 'image/webp',
        ),
        ValidatedImageFormat.webp,
      );
      expect(
        AlbumCoverSearchPolicy.detectValidatedImageFormat(
          validGifBytes(),
          contentType: 'image/gif',
        ),
        ValidatedImageFormat.gif,
      );
    });

    test('rejects HTML, wrong Content-Type, SVG, and truncated images', () {
      expect(
        () => AlbumCoverSearchPolicy.detectValidatedImageFormat(
          utf8.encode('<html><body>404 Not Found</body></html>'),
          contentType: 'text/html',
        ),
        throwsA(
          isA<AlbumCoverSearchException>().having(
            (e) => e.kind,
            'kind',
            AlbumCoverErrorKind.invalidImage,
          ),
        ),
      );
      expect(
        () => AlbumCoverSearchPolicy.detectValidatedImageFormat(
          validPngBytes(),
          contentType: 'text/html',
        ),
        throwsA(isA<AlbumCoverSearchException>()),
      );
      expect(
        () => AlbumCoverSearchPolicy.detectValidatedImageFormat(
          utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"></svg>'),
          contentType: 'image/svg+xml',
        ),
        throwsA(isA<AlbumCoverSearchException>()),
      );
      // Truncated PNG (only 4 bytes) must fail.
      expect(
        () => AlbumCoverSearchPolicy.detectValidatedImageFormat(const [
          0x89,
          0x50,
          0x4E,
          0x47,
        ], contentType: 'image/png'),
        throwsA(isA<AlbumCoverSearchException>()),
      );
      // Truncated JPEG without EOI must fail.
      expect(
        () => AlbumCoverSearchPolicy.detectValidatedImageFormat(
          List<int>.filled(32, 0x00)..setRange(0, 4, [0xFF, 0xD8, 0xFF, 0xE0]),
          contentType: 'image/jpeg',
        ),
        throwsA(isA<AlbumCoverSearchException>()),
      );
      // PNG missing IDAT chunk must fail.
      expect(
        () => AlbumCoverSearchPolicy.detectValidatedImageFormat(const [
          0x89,
          0x50,
          0x4E,
          0x47,
          0x0D,
          0x0A,
          0x1A,
          0x0A,
          0x00,
          0x00,
          0x00,
          0x0D,
          0x49,
          0x48,
          0x44,
          0x52,
          0x00,
          0x00,
          0x00,
          0x01,
          0x00,
          0x00,
          0x00,
          0x01,
          0x08,
          0x02,
          0x00,
          0x00,
          0x00,
          0x90,
          0x77,
          0x53,
          0xDE,
          0x00,
          0x00,
          0x00,
          0x00,
          0x49,
          0x45,
          0x4E,
          0x44,
          0xAE,
          0x42,
          0x60,
          0x82,
        ], contentType: 'image/png'),
        throwsA(isA<AlbumCoverSearchException>()),
      );
      // JPEG missing SOF dimensions must fail.
      expect(
        () => AlbumCoverSearchPolicy.detectValidatedImageFormat(const [
          0xFF,
          0xD8,
          0xFF,
          0xE0,
          0x00,
          0x10,
          0x4A,
          0x46,
          0x49,
          0x46,
          0x00,
          0x01,
          0x01,
          0x00,
          0x00,
          0x01,
          0x00,
          0x01,
          0x00,
          0x00,
          0xFF,
          0xD9,
        ], contentType: 'image/jpeg'),
        throwsA(isA<AlbumCoverSearchException>()),
      );
      // PNG with absurd dimensions (> maxImageDimension) must fail.
      final hugePng = List<int>.from(validPngBytes());
      hugePng[16] = 0x00;
      hugePng[17] = 0x00;
      hugePng[18] = 0x4E;
      hugePng[19] = 0x20; // width = 20000
      expect(
        () => AlbumCoverSearchPolicy.detectValidatedImageFormat(
          hugePng,
          contentType: 'image/png',
        ),
        throwsA(
          isA<AlbumCoverSearchException>().having(
            (e) => e.kind,
            'kind',
            AlbumCoverErrorKind.invalidImage,
          ),
        ),
      );
    });
  });

  group('AlbumCoverSearchPolicy parsers, dedup & ranking', () {
    test('upgradeDoubanImageUrl promotes thumbnail paths to large cover', () {
      expect(
        AlbumCoverSearchPolicy.upgradeDoubanImageUrl(
          'https://img1.doubanio.com/view/subject/s/public/s12345.jpg',
        ),
        'https://img1.doubanio.com/view/subject/l/public/s12345.jpg',
      );
      expect(
        AlbumCoverSearchPolicy.upgradeDoubanImageUrl(
          'https://img1.doubanio.com/spic/s12345.jpg',
        ),
        'https://img1.doubanio.com/lpic/s12345.jpg',
      );
    });

    test(
      'parsers filter disallowed URLs and extract year/edition metadata',
      () {
        final doubanRaw = jsonEncode([
          {
            'id': '1401967',
            'title': '范特西',
            'sub_title': '周杰伦',
            'year': '2001',
            'img':
                'https://img1.doubanio.com/view/subject/s/public/s1401967.jpg',
          },
          {
            'id': 'bad-host',
            'title': '恶意封面',
            'img': 'https://evil.example.com/bad.jpg',
          },
        ]);
        final douban = AlbumCoverSearchPolicy.parseDoubanResponse(doubanRaw);
        expect(douban, hasLength(1));
        expect(douban.single.year, '2001');
        expect(douban.single.subtitleLabel, '周杰伦 · 2001');

        final itunesRaw = jsonEncode({
          'results': [
            {
              'collectionId': 123456,
              'collectionName': 'OK Computer',
              'artistName': 'Radiohead',
              'releaseDate': '1997-05-21T07:00:00Z',
              'country': 'USA',
              'artworkUrl100':
                  'https://is1-ssl.mzstatic.com/image/100x100bb.jpg',
            },
          ],
        });
        final itunes = AlbumCoverSearchPolicy.parseItunesResponse(itunesRaw);
        expect(itunes, hasLength(1));
        expect(itunes.single.year, '1997');
        expect(itunes.single.edition, 'USA');
        expect(itunes.single.imageUrl, endsWith('1000x1000bb.jpg'));

        final mbRaw = jsonEncode({
          'releases': [
            {
              'id': 'abcd-1234',
              'title': 'Loveless',
              'date': '1991-11-04',
              'country': 'GB',
              'disambiguation': 'Remastered',
              'artist-credit': [
                {'name': 'my bloody valentine'},
              ],
            },
            {'id': '../traversal', 'title': 'Invalid Release'},
          ],
        });
        final mb = AlbumCoverSearchPolicy.parseMusicBrainzResponse(mbRaw);
        expect(mb, hasLength(1));
        expect(
          mb.single.subtitleLabel,
          'my bloody valentine · 1991 · GB · Remastered',
        );
      },
    );

    test(
      'deduplicates identical candidates and ranks exact album/artist first',
      () {
        const exact = AlbumCoverCandidate(
          id: 'itunes:1',
          source: AlbumCoverSource.itunes,
          title: '范特西',
          artist: '周杰伦',
          imageUrl: 'https://is1-ssl.mzstatic.com/image/1000x1000bb.jpg',
          previewUrl: 'https://is1-ssl.mzstatic.com/image/400x400bb.jpg',
          width: 1000,
          height: 1000,
        );
        const duplicateUrl = AlbumCoverCandidate(
          id: 'itunes:1-dup',
          source: AlbumCoverSource.itunes,
          title: '范特西',
          artist: '周杰伦',
          imageUrl: 'https://is1-ssl.mzstatic.com/image/1000x1000bb.jpg',
          previewUrl: 'https://is1-ssl.mzstatic.com/image/400x400bb.jpg',
        );
        const differentEdition = AlbumCoverCandidate(
          id: 'mb:2',
          source: AlbumCoverSource.musicBrainz,
          title: '范特西',
          artist: '周杰伦',
          year: '2001',
          edition: 'TW · Deluxe',
          imageUrl: 'https://coverartarchive.org/release/abcd-1234/front-500',
          previewUrl: 'https://coverartarchive.org/release/abcd-1234/front-250',
        );
        const unrelated = AlbumCoverCandidate(
          id: 'douban:3',
          source: AlbumCoverSource.douban,
          title: 'Other Album',
          artist: 'Someone Else',
          imageUrl: 'https://img1.doubanio.com/lpic/s3.jpg',
          previewUrl: 'https://img1.doubanio.com/spic/s3.jpg',
        );

        final ranked = AlbumCoverSearchPolicy.deduplicateAndRankCandidates(
          const [unrelated, exact, duplicateUrl, differentEdition],
          query: '范特西 周杰伦',
          albumHint: '范特西',
          artistHint: '周杰伦',
        );

        expect(ranked, hasLength(3));
        expect(ranked.first.id, 'itunes:1');
        expect(ranked.last.id, 'douban:3');
      },
    );
  });
}
