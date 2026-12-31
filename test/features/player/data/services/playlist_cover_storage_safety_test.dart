import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/repositories/file_local_media_collection_repository.dart';
import 'package:lyric_forge_ktv/features/player/data/services/playlist_cover_storage.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_playlist.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_collection_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playlist_cover_storage.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/local_collection_actions.dart';

import '../../domain/services/album_cover_search_service_test.dart'
    show validPngBytes;

class _RecordingCoverStorage implements PlaylistCoverStorage {
  final List<String> events = [];
  bool failImport = false;
  bool failDelete = false;
  int _counter = 0;

  @override
  Future<String> importCover({
    required String sourcePath,
    required String playlistId,
  }) async {
    if (failImport) {
      throw const FileSystemException('copy failed');
    }
    _counter++;
    final path = '/managed/PlaylistCovers/${playlistId}_$_counter.png';
    events.add('import:$path');
    return path;
  }

  @override
  Future<void> deleteManagedCoverIfOwned(String? coverPath) async {
    events.add('delete:$coverPath');
    if (failDelete) {
      throw const FileSystemException('delete locked');
    }
  }
}

class _FailingCollectionRepository implements LocalMediaCollectionRepository {
  LocalPlaylist? playlist;
  bool failUpdate = false;
  bool failCreate = false;
  final List<String> events = [];

  _FailingCollectionRepository({this.playlist});

  @override
  Future<LocalPlaylist> createPlaylist(
    String name, {
    String? description,
    String? coverImagePath,
  }) async {
    events.add('create:$name:$coverImagePath');
    if (failCreate) throw const FileSystemException('create failed');
    final created = LocalPlaylist(
      id: 'pl-1',
      name: name,
      sourcePaths: const [],
      description: description,
      coverImagePath: coverImagePath,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    playlist = created;
    return created;
  }

  @override
  Future<LocalPlaylist> updatePlaylist(
    String playlistId, {
    String? name,
    String? description,
    String? coverImagePath,
    bool clearDescription = false,
    bool clearCoverImage = false,
  }) async {
    events.add('update:$playlistId:$coverImagePath');
    if (failUpdate) throw const FileSystemException('save metadata failed');
    final updated = playlist!.copyWith(
      name: name ?? playlist!.name,
      description: description,
      clearDescription: clearDescription,
      coverImagePath: coverImagePath,
      clearCoverImage: clearCoverImage,
    );
    playlist = updated;
    return updated;
  }

  @override
  Future<void> deletePlaylist(String playlistId) async {
    events.add('deletePlaylist:$playlistId');
    playlist = null;
  }

  @override
  Future<List<LocalPlaylist>> getPlaylists() async =>
      playlist == null ? const [] : [playlist!];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('FilePlaylistCoverStorage safety & persistence', () {
    late Directory rootDir;
    late Directory externalDir;

    setUp(() async {
      rootDir = await Directory.systemTemp.createTemp('pl_cover_managed_');
      externalDir = await Directory.systemTemp.createTemp('pl_cover_ext_');
    });

    tearDown(() async {
      if (await rootDir.exists()) await rootDir.delete(recursive: true);
      if (await externalDir.exists()) await externalDir.delete(recursive: true);
    });

    test(
      'imports atomically into managed dir, preserves external source, blocks symlink delete, and persists across restarts',
      () async {
        final externalFile = File(
          '${externalDir.path}${Platform.pathSeparator}user_photo.png',
        );
        await externalFile.writeAsBytes(validPngBytes());

        final storage = FilePlaylistCoverStorage(rootDirectory: rootDir);
        final repo1 = FileLocalMediaCollectionRepository(
          rootDirectory: rootDir,
        );

        final created = await repo1.createPlaylist('夜晚歌单');
        final managedPath = await storage.importCover(
          playlistId: created.id,
          sourcePath: externalFile.path,
        );
        await repo1.updatePlaylist(
          created.id,
          name: created.name,
          coverImagePath: managedPath,
        );

        // Managed copy exists and original external file is untouched.
        expect(managedPath, isNot(equals(externalFile.path)));
        expect(await File(managedPath).exists(), isTrue);
        expect(await externalFile.exists(), isTrue);

        // External file must NEVER be deleted by deleteManagedCoverIfOwned.
        await storage.deleteManagedCoverIfOwned(externalFile.path);
        expect(await externalFile.exists(), isTrue);

        // Symlink inside managed dir pointing to external file must NOT delete target.
        final linkPath =
            '${File(managedPath).parent.path}${Platform.pathSeparator}escape_link.png';
        await Link(linkPath).create(externalFile.path);
        await storage.deleteManagedCoverIfOwned(linkPath);
        expect(await externalFile.exists(), isTrue);

        // Fresh repository instance after restart reads managed cover cleanly.
        final repo2 = FileLocalMediaCollectionRepository(
          rootDirectory: rootDir,
        );
        final playlists = await repo2.getPlaylists();
        expect(playlists.single.coverImagePath, managedPath);
        expect(await File(playlists.single.coverImagePath!).exists(), isTrue);

        // Owned managed file IS deleted cleanly when requested.
        await storage.deleteManagedCoverIfOwned(managedPath);
        expect(await File(managedPath).exists(), isFalse);
      },
    );
  });

  group('Playlist dialog cover transaction safety', () {
    testWidgets(
      'edit dialog rolls back newly imported cover on metadata save failure and keeps old cover',
      (tester) async {
        const oldCover = '/managed/PlaylistCovers/old.png';
        final repo = _FailingCollectionRepository(
          playlist: LocalPlaylist(
            id: 'pl-1',
            name: '旧歌单',
            sourcePaths: const [],
            coverImagePath: oldCover,
            createdAt: DateTime(2026, 1, 1),
            updatedAt: DateTime(2026, 1, 1),
          ),
        )..failUpdate = true;
        final storage = _RecordingCoverStorage();

        Object? caughtError;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () {
                    unawaited(
                      showEditLocalPlaylistDialog(
                        context,
                        repo.playlist!,
                        repository: repo,
                        coverStorage: storage,
                        coverPicker: () async => '/external/new.png',
                      ).catchError((Object error) {
                        caughtError = error;
                        return null;
                      }),
                    );
                  },
                  child: const Text('编辑歌单'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('编辑歌单'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('更换封面'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();

        // Newly imported cover was rolled back; old cover was NEVER deleted.
        expect(caughtError, isA<FileSystemException>());
        expect(storage.events, [
          'import:/managed/PlaylistCovers/pl-1_1.png',
          'delete:/managed/PlaylistCovers/pl-1_1.png',
        ]);
        expect(storage.events.contains('delete:$oldCover'), isFalse);
      },
    );

    testWidgets(
      'edit dialog deletes old managed cover only after save succeeds and ignores delete failure',
      (tester) async {
        const oldCover = '/managed/PlaylistCovers/old.png';
        final repo = _FailingCollectionRepository(
          playlist: LocalPlaylist(
            id: 'pl-1',
            name: '旧歌单',
            sourcePaths: const [],
            coverImagePath: oldCover,
            createdAt: DateTime(2026, 1, 1),
            updatedAt: DateTime(2026, 1, 1),
          ),
        );
        final storage = _RecordingCoverStorage()..failDelete = true;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () {
                    unawaited(
                      showEditLocalPlaylistDialog(
                        context,
                        repo.playlist!,
                        repository: repo,
                        coverStorage: storage,
                        coverPicker: () async => '/external/new.png',
                      ),
                    );
                  },
                  child: const Text('编辑歌单'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('编辑歌单'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('更换封面'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();

        // Dialog closed and saved new cover even though deleting old cover threw.
        expect(find.text('编辑歌单信息'), findsNothing);
        expect(
          repo.playlist?.coverImagePath,
          '/managed/PlaylistCovers/pl-1_1.png',
        );
        expect(storage.events, [
          'import:/managed/PlaylistCovers/pl-1_1.png',
          'delete:$oldCover',
        ]);
      },
    );

    testWidgets(
      'create dialog disables cover picking when coverStorage is null instead of saving raw path',
      (tester) async {
        final repo = _FailingCollectionRepository();
        var pickerCalled = false;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () {
                    unawaited(
                      showCreateLocalPlaylistDialog(
                        context,
                        repository: repo,
                        coverStorage: null,
                        coverPicker: () async {
                          pickerCalled = true;
                          return '/external/raw.png';
                        },
                      ),
                    );
                  },
                  child: const Text('新建歌单'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('新建歌单'));
        await tester.pumpAndSettle();

        // Cover picker button must not be enabled when coverStorage is null.
        final pickButtonFinder = find.text('选择封面');
        if (pickButtonFinder.evaluate().isNotEmpty) {
          await tester.tap(pickButtonFinder);
          await tester.pumpAndSettle();
        }
        expect(pickerCalled, isFalse);
      },
    );
  });
}
