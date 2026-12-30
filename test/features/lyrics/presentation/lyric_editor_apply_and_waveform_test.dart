import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/core/navigation/routes.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/forced_alignment_proofread_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_file_export_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/workbench/waveform_timeline_model.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/controllers/lyric_editor_document_controller.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/lyric_editor_dependencies.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/screens/lyric_editor_screen.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_editor_content.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_editor_toolbar.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_review_row.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/waveform_timeline_canvas.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';
import 'package:lyric_forge_ktv/features/project/presentation/widgets/project_audio_sources_section.dart';
import 'package:lyric_forge_ktv/features/project/presentation/widgets/project_detail_action_panel.dart';
import 'package:provider/provider.dart';

Future<List<ForcedAlignedSpan>> _noAlignment({
  required String audioPath,
  required String text,
  required String language,
  required Duration audioDuration,
}) async => const [];

class _FakeAudioPlayer implements AudioPlayerService {
  @override
  PlaybackState get currentState => const PlaybackState.idle();

  @override
  Stream<PlaybackState> get stateStream => const Stream.empty();

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Stream<Duration?> get durationStream => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlaybackSession implements PlaybackSessionService {
  @override
  PlaybackSessionState get currentState => const PlaybackSessionState();

  @override
  Stream<PlaybackSessionState> get stateStream => const Stream.empty();

  @override
  PlaybackState get playbackState => const PlaybackState.idle();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLyricFileExport implements LyricFileExportService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<
    ({
      MemoryProjectRepository repo,
      ProjectManifest project,
      List<String> appliedIds,
      List<String> pushedRoutes,
    })
  >
  pumpEditor(
    WidgetTester tester, {
    required TargetPlatform platform,
    bool withWaveform = true,
    bool withApply = true,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repo = MemoryProjectRepository();
    final created = await repo.createProject(name: '夜曲', artist: '周杰伦');
    final project = created.copyWith(
      audioAsset: const AudioAsset(
        originalPath: '/tmp/yequ.flac',
        vocalPath: '/tmp/yequ_vocals.wav',
        format: 'flac',
        duration: Duration(seconds: 20),
      ),
      lyricDocument: const LyricDocument(
        language: 'zh',
        lines: [
          LyricLine(
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 4),
            text: '一群嗜血的蚂蚁被腐肉所吸引',
            confidence: 90,
          ),
        ],
      ),
    );
    await repo.updateProject(project);

    final appliedIds = <String>[];
    final pushedRoutes = <String>[];

    final deps = LyricEditorDependencies(
      projectRepository: repo,
      playbackSession: _FakePlaybackSession(),
      audioPlayer: _FakeAudioPlayer(),
      lyricFileExport: _FakeLyricFileExport(),
      lyricFileImport: LocalLyricFileImportService(),
      forcedAlignmentRunner: _noAlignment,
      waveformLoader: withWaveform
          ? (_) async => WaveformEnvelope(
              totalDuration: const Duration(seconds: 20),
              bucketDuration: const Duration(milliseconds: 500),
              buckets: List.generate(
                40,
                (_) => const WaveformBucket(
                  minPeak: -0.4,
                  maxPeak: 0.4,
                  rms: 0.25,
                ),
              ),
              vocalSpans: const [
                VocalActivitySpan(
                  start: Duration(seconds: 1),
                  end: Duration(seconds: 4),
                ),
              ],
            )
          : null,
      applyLyricsToSong: withApply
          ? (manifest) async {
              appliedIds.add(manifest.id);
            }
          : null,
    );

    await tester.pumpWidget(
      MaterialApp(
        onGenerateRoute: (settings) {
          if (settings.name != null && settings.name != '/') {
            pushedRoutes.add(settings.name!);
            return MaterialPageRoute<void>(
              settings: settings,
              builder: (_) => Scaffold(body: Text('route:${settings.name}')),
            );
          }
          return MaterialPageRoute<void>(
            builder: (_) =>
                LyricEditorScreen(projectId: project.id, dependencies: deps),
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    return (
      repo: repo,
      project: project,
      appliedIds: appliedIds,
      pushedRoutes: pushedRoutes,
    );
  }

  testWidgets(
    'desktop lyric editor opens waveform timeline by default and toolbar chip toggles it (#609)',
    (tester) async {
      await pumpEditor(tester, platform: TargetPlatform.macOS);

      expect(find.byKey(LyricEditorToolbar.waveformToggleKey), findsOneWidget);
      expect(find.byType(WaveformTimelineCanvas), findsOneWidget);

      await tester.tap(find.byKey(LyricEditorToolbar.waveformToggleKey));
      await tester.pumpAndSettle();
      expect(find.byType(WaveformTimelineCanvas), findsNothing);

      await tester.tap(find.byKey(LyricEditorToolbar.waveformToggleKey));
      await tester.pumpAndSettle();
      expect(find.byType(WaveformTimelineCanvas), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'mobile lyric editor keeps waveform collapsed by default while toolbar chip can open it (#609)',
    (tester) async {
      await pumpEditor(tester, platform: TargetPlatform.android);

      expect(find.byKey(LyricEditorToolbar.waveformToggleKey), findsOneWidget);
      expect(find.byType(WaveformTimelineCanvas), findsNothing);

      await tester.tap(find.byKey(LyricEditorToolbar.waveformToggleKey));
      await tester.pumpAndSettle();
      expect(find.byType(WaveformTimelineCanvas), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'lyric editor apply-to-song button auto-saves dirty edits, links project, and offers quick jump to player (#606)',
    (tester) async {
      final env = await pumpEditor(tester, platform: TargetPlatform.macOS);

      // Make a dirty edit before clicking "应用到歌曲".
      final controller = Provider.of<LyricEditorDocumentController>(
        tester.element(find.byType(LyricReviewRow).first),
        listen: false,
      );
      controller.updateLine(
        0,
        controller.document!.lines.first.copyWith(text: '一群嗜血的蚂蚁被腐肉所吸引（已校对）'),
      );
      await tester.pumpAndSettle();
      expect(controller.hasChanges, isTrue);

      await tester.tap(find.byKey(LyricEditorContent.applyToSongKey));
      await tester.pumpAndSettle();

      expect(controller.hasChanges, isFalse);
      final persisted = await env.repo.getProjectById(env.project.id);
      expect(persisted?.lyricDocument?.lines.first.text, '一群嗜血的蚂蚁被腐肉所吸引（已校对）');
      expect(env.appliedIds, [env.project.id]);
      expect(find.text('已将该版本歌词应用到歌曲，播放时将自动滚动显示'), findsOneWidget);

      await tester.tap(find.text('去播放'));
      await tester.pumpAndSettle();
      expect(env.pushedRoutes, [Routes.playerPath(env.project.id)]);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'project detail action panel shows apply-to-song button when lyrics exist and triggers callback (#606)',
    (tester) async {
      var appliedCount = 0;
      final project = ProjectManifest(
        id: 'proj-detail-1',
        name: '晴天',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        audioAsset: const AudioAsset(
          originalPath: '/tmp/qingtian.flac',
          format: 'flac',
          duration: Duration(minutes: 4),
        ),
        lyricDocument: const LyricDocument(
          language: 'zh',
          lines: [
            LyricLine(
              startTime: Duration(seconds: 5),
              endTime: Duration(seconds: 9),
              text: '故事的小黄花',
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ProjectDetailActionPanel(
                project: project,
                isDesktop: true,
                isTranscribing: false,
                isImportingStem: false,
                isImportingVocal: false,
                audioSourcesExpanded: false,
                onAudioSourcesExpandedChanged: (_) {},
                onImportAccompaniment: () {},
                onImportVocal: () {},
                generation: const AccompanimentGenerationView(
                  onGenerate: null,
                  running: false,
                  progress: 0,
                  message: '',
                  onCancel: null,
                ),
                onTranscribe: () {},
                onSungLanguageChanged: (_) {},
                onCancelTranscription: () {},
                onConfigureTranscription: () {},
                onOpenEditor: () {},
                onApplyToSong: () => appliedCount++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final button = find.byKey(ProjectDetailActionPanel.applyToSongKey);
      expect(button, findsOneWidget);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(appliedCount, 1);
    },
  );

  testWidgets(
    'applying lyrics with deleteProject wired prompts to save sidecar LRC and clean up project',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final repo = MemoryProjectRepository();
      final created = await repo.createProject(name: '青花瓷', artist: '周杰伦');
      final project = created.copyWith(
        audioAsset: const AudioAsset(
          originalPath: '/tmp/qhc.flac',
          format: 'flac',
          duration: Duration(seconds: 20),
        ),
        lyricDocument: const LyricDocument(
          language: 'zh',
          lines: [
            LyricLine(
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 4),
              text: '素胚勾勒出青花笔锋浓转淡',
              confidence: 95,
            ),
          ],
        ),
      );
      await repo.updateProject(project);

      final appliedIds = <String>[];
      final exportedIds = <String>[];
      final deletedIds = <String>[];

      final deps = LyricEditorDependencies(
        projectRepository: repo,
        playbackSession: _FakePlaybackSession(),
        audioPlayer: _FakeAudioPlayer(),
        lyricFileExport: _FakeLyricFileExport(),
        lyricFileImport: LocalLyricFileImportService(),
        forcedAlignmentRunner: _noAlignment,
        applyLyricsToSong: (manifest) async => appliedIds.add(manifest.id),
        exportSidecarLrcForSong: (manifest) async {
          exportedIds.add(manifest.id);
          return '/tmp/qhc.lrc';
        },
        deleteProject: (manifest) async {
          deletedIds.add(manifest.id);
          await repo.deleteProject(manifest.id);
          return true;
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: LyricEditorScreen(projectId: project.id, dependencies: deps),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(LyricEditorContent.applyToSongKey));
      await tester.pumpAndSettle();

      expect(appliedIds, [project.id]);
      expect(find.text('歌词已应用到歌曲'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('lyric-editor-cleanup-after-apply')),
      );
      await tester.pumpAndSettle();

      expect(exportedIds, [project.id]);
      expect(deletedIds, [project.id]);
      expect(await repo.getProjectById(project.id), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'lyric editor toolbar delete button confirms and deletes inaccurate project',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final repo = MemoryProjectRepository();
      final created = await repo.createProject(name: '错词工程', artist: '歌手');
      final project = created.copyWith(
        audioAsset: const AudioAsset(
          originalPath: '/tmp/wrong.flac',
          format: 'flac',
          duration: Duration(seconds: 20),
        ),
        lyricDocument: const LyricDocument(
          language: 'zh',
          lines: [
            LyricLine(
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 4),
              text: '识别错误的歌词',
              confidence: 20,
            ),
          ],
        ),
      );
      await repo.updateProject(project);

      final deletedIds = <String>[];
      final deps = LyricEditorDependencies(
        projectRepository: repo,
        playbackSession: _FakePlaybackSession(),
        audioPlayer: _FakeAudioPlayer(),
        lyricFileExport: _FakeLyricFileExport(),
        lyricFileImport: LocalLyricFileImportService(),
        forcedAlignmentRunner: _noAlignment,
        deleteProject: (manifest) async {
          deletedIds.add(manifest.id);
          await repo.deleteProject(manifest.id);
          return true;
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: LyricEditorScreen(projectId: project.id, dependencies: deps),
        ),
      );
      await tester.pumpAndSettle();

      final deleteButton = find.byKey(LyricEditorContent.deleteProjectKey);
      expect(deleteButton, findsOneWidget);
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();

      expect(find.text('删除此校对工程？'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('lyric-editor-confirm-delete-project')),
      );
      await tester.pumpAndSettle();

      expect(deletedIds, [project.id]);
      expect(await repo.getProjectById(project.id), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'expanded waveform and recognition summary card do not overflow at 1268x714',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await tester.binding.setSurfaceSize(const Size(1268, 714));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final repo = MemoryProjectRepository();
      final created = await repo.createProject(
        name: 'Roadhouse Blues',
        artist: 'The Doors',
      );
      final project = created.copyWith(
        audioAsset: const AudioAsset(
          originalPath: '/tmp/roadhouse.mp3',
          format: 'mp3',
          duration: Duration(minutes: 3, seconds: 41),
        ),
        lyricDocument: LyricDocument(
          language: 'en',
          metadata: const {
            'primaryEngine': 'whisper-large-v3',
            'secondaryEngine': 'qwen3-asr-1.7b',
            'dualEngine': true,
          },
          lines: [
            for (var i = 0; i < 20; i++)
              LyricLine(
                startTime: Duration(seconds: i * 5 + 1),
                endTime: Duration(seconds: i * 5 + 4),
                text: 'Line $i sample lyric text',
                confidence: 55,
              ),
          ],
        ),
      );
      await repo.updateProject(project);

      final deps = LyricEditorDependencies(
        projectRepository: repo,
        playbackSession: _FakePlaybackSession(),
        audioPlayer: _FakeAudioPlayer(),
        lyricFileExport: _FakeLyricFileExport(),
        lyricFileImport: LocalLyricFileImportService(),
        forcedAlignmentRunner: _noAlignment,
        waveformLoader: (_) async => WaveformEnvelope(
          totalDuration: const Duration(minutes: 3, seconds: 41),
          bucketDuration: const Duration(milliseconds: 500),
          buckets: List.generate(
            442,
            (_) => const WaveformBucket(minPeak: -0.5, maxPeak: 0.5, rms: 0.3),
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: LyricEditorScreen(projectId: project.id, dependencies: deps),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('lyric_recognition_summary_card')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
