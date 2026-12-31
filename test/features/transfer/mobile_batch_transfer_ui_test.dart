import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_library_entry.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_library_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_library_import_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/media_hub_connection.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/media_transfer_queue.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/remote_audio_track.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/services/media_hub_client_service.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/services/media_hub_connection_store.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/services/media_transfer_queue_service.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/services/project_import_service.dart';
import 'package:lyric_forge_ktv/features/transfer/presentation/screens/mobile_media_transfer_hub_screen.dart';
import 'package:lyric_forge_ktv/features/transfer/presentation/screens/mobile_remote_grouped_library_screen.dart';
import 'package:lyric_forge_ktv/features/transfer/presentation/screens/mobile_remote_music_library_screen.dart';
import 'package:lyric_forge_ktv/features/transfer/presentation/transfer_screen_dependencies.dart';

void main() {
  const connection = MediaHubConnection(
    host: '192.168.1.42',
    port: 8765,
    token: 'test-token',
    transport: MediaHubTransport.lan,
  );

  final tracks = <RemoteAudioTrack>[
    const RemoteAudioTrack(
      id: 't1',
      title: 'Feedback Study I',
      artist: 'Merzbow',
      album: 'Pulse Demon',
      format: 'flac',
      byteLength: 1024 * 1024,
      streamPath: '/tracks/t1/stream',
      downloadPath: '/tracks/t1/download',
    ),
    const RemoteAudioTrack(
      id: 't2',
      title: 'Feedback Study II',
      artist: 'Merzbow',
      album: 'Pulse Demon',
      format: 'mp3',
      byteLength: 512 * 1024,
      streamPath: '/tracks/t2/stream',
      downloadPath: '/tracks/t2/download',
    ),
  ];

  testWidgets(
    'MobileRemoteMusicLibraryScreen multi-select enqueues downloads and plays selection',
    (tester) async {
      final client = _FakeClient(connection: connection, tracks: tracks);
      final queue = _FakeTransferQueue();
      final library = _FakeLibrary();
      final session = _FakePlaybackSession();

      await tester.pumpWidget(
        MaterialApp(
          home: MobileRemoteMusicLibraryScreen(
            dependencies: MobileRemoteLibraryDependencies(
              client: client,
              connectionStore: _FakeConnectionStore(connection),
              transferQueue: queue,
              localLibrary: library,
              playbackSession: session,
              projectImport: _FakeProjectImport(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Feedback Study I'), findsOneWidget);
      expect(find.text('Feedback Study II'), findsOneWidget);

      // Enter multi-select mode and select all undownloaded tracks.
      await tester.tap(find.byTooltip('多选批量下载'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选未下载'));
      await tester.pumpAndSettle();

      expect(find.text('批量下载 (2)'), findsOneWidget);

      // Play selected tracks (exits multi-select mode after starting playback).
      await tester.tap(find.text('播放').last);
      await tester.pumpAndSettle();
      expect(session.queuedItems, hasLength(2));

      // Re-enter multi-select mode and enqueue batch downloads.
      await tester.tap(find.byTooltip('多选批量下载'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选未下载'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('批量下载 (2)'));
      await tester.pumpAndSettle();
      expect(queue.enqueuedDownloads, hasLength(2));
      expect(queue.enqueuedDownloads.map((t) => t.id), ['t1', 't2']);
    },
  );

  testWidgets(
    'MobileRemoteGroupedLibraryScreen whole-album download enqueues all album tracks',
    (tester) async {
      final client = _FakeClient(connection: connection, tracks: tracks);
      final queue = _FakeTransferQueue();
      final library = _FakeLibrary();
      final session = _FakePlaybackSession();

      await tester.pumpWidget(
        MaterialApp(
          home: MobileRemoteGroupedLibraryScreen(
            view: RemoteCatalogView.albums,
            dependencies: MobileRemoteLibraryDependencies(
              client: client,
              connectionStore: _FakeConnectionStore(connection),
              transferQueue: queue,
              localLibrary: library,
              playbackSession: session,
              projectImport: _FakeProjectImport(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Pulse Demon'), findsOneWidget);
      await tester.tap(find.text('Pulse Demon'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载(2)'));
      await tester.pumpAndSettle();

      expect(queue.enqueuedDownloads, hasLength(2));
      expect(queue.enqueuedDownloads.map((t) => t.id), ['t1', 't2']);
    },
  );

  testWidgets(
    'MobileMediaTransferHubScreen local library picker filters and enqueues batch uploads',
    (tester) async {
      final client = _FakeClient(connection: connection, tracks: tracks);
      final queue = _FakeTransferQueue();
      final library = _FakeLibrary(
        entries: <LocalMediaLibraryEntry>[
          LocalMediaLibraryEntry(
            sourcePath: '/music/sun_ra_space.mp3',
            embeddedTitle: 'Space Is the Place',
            embeddedArtist: 'Sun Ra',
            format: 'mp3',
            addedAt: DateTime(2026, 1, 1),
            lastSeenAt: DateTime(2026, 1, 1),
          ),
          LocalMediaLibraryEntry(
            sourcePath: '/music/bailey_guitar.flac',
            embeddedTitle: 'Improvisation 7',
            embeddedArtist: 'Derek Bailey',
            format: 'flac',
            addedAt: DateTime(2026, 1, 2),
            lastSeenAt: DateTime(2026, 1, 2),
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MobileMediaTransferHubScreen(
            dependencies: MobileMediaTransferDependencies(
              client: client,
              transferQueue: queue,
              audioLibraryImport: _FakeAudioLibraryImport(),
              localLibrary: library,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final pickerButton = find.text('从本机曲库勾选发送');
      await tester.scrollUntilVisible(
        pickerButton,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(pickerButton);
      await tester.pumpAndSettle();

      expect(find.text('Space Is the Place'), findsOneWidget);
      expect(find.text('Improvisation 7'), findsOneWidget);

      // Filter by keyword and select all matching items.
      await tester.enterText(find.byType(TextField).last, 'Sun Ra');
      await tester.pumpAndSettle();
      expect(find.text('Space Is the Place'), findsOneWidget);
      expect(find.text('Improvisation 7'), findsNothing);

      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('发送 (1)'));
      await tester.pumpAndSettle();

      expect(queue.enqueuedUploads, ['/music/sun_ra_space.mp3']);
    },
  );
}

class _FakeClient implements MediaHubClientService {
  final MediaHubConnection? _connection;
  final List<RemoteAudioTrack> _tracks;

  _FakeClient({
    required MediaHubConnection? connection,
    required List<RemoteAudioTrack> tracks,
  }) : _connection = connection,
       _tracks = tracks;

  @override
  MediaHubConnection? get currentConnection => _connection;

  @override
  bool get isConnected => _connection != null;

  @override
  Future<List<RemoteAudioTrack>> fetchTracks() async => _tracks;

  @override
  Uri playbackUriFor(RemoteAudioTrack track) =>
      Uri.parse('https://192.168.1.42:8765${track.streamPath}');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeConnectionStore implements MediaHubConnectionStore {
  final MediaHubConnection? _connection;
  _FakeConnectionStore(this._connection);

  @override
  Future<MediaHubConnection?> loadLastConnection() async => _connection;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeTransferQueue implements MediaTransferQueueService {
  final StreamController<MediaTransferQueueSnapshot> _controller =
      StreamController<MediaTransferQueueSnapshot>.broadcast();
  final List<RemoteAudioTrack> enqueuedDownloads = <RemoteAudioTrack>[];
  final List<String> enqueuedUploads = <String>[];

  @override
  MediaTransferQueueSnapshot get currentState =>
      const MediaTransferQueueSnapshot();

  @override
  Stream<MediaTransferQueueSnapshot> get stateStream => _controller.stream;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> enqueueDownloads(
    List<RemoteAudioTrack> tracks, {
    bool includeLyrics = true,
    bool includeArtwork = true,
  }) async {
    enqueuedDownloads.addAll(tracks);
  }

  @override
  Future<void> enqueueUploads(List<String> sourcePaths) async {
    enqueuedUploads.addAll(sourcePaths);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLibrary implements LocalMediaLibraryRepository {
  final List<LocalMediaLibraryEntry> entries;
  _FakeLibrary({this.entries = const []});

  @override
  Future<List<LocalMediaLibraryEntry>> getAll() async => entries;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlaybackSession implements PlaybackSessionService {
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

class _FakeProjectImport implements ProjectImportService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAudioLibraryImport implements AudioLibraryImportService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
