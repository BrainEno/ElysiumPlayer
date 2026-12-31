import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/http_album_cover_search_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/album_cover_search_service.dart';

import '../../domain/services/album_cover_search_service_test.dart'
    show validJpegBytes, validPngBytes;

AlbumCoverRawHttpResponse _bytesResponse(
  List<int> bytes, {
  int statusCode = 200,
  Map<String, String> headers = const {},
  int? contentLength,
  Future<void> Function()? abort,
}) {
  return AlbumCoverRawHttpResponse(
    statusCode: statusCode,
    headers: headers,
    contentLength: contentLength ?? bytes.length,
    byteStream: Stream<List<int>>.value(bytes),
    abort: abort,
  );
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('http_cover_svc_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('HttpAlbumCoverSearchService search resilience & caching', () {
    test('keeps results from healthy sources when one source fails', () async {
      final service = HttpAlbumCoverSearchService(
        defaultTempDirectory: tempDir,
        httpSender: (uri, headers) async {
          if (uri.host == 'music.douban.com') {
            return _bytesResponse(const [], statusCode: 403);
          }
          if (uri.host == 'itunes.apple.com') {
            expect(headers.containsKey('Referer'), isFalse);
            return _bytesResponse(
              utf8.encode(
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
              headers: const {'content-type': 'application/json'},
            );
          }
          return _bytesResponse(
            utf8.encode(jsonEncode({'releases': []})),
            headers: const {'content-type': 'application/json'},
          );
        },
      );
      addTearDown(service.dispose);

      final result = await service.search('范特西 周杰伦');
      expect(result.candidates, hasLength(1));
      expect(result.candidates.single.source, AlbumCoverSource.itunes);
      expect(result.failedSources.keys, contains(AlbumCoverSource.douban));
    });

    test('aborts oversized JSON search response mid-stream', () async {
      var aborted = false;
      final service = HttpAlbumCoverSearchService(
        defaultTempDirectory: tempDir,
        maxSearchBytes: 64,
        httpSender: (uri, headers) async {
          return AlbumCoverRawHttpResponse(
            statusCode: 200,
            headers: const {'content-type': 'application/json'},
            byteStream: Stream<List<int>>.fromIterable([
              List<int>.filled(40, 0x20),
              List<int>.filled(40, 0x20),
            ]),
            abort: () async {
              aborted = true;
            },
          );
        },
      );
      addTearDown(service.dispose);

      final result = await service.search(
        'test',
        sources: const {AlbumCoverSource.itunes},
      );
      expect(result.candidates, isEmpty);
      expect(result.failedSources[AlbumCoverSource.itunes], contains('大小限制'));
      expect(aborted, isTrue);
    });

    test('enforces MusicBrainz rate limit without blocking iTunes', () async {
      var now = DateTime(2026, 1, 1, 12, 0, 0);
      final delays = <Duration>[];
      var mbCalls = 0;

      final service = HttpAlbumCoverSearchService(
        defaultTempDirectory: tempDir,
        musicBrainzMinInterval: const Duration(milliseconds: 1100),
        clock: () => now,
        delay: (d) async {
          delays.add(d);
          now = now.add(d);
        },
        httpSender: (uri, headers) async {
          if (uri.host == 'musicbrainz.org') {
            mbCalls++;
            return _bytesResponse(utf8.encode(jsonEncode({'releases': []})));
          }
          return _bytesResponse(utf8.encode(jsonEncode({'results': []})));
        },
      );
      addTearDown(service.dispose);

      await service.search(
        'query-one',
        sources: const {AlbumCoverSource.musicBrainz},
      );
      now = now.add(const Duration(milliseconds: 200));
      await service.search(
        'query-two',
        sources: const {AlbumCoverSource.musicBrainz, AlbumCoverSource.itunes},
      );

      expect(mbCalls, 2);
      expect(delays, hasLength(1));
      expect(delays.single, const Duration(milliseconds: 900));
    });

    test('caches successful searches until TTL expires', () async {
      var now = DateTime(2026, 1, 1, 12, 0, 0);
      var networkCalls = 0;
      final service = HttpAlbumCoverSearchService(
        defaultTempDirectory: tempDir,
        cacheTtl: const Duration(minutes: 5),
        clock: () => now,
        httpSender: (uri, headers) async {
          networkCalls++;
          return _bytesResponse(
            utf8.encode(
              jsonEncode({
                'results': [
                  {
                    'collectionId': 1,
                    'collectionName': '范特西',
                    'artistName': '周杰伦',
                    'artworkUrl100':
                        'https://is1-ssl.mzstatic.com/image/100x100bb.jpg',
                  },
                ],
              }),
            ),
          );
        },
      );
      addTearDown(service.dispose);

      final first = await service.search(
        '范特西',
        sources: const {AlbumCoverSource.itunes},
      );
      final second = await service.search(
        '范特西',
        sources: const {AlbumCoverSource.itunes},
      );
      expect(first.candidates, hasLength(1));
      expect(second.candidates, hasLength(1));
      expect(networkCalls, 1);

      now = now.add(const Duration(minutes: 6));
      await service.search('范特西', sources: const {AlbumCoverSource.itunes});
      expect(networkCalls, 2);
    });

    test(
      'never caches failed searches and coalesces identical in-flight searches',
      () async {
        var calls = 0;
        var failNext = true;
        final gate = Completer<void>();

        final service = HttpAlbumCoverSearchService(
          defaultTempDirectory: tempDir,
          httpSender: (uri, headers) async {
            calls++;
            if (failNext) {
              return _bytesResponse(const [], statusCode: 429);
            }
            await gate.future;
            return _bytesResponse(
              utf8.encode(
                jsonEncode({
                  'results': [
                    {
                      'collectionId': 10,
                      'collectionName': '范特西',
                      'artistName': '周杰伦',
                      'artworkUrl100':
                          'https://is1-ssl.mzstatic.com/image/100x100bb.jpg',
                    },
                  ],
                }),
              ),
            );
          },
        );
        addTearDown(service.dispose);

        // 1. Failed (429) search must NOT be cached.
        final failed = await service.search(
          '范特西',
          sources: const {AlbumCoverSource.itunes},
        );
        expect(failed.candidates, isEmpty);
        expect(failed.failedSources[AlbumCoverSource.itunes], contains('频繁'));
        expect(calls, 1);

        // 2. Two concurrent identical searches must coalesce into 1 network call.
        failNext = false;
        final f1 = service.search(
          '范特西',
          sources: const {AlbumCoverSource.itunes},
        );
        final f2 = service.search(
          '范特西',
          sources: const {AlbumCoverSource.itunes},
        );
        await Future<void>.delayed(Duration.zero);
        expect(calls, 2);
        gate.complete();
        final results = await Future.wait([f1, f2]);
        expect(results[0].candidates, hasLength(1));
        expect(results[1].candidates, hasLength(1));
        expect(calls, 2);
      },
    );

    test(
      'dispose unblocks queued concurrency waiters and rejects new calls',
      () async {
        final blocker = Completer<AlbumCoverRawHttpResponse>();
        var started = 0;
        final service = HttpAlbumCoverSearchService(
          defaultTempDirectory: tempDir,
          maxConcurrentRequests: 1,
          httpSender: (uri, headers) {
            started++;
            return blocker.future;
          },
        );

        final first = service.downloadCover(
          const AlbumCoverCandidate(
            id: 'c1',
            source: AlbumCoverSource.itunes,
            title: 'A',
            artist: 'B',
            imageUrl: 'https://is1-ssl.mzstatic.com/image/1000x1000bb.jpg',
            previewUrl: '',
          ),
        );
        final second = service.downloadCover(
          const AlbumCoverCandidate(
            id: 'c2',
            source: AlbumCoverSource.itunes,
            title: 'A',
            artist: 'B',
            imageUrl: 'https://is1-ssl.mzstatic.com/image/1000x1000bb.jpg',
            previewUrl: '',
          ),
        );

        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(started, 1);

        service.dispose();

        // Queued second call must unblock immediately with cancelled.
        await expectLater(
          second,
          throwsA(
            isA<AlbumCoverSearchException>().having(
              (e) => e.kind,
              'kind',
              AlbumCoverErrorKind.cancelled,
            ),
          ),
        );

        // Complete first blocker so future settles cleanly.
        blocker.complete(_bytesResponse(validPngBytes()));
        await expectLater(
          first,
          throwsA(
            isA<AlbumCoverSearchException>().having(
              (e) => e.kind,
              'kind',
              AlbumCoverErrorKind.cancelled,
            ),
          ),
        );

        // Subsequent calls after dispose must fail immediately.
        await expectLater(
          service.search('范特西'),
          throwsA(
            isA<AlbumCoverSearchException>().having(
              (e) => e.kind,
              'kind',
              AlbumCoverErrorKind.cancelled,
            ),
          ),
        );
      },
    );
  });

  group('HttpAlbumCoverSearchService download security & validation', () {
    const doubanCandidate = AlbumCoverCandidate(
      id: 'douban:42',
      source: AlbumCoverSource.douban,
      title: '范特西',
      artist: '周杰伦',
      imageUrl: 'https://img1.doubanio.com/view/subject/l/public/s42.jpg',
      previewUrl: 'https://img1.doubanio.com/view/subject/s/public/s42.jpg',
      headers: AlbumCoverSearchPolicy.doubanHeaders,
    );

    test('downloads valid PNG with scoped Douban Referer header', () async {
      String? capturedReferer;
      final service = HttpAlbumCoverSearchService(
        defaultTempDirectory: tempDir,
        httpSender: (uri, headers) async {
          capturedReferer = headers['Referer'];
          return _bytesResponse(
            validPngBytes(),
            headers: const {'content-type': 'image/png'},
          );
        },
      );
      addTearDown(service.dispose);

      final path = await service.downloadCover(doubanCandidate);
      expect(capturedReferer, 'https://music.douban.com/');
      expect(path, endsWith('.png'));
      expect(await File(path).readAsBytes(), validPngBytes());
    });

    test(
      'follows allowlisted redirect without leaking Douban Referer',
      () async {
        final seenHeaders = <String, Map<String, String>>{};
        final service = HttpAlbumCoverSearchService(
          defaultTempDirectory: tempDir,
          httpSender: (uri, headers) async {
            seenHeaders[uri.host] = Map<String, String>.from(headers);
            if (uri.host == 'coverartarchive.org') {
              return _bytesResponse(
                const [],
                statusCode: 302,
                headers: const {
                  'location':
                      'https://ia801.us.archive.org/12/items/mbid-1/cover.jpg',
                },
              );
            }
            return _bytesResponse(
              validJpegBytes(),
              headers: const {'content-type': 'image/jpeg'},
            );
          },
        );
        addTearDown(service.dispose);

        final path = await service.downloadCover(
          const AlbumCoverCandidate(
            id: 'mb:1',
            source: AlbumCoverSource.musicBrainz,
            title: 'Loveless',
            artist: 'my bloody valentine',
            imageUrl: 'https://coverartarchive.org/release/abcd-1234/front-500',
            previewUrl:
                'https://coverartarchive.org/release/abcd-1234/front-250',
          ),
        );

        expect(path, endsWith('.jpg'));
        expect(
          seenHeaders['coverartarchive.org']?.containsKey('Referer'),
          isFalse,
        );
        expect(
          seenHeaders['ia801.us.archive.org']?.containsKey('Referer'),
          isFalse,
        );
      },
    );

    test('blocks redirect to non-allowlisted host or HTTP downgrade', () async {
      final service = HttpAlbumCoverSearchService(
        defaultTempDirectory: tempDir,
        httpSender: (uri, headers) async {
          return _bytesResponse(
            const [],
            statusCode: 302,
            headers: const {'location': 'https://evil.example.com/steal.jpg'},
          );
        },
      );
      addTearDown(service.dispose);

      await expectLater(
        service.downloadCover(
          const AlbumCoverCandidate(
            id: 'mb:bad-redirect',
            source: AlbumCoverSource.musicBrainz,
            title: 'Test',
            artist: 'Artist',
            imageUrl: 'https://coverartarchive.org/release/abcd-1234/front-500',
            previewUrl: '',
          ),
        ),
        throwsA(
          isA<AlbumCoverSearchException>().having(
            (e) => e.kind,
            'kind',
            AlbumCoverErrorKind.disallowedRedirect,
          ),
        ),
      );
      expect(tempDir.listSync(), isEmpty);
    });

    test(
      'rejects HTTP timeout, non-200, oversized image, non-image body, and corrupted bytes with zero leftover files',
      () async {
        // 1. Timeout
        final timeoutService = HttpAlbumCoverSearchService(
          defaultTempDirectory: tempDir,
          downloadTimeout: const Duration(milliseconds: 30),
          httpSender: (uri, headers) async {
            await Future<void>.delayed(const Duration(milliseconds: 120));
            return _bytesResponse(validPngBytes());
          },
        );
        addTearDown(timeoutService.dispose);
        await expectLater(
          timeoutService.downloadCover(
            const AlbumCoverCandidate(
              id: 't1',
              source: AlbumCoverSource.itunes,
              title: 'A',
              artist: 'B',
              imageUrl: 'https://is1-ssl.mzstatic.com/image/1000x1000bb.jpg',
              previewUrl: '',
            ),
          ),
          throwsA(
            isA<AlbumCoverSearchException>().having(
              (e) => e.kind,
              'kind',
              AlbumCoverErrorKind.timeout,
            ),
          ),
        );

        // 2. Oversized image
        var abortedOversize = false;
        final oversizeService = HttpAlbumCoverSearchService(
          defaultTempDirectory: tempDir,
          maxImageBytes: 32,
          httpSender: (uri, headers) async {
            return AlbumCoverRawHttpResponse(
              statusCode: 200,
              headers: const {'content-type': 'image/png'},
              byteStream: Stream<List<int>>.value(validPngBytes()),
              abort: () async => abortedOversize = true,
            );
          },
        );
        addTearDown(oversizeService.dispose);
        await expectLater(
          oversizeService.downloadCover(
            const AlbumCoverCandidate(
              id: 't2',
              source: AlbumCoverSource.itunes,
              title: 'A',
              artist: 'B',
              imageUrl: 'https://is1-ssl.mzstatic.com/image/1000x1000bb.jpg',
              previewUrl: '',
            ),
          ),
          throwsA(
            isA<AlbumCoverSearchException>().having(
              (e) => e.kind,
              'kind',
              AlbumCoverErrorKind.responseTooLarge,
            ),
          ),
        );
        expect(abortedOversize, isTrue);

        // 3. Non-image HTML body & wrong Content-Type
        final htmlService = HttpAlbumCoverSearchService(
          defaultTempDirectory: tempDir,
          httpSender: (uri, headers) async => _bytesResponse(
            utf8.encode('<html>error</html>'),
            headers: const {'content-type': 'text/html'},
          ),
        );
        addTearDown(htmlService.dispose);
        await expectLater(
          htmlService.downloadCover(
            const AlbumCoverCandidate(
              id: 't3',
              source: AlbumCoverSource.itunes,
              title: 'A',
              artist: 'B',
              imageUrl: 'https://is1-ssl.mzstatic.com/image/1000x1000bb.jpg',
              previewUrl: '',
            ),
          ),
          throwsA(
            isA<AlbumCoverSearchException>().having(
              (e) => e.kind,
              'kind',
              AlbumCoverErrorKind.invalidImage,
            ),
          ),
        );

        // 4. Corrupted/truncated image bytes
        final corruptService = HttpAlbumCoverSearchService(
          defaultTempDirectory: tempDir,
          httpSender: (uri, headers) async => _bytesResponse(
            const [0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02, 0x03],
            headers: const {'content-type': 'image/png'},
          ),
        );
        addTearDown(corruptService.dispose);
        await expectLater(
          corruptService.downloadCover(
            const AlbumCoverCandidate(
              id: 't4',
              source: AlbumCoverSource.itunes,
              title: 'A',
              artist: 'B',
              imageUrl: 'https://is1-ssl.mzstatic.com/image/1000x1000bb.jpg',
              previewUrl: '',
            ),
          ),
          throwsA(
            isA<AlbumCoverSearchException>().having(
              (e) => e.kind,
              'kind',
              AlbumCoverErrorKind.invalidImage,
            ),
          ),
        );

        expect(tempDir.listSync(), isEmpty);
      },
    );

    test(
      'falls back to previewUrl when high-res imageUrl returns 404',
      () async {
        final requested = <String>[];
        final service = HttpAlbumCoverSearchService(
          defaultTempDirectory: tempDir,
          httpSender: (uri, headers) async {
            requested.add(uri.toString());
            if (uri.path.contains('/l/public/')) {
              return _bytesResponse(const [], statusCode: 404);
            }
            return _bytesResponse(
              validJpegBytes(),
              headers: const {'content-type': 'image/jpeg'},
            );
          },
        );
        addTearDown(service.dispose);

        final path = await service.downloadCover(doubanCandidate);
        expect(requested, [
          doubanCandidate.imageUrl,
          doubanCandidate.previewUrl,
        ]);
        expect(await File(path).exists(), isTrue);
      },
    );

    test(
      'deleteTemporaryCover deletes only files inside managed temp directory',
      () async {
        final externalDir = await Directory.systemTemp.createTemp('ext_cover_');
        addTearDown(() async {
          if (await externalDir.exists()) {
            await externalDir.delete(recursive: true);
          }
        });
        final externalFile = File(
          '${externalDir.path}${Platform.pathSeparator}keep_me.jpg',
        );
        await externalFile.writeAsBytes(validJpegBytes());

        final service = HttpAlbumCoverSearchService(
          defaultTempDirectory: tempDir,
          httpSender: (uri, headers) async => _bytesResponse(
            validPngBytes(),
            headers: const {'content-type': 'image/png'},
          ),
        );
        addTearDown(service.dispose);

        final tempCover = await service.downloadCover(doubanCandidate);
        expect(await File(tempCover).exists(), isTrue);

        await service.deleteTemporaryCover(tempCover);
        expect(await File(tempCover).exists(), isFalse);

        await service.deleteTemporaryCover(externalFile.path);
        expect(await externalFile.exists(), isTrue);

        // Symlink inside temp directory pointing outside must NOT delete target.
        final linkPath =
            '${tempDir.path}${Platform.pathSeparator}evil_link.jpg';
        final link = Link(linkPath);
        await link.create(externalFile.path);
        await service.deleteTemporaryCover(linkPath);
        expect(await externalFile.exists(), isTrue);
      },
    );

    test(
      'supports chunked image response without Content-Length and rejects 404/429',
      () async {
        final bytes = validPngBytes();
        final service = HttpAlbumCoverSearchService(
          defaultTempDirectory: tempDir,
          httpSender: (uri, headers) async {
            if (uri.path.contains('notfound')) {
              return _bytesResponse(const [], statusCode: 404);
            }
            if (uri.path.contains('ratelimit')) {
              return _bytesResponse(const [], statusCode: 429);
            }
            return AlbumCoverRawHttpResponse(
              statusCode: 200,
              headers: const {'content-type': 'image/png'},
              contentLength: -1,
              byteStream: Stream<List<int>>.fromIterable([
                bytes.sublist(0, 16),
                bytes.sublist(16),
              ]),
            );
          },
        );
        addTearDown(service.dispose);

        final path = await service.downloadCover(
          const AlbumCoverCandidate(
            id: 'chunked',
            source: AlbumCoverSource.itunes,
            title: 'A',
            artist: 'B',
            imageUrl: 'https://is1-ssl.mzstatic.com/image/chunked.png',
            previewUrl: '',
          ),
        );
        expect(await File(path).readAsBytes(), bytes);

        await expectLater(
          service.downloadCover(
            const AlbumCoverCandidate(
              id: '404',
              source: AlbumCoverSource.itunes,
              title: 'A',
              artist: 'B',
              imageUrl: 'https://is1-ssl.mzstatic.com/image/notfound.png',
              previewUrl: '',
            ),
          ),
          throwsA(
            isA<AlbumCoverSearchException>().having(
              (e) => e.kind,
              'kind',
              AlbumCoverErrorKind.notFound,
            ),
          ),
        );

        await expectLater(
          service.downloadCover(
            const AlbumCoverCandidate(
              id: '429',
              source: AlbumCoverSource.itunes,
              title: 'A',
              artist: 'B',
              imageUrl: 'https://is1-ssl.mzstatic.com/image/ratelimit.png',
              previewUrl: '',
            ),
          ),
          throwsA(
            isA<AlbumCoverSearchException>().having(
              (e) => e.kind,
              'kind',
              AlbumCoverErrorKind.rateLimited,
            ),
          ),
        );
      },
    );
  });
}
