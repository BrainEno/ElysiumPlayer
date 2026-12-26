import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/discover/domain/models/open_audio_models.dart';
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

      expect(find.text('开放音频发现'), findsOneWidget);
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

      // Tap quick keyword chip.
      await tester.tap(find.text('# harsh noise'));
      await tester.pumpAndSettle();
      expect(discovery.lastQuery, 'harsh noise');
      expect(discovery.requestedPages, contains(1));

      // Scroll down to reveal pagination button and load page 2.
      final loadMore = find.text('加载更多');
      await tester.scrollUntilVisible(
        loadMore,
        400,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(loadMore);
      await tester.pumpAndSettle();

      expect(discovery.requestedPages, contains(2));
      expect(find.text('Page Two Release'), findsOneWidget);
      // Duplicate release from page 2 ('rel-0') must not be appended at the bottom.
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
}

class _FakeDiscoveryService implements OpenAudioDiscoveryService {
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
