import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/controllers/line_audition_controller.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/controllers/lyric_editor_audition_flow.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/lyric_review_strings.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';

final _at = DateTime(2027, 1, 6);

const _asset = AudioAsset(
  originalPath: '/songs/qingtian.mp3',
  format: 'mp3',
  thumbnailPath: '/covers/qingtian.jpg',
  duration: Duration(minutes: 4),
);

ProjectManifest _project({String id = 'p1', LyricDocument? lyrics}) =>
    ProjectManifest(
      id: id,
      name: '晴天',
      artist: '周杰伦',
      createdAt: _at,
      updatedAt: _at,
      audioAsset: _asset,
      lyricDocument: lyrics,
    );

PlaybackItem _playing(String projectId) => PlaybackItem(
  id: 'project:$projectId',
  title: projectId,
  projectId: projectId,
  audioAsset: _asset,
);

void main() {
  group('playbackItemFor', () {
    test('plays the project as itself, from the original audio', () {
      final item = LyricEditorAuditionFlow.playbackItemFor(_project(), _asset);

      expect(item.id, 'project:p1');
      expect(item.title, '晴天');
      expect(item.artist, '周杰伦');
      expect(item.projectId, 'p1');
      expect(item.artworkPath, '/covers/qingtian.jpg');
      expect(item.hasLyrics, isFalse);
      expect(item.preferredSource, AudioSourceType.original);
    });

    test(
      'defaults to original mix even when a vocal stem exists, and allows explicit vocals opt-in',
      () {
        const separated = AudioAsset(
          originalPath: '/songs/qingtian.mp3',
          vocalPath: '/stems/qingtian_vocals.wav',
          format: 'mp3',
        );
        final project = _project(
          lyrics: const LyricDocument(
            language: 'zh',
            lines: [
              LyricLine(
                id: 'l1',
                text: '故事的小黄花',
                startTime: Duration(seconds: 1),
                endTime: Duration(seconds: 3),
              ),
            ],
          ),
        );

        final defaultItem = LyricEditorAuditionFlow.playbackItemFor(
          project,
          separated,
        );
        expect(defaultItem.preferredSource, AudioSourceType.original);
        expect(defaultItem.hasLyrics, isTrue);

        final vocalItem = LyricEditorAuditionFlow.playbackItemFor(
          project,
          separated,
          preferredSource: AudioSourceType.vocals,
        );
        expect(vocalItem.preferredSource, AudioSourceType.vocals);
        expect(vocalItem.hasLyrics, isTrue);
      },
    );

    test('sanitizeCorruptedStems clears only corrupted stem bindings', () {
      const asset = AudioAsset(
        originalPath: '/songs/roadhouse.mp3',
        vocalPath: '/stems/bad_vocals.wav',
        instrumentalPath: '/stems/good_inst.wav',
        format: 'mp3',
        metadata: {
          'vocalSeparation': {'provider': 'dml'},
        },
      );
      final cleaned = LyricEditorAuditionFlow.sanitizeCorruptedStems(
        asset,
        (path) => path.contains('bad_'),
      );
      expect(cleaned, isNotNull);
      expect(cleaned!.vocalPath, isNull);
      expect(cleaned.instrumentalPath, '/stems/good_inst.wav');
      expect(cleaned.metadata.containsKey('vocalSeparation'), isTrue);

      final allBad = LyricEditorAuditionFlow.sanitizeCorruptedStems(
        asset,
        (_) => true,
      );
      expect(allBad!.vocalPath, isNull);
      expect(allBad.instrumentalPath, isNull);
      expect(allBad.metadata.containsKey('vocalSeparation'), isFalse);

      expect(
        LyricEditorAuditionFlow.sanitizeCorruptedStems(asset, (_) => false),
        isNull,
      );
    });
  });

  group('audioDurationFor', () {
    const measured = Duration(minutes: 4, seconds: 9);

    test('uses what the player measured while it plays this project', () {
      expect(
        LyricEditorAuditionFlow.audioDurationFor(
          _project(),
          _asset,
          current: _playing('p1'),
          playerDuration: measured,
        ),
        measured,
      );
    });

    test('falls back to the stored length before the player knows', () {
      expect(
        LyricEditorAuditionFlow.audioDurationFor(
          _project(),
          _asset,
          current: _playing('p1'),
          playerDuration: null,
        ),
        _asset.duration,
      );
    });

    test('ignores the player while it plays something else', () {
      for (final current in [_playing('other'), null]) {
        expect(
          LyricEditorAuditionFlow.audioDurationFor(
            _project(),
            _asset,
            current: current,
            playerDuration: measured,
          ),
          _asset.duration,
        );
      }
    });
  });

  group('previewLine 的点击反馈', () {
    late _FakeAudioPlayer audio;
    late _FakePlaybackSession session;
    late LineAuditionController audition;
    late List<String> messages;
    late List<int> selected;
    late LyricDocument? document;
    late LyricEditorAuditionFlow flow;

    setUp(() {
      audio = _FakeAudioPlayer();
      session = _FakePlaybackSession();
      audition = LineAuditionController(
        audioService: audio,
        playbackSession: session,
        onBoundaryError: (_) {},
      );
      messages = <String>[];
      selected = <int>[];
      document = const LyricDocument(
        language: 'zh',
        lines: [
          LyricLine(
            id: 'line-a',
            text: '第一句',
            startTime: Duration.zero,
            endTime: Duration(seconds: 3),
          ),
        ],
      );
      flow = LyricEditorAuditionFlow(
        audition: audition,
        audioService: audio,
        playbackSession: session,
        document: () => document,
        isMounted: () => true,
        selectLine: selected.add,
        showMessage: messages.add,
      );
    });

    tearDown(() {
      audition.dispose();
      audio.dispose();
      session.dispose();
    });

    test('行或音频不可用时点击也给出提示，不再无声无息', () async {
      document = null;

      await flow.previewLine(_project(), 0);

      expect(messages, [LyricReviewStrings.auditionLineUnavailable]);
      expect(selected, isEmpty);
    });

    test('正常的行会装载音源、启动有界试听并选中该行', () async {
      await flow.previewLine(_project(), 0);

      expect(messages, isEmpty);
      expect(selected, [0]);
      expect(session.playItemCalls, 1);
      expect(session.seeks, [Duration.zero]);
      expect(audio.isPlaying, isTrue);
    });

    test('时间窗无效时给出可读的失败提示', () async {
      document = const LyricDocument(
        language: 'zh',
        lines: [
          LyricLine(
            id: 'line-b',
            text: '坏时间',
            startTime: Duration(seconds: 5),
            endTime: Duration(seconds: 5),
          ),
        ],
      );

      await flow.previewLine(_project(), 0);

      expect(messages, [LyricReviewStrings.auditionInvalidStart]);
      expect(selected, isEmpty);
    });
  });
}

class _FakeAudioPlayer implements AudioPlayerService {
  final StreamController<Duration> _positions =
      StreamController<Duration>.broadcast();
  PlaybackState _state = const PlaybackState.idle();

  bool get isPlaying => _state.isPlaying;

  @override
  PlaybackState get currentState => _state;

  @override
  Stream<Duration> get positionStream => _positions.stream;

  @override
  Future<void> play() async {
    _state = _state.copyWith(isPlaying: true);
  }

  @override
  Future<void> pause() async {
    _state = _state.copyWith(isPlaying: false);
  }

  @override
  Future<void> seek(Duration target) async {
    _state = _state.copyWith(position: target);
  }

  @override
  Future<void> dispose() async {
    await _positions.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlaybackSession implements PlaybackSessionService {
  final List<Duration> seeks = <Duration>[];
  int playItemCalls = 0;
  PlaybackSessionState _state = PlaybackSessionState(
    queue: const [],
    currentIndex: -1,
  );

  @override
  PlaybackSessionState get currentState => _state;

  @override
  Future<void> playItem(PlaybackItem item, {Duration? resumeFrom}) async {
    playItemCalls += 1;
    _state = PlaybackSessionState(queue: [item], currentIndex: 0);
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
  }

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
