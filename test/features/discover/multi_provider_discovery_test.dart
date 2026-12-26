import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/composite_music_discovery_service.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/file_discover_search_history_store.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/internet_archive_audio_service.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/radio_browser_music_provider.dart';
import 'package:lyric_forge_ktv/features/discover/domain/models/open_audio_models.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/music_resource_provider.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/open_audio_discovery_service.dart';

void main() {
  test(
    'InternetArchiveAudioService builds advanced artist/album/track/kind queries',
    () {
      final q = InternetArchiveAudioService.buildAdvancedSearchQuery(
        const MusicResourceSearchQuery(
          keyword: 'tape',
          artist: 'Derek Bailey',
          album: 'Improvisation',
          track: 'Side A',
          preset: OpenAudioPreset.freeJazz,
          kind: MusicResourceKind.liveRecording,
        ),
      );
      expect(q, contains('mediatype:audio'));
      expect(q, contains('creator:("Derek Bailey")'));
      expect(q, contains('title:("Improvisation")'));
      expect(q, contains('(title:("Side A") OR description:("Side A"))'));
      expect(q, contains('collection:etree'));
    },
  );

  test(
    'InternetArchiveAudioService retries 503, deduplicates results, and parses expanded formats',
    () async {
      var searchAttempts = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        if (request.uri.path == '/advancedsearch.php') {
          searchAttempts++;
          if (searchAttempts == 1) {
            request.response.statusCode = HttpStatus.serviceUnavailable;
            await request.response.close();
            return;
          }
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'response': {
                  'numFound': 2,
                  'docs': [
                    {
                      'identifier': 'live-noise-1998',
                      'title': 'Live Noise 1998',
                      'creator': 'Merz Unit',
                      'year': '1998',
                      'downloads': 500,
                      'collection': ['etree'],
                    },
                    {
                      'identifier': 'live-noise-1998',
                      'title': 'Duplicate Entry',
                      'creator': 'Merz Unit',
                    },
                  ],
                },
              }),
            );
          await request.response.close();
          return;
        }
        if (request.uri.path == '/metadata/live-noise-1998') {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'files': [
                  {'name': '01_intro.opus', 'title': 'Intro', 'size': '1024'},
                  {
                    'name': '02_feedback.aiff',
                    'title': 'Feedback',
                    'size': '4096',
                  },
                  {'name': 'cover.jpg', 'size': '500'},
                ],
              }),
            );
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });

      final service = InternetArchiveAudioService(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        retryBaseDelay: const Duration(milliseconds: 5),
      );
      addTearDown(service.dispose);

      final page = await service.searchResources(
        const MusicResourceSearchQuery(keyword: 'noise', pageSize: 10),
      );
      expect(searchAttempts, 2);
      expect(page.releases, hasLength(1));
      expect(page.releases.single.kind, MusicResourceKind.liveRecording);
      expect(
        page.releases.single.sourceUrl?.toString(),
        'http://127.0.0.1:${server.port}/details/live-noise-1998',
      );

      final tracks = await service.fetchReleaseTracks(page.releases.single);
      expect(tracks.map((t) => t.format).toList(), ['opus', 'aiff']);
    },
  );

  test(
    'RadioBrowserMusicProvider parses stations, builds stream track, and rejects offline download',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        expect(request.uri.path, '/json/stations/search');
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode([
              {
                'stationuuid': 'st-1',
                'name': 'NTS Experimental',
                'url_resolved': 'https://stream.example.org/nts.mp3',
                'homepage': 'https://www.nts.live',
                'country': 'UK',
                'tags': 'experimental,free jazz',
                'codec': 'MP3',
                'bitrate': 192,
                'clickcount': 420,
              },
            ]),
          );
        await request.response.close();
      });

      final provider = RadioBrowserMusicProvider(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      );
      addTearDown(provider.dispose);

      final page = await provider.searchResources(
        const MusicResourceSearchQuery(
          preset: OpenAudioPreset.experimentalNoise,
        ),
      );
      expect(page.releases, hasLength(1));
      expect(
        page.releases.single.providerId,
        RadioBrowserMusicProvider.kProviderId,
      );
      expect(page.releases.single.kind, MusicResourceKind.radioRecording);

      final tracks = await provider.fetchReleaseTracks(page.releases.single);
      expect(tracks, hasLength(1));
      expect(
        tracks.single.downloadUri.toString(),
        'https://stream.example.org/nts.mp3',
      );

      expect(
        () => provider.downloadTrack(track: tracks.single),
        throwsUnsupportedError,
      );
    },
  );

  test(
    'CompositeMusicDiscoveryService isolates failing provider and merges healthy provider results',
    () async {
      final composite = CompositeMusicDiscoveryService(
        providers: <MusicResourceProvider>[
          _StaticProvider(
            providerId: 'p1',
            displayName: 'Healthy Provider',
            releases: const [
              OpenAudioRelease(id: 'r1', title: 'Drone 1', providerId: 'p1'),
            ],
          ),
          _FailingProvider(providerId: 'p2', displayName: 'Flaky Provider'),
        ],
      );

      final page = await composite.searchResources(
        const MusicResourceSearchQuery(keyword: 'drone'),
      );
      expect(page.releases, hasLength(1));
      expect(page.releases.single.title, 'Drone 1');
      expect(page.providerIssues, hasLength(1));
      expect(page.providerIssues.single.providerName, 'Flaky Provider');
    },
  );

  test(
    'FileDiscoverSearchHistoryStore persists history dedup and saved searches',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('discover_hist_');
      addTearDown(() => tempDir.delete(recursive: true));
      final storeFile = File('${tempDir.path}/history.json');

      final store = FileDiscoverSearchHistoryStore(
        fileResolver: () async => storeFile,
      );

      await store.recordQuery('free jazz');
      await store.recordQuery('harsh noise');
      final history = await store.recordQuery('Free Jazz');
      expect(history, ['Free Jazz', 'harsh noise']);

      final savedEntry = SavedSearchEntry(
        id: 's1',
        label: '自由爵士 · Derek Bailey',
        keyword: 'Derek Bailey',
        presetId: OpenAudioPreset.freeJazz.id,
        createdAt: DateTime.utc(2026, 1, 1),
      );
      await store.saveSearch(savedEntry);

      final reloaded = FileDiscoverSearchHistoryStore(
        fileResolver: () async => storeFile,
      );
      expect(await reloaded.loadHistory(), ['Free Jazz', 'harsh noise']);
      final saved = await reloaded.loadSavedSearches();
      expect(saved, hasLength(1));
      expect(saved.single.keyword, 'Derek Bailey');

      await reloaded.removeSavedSearch('s1');
      expect(await reloaded.loadSavedSearches(), isEmpty);
    },
  );
}

class _StaticProvider implements MusicResourceProvider {
  @override
  final String providerId;
  @override
  final String displayName;
  final List<OpenAudioRelease> releases;

  _StaticProvider({
    required this.providerId,
    required this.displayName,
    required this.releases,
  });

  @override
  Set<MusicResourceKind> get supportedKinds => const {MusicResourceKind.album};

  @override
  Future<MusicSearchPage> searchResources(
    MusicResourceSearchQuery query,
  ) async =>
      MusicSearchPage(releases: releases, page: query.page, hasMore: false);

  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(
    OpenAudioRelease release,
  ) async => const [];

  @override
  Uri resolveDownloadUri(OpenAudioTrack track) => track.downloadUri;

  @override
  Future<String> downloadTrack({
    required OpenAudioTrack track,
    OpenAudioDownloadProgress? onProgress,
  }) async => '/tmp/a.mp3';

  @override
  Future<void> dispose() async {}
}

class _FailingProvider extends _StaticProvider {
  _FailingProvider({required super.providerId, required super.displayName})
    : super(releases: const []);

  @override
  Future<MusicSearchPage> searchResources(
    MusicResourceSearchQuery query,
  ) async {
    throw const SocketException('simulated upstream outage');
  }
}
