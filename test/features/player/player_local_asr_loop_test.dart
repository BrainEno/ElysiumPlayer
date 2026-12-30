import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/core/layout/app_capabilities.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/song_lyrics_lookup.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/project_lyric_retranscription.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_metadata_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_path_canonicalizer.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_preview_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_microphone_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_recording_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_take_history_store.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/presentation/playback_screen_dependencies.dart';
import 'package:lyric_forge_ktv/features/player/presentation/screens/player_screen.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';
import 'package:lyric_forge_ktv/features/project/domain/repositories/project_repository.dart';

const _audioA = AudioAsset(
  originalPath: '/music/song_a.mp3',
  format: 'mp3',
  duration: Duration(minutes: 3, seconds: 30),
);

const _audioB = AudioAsset(
  originalPath: '/music/song_b.mp3',
  format: 'mp3',
  duration: Duration(minutes: 4),
);

ProjectManifest _project({
  String id = 'proj-a',
  String name = 'Song A',
  AudioAsset audio = _audioA,
  LyricDocument? document,
}) => ProjectManifest(
  id: id,
  name: name,
  artist: 'Artist A',
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
  audioAsset: audio,
  lyricDocument: document,
);

const _recognizedDocA = LyricDocument(
  language: 'zh',
  lines: [
    LyricLine(
      text: '本地识别出的第一句歌词',
      startTime: Duration(seconds: 2),
      endTime: Duration(seconds: 5),
    ),
    LyricLine(
      text: '本地识别出的第二句歌词',
      startTime: Duration(seconds: 6),
      endTime: Duration(seconds: 10),
    ),
  ],
  metadata: {'source': 'local-asr'},
);

const _existingDocB = LyricDocument(
  language: 'zh',
  lines: [
    LyricLine(
      text: '歌曲B原有的同步歌词',
      startTime: Duration(seconds: 1),
      endTime: Duration(seconds: 4),
    ),
  ],
  metadata: {'source': 'imported-file'},
);

Future<
  ({
    _Projects repository,
    _Session session,
    _Audio audio,
    _FakeRetranscriber retranscriber,
  })
>
_pumpPlayer(
  WidgetTester tester, {
  required Map<String, ProjectManifest> projects,
  String initialProjectId = 'proj-a',
  required _FakeRetranscriber? retranscriber,
  SongLyricsLookup? lookup,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1366, 900);
  final initial = projects[initialProjectId]!;
  final session = _Session(
    PlaybackSessionState(
      queue: [
        for (final p in projects.values)
          PlaybackItem(
            id: 'project:${p.id}',
            title: p.name,
            artist: p.artist,
            projectId: p.id,
            audioAsset: p.audioAsset!,
            hasLyrics: p.hasLyrics,
          ),
      ],
      currentIndex: 0,
    ),
  );
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    session.close();
  });

  final repository = _Projects(projects);
  final audio = _Audio();
  final effectiveRetranscriber = retranscriber ?? _FakeRetranscriber();
  await tester.pumpWidget(
    MaterialApp(
      home: PlayerScreen(
        projectId: initial.id,
        dependencies: PlayerScreenDependencies(
          projectRepository: repository,
          audioPlayer: audio,
          playbackSession: session,
          lyricFileImport: LocalLyricFileImportService(),
          songLyricsLookup: lookup,
          lyricRetranscriber: retranscriber,
          immersiveKtv: ImmersiveKtvDependencies(
            projectRepository: repository,
            metadataRepository: _Metadata(),
            audioPlayer: audio,
            playbackSession: session,
            pathCanonicalizer: _Canonicalizer(),
            microphoneService: _Microphone(),
            recordingService: _Recording(),
            takeHistoryStore: _History(),
            previewService: _Preview(),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (
    repository: repository,
    session: session,
    audio: audio,
    retranscriber: effectiveRetranscriber,
  );
}

void main() {
  tearDown(() => AppCapabilities.debugLyricWorkbenchOverride = null);

  testWidgets('1. 桌面端无歌词时显示本地 AI 识别入口', (tester) async {
    AppCapabilities.debugLyricWorkbenchOverride = true;
    final retranscriber = _FakeRetranscriber();
    await _pumpPlayer(
      tester,
      projects: {'proj-a': _project()},
      retranscriber: retranscriber,
    );

    expect(
      find.byKey(const ValueKey('player-local-asr-lyrics')),
      findsOneWidget,
    );
    expect(find.text('本地 AI 识别歌词'), findsOneWidget);
  });

  testWidgets('2. 移动端隐藏桌面专属本地 AI 入口', (tester) async {
    AppCapabilities.debugLyricWorkbenchOverride = false;
    final retranscriber = _FakeRetranscriber();
    await _pumpPlayer(
      tester,
      projects: {'proj-a': _project()},
      retranscriber: retranscriber,
    );

    expect(find.byKey(const ValueKey('player-local-asr-lyrics')), findsNothing);
  });

  testWidgets('3 & 5. 点击本地 AI 识别入口后进入真实识别流程，成功后应用歌词并刷新播放器且不新建工程', (
    tester,
  ) async {
    AppCapabilities.debugLyricWorkbenchOverride = true;
    late _Projects repoRef;
    final retranscriber = _FakeRetranscriber(
      onRun: (projectId) async {
        final current = repoRef.projects[projectId]!;
        repoRef.projects[projectId] = current.copyWith(
          lyricDocument: _recognizedDocA,
        );
      },
    );
    final env = await _pumpPlayer(
      tester,
      projects: {'proj-a': _project()},
      retranscriber: retranscriber,
    );
    repoRef = env.repository;

    await tester.tap(find.byKey(const ValueKey('player-local-asr-lyrics')));
    await tester.pumpAndSettle();

    // Confirms the real recognition flow is entered (not just opening an empty editor).
    expect(find.text('开始本地识别歌词？'), findsOneWidget);
    await tester.tap(find.text('开始识别'));
    await tester.pumpAndSettle();

    expect(retranscriber.calledProjectIds, ['proj-a']);
    expect(env.repository.projects.keys, ['proj-a']);
    expect(env.session.currentState.currentItem?.projectId, 'proj-a');
    expect(find.text('同步歌词'), findsOneWidget);
    expect(find.text('本地识别出的第一句歌词'), findsOneWidget);
    expect(find.text('本地识别出的第二句歌词'), findsOneWidget);
  });

  testWidgets('4. 在线歌词检索无匹配结果时可降级进入本地 AI 识别并保持原 Project ID', (tester) async {
    AppCapabilities.debugLyricWorkbenchOverride = true;
    late _Projects repoRef;
    final retranscriber = _FakeRetranscriber(
      onRun: (projectId) async {
        final current = repoRef.projects[projectId]!;
        repoRef.projects[projectId] = current.copyWith(
          lyricDocument: _recognizedDocA,
        );
      },
    );
    final lookup = _FakeSongLyricsLookup(const []);

    final env = await _pumpPlayer(
      tester,
      projects: {'proj-a': _project()},
      retranscriber: retranscriber,
      lookup: lookup,
    );
    repoRef = env.repository;

    await tester.tap(find.byKey(const ValueKey('player-fetch-lyrics')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('song-lyrics-empty-fallback-asr')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('song-lyrics-empty-fallback-asr')),
    );
    await tester.pumpAndSettle();

    expect(find.text('开始本地识别歌词？'), findsOneWidget);
    await tester.tap(find.text('开始识别'));
    await tester.pumpAndSettle();

    expect(retranscriber.calledProjectIds, ['proj-a']);
    expect(env.repository.projects.keys, ['proj-a']);
    expect(find.text('本地识别出的第一句歌词'), findsOneWidget);
  });

  testWidgets('4b. 在线候选时长与实际歌曲不匹配时可降级进入本地 AI 识别', (tester) async {
    AppCapabilities.debugLyricWorkbenchOverride = true;
    final retranscriber = _FakeRetranscriber();
    final lookup = _FakeSongLyricsLookup([
      const OnlineLyricCandidate(
        source: OnlineLyricSourceKind.lrclib,
        sourceId: 'lrclib-1',
        title: 'Song A (Live 8min)',
        artist: 'Artist A',
        duration: Duration(minutes: 8),
        lyricText: '[00:05.00]远超实际时长的候选歌词',
      ),
    ]);

    await _pumpPlayer(
      tester,
      projects: {'proj-a': _project()},
      retranscriber: retranscriber,
      lookup: lookup,
    );

    await tester.tap(find.byKey(const ValueKey('player-fetch-lyrics')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('song-lyrics-fallback-asr')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('song-lyrics-fallback-asr')));
    await tester.pumpAndSettle();

    expect(find.text('开始本地识别歌词？'), findsOneWidget);
    await tester.tap(find.text('开始识别'));
    await tester.pumpAndSettle();

    expect(retranscriber.calledProjectIds, ['proj-a']);
  });

  testWidgets('6. 识别取消不修改原数据', (tester) async {
    AppCapabilities.debugLyricWorkbenchOverride = true;
    final retranscriber = _FakeRetranscriber(
      onRun: (_) async {
        throw const LyricRetranscriptionCancelledException();
      },
    );
    final env = await _pumpPlayer(
      tester,
      projects: {'proj-a': _project()},
      retranscriber: retranscriber,
    );

    await tester.tap(find.byKey(const ValueKey('player-local-asr-lyrics')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始识别'));
    await tester.pumpAndSettle();

    expect(env.repository.projects['proj-a']?.lyricDocument, isNull);
    expect(find.text('已取消本地识别。'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('player-local-asr-lyrics')),
      findsOneWidget,
    );
  });

  testWidgets('7. 识别失败不破坏原始工程', (tester) async {
    AppCapabilities.debugLyricWorkbenchOverride = true;
    final retranscriber = _FakeRetranscriber(
      onRun: (_) async {
        throw const LyricRetranscriptionUnavailableException('本地语音识别环境尚未就绪');
      },
    );
    final env = await _pumpPlayer(
      tester,
      projects: {'proj-a': _project()},
      retranscriber: retranscriber,
    );

    await tester.tap(find.byKey(const ValueKey('player-local-asr-lyrics')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始识别'));
    await tester.pumpAndSettle();

    expect(env.repository.projects['proj-a']?.lyricDocument, isNull);
    expect(env.repository.projects['proj-a']?.name, 'Song A');
    expect(find.text('本地语音识别环境尚未就绪'), findsOneWidget);
  });

  testWidgets('8. 快速切换歌曲后，旧歌曲的异步识别结果不会污染新歌曲', (tester) async {
    AppCapabilities.debugLyricWorkbenchOverride = true;
    final completer = Completer<void>();
    late _Projects repoRef;
    final retranscriber = _FakeRetranscriber(
      onRun: (projectId) async {
        await completer.future;
        final current = repoRef.projects[projectId]!;
        repoRef.projects[projectId] = current.copyWith(
          lyricDocument: _recognizedDocA,
        );
      },
    );
    final env = await _pumpPlayer(
      tester,
      projects: {
        'proj-a': _project(id: 'proj-a', name: 'Song A', audio: _audioA),
        'proj-b': _project(
          id: 'proj-b',
          name: 'Song B',
          audio: _audioB,
          document: _existingDocB,
        ),
      },
      retranscriber: retranscriber,
    );
    repoRef = env.repository;

    await tester.tap(find.byKey(const ValueKey('player-local-asr-lyrics')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始识别'));
    await tester.pump();

    // User switches to Song B while Song A is still recognizing.
    env.session.emit(
      PlaybackSessionState(
        queue: env.session.currentState.queue,
        currentIndex: 1,
      ),
    );
    await tester.pump();

    // Now Song A's recognition finishes asynchronously.
    completer.complete();
    await tester.pumpAndSettle();

    // Player must stay on Song B with Song B's lyrics, never overwritten by Song A.
    expect(find.text('歌曲B原有的同步歌词'), findsOneWidget);
    expect(find.text('本地识别出的第一句歌词'), findsNothing);
  });
}

class _FakeRetranscriber implements ProjectLyricRetranscriber {
  final Future<void> Function(String projectId)? onRun;
  final calledProjectIds = <String>[];
  final _progress = StreamController<LyricRetranscriptionProgress>.broadcast();

  _FakeRetranscriber({this.onRun});

  @override
  Stream<LyricRetranscriptionProgress> get progressStream => _progress.stream;

  @override
  Future<void> retranscribeProject(String projectId) async {
    calledProjectIds.add(projectId);
    if (onRun != null) {
      await onRun!(projectId);
    }
  }

  @override
  Future<void> cancel() async {}
}

class _FakeSongLyricsLookup extends SongLyricsLookup {
  final List<OnlineLyricCandidate> candidates;

  _FakeSongLyricsLookup(this.candidates)
    : super(
        search: const OnlineLyricSearchService(sources: []),
        importer: LocalLyricFileImportService(),
      );

  @override
  Future<SongLyricsLookupResult> find(OnlineLyricQuery query) async {
    return SongLyricsLookupResult(
      query: query,
      options: rank(candidates, query),
      failures: const {},
    );
  }
}

class _Projects extends Fake implements ProjectRepository {
  _Projects(this.projects);
  final Map<String, ProjectManifest> projects;

  @override
  Future<ProjectManifest?> getProjectById(String id) async => projects[id];

  @override
  Future<ProjectManifest> updateProject(ProjectManifest next) async {
    projects[next.id] = next;
    return next;
  }
}

class _Session extends Fake implements PlaybackSessionService {
  _Session(this._state);
  PlaybackSessionState _state;
  final _controller = StreamController<PlaybackSessionState>.broadcast();

  @override
  PlaybackSessionState get currentState => _state;

  @override
  Stream<PlaybackSessionState> get stateStream => _controller.stream;

  void emit(PlaybackSessionState next) {
    _state = next;
    _controller.add(next);
  }

  @override
  Future<void> playItem(PlaybackItem item, {Duration? resumeFrom}) async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> togglePlayPause() async {}

  void close() => _controller.close();
}

class _Audio extends Fake implements AudioPlayerService {
  @override
  PlaybackState get currentState => const PlaybackState.idle();
  @override
  Stream<PlaybackState> get stateStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Future<void> pause() async {}
}

class _Metadata extends Fake implements LocalMediaMetadataRepository {}

class _Canonicalizer extends Fake implements AudioPathCanonicalizer {}

class _Microphone extends Fake implements KtvMicrophoneService {}

class _Recording extends Fake implements KtvRecordingService {}

class _History extends Fake implements KtvTakeHistoryStore {}

class _Preview extends Fake implements AudioPreviewService {}
