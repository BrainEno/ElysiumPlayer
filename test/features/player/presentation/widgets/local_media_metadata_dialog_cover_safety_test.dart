import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/repositories/file_local_media_metadata_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_metadata.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_metadata_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/album_cover_search_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/local_media_metadata_dialog.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';

import '../../domain/services/album_cover_search_service_test.dart'
    show validPngBytes;

class _FakePlaybackSession implements PlaybackSessionService {
  final _controller = StreamController<PlaybackSessionState>.broadcast();
  final PlaybackSessionState _state = const PlaybackSessionState();

  @override
  PlaybackSessionState get currentState => _state;

  @override
  Stream<PlaybackSessionState> get stateStream => _controller.stream;

  @override
  Future<void> updateItem(PlaybackItem item) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCoverService implements AlbumCoverSearchService {
  final List<String> downloadPaths;
  final List<String> deletedTempCovers = [];
  bool failDeleteTempCover = false;
  int _downloadIndex = 0;

  _FakeCoverService(String downloadPath) : downloadPaths = [downloadPath];
  _FakeCoverService.sequence(this.downloadPaths);

  @override
  Future<AlbumCoverSearchResult> search(
    String query, {
    Set<AlbumCoverSource> sources = const {
      AlbumCoverSource.douban,
      AlbumCoverSource.itunes,
      AlbumCoverSource.musicBrainz,
    },
    String? artistHint,
    String? albumHint,
  }) async {
    return const AlbumCoverSearchResult(
      candidates: [
        AlbumCoverCandidate(
          id: 'itunes:1',
          source: AlbumCoverSource.itunes,
          title: '范特西',
          artist: '周杰伦',
          imageUrl: 'https://is1-ssl.mzstatic.com/image/1000x1000bb.jpg',
          previewUrl: '',
        ),
      ],
    );
  }

  @override
  Future<String> downloadCover(
    AlbumCoverCandidate candidate, {
    String? targetDirectoryPath,
  }) async {
    final index = _downloadIndex < downloadPaths.length
        ? _downloadIndex++
        : downloadPaths.length - 1;
    return downloadPaths[index];
  }

  @override
  Future<void> deleteTemporaryCover(String? filePath) async {
    if (filePath != null) deletedTempCovers.add(filePath);
    if (failDeleteTempCover) {
      throw const FileSystemException('temp delete failed');
    }
  }

  @override
  void dispose() {}
}

class _RecordingMetadataRepository implements LocalMediaMetadataRepository {
  LocalMediaMetadata? stored;
  bool failSave = false;
  bool failRemoveOldArtwork = false;
  final List<String> events = [];
  int _importCounter = 0;

  _RecordingMetadataRepository({this.stored});

  @override
  Future<List<LocalMediaMetadata>> getAll() async =>
      stored == null ? const [] : [stored!];

  @override
  Future<LocalMediaMetadata?> getForAudio(String sourcePath) async => stored;

  @override
  Future<LocalMediaMetadata> save(LocalMediaMetadata metadata) async {
    events.add('save:${metadata.artworkPath}');
    if (failSave) {
      throw const FileSystemException('disk full');
    }
    stored = metadata;
    return metadata;
  }

  @override
  Future<void> removeForAudio(String sourcePath) async {
    stored = null;
  }

  @override
  Future<String> importArtwork({
    required String sourcePath,
    required String imagePath,
  }) async {
    _importCounter++;
    final imported = '/managed/MediaArtwork/new_cover_$_importCounter.png';
    events.add('import:$imported');
    return imported;
  }

  @override
  Future<void> removeManagedArtwork(String? artworkPath) async {
    events.add('remove:$artworkPath');
    if (failRemoveOldArtwork &&
        artworkPath == '/managed/MediaArtwork/old.png') {
      throw const FileSystemException('file locked');
    }
  }
}

PlaybackItem _testItem(String audioPath, {String? artworkPath}) {
  return PlaybackItem(
    id: 'local:$audioPath',
    title: '爱在西元前',
    artist: '周杰伦',
    audioAsset: AudioAsset(originalPath: audioPath, format: 'mp3'),
    preferredSource: AudioSourceType.original,
    artworkPath: artworkPath,
  );
}

void main() {
  testWidgets(
    'preserves old managed cover and rolls back newly imported copy when metadata save fails',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const oldCover = '/managed/MediaArtwork/old.png';
      final repo = _RecordingMetadataRepository(
        stored: LocalMediaMetadata(
          sourcePath: '/music/song.mp3',
          title: '爱在西元前',
          artist: '周杰伦',
          album: '范特西',
          artworkPath: oldCover,
          updatedAt: DateTime(2026, 1, 1),
        ),
      )..failSave = true;
      final coverService = _FakeCoverService('/tmp/elysium_cover_cache/dl.png');
      final session = _FakePlaybackSession();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  unawaited(
                    showLocalMediaMetadataDialog(
                      context,
                      _testItem('/music/song.mp3', artworkPath: oldCover),
                      repository: repo,
                      session: session,
                      albumCoverSearchService: coverService,
                    ),
                  );
                },
                child: const Text('编辑'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('metadata-dialog-search-cover-online')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('album-cover-candidate:itunes:1')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      // Dialog stays open with error; old cover was NEVER removed; new copy WAS rolled back.
      expect(find.textContaining('保存歌曲资料失败'), findsOneWidget);
      expect(repo.stored?.artworkPath, oldCover);
      expect(repo.events, [
        'import:/managed/MediaArtwork/new_cover_1.png',
        'save:/managed/MediaArtwork/new_cover_1.png',
        'remove:/managed/MediaArtwork/new_cover_1.png',
      ]);
      expect(repo.events.contains('remove:$oldCover'), isFalse);
    },
  );

  testWidgets(
    'deletes old managed cover ONLY after save succeeds and ignores non-fatal old cover delete errors',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const oldCover = '/managed/MediaArtwork/old.png';
      final repo = _RecordingMetadataRepository(
        stored: LocalMediaMetadata(
          sourcePath: '/music/song.mp3',
          title: '爱在西元前',
          artist: '周杰伦',
          album: '范特西',
          artworkPath: oldCover,
          updatedAt: DateTime(2026, 1, 1),
        ),
      )..failRemoveOldArtwork = true;
      final coverService = _FakeCoverService('/tmp/elysium_cover_cache/dl.png');
      final session = _FakePlaybackSession();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  unawaited(
                    showLocalMediaMetadataDialog(
                      context,
                      _testItem('/music/song.mp3', artworkPath: oldCover),
                      repository: repo,
                      session: session,
                      albumCoverSearchService: coverService,
                    ),
                  );
                },
                child: const Text('编辑'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('metadata-dialog-search-cover-online')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('album-cover-candidate:itunes:1')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      // Dialog closed cleanly even though deleting old cover threw.
      expect(find.text('编辑歌曲资料'), findsNothing);
      expect(repo.stored?.artworkPath, '/managed/MediaArtwork/new_cover_1.png');
      expect(repo.events, [
        'import:/managed/MediaArtwork/new_cover_1.png',
        'save:/managed/MediaArtwork/new_cover_1.png',
        'remove:$oldCover',
      ]);
      expect(
        coverService.deletedTempCovers,
        contains('/tmp/elysium_cover_cache/dl.png'),
      );
    },
  );

  test(
    'persists imported online cover into managed storage across repository restarts',
    () async {
      final rootDir = await Directory.systemTemp.createTemp('cover_persist_');
      addTearDown(() async {
        if (await rootDir.exists()) {
          await rootDir.delete(recursive: true);
        }
      });

      final audioPath = '${rootDir.path}${Platform.pathSeparator}song.mp3';
      final tempCoverFile = File(
        '${rootDir.path}${Platform.pathSeparator}temp_downloaded.png',
      );
      await File(audioPath).writeAsBytes(const [0x49, 0x44, 0x33, 0x03]);
      await tempCoverFile.writeAsBytes(validPngBytes());

      final repo1 = FileLocalMediaMetadataRepository(rootDirectory: rootDir);
      final managedPath = await repo1.importArtwork(
        sourcePath: audioPath,
        imagePath: tempCoverFile.path,
      );
      await repo1.save(
        LocalMediaMetadata(
          sourcePath: audioPath,
          title: '爱在西元前',
          artist: '周杰伦',
          album: '范特西',
          artworkPath: managedPath,
          updatedAt: DateTime(2026, 1, 1),
        ),
      );
      // Delete the original temporary download to verify managed copy is independent.
      await tempCoverFile.delete();

      // Simulate app restart with a fresh repository instance reading from disk.
      final repo2 = FileLocalMediaMetadataRepository(rootDirectory: rootDir);
      final reloaded = await repo2.getForAudio(audioPath);
      expect(reloaded, isNotNull);
      expect(reloaded!.artworkPath, managedPath);
      expect(reloaded.artworkPath, isNot(equals(tempCoverFile.path)));
      expect(await File(reloaded.artworkPath!).exists(), isTrue);
      expect(await File(reloaded.artworkPath!).readAsBytes(), validPngBytes());
    },
  );

  testWidgets(
    'cleans replaced temp cover immediately, clears temp cover on remove, and survives temp cleanup failure on retry',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = _RecordingMetadataRepository(
        stored: LocalMediaMetadata(
          sourcePath: '/music/song.mp3',
          title: '爱在西元前',
          artist: '周杰伦',
          album: '范特西',
          updatedAt: DateTime(2026, 1, 1),
          metadata: const {'linkedLyricProjectId': 'proj-keep-me'},
        ),
      )..failSave = true;
      final coverService = _FakeCoverService.sequence([
        '/tmp/elysium_cover_cache/first.png',
        '/tmp/elysium_cover_cache/second.png',
      ])..failDeleteTempCover = true;
      final session = _FakePlaybackSession();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  unawaited(
                    showLocalMediaMetadataDialog(
                      context,
                      _testItem('/music/song.mp3'),
                      repository: repo,
                      session: session,
                      albumCoverSearchService: coverService,
                    ),
                  );
                },
                child: const Text('编辑'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();

      // 1. Download first cover.
      await tester.tap(
        find.byKey(const ValueKey('metadata-dialog-search-cover-online')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('album-cover-candidate:itunes:1')),
      );
      await tester.pumpAndSettle();
      expect(coverService.deletedTempCovers, isEmpty);

      // 2. Replace with second cover -> first temp cover cleaned immediately.
      await tester.tap(
        find.byKey(const ValueKey('metadata-dialog-search-cover-online')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('album-cover-candidate:itunes:1')),
      );
      await tester.pumpAndSettle();
      expect(
        coverService.deletedTempCovers,
        contains('/tmp/elysium_cover_cache/first.png'),
      );

      // 3. First save fails -> second temp cover is NOT deleted so retry works.
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.textContaining('保存歌曲资料失败'), findsOneWidget);
      expect(
        coverService.deletedTempCovers.contains(
          '/tmp/elysium_cover_cache/second.png',
        ),
        isFalse,
      );

      // 4. Retry save succeeds even though deleteTemporaryCover throws, and
      //    preserves existing lyrics metadata.
      repo.failSave = false;
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('编辑歌曲资料'), findsNothing);
      expect(
        coverService.deletedTempCovers,
        contains('/tmp/elysium_cover_cache/second.png'),
      );
      expect(repo.stored?.metadata['linkedLyricProjectId'], 'proj-keep-me');
    },
  );
}
