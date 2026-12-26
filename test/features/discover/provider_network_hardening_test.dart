import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/core/network/http_range_downloader.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/composite_music_discovery_service.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/ubuweb_sound_music_provider.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/wikimedia_commons_music_provider.dart';
import 'package:lyric_forge_ktv/features/discover/domain/models/open_audio_models.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/music_resource_provider.dart';

void main() {
  group('WikimediaCommonsMusicProvider network & security hardening', () {
    test(
      'validates URL protocol/trusted host, blocks untrusted redirects, and enforces redirect hop limit',
      () async {
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = previousOverrides);

        final tempDir = await Directory.systemTemp.createTemp('wm_sec_');
        addTearDown(() => tempDir.delete(recursive: true));

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          if (req.uri.path == '/redirect-evil') {
            req.response
              ..statusCode = HttpStatus.found
              ..headers.set(
                HttpHeaders.locationHeader,
                'https://evil.untrusted.example/payload.ogg',
              );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/redirect-loop') {
            req.response
              ..statusCode = HttpStatus.found
              ..headers.set(HttpHeaders.locationHeader, '/redirect-loop');
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        });

        final provider = WikimediaCommonsMusicProvider(
          apiUri: Uri.parse('http://127.0.0.1:${server.port}/w/api.php'),
          downloadRootResolver: () async => tempDir.path,
          retryBaseDelay: const Duration(milliseconds: 5),
          maxRedirects: 2,
        );
        addTearDown(provider.dispose);

        // Protocol & domain checks
        expect(
          provider.isTrustedUrl(
            Uri.parse('https://upload.wikimedia.org/a.ogg'),
          ),
          isTrue,
        );
        expect(provider.isTrustedUrl(Uri.parse('file:///etc/passwd')), isFalse);
        expect(
          provider.isTrustedUrl(Uri.parse('https://evil.example.com/a.ogg')),
          isFalse,
        );
        expect(
          provider.isTrustedUrl(Uri.parse('http://upload.wikimedia.org/a.ogg')),
          isFalse,
        );

        // Untrusted track URL rejected before downloader
        final untrustedTrack = OpenAudioTrack(
          releaseId: 'wm:1',
          fileName: 'evil.ogg',
          title: 'Evil',
          format: 'ogg',
          downloadUri: Uri.parse('https://evil.example.com/evil.ogg'),
          providerId: WikimediaCommonsMusicProvider.kProviderId,
        );
        await expectLater(
          () => provider.downloadTrack(track: untrustedTrack),
          throwsA(isA<HttpException>()),
        );

        // Untrusted redirect during download blocked
        final evilRedirectTrack = OpenAudioTrack(
          releaseId: 'wm:2',
          fileName: 'r.ogg',
          title: 'Redirect',
          format: 'ogg',
          downloadUri: Uri.parse(
            'http://127.0.0.1:${server.port}/redirect-evil',
          ),
          providerId: WikimediaCommonsMusicProvider.kProviderId,
        );
        await expectLater(
          () => provider.downloadTrack(track: evilRedirectTrack),
          throwsA(isA<HttpRangeDownloadException>()),
        );

        // Redirect loop blocked
        final loopTrack = OpenAudioTrack(
          releaseId: 'wm:3',
          fileName: 'loop.ogg',
          title: 'Loop',
          format: 'ogg',
          downloadUri: Uri.parse(
            'http://127.0.0.1:${server.port}/redirect-loop',
          ),
          providerId: WikimediaCommonsMusicProvider.kProviderId,
        );
        await expectLater(
          () => provider.downloadTrack(track: loopTrack),
          throwsA(
            isA<HttpRangeDownloadException>().having(
              (e) => e.message,
              'message',
              contains('重定向次数超过上限'),
            ),
          ),
        );
      },
    );

    test(
      'handles 403/404 fail-fast, retries 429/500 with backoff, deduplicates pages, and respects cancellation',
      () async {
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = previousOverrides);

        final tempDir = await Directory.systemTemp.createTemp('wm_retry_');
        addTearDown(() => tempDir.delete(recursive: true));

        var mode = '403';
        var attempts = 0;

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          attempts++;
          if (mode == '403') {
            req.response.statusCode = HttpStatus.forbidden;
            await req.response.close();
            return;
          }
          if (mode == '404') {
            req.response.statusCode = HttpStatus.notFound;
            await req.response.close();
            return;
          }
          if (mode == '429_then_ok' && attempts == 1) {
            req.response
              ..statusCode = 429
              ..headers.set(HttpHeaders.retryAfterHeader, '0');
            await req.response.close();
            return;
          }
          if (mode == '500_then_ok' && attempts == 1) {
            req.response.statusCode = HttpStatus.internalServerError;
            await req.response.close();
            return;
          }

          final offset =
              int.tryParse(req.uri.queryParameters['gsroffset'] ?? '0') ?? 0;
          final pages = offset == 0
              ? <String, Object?>{
                  '1': <String, Object?>{
                    'pageid': 1,
                    'title': 'File:Track_A.ogg',
                    'imageinfo': <Object?>[
                      <String, Object?>{
                        'url': 'http://127.0.0.1:${server.port}/a.ogg',
                        'mime': 'audio/ogg',
                      },
                    ],
                  },
                }
              : <String, Object?>{
                  // Duplicate page 1 item + 1 new item, no continue => end of pagination
                  '1': <String, Object?>{
                    'pageid': 1,
                    'title': 'File:Track_A.ogg',
                    'imageinfo': <Object?>[
                      <String, Object?>{
                        'url': 'http://127.0.0.1:${server.port}/a.ogg',
                        'mime': 'audio/ogg',
                      },
                    ],
                  },
                  '2': <String, Object?>{
                    'pageid': 2,
                    'title': 'File:Track_B.ogg',
                    'imageinfo': <Object?>[
                      <String, Object?>{
                        'url': 'http://127.0.0.1:${server.port}/b.ogg',
                        'mime': 'audio/ogg',
                      },
                    ],
                  },
                };

          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, Object?>{
                if (offset == 0) 'continue': <String, Object?>{'gsroffset': 1},
                'query': <String, Object?>{'pages': pages},
              }),
            );
          await req.response.close();
        });

        final provider = WikimediaCommonsMusicProvider(
          apiUri: Uri.parse('http://127.0.0.1:${server.port}/w/api.php'),
          downloadRootResolver: () async => tempDir.path,
          maxRetries: 2,
          retryBaseDelay: const Duration(milliseconds: 5),
        );
        addTearDown(provider.dispose);

        // 403 fail-fast (1 attempt, no retries)
        attempts = 0;
        mode = '403';
        await expectLater(
          () => provider.searchResources(
            const MusicResourceSearchQuery(keyword: 'test'),
          ),
          throwsA(isA<HttpException>()),
        );
        expect(attempts, 1);

        // 404 fail-fast (1 attempt, no retries)
        attempts = 0;
        mode = '404';
        await expectLater(
          () => provider.searchResources(
            const MusicResourceSearchQuery(keyword: 'test'),
          ),
          throwsA(isA<HttpException>()),
        );
        expect(attempts, 1);

        // 429 retries and recovers
        attempts = 0;
        mode = '429_then_ok';
        final page1 = await provider.searchResources(
          const MusicResourceSearchQuery(
            keyword: 'dupcheck',
            page: 1,
            pageSize: 1,
          ),
        );
        expect(attempts, 2);
        expect(page1.releases, hasLength(1));
        expect(page1.hasMore, isTrue);

        // 500 retries and recovers + page 2 deduplicates Track_A and terminates
        attempts = 0;
        mode = '500_then_ok';
        final page2 = await provider.searchResources(
          const MusicResourceSearchQuery(
            keyword: 'dupcheck',
            page: 2,
            pageSize: 1,
          ),
        );
        expect(attempts, 2);
        expect(page2.releases, hasLength(1));
        expect(page2.releases.single.title, 'Track B');
        expect(page2.hasMore, isFalse);

        // Cancellation token aborts immediately
        final token = HttpRangeCancellationToken()..cancel();
        await expectLater(
          () => provider.searchResources(
            const MusicResourceSearchQuery(keyword: 'cancelled'),
            cancelToken: token,
          ),
          throwsA(
            isA<HttpRangeDownloadException>().having(
              (e) => e.isCancelled,
              'isCancelled',
              isTrue,
            ),
          ),
        );
      },
    );
  });

  group(
    'UbuWebSoundMusicProvider HTML resilience, cache TTL & Composite isolation',
    () {
      test(
        'parses root-relative links & <audio>/<source> tags, diagnoses HTML failure, and refreshes expired cache',
        () async {
          final previousOverrides = HttpOverrides.current;
          HttpOverrides.global = null;
          addTearDown(() => HttpOverrides.global = previousOverrides);

          final tempDir = await Directory.systemTemp.createTemp('ubu_hard_');
          addTearDown(() => tempDir.delete(recursive: true));

          var indexVersion = 1;
          var brokenHtml = false;
          var indexHits = 0;

          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => server.close(force: true));

          server.listen((req) async {
            if (req.uri.path == '/sound/index.html') {
              indexHits++;
              req.response
                ..statusCode = HttpStatus.ok
                ..headers.contentType = ContentType.html
                ..write(
                  brokenHtml
                      ? '<html><body><p>Maintenance page</p></body></html>'
                      : indexVersion == 1
                      ? '<html><body><a href="/sound/stockhausen.html">Karlheinz Stockhausen</a></body></html>'
                      : '<html><body><a href="/sound/xenakis.html">Iannis Xenakis</a></body></html>',
                );
              await req.response.close();
              return;
            }
            if (req.uri.path == '/sound/stockhausen.html') {
              req.response
                ..statusCode = HttpStatus.ok
                ..headers.contentType = ContentType.html
                ..write('''
                <html><body>
                  <audio src="/media/kontakte.mp3"></audio>
                  <source src="https://evil.example.com/steal.mp3">
                </body></html>
              ''');
              await req.response.close();
              return;
            }
            req.response.statusCode = HttpStatus.notFound;
            await req.response.close();
          });

          var clock = DateTime.utc(2026, 1, 1, 12, 0);
          final provider = UbuWebSoundMusicProvider(
            baseUri: Uri.parse('http://127.0.0.1:${server.port}/sound/'),
            downloadRootResolver: () async => tempDir.path,
            cacheTtl: const Duration(minutes: 10),
            now: () => clock,
            retryBaseDelay: const Duration(milliseconds: 5),
          );
          addTearDown(provider.dispose);

          // 1. Broken HTML throws diagnostic FormatException and is NOT cached.
          brokenHtml = true;
          await expectLater(
            () => provider.searchResources(const MusicResourceSearchQuery()),
            throwsA(isA<FormatException>()),
          );
          brokenHtml = false;

          // 2. Root-relative directory link works and caches.
          final r1 = await provider.searchResources(
            const MusicResourceSearchQuery(),
          );
          expect(r1.releases.single.title, 'Karlheinz Stockhausen');
          final hitsAfterFirst = indexHits;

          // Cached within TTL
          await provider.searchResources(const MusicResourceSearchQuery());
          expect(indexHits, hitsAfterFirst);

          // 3. <audio src> parsed, untrusted off-domain <source> filtered out.
          final tracks = await provider.fetchReleaseTracks(r1.releases.single);
          expect(tracks, hasLength(1));
          expect(tracks.single.fileName, 'kontakte.mp3');

          // 4. Advance clock past TTL -> re-fetches updated directory!
          indexVersion = 2;
          clock = clock.add(const Duration(minutes: 15));
          final r2 = await provider.searchResources(
            const MusicResourceSearchQuery(),
          );
          expect(r2.releases.single.title, 'Iannis Xenakis');
          expect(indexHits, hitsAfterFirst + 1);
        },
      );

      test(
        'CompositeMusicDiscoveryService isolates failing/timing-out provider so healthy provider succeeds',
        () async {
          final composite = CompositeMusicDiscoveryService(
            providerTimeout: const Duration(milliseconds: 100),
            providers: <MusicResourceProvider>[
              _FailingProvider(),
              _HangingProvider(),
              _HealthyProvider(),
            ],
          );

          final page = await composite.searchResources(
            const MusicResourceSearchQuery(keyword: 'drone'),
          );

          expect(page.releases, hasLength(1));
          expect(page.releases.single.title, 'Healthy Archive Track');
          expect(page.providerIssues, hasLength(2));
          expect(
            page.providerIssues.map((i) => i.providerId),
            containsAll(<String>['failing_src', 'hanging_src']),
          );
        },
      );
    },
  );
}

class _FailingProvider implements MusicResourceProvider {
  @override
  String get providerId => 'failing_src';
  @override
  String get displayName => 'Failing Source';
  @override
  Set<MusicResourceKind> get supportedKinds => const {MusicResourceKind.track};
  @override
  Future<MusicSearchPage> searchResources(MusicResourceSearchQuery query) =>
      Future<MusicSearchPage>.error(const HttpException('HTTP 500'));
  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(OpenAudioRelease release) =>
      Future.value(const []);
  @override
  Uri resolveDownloadUri(OpenAudioTrack track) => track.downloadUri;
  @override
  Future<String> downloadTrack({
    required OpenAudioTrack track,
    void Function(int received, int? total)? onProgress,
  }) => Future.error(UnimplementedError());
  @override
  Future<void> dispose() async {}
}

class _HangingProvider implements MusicResourceProvider {
  @override
  String get providerId => 'hanging_src';
  @override
  String get displayName => 'Hanging Source';
  @override
  Set<MusicResourceKind> get supportedKinds => const {MusicResourceKind.track};
  @override
  Future<MusicSearchPage> searchResources(MusicResourceSearchQuery query) =>
      Completer<MusicSearchPage>().future;
  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(OpenAudioRelease release) =>
      Future.value(const []);
  @override
  Uri resolveDownloadUri(OpenAudioTrack track) => track.downloadUri;
  @override
  Future<String> downloadTrack({
    required OpenAudioTrack track,
    void Function(int received, int? total)? onProgress,
  }) => Future.error(UnimplementedError());
  @override
  Future<void> dispose() async {}
}

class _HealthyProvider implements MusicResourceProvider {
  @override
  String get providerId => 'healthy_src';
  @override
  String get displayName => 'Healthy Source';
  @override
  Set<MusicResourceKind> get supportedKinds => const {MusicResourceKind.track};
  @override
  Future<MusicSearchPage> searchResources(
    MusicResourceSearchQuery query,
  ) async {
    return const MusicSearchPage(
      releases: <OpenAudioRelease>[
        OpenAudioRelease(
          id: 'healthy_1',
          title: 'Healthy Archive Track',
          providerId: 'healthy_src',
          sourceName: 'Healthy Source',
        ),
      ],
      page: 1,
      hasMore: false,
    );
  }

  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(OpenAudioRelease release) =>
      Future.value(const []);
  @override
  Uri resolveDownloadUri(OpenAudioTrack track) => track.downloadUri;
  @override
  Future<String> downloadTrack({
    required OpenAudioTrack track,
    void Function(int received, int? total)? onProgress,
  }) => Future.error(UnimplementedError());
  @override
  Future<void> dispose() async {}
}
