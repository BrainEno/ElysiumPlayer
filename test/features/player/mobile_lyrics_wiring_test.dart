import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/app/lyric_editor_assembly.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/online_lyrics/file_online_lyric_match_cache.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/online_lyrics/resilient_online_lyric_source.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_match_cache.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_library_entry.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_metadata.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_collection_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_library_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_metadata_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/play_history_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_library_import_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_path_canonicalizer.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/local_media_relink_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_lyrics_availability.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/presentation/local_library_dependencies.dart';
import 'package:lyric_forge_ktv/features/player/presentation/screens/mobile_lyrics_screen.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/mobile_lyric_offset_sheet.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';

class _Library implements LocalMediaLibraryRepository {
  _Library(this.entries);
  final List<LocalMediaLibraryEntry> entries;

  @override
  Future<List<LocalMediaLibraryEntry>> getAll() async => entries;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Metadata implements LocalMediaMetadataRepository {
  _Metadata(this.items);
  final List<LocalMediaMetadata> items;

  @override
  Future<List<LocalMediaMetadata>> getAll() async => items;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedCollections implements LocalMediaCollectionRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedHistory implements PlayHistoryRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedRelink implements LocalMediaRelinkService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedImport implements AudioLibraryImportService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedSession implements PlaybackSessionService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedPlayer implements AudioPlayerService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedLyricImport implements LyricFileImportService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _IdentityCanonicalizer implements AudioPathCanonicalizer {
  @override
  String canonicalize(String path) => path;
}

void main() {
  group('PR #575 production wiring: LazyFileOnlineLyricMatchCache & search', () {
    test(
      'LazyFileOnlineLyricMatchCache resolves file lazily and persists across instances',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'lazy_online_lyric_cache_',
        );
        addTearDown(() => dir.delete(recursive: true));

        var resolveCalls = 0;
        final cacheFile = File(
          '${dir.path}${Platform.pathSeparator}online_lyric_cache.json',
        );
        final cache1 = LazyFileOnlineLyricMatchCache(
          resolveFile: () async {
            resolveCalls++;
            return cacheFile;
          },
        );
        // Construction must not touch disk or resolveFile.
        expect(resolveCalls, 0);

        const query = OnlineLyricQuery(
          title: '晴天',
          artist: '周杰伦',
          duration: Duration(seconds: 269),
        );
        const key = 'qingtian|zhoujielun|269';
        const candidate = OnlineLyricCandidate(
          source: OnlineLyricSourceKind.lrclib,
          sourceId: 'lrclib-1',
          title: '晴天',
          artist: '周杰伦',
          lyricText: '[00:01.00]故事的小黄花',
        );
        await cache1.putPositive(
          cacheKey: key,
          query: query,
          candidates: const [candidate],
        );
        expect(resolveCalls, 1);
        expect(await cacheFile.exists(), isTrue);

        // Fresh instance reads persisted entry back from disk.
        final cache2 = LazyFileOnlineLyricMatchCache(
          resolveFile: () async => cacheFile,
        );
        final lookup = await cache2.get(key);
        expect(lookup.status, OnlineLyricCacheStatus.hit);
        expect(lookup.entry, isNotNull);
        expect(lookup.entry!.candidates.single.title, '晴天');
      },
    );

    test(
      'buildOnlineLyricSearch wraps resilient sources with CachedOnlineLyricSearchService when cache provided',
      () {
        final dir = Directory.systemTemp.createTempSync('online_search_wire_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final cache = LazyFileOnlineLyricMatchCache(
          resolveFile: () async =>
              File('${dir.path}${Platform.pathSeparator}cache.json'),
        );
        final search = buildOnlineLyricSearch(cache: cache);
        expect(search, isA<CachedOnlineLyricSearchService>());
      },
    );
  });

  group('PR #575 production wiring: MobileLyricsScreen offset sheet', () {
    testWidgets(
      'paired song opens MobileLyricOffsetSheet and saves updated globalOffset to project',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('mobile_offset_wire_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final songFile = File('${dir.path}${Platform.pathSeparator}song.mp3')
          ..writeAsBytesSync(const [0]);

        final projects = MemoryProjectRepository();
        final now = DateTime(2026, 11, 1);
        await projects.restoreProject(
          ProjectManifest(
            id: 'proj-paired',
            name: '稻香',
            createdAt: now,
            updatedAt: now,
            lyricDocument: const LyricDocument(
              language: 'zh',
              globalOffset: Duration.zero,
              lines: [
                LyricLine(
                  text: '对这个世界如果你有太多的抱怨',
                  startTime: Duration(seconds: 2),
                  endTime: Duration(seconds: 6),
                ),
              ],
            ),
          ),
        );

        final metadataRepo = _Metadata([
          LocalMediaMetadata(
            sourcePath: songFile.path,
            title: '稻香',
            updatedAt: now,
            metadata: const {'linkedProjectId': 'proj-paired'},
          ),
        ]);
        final deps = LocalLibraryDependencies(
          libraryRepository: _Library([
            LocalMediaLibraryEntry(
              sourcePath: songFile.path,
              format: 'mp3',
              addedAt: now,
              lastSeenAt: now,
              embeddedTitle: '稻香',
            ),
          ]),
          collectionRepository: _UnusedCollections(),
          metadataRepository: metadataRepo,
          playHistoryRepository: _UnusedHistory(),
          relinkService: _UnusedRelink(),
          libraryImportService: _UnusedImport(),
          playbackSession: _UnusedSession(),
          audioPlayer: _UnusedPlayer(),
          lyricsImport: LyricsImportDependencies(
            lyricsResolver: PlaybackLyricsResolver(
              projectRepository: projects,
              metadataRepository: metadataRepo,
              playbackSession: _UnusedSession(),
              pathCanonicalizer: _IdentityCanonicalizer(),
            ),
            importer: _UnusedLyricImport(),
          ),
        );

        await tester.pumpWidget(
          MaterialApp(home: MobileLyricsScreen(dependencies: deps)),
        );
        await tester.pumpAndSettle();

        final offsetBtn = find.byKey(
          ValueKey(MobileLyricsScreen.offsetButtonKey(songFile.path)),
        );
        expect(offsetBtn, findsOneWidget);

        await tester.tap(offsetBtn);
        await tester.pumpAndSettle();
        expect(find.byType(MobileLyricOffsetSheet), findsOneWidget);

        await tester.tap(find.byKey(MobileLyricOffsetSheet.plusCoarseKey));
        await tester.pump();
        await tester.tap(find.byKey(MobileLyricOffsetSheet.confirmKey));
        await tester.pumpAndSettle();

        final updated = await projects.getProjectById('proj-paired');
        expect(
          updated!.lyricDocument!.globalOffset,
          const Duration(milliseconds: 500),
        );
        expect(find.textContaining('已保存歌词偏移：+500 ms'), findsOneWidget);
      },
    );
  });
}
