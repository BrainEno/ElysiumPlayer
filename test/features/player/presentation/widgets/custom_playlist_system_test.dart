import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/core/navigation/routes.dart';
import 'package:lyric_forge_ktv/core/theme/app_theme.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playlist_cover_storage.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_library_entry.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_playlist.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_collection_repository.dart';
import 'package:lyric_forge_ktv/features/player/presentation/local_library_explorer_song.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/desktop_playlist_sidebar_section.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/listen_home_sections.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/local_collection_actions.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/local_library_explorer_views.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/now_playing_listener.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/playlist_cover_artwork.dart';

class _InMemoryPlaylistCoverStorage extends PlaylistCoverStorage {
  const _InMemoryPlaylistCoverStorage();

  @override
  Future<String> importCover({
    required String playlistId,
    required String sourcePath,
  }) async => '/managed_covers/$playlistId.png';

  @override
  Future<void> deleteManagedCoverIfOwned(String? coverPath) async {}
}

class _InMemoryCollectionRepository implements LocalMediaCollectionRepository {
  final _changesController = StreamController<int>.broadcast();
  final _playlists = <LocalPlaylist>[];
  final _favorites = <String>{};
  int _rev = 0;
  int _nextId = 1;

  void _emit() {
    _rev++;
    if (!_changesController.isClosed) {
      _changesController.add(_rev);
    }
  }

  void dispose() {
    _changesController.close();
  }

  @override
  Stream<int> get changes => _changesController.stream;

  @override
  Future<Set<String>> getFavoritePaths() async => Set.of(_favorites);

  @override
  Future<bool> isFavorite(String sourcePath) async =>
      _favorites.contains(sourcePath);

  @override
  Future<bool> setFavorite(String sourcePath, bool favorite) async {
    if (favorite) {
      _favorites.add(sourcePath);
    } else {
      _favorites.remove(sourcePath);
    }
    _emit();
    return favorite;
  }

  @override
  Future<bool> toggleFavorite(String sourcePath) =>
      setFavorite(sourcePath, !_favorites.contains(sourcePath));

  @override
  Future<List<LocalPlaylist>> getPlaylists() async => List.of(_playlists);

  @override
  Future<LocalPlaylist> createPlaylist(
    String name, {
    String? description,
    String? coverImagePath,
  }) async {
    final now = DateTime.now();
    final created = LocalPlaylist(
      id: 'pl-${_nextId++}',
      name: name.trim(),
      description: description?.trim().isEmpty ?? true
          ? null
          : description!.trim(),
      coverImagePath: coverImagePath?.trim().isEmpty ?? true
          ? null
          : coverImagePath!.trim(),
      sourcePaths: const [],
      createdAt: now,
      updatedAt: now,
    );
    _playlists.insert(0, created);
    _emit();
    return created;
  }

  @override
  Future<LocalPlaylist> renamePlaylist(
    String playlistId,
    String name, {
    String? description,
  }) async => updatePlaylist(playlistId, name: name, description: description);

  @override
  Future<LocalPlaylist> updatePlaylist(
    String playlistId, {
    String? name,
    String? description,
    bool clearDescription = false,
    String? coverImagePath,
    bool clearCoverImage = false,
  }) async {
    final idx = _playlists.indexWhere((p) => p.id == playlistId);
    final updated = _playlists[idx].copyWith(
      name: name?.trim() ?? _playlists[idx].name,
      description: description,
      clearDescription: clearDescription,
      coverImagePath: coverImagePath,
      clearCoverImage: clearCoverImage,
      updatedAt: DateTime.now(),
    );
    _playlists[idx] = updated;
    _emit();
    return updated;
  }

  @override
  Future<void> deletePlaylist(String playlistId) async {
    _playlists.removeWhere((p) => p.id == playlistId);
    _emit();
  }

  @override
  Future<LocalPlaylist> addToPlaylist(
    String playlistId,
    Iterable<String> sourcePaths,
  ) async {
    final idx = _playlists.indexWhere((p) => p.id == playlistId);
    final existing = List<String>.of(_playlists[idx].sourcePaths);
    for (final path in sourcePaths) {
      if (!existing.contains(path)) {
        existing.add(path);
      }
    }
    final updated = _playlists[idx].copyWith(
      sourcePaths: existing,
      updatedAt: DateTime.now(),
    );
    _playlists[idx] = updated;
    _emit();
    return updated;
  }

  @override
  Future<LocalPlaylist> removeFromPlaylist(
    String playlistId,
    String sourcePath,
  ) async {
    final idx = _playlists.indexWhere((p) => p.id == playlistId);
    final updated = _playlists[idx].copyWith(
      sourcePaths: _playlists[idx].sourcePaths
          .where((p) => p != sourcePath)
          .toList(),
      updatedAt: DateTime.now(),
    );
    _playlists[idx] = updated;
    _emit();
    return updated;
  }

  @override
  Future<LocalPlaylist> moveInPlaylist(
    String playlistId,
    int oldIndex,
    int newIndex,
  ) async {
    final idx = _playlists.indexWhere((p) => p.id == playlistId);
    final items = List<String>.of(_playlists[idx].sourcePaths);
    final item = items.removeAt(oldIndex);
    items.insert(newIndex > oldIndex ? newIndex - 1 : newIndex, item);
    final updated = _playlists[idx].copyWith(
      sourcePaths: items,
      updatedAt: DateTime.now(),
    );
    _playlists[idx] = updated;
    _emit();
    return updated;
  }
}

void main() {
  late _InMemoryCollectionRepository repository;

  setUp(() {
    repository = _InMemoryCollectionRepository();
  });

  tearDown(() {
    repository.dispose();
  });

  group('3-tier playlist cover resolution', () {
    test('prefers custom cover > earliest track album cover > generated', () {
      final now = DateTime.now();
      final playlist = LocalPlaylist(
        id: 'pl-1',
        name: '爵士夜色',
        sourcePaths: const ['/a.mp3', '/b.mp3', '/c.mp3'],
        coverImagePath: '/custom.png',
        createdAt: now,
        updatedAt: now,
      );

      final custom = resolvePlaylistCover(
        playlist: playlist,
        firstTrackArtworkPath: '/album_b.png',
        fileExists: (path) => path == '/custom.png' || path == '/album_b.png',
      );
      expect(custom.source, PlaylistCoverSource.custom);
      expect(custom.imagePath, '/custom.png');

      final firstTrack = resolvePlaylistCover(
        playlist: playlist.copyWith(clearCoverImage: true),
        firstTrackArtworkPath: '/album_b.png',
        fileExists: (path) => path == '/album_b.png',
      );
      expect(firstTrack.source, PlaylistCoverSource.firstTrackAlbum);
      expect(firstTrack.imagePath, '/album_b.png');

      final generated = resolvePlaylistCover(
        playlist: playlist.copyWith(clearCoverImage: true),
        firstTrackArtworkPath: null,
        fileExists: (_) => false,
      );
      expect(generated.source, PlaylistCoverSource.generated);
      expect(generated.imagePath, isNull);
    });

    test(
      'resolveFirstTrackArtworkPath picks earliest added track with cover',
      () {
        final now = DateTime.now();
        final playlist = LocalPlaylist(
          id: 'pl-2',
          name: '顺序测试',
          sourcePaths: const ['/track1.mp3', '/track2.mp3', '/track3.mp3'],
          createdAt: now,
          updatedAt: now,
        );
        final artworkMap = {
          '/track1.mp3': null,
          '/track2.mp3': '/cover2.jpg',
          '/track3.mp3': '/cover3.jpg',
        };

        final resolved = resolveFirstTrackArtworkPath(
          playlist,
          (path) => artworkMap[path],
          fileExists: (path) => path == '/cover2.jpg' || path == '/cover3.jpg',
        );
        expect(resolved, '/cover2.jpg');
      },
    );

    testWidgets(
      'PlaylistCoverArtwork renders GeneratedPlaylistCover fallback',
      (tester) async {
        final now = DateTime.now();
        final playlist = LocalPlaylist(
          id: 'pl-gen',
          name: '深夜循环',
          sourcePaths: const [],
          createdAt: now,
          updatedAt: now,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme,
            home: Scaffold(
              body: Center(
                child: PlaylistCoverArtwork(playlist: playlist, size: 96),
              ),
            ),
          ),
        );

        expect(
          find.byKey(const ValueKey('generated-playlist-cover')),
          findsOneWidget,
        );
        expect(find.text('深'), findsOneWidget);
      },
    );
  });

  group('Create & Edit playlist dialogs', () {
    testWidgets('creates playlist with description and custom cover', (
      tester,
    ) async {
      const storage = _InMemoryPlaylistCoverStorage();
      LocalPlaylist? created;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  created = await showCreateLocalPlaylistDialog(
                    context,
                    repository: repository,
                    coverStorage: storage,
                    coverPicker: () async => '/picked/c.png',
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('playlist-create-name-field')),
        '雨夜爵士',
      );
      await tester.enterText(
        find.byKey(const ValueKey('playlist-create-description-field')),
        '适合下雨天循环',
      );
      await tester.tap(
        find.byKey(const ValueKey('playlist-create-cover-picker')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('playlist-create-submit')));
      await tester.pumpAndSettle();

      expect(created, isNotNull);
      expect(created!.name, '雨夜爵士');
      expect(created!.description, '适合下雨天循环');
      expect(created!.coverImagePath, startsWith('/managed_covers/'));
    });
  });

  group('Add to playlist picker (desktop dialog & mobile bottom sheet)', () {
    testWidgets('desktop picker shows pinned 新建歌单 and 已收录 badge', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const trackPath = '/music/song.mp3';
      final p1 = await repository.createPlaylist('已有歌单');
      await repository.addToPlaylist(p1.id, [trackPath]);
      final p2 = await repository.createPlaylist('目标歌单');

      LocalPlaylist? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  result = await showAddToLocalPlaylistDialog(
                    context,
                    sourcePath: trackPath,
                    title: '测试歌曲',
                    repository: repository,
                    coverStorage: const _InMemoryPlaylistCoverStorage(),
                  );
                },
                child: const Text('add'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('add'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        find.byKey(const ValueKey('add-to-playlist-create-new')),
        findsOneWidget,
      );
      expect(find.text('已收录'), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('add-to-playlist-item:${p2.id}')));
      await tester.pumpAndSettle();

      expect(result?.id, p2.id);
      expect(result?.sourcePaths, [trackPath]);
    });

    testWidgets('mobile picker opens bottom sheet and adds song on tap', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const trackPath = '/music/mobile.mp3';
      final p1 = await repository.createPlaylist('通勤歌单');

      LocalPlaylist? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  result = await showAddToLocalPlaylistDialog(
                    context,
                    sourcePath: trackPath,
                    title: '早高峰',
                    repository: repository,
                    coverStorage: const _InMemoryPlaylistCoverStorage(),
                  );
                },
                child: const Text('add'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('add'));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsOneWidget);
      expect(
        find.byKey(const ValueKey('add-to-playlist-create-new')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(ValueKey('add-to-playlist-item:${p1.id}')));
      await tester.pumpAndSettle();

      expect(result?.id, p1.id);
      expect(result?.sourcePaths, [trackPath]);
    });
  });

  group('Desktop sidebar & Mobile shelf & Library 1-click button', () {
    testWidgets(
      'DesktopPlaylistSidebarSection updates live and routes on tap',
      (tester) async {
        final openedRoutes = <String>[];
        final p1 = await repository.createPlaylist('工作专注');

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme,
            home: Scaffold(
              body: SizedBox(
                width: 200,
                height: 400,
                child: DesktopPlaylistSidebarSection(
                  collectionRepository: repository,
                  extended: true,
                  currentRoute: Routes.playlistDetailPath(p1.id),
                  onOpenRoute: openedRoutes.add,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('我的歌单'), findsOneWidget);
        expect(find.text('工作专注'), findsOneWidget);
        expect(
          find.byKey(DesktopPlaylistSidebarSection.createButtonKey),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(ValueKey('sidebar-playlist-item:${p1.id}')),
        );
        await tester.pump();
        expect(openedRoutes, [Routes.playlistDetailPath(p1.id)]);

        // Adding a playlist in the repo updates the sidebar automatically.
        await repository.createPlaylist('运动燃脂');
        await tester.pumpAndSettle();
        expect(find.text('运动燃脂'), findsOneWidget);
      },
    );

    testWidgets('ListenHomePlaylistShelf shows 新建歌单 tile and opens playlists', (
      tester,
    ) async {
      final now = DateTime.now();
      final playlist = LocalPlaylist(
        id: 'pl-mobile',
        name: '周末咖啡馆',
        sourcePaths: const ['/a.mp3'],
        createdAt: now,
        updatedAt: now,
      );
      var createTapped = false;
      LocalPlaylist? opened;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: ListenHomePlaylistShelf(
              playlists: [playlist],
              gutter: 16,
              firstArtworkFor: (_) => null,
              onCreate: () => createTapped = true,
              onOpenPlaylist: (p) => opened = p,
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(ListenHomePlaylistShelf.createTileKey));
      await tester.pump();
      expect(createTapped, isTrue);

      await tester.tap(
        find.byKey(const ValueKey('listen-home-playlist:pl-mobile')),
      );
      await tester.pump();
      expect(opened?.id, 'pl-mobile');
    });

    testWidgets('Desktop library list row shows 1-click 添加到歌单 button', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final tempDir = Directory.systemTemp.createTempSync('pl-row-test-');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final audioFile = File('${tempDir.path}${Platform.pathSeparator}demo.mp3')
        ..writeAsBytesSync([1, 2, 3]);
      final audioPath = audioFile.path;
      final now = DateTime.now();
      final song = LocalLibraryExplorerSong(
        entry: LocalMediaLibraryEntry(
          sourcePath: audioPath,
          format: 'mp3',
          addedAt: now,
          lastSeenAt: now,
          embeddedTitle: 'Demo Track',
          embeddedArtist: 'Tester',
        ),
        override: null,
        lastPlayedAt: null,
        playlistNames: const [],
      );

      LocalLibraryExplorerSong? addedSong;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: LocalLibraryExplorerList(
              songs: [song],
              nowPlaying: const NowPlaying(item: null, isPlaying: false),
              onPlay: (_) {},
              onEnqueue: (_) {},
              onAddToPlaylist: (s) => addedSong = s,
              onEdit: (_) {},
              onLyrics: (_) {},
              onUnpair: null,
              onRelink: (_) {},
              onRemove: (_) {},
            ),
          ),
        ),
      );

      final addButton = find.byKey(
        ValueKey('library-song-add-to-playlist:$audioPath'),
      );
      expect(addButton, findsOneWidget);
      await tester.tap(addButton);
      await tester.pump();
      expect(addedSong?.entry.sourcePath, audioPath);
    });
  });
}
