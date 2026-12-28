import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/file_audio_path_canonicalizer.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/audio_preview_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/ktv_microphone_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/ktv_recording_session.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_metadata_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_preview_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_microphone_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_recording_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_take_history_store.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/presentation/playback_screen_dependencies.dart';
import 'package:lyric_forge_ktv/features/player/presentation/screens/immersive_ktv_screen.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';
import 'package:lyric_forge_ktv/features/project/domain/repositories/project_repository.dart';

ProjectManifest _projectWithLines(List<LyricLine> lines) {
  return ProjectManifest(
    id: 'ktv-song',
    name: 'KTV Song',
    createdAt: DateTime.utc(2026, 10, 10),
    updatedAt: DateTime.utc(2026, 10, 10),
    audioAsset: const AudioAsset(
      originalPath: '/music/backing.wav',
      format: 'wav',
    ),
    lyricDocument: LyricDocument(language: 'ja', lines: lines),
  );
}

ImmersiveKtvScreen _buildScreen(ProjectManifest project) {
  return ImmersiveKtvScreen(
    initialProjectId: project.id,
    dependencies: ImmersiveKtvDependencies(
      projectRepository: _FakeProjectRepository(project),
      metadataRepository: _FakeMetadataRepository(),
      audioPlayer: _FakeAudioPlayerService(),
      playbackSession: _FakePlaybackSession(),
      pathCanonicalizer: const FileAudioPathCanonicalizer(),
      microphoneService: _FakeMicrophoneService(),
      recordingService: _FakeRecordingService(),
      takeHistoryStore: _FakeTakeHistoryStore(),
      previewService: _FakePreviewService(),
    ),
  );
}

void main() {
  testWidgets(
    'ImmersiveKtvScreen shows bilingual toggle for bilingual lyrics and toggles secondary line',
    (tester) async {
      final project = _projectWithLines(const [
        LyricLine(
          text: '君の名は\n你的名字',
          startTime: Duration.zero,
          endTime: Duration(seconds: 4),
        ),
      ]);

      await tester.pumpWidget(MaterialApp(home: _buildScreen(project)));
      await tester.pump();
      await tester.pump();

      final toggle = find.byKey(ImmersiveKtvScreen.bilingualToggleKey);
      expect(toggle, findsOneWidget);
      expect(find.text('双语'), findsOneWidget);
      expect(find.text('你的名字'), findsOneWidget);

      await tester.tap(toggle);
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('仅原文'), findsOneWidget);
      expect(find.text('你的名字'), findsNothing);

      await tester.tap(toggle);
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('双语'), findsOneWidget);
      expect(find.text('你的名字'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets(
    'ImmersiveKtvScreen hides bilingual toggle for monolingual lyrics',
    (tester) async {
      final project = _projectWithLines(const [
        LyricLine(
          text: '单语歌词行',
          startTime: Duration.zero,
          endTime: Duration(seconds: 4),
        ),
      ]);

      await tester.pumpWidget(MaterialApp(home: _buildScreen(project)));
      await tester.pump();
      await tester.pump();

      expect(find.byKey(ImmersiveKtvScreen.bilingualToggleKey), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets(
    'ImmersiveKtvScreen hides bilingual toggle for untimed reference lyrics',
    (tester) async {
      final project = _projectWithLines(const [
        LyricLine(
          text: 'Line 1\n译文 1',
          startTime: Duration.zero,
          endTime: Duration.zero,
        ),
      ]);

      await tester.pumpWidget(MaterialApp(home: _buildScreen(project)));
      await tester.pump();
      await tester.pump();

      expect(find.byKey(ImmersiveKtvScreen.bilingualToggleKey), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
}

class _FakeProjectRepository implements ProjectRepository {
  final ProjectManifest project;
  _FakeProjectRepository(this.project);

  @override
  Future<ProjectManifest?> getProjectById(String id) async =>
      id == project.id ? project : null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMetadataRepository implements LocalMediaMetadataRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAudioPlayerService implements AudioPlayerService {
  final _controller = StreamController<PlaybackState>.broadcast();
  final _state = const PlaybackState.idle().copyWith(
    position: const Duration(seconds: 1),
    duration: const Duration(seconds: 10),
  );

  @override
  PlaybackState get currentState => _state;

  @override
  Stream<PlaybackState> get stateStream => _controller.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlaybackSession implements PlaybackSessionService {
  final _controller = StreamController<PlaybackSessionState>.broadcast();

  @override
  PlaybackSessionState get currentState => const PlaybackSessionState();

  @override
  Stream<PlaybackSessionState> get stateStream => _controller.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMicrophoneService implements KtvMicrophoneService {
  final _controller = StreamController<KtvMicrophoneState>.broadcast();

  @override
  KtvMicrophoneState get currentState => const KtvMicrophoneState();

  @override
  Stream<KtvMicrophoneState> get stateStream => _controller.stream;

  @override
  Future<void> stopMonitoring() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRecordingService implements KtvRecordingService {
  final _controller = StreamController<KtvRecordingState>.broadcast();

  @override
  KtvRecordingState get currentState => const KtvRecordingState();

  @override
  Stream<KtvRecordingState> get stateStream => _controller.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeTakeHistoryStore implements KtvTakeHistoryStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePreviewService implements AudioPreviewService {
  final _controller = StreamController<AudioPreviewState>.broadcast();

  @override
  AudioPreviewState get currentState => const AudioPreviewState.idle();

  @override
  Stream<AudioPreviewState> get stateStream => _controller.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
