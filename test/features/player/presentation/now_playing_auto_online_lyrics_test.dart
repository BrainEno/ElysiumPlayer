import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/song_lyrics_lookup.dart';
import 'package:lyric_forge_ktv/features/player/data/services/file_audio_path_canonicalizer.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_metadata.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_metadata_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_preview_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/auto_online_lyrics_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_microphone_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_recording_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_take_history_store.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_lyrics_availability.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/presentation/local_library_dependencies.dart';
import 'package:lyric_forge_ktv/features/player/presentation/playback_screen_dependencies.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/now_playing_lyrics_project_action.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';
import 'package:lyric_forge_ktv/features/project/domain/repositories/project_repository.dart';

void main() {
  testWidgets(
    'automatically matches online lyrics for local song and shows 全屏 KTV',
    (tester) async {
      final projects = _MemoryProjectRepository();
      final metadata = _MemoryMetadataRepository();
      final session = _StubPlaybackSessionService();
      final resolver = PlaybackLyricsResolver(
        projectRepository: projects,
        metadataRepository: metadata,
        playbackSession: session,
        pathCanonicalizer: const FileAudioPathCanonicalizer(),
      );
      final lookup = SongLyricsLookup(
        search: OnlineLyricSearchService(
          sources: [
            _FakeSource([
              const OnlineLyricCandidate(
                source: OnlineLyricSourceKind.lrclib,
                sourceId: 'lrc-1',
                title: 'My Wild Love',
                artist: 'The Doors',
                lyricText:
                    '[00:01.00]My wild love went riding\n[00:04.00]She rode all the day\n',
              ),
            ]),
          ],
        ),
        importer: LocalLyricFileImportService(),
      );
      final autoService = AutoOnlineLyricsService(
        lookup: lookup,
        lyricsResolver: resolver,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NowPlayingLyricsProjectAction(
              item: _localItem('My Wild Love', artist: 'The Doors'),
              lyricsResolver: resolver,
              immersiveKtv: _unusedKtv(projects, metadata, session),
              autoOnlineLyrics: autoService,
              lyricsImport: LyricsImportDependencies(
                lyricsResolver: resolver,
                importer: LocalLyricFileImportService(),
                songLyricsLookup: lookup,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('全屏 KTV'), findsOneWidget);
      expect(
        find.byKey(NowPlayingLyricsProjectAction.manualSearchKey),
        findsNothing,
      );
    },
  );

  testWidgets(
    'shows manual 联网搜词 fallback when automatic lookup finds no match',
    (tester) async {
      final projects = _MemoryProjectRepository();
      final metadata = _MemoryMetadataRepository();
      final session = _StubPlaybackSessionService();
      final resolver = PlaybackLyricsResolver(
        projectRepository: projects,
        metadataRepository: metadata,
        playbackSession: session,
        pathCanonicalizer: const FileAudioPathCanonicalizer(),
      );
      final lookup = SongLyricsLookup(
        search: OnlineLyricSearchService(sources: [_FakeSource(const [])]),
        importer: LocalLyricFileImportService(),
      );
      final autoService = AutoOnlineLyricsService(
        lookup: lookup,
        lyricsResolver: resolver,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NowPlayingLyricsProjectAction(
              item: _localItem('Rare Demo Track'),
              lyricsResolver: resolver,
              immersiveKtv: _unusedKtv(projects, metadata, session),
              autoOnlineLyrics: autoService,
              lyricsImport: LyricsImportDependencies(
                lyricsResolver: resolver,
                importer: LocalLyricFileImportService(),
                songLyricsLookup: lookup,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(NowPlayingLyricsProjectAction.manualSearchKey),
        findsOneWidget,
      );
      expect(find.text('联网搜词'), findsOneWidget);
    },
  );
}

PlaybackItem _localItem(String title, {String? artist}) => PlaybackItem(
  id: 'local:/music/$title.mp3',
  title: title,
  artist: artist,
  audioAsset: AudioAsset(originalPath: '/music/$title.mp3', format: 'mp3'),
);

ImmersiveKtvDependencies _unusedKtv(
  ProjectRepository projects,
  LocalMediaMetadataRepository metadata,
  PlaybackSessionService session,
) => ImmersiveKtvDependencies(
  projectRepository: projects,
  metadataRepository: metadata,
  audioPlayer: _UnusedAudioPlayer(),
  playbackSession: session,
  pathCanonicalizer: const FileAudioPathCanonicalizer(),
  microphoneService: _UnusedMic(),
  recordingService: _UnusedRec(),
  takeHistoryStore: _UnusedHistory(),
  previewService: _UnusedPreview(),
);

class _FakeSource implements OnlineLyricSource {
  final List<OnlineLyricCandidate> candidates;
  _FakeSource(this.candidates);

  @override
  OnlineLyricSourceKind get kind => OnlineLyricSourceKind.lrclib;

  @override
  Future<List<OnlineLyricCandidate>> search(OnlineLyricQuery query) async =>
      candidates;
}

class _MemoryProjectRepository implements ProjectRepository {
  final Map<String, ProjectManifest> projects = {};
  int _nextId = 1;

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
  final Map<String, LocalMediaMetadata> items = {};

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

class _UnusedAudioPlayer implements AudioPlayerService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedMic implements KtvMicrophoneService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedRec implements KtvRecordingService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedHistory implements KtvTakeHistoryStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedPreview implements AudioPreviewService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
