import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/default_user_resource_import_service.dart';
import 'package:lyric_forge_ktv/features/discover/domain/models/open_audio_models.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/music_resource_provider.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/open_audio_discovery_service.dart';
import 'package:lyric_forge_ktv/features/discover/presentation/discover_dependencies.dart';
import 'package:lyric_forge_ktv/features/discover/presentation/screens/mobile_open_audio_discover_screen.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_library_entry.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_library_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';

void main() {
  testWidgets(
    'MobileOpenAudioDiscoverScreen loads presets, plays and downloads to library',
    (tester) async {
      final discovery = _FakeDiscoveryService();
      final library = _FakeLocalLibraryRepository();
      final playback = _FakePlaybackSessionService();

      await tester.pumpWidget(
        MaterialApp(
          home: MobileOpenAudioDiscoverScreen(
            dependencies: OpenAudioDiscoverDependencies(
              discoveryService: discovery,
              localLibrary: library,
              playbackSession: playback,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('音频资源发现'), findsOneWidget);
      expect(find.text('No Wave Sessions'), findsOneWidget);
      expect(discovery.lastPreset, OpenAudioPreset.experimentalNoise);

      await tester.tap(find.text('自由爵士'));
      await tester.pumpAndSettle();
      expect(discovery.lastPreset, OpenAudioPreset.freeJazz);

      await tester.tap(find.text('No Wave Sessions'));
      await tester.pumpAndSettle();
      expect(find.text('Skronk Improv #1'), findsOneWidget);

      await tester.tap(find.text('Skronk Improv #1'));
      await tester.pumpAndSettle();
      expect(playback.queuedItems, hasLength(1));
      expect(playback.queuedItems.single.isRemoteStream, isTrue);

      await tester.tap(find.byTooltip('下载到手机曲库'));
      await tester.pumpAndSettle();
      expect(library.addedPaths, ['/tmp/skronk.mp3']);
    },
  );

  testWidgets(
    'Quick keyword chips trigger search and pagination appends deduplicated page 2',
    (tester) async {
      final discovery = _PaginatedFakeDiscoveryService();
      final library = _FakeLocalLibraryRepository();
      final playback = _FakePlaybackSessionService();

      await tester.pumpWidget(
        MaterialApp(
          home: MobileOpenAudioDiscoverScreen(
            dependencies: OpenAudioDiscoverDependencies(
              discoveryService: discovery,
              localLibrary: library,
              playbackSession: playback,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('# harsh noise'));
      await tester.pumpAndSettle();
      expect(discovery.lastQuery, 'harsh noise');
      expect(discovery.requestedPages, contains(1));

      // Scrolling toward the bottom triggers infinite scroll to fetch page 2.
      final pageTwoRelease = find.text('Page Two Release');
      await tester.scrollUntilVisible(
        pageTwoRelease,
        400,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();

      expect(discovery.requestedPages, contains(2));
      expect(pageTwoRelease, findsOneWidget);
      expect(find.text('Release 0'), findsNothing);
    },
  );

  testWidgets(
    'OpenAudioReleaseSheet pre-marks tracks already present in local library',
    (tester) async {
      final discovery = _FakeDiscoveryService();
      final library = _FakeLocalLibraryRepository(
        existing: <LocalMediaLibraryEntry>[
          LocalMediaLibraryEntry(
            sourcePath: '/Users/test/open_audio/nowave-01/01_skronk.mp3',
            embeddedTitle: 'Skronk Improv #1',
            format: 'mp3',
            addedAt: DateTime(2026, 1, 1),
            lastSeenAt: DateTime(2026, 1, 1),
          ),
        ],
      );
      final playback = _FakePlaybackSessionService();

      await tester.pumpWidget(
        MaterialApp(
          home: MobileOpenAudioDiscoverScreen(
            dependencies: OpenAudioDiscoverDependencies(
              discoveryService: discovery,
              localLibrary: library,
              playbackSession: playback,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('No Wave Sessions'));
      await tester.pumpAndSettle();

      expect(find.text('Skronk Improv #1'), findsOneWidget);
      expect(find.byIcon(Icons.offline_pin_rounded), findsOneWidget);
      expect(find.byTooltip('下载到手机曲库'), findsNothing);
    },
  );

  testWidgets(
    'ResourceImportSheet opens from discover screen and parses pasted Magnet URI',
    (tester) async {
      final discovery = _FakeDiscoveryService();
      final library = _FakeLocalLibraryRepository();
      final playback = _FakePlaybackSessionService();

      await tester.pumpWidget(
        MaterialApp(
          home: MobileOpenAudioDiscoverScreen(
            dependencies: OpenAudioDiscoverDependencies(
              discoveryService: discovery,
              localLibrary: library,
              playbackSession: playback,
              resourceImportService: DefaultUserResourceImportService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('导入链接 / 种子 / 本地'));
      await tester.pumpAndSettle();
      expect(find.text('导入音乐资源'), findsOneWidget);

      await tester.enterText(
        find.byType(TextField).last,
        'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=Harsh+Noise+Tape',
      );
      await tester.tap(find.text('解析粘贴内容'));
      await tester.pumpAndSettle();

      expect(find.text('Harsh Noise Tape'), findsOneWidget);
      expect(find.textContaining('BitTorrent 引擎状态'), findsOneWidget);
    },
  );

  testWidgets(
    'Desktop wide layout exposes playlist auto-download CTA and grid view',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeService = _FakeDownloadableDiscoveryService();
      final fakeLibrary = _FakeLocalLibraryRepository();
      final fakePlayback = _FakePlaybackSessionService();

      await tester.pumpWidget(
        MaterialApp(
          home: MobileOpenAudioDiscoverScreen(
            dependencies: OpenAudioDiscoverDependencies(
              discoveryService: fakeService,
              localLibrary: fakeLibrary,
              playbackSession: fakePlayback,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final cta = find.byKey(
        const ValueKey('discover-playlist-auto-download-cta'),
      );
      expect(cta, findsOneWidget);
      expect(find.byType(SliverGrid), findsOneWidget);

      await tester.tap(cta);
      await tester.pumpAndSettle();
      expect(find.text('导入歌单并自动下载'), findsWidgets);
    },
  );
}

class _FakeDiscoveryService extends OpenAudioDiscoveryService {
  OpenAudioPreset? lastPreset;

  @override
  Future<List<OpenAudioRelease>> search({
    String query = '',
    OpenAudioPreset preset = OpenAudioPreset.experimentalNoise,
    int page = 1,
    int pageSize = 24,
  }) async {
    lastPreset = preset;
    return const [
      OpenAudioRelease(
        id: 'nowave-01',
        title: 'No Wave Sessions',
        creator: 'Downtown Trio',
        year: '1979',
        downloads: 120,
      ),
    ];
  }

  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(
    OpenAudioRelease release,
  ) async {
    return [
      OpenAudioTrack(
        releaseId: release.id,
        fileName: '01_skronk.mp3',
        title: 'Skronk Improv #1',
        artist: release.creator,
        album: release.title,
        format: 'mp3',
        sizeBytes: 1024,
        downloadUri: Uri.parse(
          'https://archive.org/download/nowave-01/01_skronk.mp3',
        ),
      ),
    ];
  }

  @override
  Future<String> downloadTrack({
    required OpenAudioTrack track,
    OpenAudioDownloadProgress? onProgress,
  }) async {
    onProgress?.call(1024, 1024);
    return '/tmp/skronk.mp3';
  }

  @override
  Future<void> dispose() async {}
}

class _PaginatedFakeDiscoveryService extends _FakeDiscoveryService {
  String lastQuery = '';
  final List<int> requestedPages = <int>[];

  @override
  Future<List<OpenAudioRelease>> search({
    String query = '',
    OpenAudioPreset preset = OpenAudioPreset.experimentalNoise,
    int page = 1,
    int pageSize = 24,
  }) async {
    lastPreset = preset;
    lastQuery = query;
    requestedPages.add(page);
    if (page == 1) {
      return List<OpenAudioRelease>.generate(
        pageSize,
        (i) => OpenAudioRelease(
          id: 'rel-$i',
          title: 'Release $i',
          creator: 'Noise Unit',
          year: '1994',
          downloads: 100 - i,
        ),
      );
    }
    return const <OpenAudioRelease>[
      OpenAudioRelease(id: 'rel-0', title: 'Release 0', creator: 'Noise Unit'),
      OpenAudioRelease(
        id: 'rel-page2',
        title: 'Page Two Release',
        creator: 'Tape Collective',
      ),
    ];
  }
}

class _FakeLocalLibraryRepository implements LocalMediaLibraryRepository {
  final List<String> addedPaths = <String>[];
  final List<LocalMediaLibraryEntry> existing;

  _FakeLocalLibraryRepository({this.existing = const []});

  @override
  Future<List<LocalMediaLibraryEntry>> getAll() async => existing;

  @override
  Future<List<LocalMediaLibraryEntry>> addPaths(
    Iterable<String> filePaths,
  ) async {
    addedPaths.addAll(filePaths);
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlaybackSessionService implements PlaybackSessionService {
  List<PlaybackItem> queuedItems = const [];

  @override
  Future<void> setQueue(
    List<PlaybackItem> items, {
    int startIndex = 0,
    bool autoPlay = true,
  }) async {
    queuedItems = items;
  }

  @override
  PlaybackSessionState get currentState => const PlaybackSessionState();

  @override
  Stream<PlaybackSessionState> get stateStream =>
      const Stream<PlaybackSessionState>.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDownloadableDiscoveryService extends _FakeDiscoveryService {
  @override
  List<MusicResourceProvider> get downloadableProviders => [
    _FakeMusicResourceProvider(this),
  ];
}

class _FakeMusicResourceProvider extends MusicResourceProvider {
  final _FakeDiscoveryService _delegate;

  _FakeMusicResourceProvider(this._delegate);

  @override
  String get providerId => 'fake_archive';

  @override
  String get displayName => 'Fake Archive';

  @override
  Set<MusicResourceKind> get supportedKinds => const {MusicResourceKind.album};

  @override
  Future<MusicSearchPage> searchResources(
    MusicResourceSearchQuery query,
  ) async {
    final releases = await _delegate.search(
      query: query.keyword,
      preset: query.preset,
      page: query.page,
      pageSize: query.pageSize,
    );
    return MusicSearchPage(
      releases: releases,
      page: query.page,
      hasMore: false,
    );
  }

  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(OpenAudioRelease release) =>
      _delegate.fetchReleaseTracks(release);

  @override
  Future<String> downloadTrack({
    required OpenAudioTrack track,
    OpenAudioDownloadProgress? onProgress,
  }) => _delegate.downloadTrack(track: track, onProgress: onProgress);

  @override
  Future<void> dispose() async {}
}
