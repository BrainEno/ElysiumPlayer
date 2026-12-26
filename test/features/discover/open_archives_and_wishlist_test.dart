import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/file_collector_wishlist_store.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/ubuweb_sound_music_provider.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/wikimedia_commons_music_provider.dart';
import 'package:lyric_forge_ktv/features/discover/domain/models/collector_wishlist_models.dart';
import 'package:lyric_forge_ktv/features/discover/domain/models/open_audio_models.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/collector_wishlist_matcher.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/collector_wishlist_parser.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/collector_wishlist_store.dart';
import 'package:lyric_forge_ktv/features/discover/presentation/widgets/collector_wishlist_sheet.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_library_entry.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_library_repository.dart';

void main() {
  group('WikimediaCommonsMusicProvider', () {
    test(
      'searches audio files, filters non-audio, and downloads track',
      () async {
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = previousOverrides);

        final tempDir = await Directory.systemTemp.createTemp('wm_provider_');
        addTearDown(() => tempDir.delete(recursive: true));

        final audioPayload = List<int>.generate(256, (i) => i % 251);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          if (req.uri.path == '/w/api.php') {
            final jsonBody = jsonEncode(<String, Object?>{
              'continue': <String, Object?>{'gsroffset': 10},
              'query': <String, Object?>{
                'pages': <String, Object?>{
                  '101': <String, Object?>{
                    'pageid': 101,
                    'title': 'File:Tape_Loop_Study_1974.ogg',
                    'imageinfo': <Object?>[
                      <String, Object?>{
                        'url': 'http://127.0.0.1:${server.port}/audio/loop.ogg',
                        'descriptionurl':
                            'https://commons.wikimedia.org/wiki/File:Tape_Loop_Study_1974.ogg',
                        'size': audioPayload.length,
                        'mime': 'audio/ogg',
                        'extmetadata': <String, Object?>{
                          'Artist': <String, Object?>{
                            'value': '<b>Archive Unit</b>',
                          },
                          'DateTimeOriginal': <String, Object?>{
                            'value': '1974-05-01',
                          },
                        },
                      },
                    ],
                  },
                  '102': <String, Object?>{
                    'pageid': 102,
                    'title': 'File:Not_Audio_Cover.png',
                    'imageinfo': <Object?>[
                      <String, Object?>{
                        'url': 'http://127.0.0.1:${server.port}/img/cover.png',
                        'size': 120,
                        'mime': 'image/png',
                      },
                    ],
                  },
                },
              },
            });
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(jsonBody);
            await req.response.close();
            return;
          }
          if (req.uri.path == '/audio/loop.ogg') {
            req.response
              ..statusCode = HttpStatus.ok
              ..contentLength = audioPayload.length
              ..add(audioPayload);
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        });

        final provider = WikimediaCommonsMusicProvider(
          apiUri: Uri.parse('http://127.0.0.1:${server.port}/w/api.php'),
          downloadRootResolver: () async => tempDir.path,
        );
        addTearDown(provider.dispose);

        final page = await provider.searchResources(
          const MusicResourceSearchQuery(keyword: 'tape loop'),
        );
        expect(page.releases, hasLength(1));
        expect(page.hasMore, isTrue);
        expect(page.releases.first.title, 'Tape Loop Study 1974');
        expect(page.releases.first.creator, 'Archive Unit');
        expect(page.releases.first.year, '1974');
        expect(
          page.releases.first.sourceUrl?.toString(),
          'https://commons.wikimedia.org/wiki/File:Tape_Loop_Study_1974.ogg',
        );

        final tracks = await provider.fetchReleaseTracks(page.releases.first);
        expect(tracks, hasLength(1));
        final savedPath = await provider.downloadTrack(track: tracks.first);
        expect(await File(savedPath).readAsBytes(), audioPayload);
      },
    );
  });

  group('UbuWebSoundMusicProvider', () {
    test(
      'parses directory index, filters artist, extracts mp3 links, and downloads',
      () async {
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = previousOverrides);

        final tempDir = await Directory.systemTemp.createTemp('ubu_provider_');
        addTearDown(() => tempDir.delete(recursive: true));

        final mp3Bytes = List<int>.generate(128, (i) => (i * 3) % 256);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          if (req.uri.path == '/sound/index.html') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.html
              ..write('''
              <html><body>
                <a href="parmegiani.html">Bernard Parmegiani</a>
                <a href="cage.html">John Cage</a>
              </body></html>
            ''');
            await req.response.close();
            return;
          }
          if (req.uri.path == '/sound/parmegiani.html') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.html
              ..write('''
              <html><body>
                <a href="/media/de_natura_01.mp3">De Natura Sonorum 01</a>
                <a href="/media/de_natura_01.mp3">Duplicate Link</a>
                <a href="notes.pdf">PDF Notes</a>
              </body></html>
            ''');
            await req.response.close();
            return;
          }
          if (req.uri.path == '/media/de_natura_01.mp3') {
            req.response
              ..statusCode = HttpStatus.ok
              ..contentLength = mp3Bytes.length
              ..add(mp3Bytes);
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        });

        final provider = UbuWebSoundMusicProvider(
          baseUri: Uri.parse('http://127.0.0.1:${server.port}/sound/'),
          downloadRootResolver: () async => tempDir.path,
        );
        addTearDown(provider.dispose);

        final page = await provider.searchResources(
          const MusicResourceSearchQuery(keyword: 'parmegiani'),
        );
        expect(page.releases, hasLength(1));
        expect(page.releases.first.title, 'Bernard Parmegiani');

        final tracks = await provider.fetchReleaseTracks(page.releases.first);
        expect(tracks, hasLength(1));
        expect(tracks.first.title, 'De Natura Sonorum 01');

        final savedPath = await provider.downloadTrack(track: tracks.first);
        expect(await File(savedPath).readAsBytes(), mp3Bytes);
      },
    );
  });

  group('CollectorWishlistParser, Matcher & Store', () {
    test(
      'parses Douban CSV with placeholders/dedup and matches local library',
      () {
        const csv =
            '\uFEFF标题,艺人,年份,标签\n'
            '"Machine Gun",Peter Brotzmann,1968,"Free Jazz,Avant-Garde"\n'
            '嗯…,Les Rallizes Denudes,1977,Noise\n'
            'De Natura Sonorum,Bernard Parmegiani,1975,Electroacoustic\n'
            '"Machine Gun",Peter Brotzmann,1968,Free Jazz\n';

        final parsed = CollectorWishlistParser.parseAuto(
          csv,
          fileName: 'douban-music-collect-20260417.notion.csv',
        );
        expect(parsed.items, hasLength(2));
        expect(parsed.skippedPlaceholderCount, 1);
        expect(parsed.duplicateCount, 1);

        final summary = CollectorWishlistMatcher.matchAgainstLibrary(
          items: parsed.items,
          libraryEntries: <LocalMediaLibraryEntry>[
            LocalMediaLibraryEntry(
              sourcePath:
                  '/music/Peter Brotzmann - Machine Gun (Remastered).flac',
              embeddedTitle: 'Machine Gun (Remastered)',
              embeddedArtist: 'Peter Brotzmann',
              embeddedAlbum: 'Machine Gun',
              format: 'flac',
              addedAt: DateTime(2026, 1, 1),
              lastSeenAt: DateTime(2026, 1, 1),
            ),
          ],
        );

        expect(summary.total, 2);
        expect(summary.ownedCount, 1);
        expect(summary.missingCount, 1);
        expect(summary.items.first.isOwned, isTrue);
        expect(summary.items.last.isOwned, isFalse);

        final links = CollectorLookupLinks.forItem(summary.items.last);
        expect(links.bandcamp.host, 'bandcamp.com');
        expect(links.ototoy.host, 'ototoy.jp');
        expect(links.discogs.host, 'www.discogs.com');
        expect(links.internetArchive.host, 'archive.org');
      },
    );

    test('FileCollectorWishlistStore persists and imports CSV files', () async {
      final tempDir = await Directory.systemTemp.createTemp('wishlist_store_');
      addTearDown(() => tempDir.delete(recursive: true));

      final store = FileCollectorWishlistStore(
        filePathResolver: () async => '${tempDir.path}/wishlist.json',
      );
      final csvFile = File('${tempDir.path}/douban.csv');
      await csvFile.writeAsString('标题,艺人,年份\nLama Rabi Rabi,Ghost,1996\n');

      final imported = await store.importFile(csvFile.path);
      expect(imported.items, hasLength(1));

      final loaded = await store.loadItems();
      expect(loaded, hasLength(1));
      expect(loaded.first.title, 'Lama Rabi Rabi');
      expect(loaded.first.artist, 'Ghost');
    });

    testWidgets(
      'CollectorWishlistSheet imports text, filters missing, and triggers search',
      (tester) async {
        final store = _InMemoryWishlistStore();
        final library = _FakeLibraryRepository(
          entries: <LocalMediaLibraryEntry>[
            LocalMediaLibraryEntry(
              sourcePath: '/music/Ruins - Hyderomastgroningem.flac',
              embeddedTitle: 'Hyderomastgroningem',
              embeddedArtist: 'Ruins',
              format: 'flac',
              addedAt: DateTime(2026, 1, 1),
              lastSeenAt: DateTime(2026, 1, 1),
            ),
          ],
        );

        String? searchedQuery;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CollectorWishlistSheet(
                store: store,
                localLibrary: library,
                onSearchInDiscover: (q) => searchedQuery = q,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byType(TextField),
          'Ruins - Hyderomastgroningem\nToshimaru Nakamura - NIMB #1',
        );
        await tester.tap(find.text('添加'));
        await tester.pumpAndSettle();

        expect(find.textContaining('共 2 条 · 本地已有 1 · 待收集 1'), findsOneWidget);

        await tester.tap(find.text('待收集 (1)'));
        await tester.pumpAndSettle();
        expect(find.text('NIMB #1'), findsOneWidget);
        expect(find.text('Hyderomastgroningem'), findsNothing);

        await tester.tap(find.text('站内搜'));
        await tester.pumpAndSettle();
        expect(searchedQuery, 'Toshimaru Nakamura NIMB #1');
      },
    );
  });
}

class _InMemoryWishlistStore implements CollectorWishlistStore {
  List<CollectorWishlistItem> _items = <CollectorWishlistItem>[];

  @override
  Future<List<CollectorWishlistItem>> loadItems() async =>
      List<CollectorWishlistItem>.of(_items);

  @override
  Future<CollectorWishlistParseResult> importText(
    String rawText, {
    String? sourceName,
  }) async {
    final parsed = CollectorWishlistParser.parseAuto(
      rawText,
      fileName: sourceName,
    );
    final byId = <String, CollectorWishlistItem>{
      for (final item in _items) item.id: item,
    };
    for (final item in parsed.items) {
      byId.putIfAbsent(item.id, () => item);
    }
    _items = byId.values.toList();
    return parsed;
  }

  @override
  Future<CollectorWishlistParseResult> importFile(String filePath) async =>
      const CollectorWishlistParseResult(items: <CollectorWishlistItem>[]);

  @override
  Future<void> removeItem(String id) async {
    _items = _items.where((item) => item.id != id).toList();
  }

  @override
  Future<void> clear() async {
    _items = <CollectorWishlistItem>[];
  }
}

class _FakeLibraryRepository implements LocalMediaLibraryRepository {
  final List<LocalMediaLibraryEntry> entries;

  _FakeLibraryRepository({this.entries = const <LocalMediaLibraryEntry>[]});

  @override
  Future<List<LocalMediaLibraryEntry>> getAll() async => entries;

  @override
  Future<LocalMediaLibraryEntry?> getByPath(String sourcePath) async => null;

  @override
  Future<List<LocalMediaLibraryEntry>> addPaths(Iterable<String> paths) async =>
      entries;

  @override
  Future<List<String>> getRoots() async => const <String>[];

  @override
  Future<void> addRoot(String rootPath) async {}

  @override
  Future<List<LocalMediaLibraryEntry>> refreshAvailability() async => entries;

  @override
  Future<List<LocalMediaLibraryEntry>> refreshFromRoots(
    Iterable<String> supportedExtensions,
  ) async => entries;

  @override
  Future<List<LocalMediaLibraryEntry>> refreshMetadata({
    bool force = false,
  }) async => entries;

  @override
  Future<void> remove(String sourcePath) async {}

  @override
  Future<void> removeMissing() async {}
}
