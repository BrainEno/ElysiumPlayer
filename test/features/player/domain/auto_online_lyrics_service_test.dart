import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/song_lyrics_lookup.dart';
import 'package:lyric_forge_ktv/features/player/data/services/file_audio_path_canonicalizer.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_metadata.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_metadata_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/auto_online_lyrics_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_lyrics_availability.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';
import 'package:lyric_forge_ktv/features/project/domain/repositories/project_repository.dart';

void main() {
  group('AutoOnlineLyricsService', () {
    test(
      'saves and links a confident timed online match for a local song',
      () async {
        final projects = _MemoryProjectRepository();
        final metadata = _MemoryMetadataRepository();
        final session = _StubPlaybackSessionService();
        final search = _FakeOnlineLyricSource(
          candidates: [
            const OnlineLyricCandidate(
              source: OnlineLyricSourceKind.lrclib,
              sourceId: 'lrc-1',
              title: 'Moonlight Drive',
              artist: 'The Doors',
              duration: Duration(seconds: 185),
              lyricText:
                  '[00:02.00]Let us swim to the moon\n[00:05.00]Let us climb through the tide\n',
            ),
          ],
        );
        final service = _buildService(
          projects: projects,
          metadata: metadata,
          session: session,
          search: search,
        );

        final result = await service.fetchForItem(
          _localItem(
            path: '/music/moonlight.mp3',
            title: 'Moonlight Drive',
            artist: 'The Doors',
            duration: const Duration(seconds: 185),
          ),
        );

        expect(result.outcome, AutoOnlineLyricsOutcome.matched);
        expect(result.hasLyrics, isTrue);
        expect(result.timed, isTrue);
        expect(result.projectId, isNotNull);
        final saved = await projects.getProjectById(result.projectId!);
        expect(saved, isNotNull);
        expect(saved!.hasLyrics, isTrue);
        expect(saved.metadata['lyricSource'], onlineLyricsSource);
        final linked = await metadata.getForAudio('/music/moonlight.mp3');
        expect(linked?.metadata['linkedProjectId'], saved.id);
        expect(linked?.metadata['hasLyrics'], isTrue);
      },
    );

    test(
      'rejects duration-mismatched candidates and caches session miss',
      () async {
        final projects = _MemoryProjectRepository();
        final metadata = _MemoryMetadataRepository();
        final session = _StubPlaybackSessionService();
        final search = _FakeOnlineLyricSource(
          candidates: [
            const OnlineLyricCandidate(
              source: OnlineLyricSourceKind.lrclib,
              sourceId: 'lrc-2',
              title: 'Moonlight Drive',
              artist: 'The Doors',
              duration: Duration(seconds: 260),
              lyricText: '[00:02.00]Live extended version\n',
            ),
          ],
        );
        final service = _buildService(
          projects: projects,
          metadata: metadata,
          session: session,
          search: search,
        );
        final item = _localItem(
          path: '/music/moonlight.mp3',
          title: 'Moonlight Drive',
          artist: 'The Doors',
          duration: const Duration(seconds: 185),
        );

        final first = await service.fetchForItem(item);
        expect(first.outcome, AutoOnlineLyricsOutcome.noConfidentMatch);
        expect(projects.projects, isEmpty);
        final callsAfterFirst = search.callCount;

        final second = await service.fetchForItem(item);
        expect(second.outcome, AutoOnlineLyricsOutcome.skipped);
        expect(search.callCount, callsAfterFirst);
      },
    );

    test('never overwrites an existing paired lyric project', () async {
      final existing = ProjectManifest(
        id: 'existing-project',
        name: 'Moonlight Drive',
        createdAt: DateTime(2026, 12, 1),
        updatedAt: DateTime(2026, 12, 1),
        lyricDocument: const LyricDocument(
          language: 'en',
          lines: [
            LyricLine(
              text: 'User edited line',
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 4),
            ),
          ],
        ),
      );
      final projects = _MemoryProjectRepository([existing]);
      final metadata = _MemoryMetadataRepository([
        LocalMediaMetadata(
          sourcePath: '/music/moonlight.mp3',
          updatedAt: DateTime(2026, 12, 1),
          metadata: const {'linkedProjectId': 'existing-project'},
        ),
      ]);
      final session = _StubPlaybackSessionService();
      final search = _FakeOnlineLyricSource(candidates: const []);
      final service = _buildService(
        projects: projects,
        metadata: metadata,
        session: session,
        search: search,
      );

      final result = await service.fetchForItem(
        _localItem(path: '/music/moonlight.mp3', title: 'Moonlight Drive'),
      );

      expect(result.outcome, AutoOnlineLyricsOutcome.alreadyHasLyrics);
      expect(result.projectId, 'existing-project');
      expect(search.callCount, 0);
    });

    test('batch fetch summarizes matched and unmatched items', () async {
      final projects = _MemoryProjectRepository();
      final metadata = _MemoryMetadataRepository();
      final session = _StubPlaybackSessionService();
      final search = _FakeOnlineLyricSource(
        byTitle: {
          'moonlight drive': [
            const OnlineLyricCandidate(
              source: OnlineLyricSourceKind.lrclib,
              sourceId: 'lrc-3',
              title: 'Moonlight Drive',
              artist: 'The Doors',
              lyricText: '[00:02.00]Let us swim to the moon\n',
            ),
          ],
        },
      );
      final service = _buildService(
        projects: projects,
        metadata: metadata,
        session: session,
        search: search,
      );

      final progressEvents = <AutoOnlineLyricsBatchProgress>[];
      final summary = await service.fetchBatch([
        _localItem(
          path: '/music/a.mp3',
          title: 'Moonlight Drive',
          artist: 'The Doors',
        ),
        _localItem(path: '/music/b.mp3', title: 'Unknown Rare Instrumental'),
      ], onProgress: progressEvents.add);

      expect(summary.total, 2);
      expect(summary.matched, 1);
      expect(summary.noMatch, 1);
      expect(summary.unmatched, 1);
      expect(progressEvents.length, 3);
      expect(progressEvents.last.completed, 2);
    });
  });
}

AutoOnlineLyricsService _buildService({
  required _MemoryProjectRepository projects,
  required _MemoryMetadataRepository metadata,
  required _StubPlaybackSessionService session,
  required _FakeOnlineLyricSource search,
}) {
  return AutoOnlineLyricsService(
    lookup: SongLyricsLookup(
      search: OnlineLyricSearchService(sources: [search]),
      importer: LocalLyricFileImportService(),
    ),
    lyricsResolver: PlaybackLyricsResolver(
      projectRepository: projects,
      metadataRepository: metadata,
      playbackSession: session,
      pathCanonicalizer: const FileAudioPathCanonicalizer(),
    ),
    batchRequestDelay: Duration.zero,
    clock: () => DateTime(2026, 12, 24),
  );
}

PlaybackItem _localItem({
  required String path,
  required String title,
  String? artist,
  Duration? duration,
}) => PlaybackItem(
  id: 'local:$path',
  title: title,
  artist: artist,
  audioAsset: AudioAsset(originalPath: path, format: 'mp3', duration: duration),
);

class _FakeOnlineLyricSource implements OnlineLyricSource {
  final List<OnlineLyricCandidate> candidates;
  final Map<String, List<OnlineLyricCandidate>> byTitle;
  int callCount = 0;

  _FakeOnlineLyricSource({this.candidates = const [], this.byTitle = const {}});

  @override
  OnlineLyricSourceKind get kind => OnlineLyricSourceKind.lrclib;

  @override
  Future<List<OnlineLyricCandidate>> search(OnlineLyricQuery query) async {
    callCount++;
    final key = query.title.toLowerCase();
    return byTitle.isNotEmpty ? (byTitle[key] ?? const []) : candidates;
  }
}

class _MemoryProjectRepository implements ProjectRepository {
  final Map<String, ProjectManifest> projects;
  int _nextId = 1;

  _MemoryProjectRepository([Iterable<ProjectManifest> initial = const []])
    : projects = {for (final p in initial) p.id: p};

  @override
  Future<ProjectManifest> createProject({
    required String name,
    String? artist,
    String? album,
  }) async {
    final now = DateTime(2026, 12, 24);
    final created = ProjectManifest(
      id: 'proj-${_nextId++}',
      name: name,
      artist: artist,
      album: album,
      createdAt: now,
      updatedAt: now,
    );
    projects[created.id] = created;
    return created;
  }

  @override
  Future<ProjectManifest> updateProject(ProjectManifest project) async {
    projects[project.id] = project;
    return project;
  }

  @override
  Future<ProjectManifest?> getProjectById(String id) async => projects[id];

  @override
  Future<List<ProjectManifest>> getAllProjects() async =>
      projects.values.toList();

  @override
  Future<List<ProjectManifest>> getRecentProjects({int limit = 10}) async =>
      projects.values.take(limit).toList();

  @override
  Future<ProjectManifest> updateProjectIfUnchanged(
    ProjectManifest project, {
    required int expectedRevision,
  }) => updateProject(project);

  @override
  Future<void> deleteProject(String id) async => projects.remove(id);
}

class _MemoryMetadataRepository implements LocalMediaMetadataRepository {
  final Map<String, LocalMediaMetadata> items;

  _MemoryMetadataRepository([Iterable<LocalMediaMetadata> initial = const []])
    : items = {for (final item in initial) item.sourcePath: item};

  @override
  Future<LocalMediaMetadata?> getForAudio(String sourcePath) async =>
      items[sourcePath];

  @override
  Future<List<LocalMediaMetadata>> getAll() async => items.values.toList();

  @override
  Future<LocalMediaMetadata> save(LocalMediaMetadata metadata) async {
    items[metadata.sourcePath] = metadata;
    return metadata;
  }

  @override
  Future<void> removeForAudio(String sourcePath) async =>
      items.remove(sourcePath);

  @override
  Future<String> importArtwork({
    required String sourcePath,
    required String imagePath,
  }) async => imagePath;

  @override
  Future<void> removeManagedArtwork(String? artworkPath) async {}
}

class _StubPlaybackSessionService implements PlaybackSessionService {
  @override
  PlaybackSessionState get currentState => const PlaybackSessionState();

  @override
  Future<void> updateItem(PlaybackItem item) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
