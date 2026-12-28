import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/online_lyrics/online_lyric_endpoints.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/online_lyrics/online_lyric_sources.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';

void main() {
  group('OnlineLyricEndpoints', () {
    test('uses ElysiumPlayer identifying User-Agent and builds new URIs', () {
      expect(OnlineLyricEndpoints.userAgent, contains('ElysiumPlayer'));
      final query = const OnlineLyricQuery(
        title: '晴天',
        artist: '周杰伦',
        duration: Duration(minutes: 4, seconds: 29),
      );
      final getUri = OnlineLyricEndpoints.lrclibGet(query);
      expect(getUri.path, '/api/get');
      expect(getUri.queryParameters['duration'], '269');

      final neteaseUri = OnlineLyricEndpoints.neteaseLyric('186016');
      expect(neteaseUri.queryParameters['lv'], '1');
      expect(neteaseUri.queryParameters['tv'], '1');
      expect(neteaseUri.queryParameters['rv'], '1');

      final amllUri = OnlineLyricEndpoints.amllTtmlByNeteaseId('186016');
      expect(amllUri.host, 'raw.githubusercontent.com');
      expect(amllUri.path, endsWith('/ncm-lyrics/186016.ttml'));
    });
  });

  group('LrclibLyricSource', () {
    test('tries /api/get first and deduplicates against /api/search', () async {
      final requestedPaths = <String>[];
      final source = LrclibLyricSource(
        get: (uri, {headers = const {}}) async {
          requestedPaths.add(uri.path);
          if (uri.path == '/api/get') {
            return jsonEncode({
              'id': 42,
              'trackName': 'Sunny Day',
              'artistName': 'Jay',
              'duration': 269,
              'syncedLyrics': '[00:01.00]Hello exact',
            });
          }
          return jsonEncode([
            {
              'id': 42,
              'trackName': 'Sunny Day',
              'artistName': 'Jay',
              'duration': 269,
              'syncedLyrics': '[00:01.00]Hello exact',
            },
            {
              'id': 99,
              'trackName': 'Sunny Day (Live)',
              'artistName': 'Jay',
              'duration': 275,
              'syncedLyrics': '[00:02.00]Hello live',
            },
          ]);
        },
      );

      final results = await source.search(
        const OnlineLyricQuery(
          title: 'Sunny Day',
          artist: 'Jay',
          duration: Duration(seconds: 269),
        ),
      );

      expect(requestedPaths, ['/api/get', '/api/search']);
      expect(results.length, 2);
      expect(results.first.sourceId, '42');
      expect(results.last.sourceId, '99');
    });

    test('falls back cleanly to /api/search when /api/get fails', () async {
      final source = LrclibLyricSource(
        get: (uri, {headers = const {}}) async {
          if (uri.path == '/api/get') {
            throw StateError('HTTP 404');
          }
          return jsonEncode([
            {
              'id': 7,
              'trackName': 'Fallback Song',
              'artistName': 'Artist',
              'duration': 200,
              'syncedLyrics': '[00:05.00]Fallback line',
            },
          ]);
        },
      );

      final results = await source.search(
        const OnlineLyricQuery(
          title: 'Fallback Song',
          artist: 'Artist',
          duration: Duration(seconds: 205),
        ),
      );

      expect(results.length, 1);
      expect(results.first.sourceId, '7');
    });
  });

  group('NeteaseLyricSource', () {
    test('extracts lrc, tlyric, romalrc and optional AMLL TTML', () async {
      final source = NeteaseLyricSource(
        fetchAmllTtml: true,
        get: (uri, {headers = const {}}) async {
          if (uri.path == '/api/cloudsearch/pc') {
            return jsonEncode({
              'result': {
                'songs': [
                  {
                    'id': 186016,
                    'name': '夜に駆ける',
                    'ar': [
                      {'name': 'YOASOBI'},
                    ],
                    'dt': 261000,
                  },
                ],
              },
            });
          }
          if (uri.path == '/api/song/lyric') {
            return jsonEncode({
              'lrc': {'lyric': '[00:01.00]沈むように溶けてゆくように'},
              'tlyric': {'lyric': '[00:01.00]如同沉沦般如同融化般'},
              'romalrc': {
                'lyric': '[00:01.00]shizumu you ni tokete yuku you ni',
              },
            });
          }
          if (uri.host == 'raw.githubusercontent.com') {
            return '<tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="00:01.00" end="00:04.00"><span>test</span></p></div></body></tt>';
          }
          throw StateError('Unexpected URI: $uri');
        },
      );

      final results = await source.search(
        const OnlineLyricQuery(title: '夜に駆ける', artist: 'YOASOBI'),
      );

      expect(results.length, 1);
      final first = results.first;
      expect(first.lyricText, contains('沈むように'));
      expect(first.hasTranslation, isTrue);
      expect(first.translationLyricText, contains('如同沉沦般'));
      expect(first.hasRomanization, isTrue);
      expect(first.romanizationLyricText, contains('shizumu'));
      expect(first.hasWordSyncTtml, isTrue);
      expect(first.ttmlLyricText, contains('<tt'));
    });
  });

  group('OnlineLyricQuery CJK normalization', () {
    test(
      'adds Simplified Chinese fallback for Traditional Chinese metadata',
      () {
        final queries = OnlineLyricQuery.candidatesFor(
          name: '周杰倫 - 晴天',
          artist: '周杰倫',
        );

        expect(queries.length, 2);
        expect(queries.first.artist, '周杰倫');
        expect(queries.last.artist, '周杰伦');
        expect(queries.last.title, '晴天');
      },
    );

    test('does not rewrite Japanese titles containing Kana', () {
      final queries = OnlineLyricQuery.candidatesFor(
        name: '夜に駆ける',
        artist: 'YOASOBI',
      );

      expect(queries.length, 1);
      expect(queries.first.title, '夜に駆ける');
    });
  });
}
