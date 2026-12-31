import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/default_playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';

PlaybackItem _localItem(String id, String path) => PlaybackItem(
  id: id,
  title: 'Track $id',
  audioAsset: AudioAsset(originalPath: path, format: 'mp3'),
);

PlaybackItem _remoteItem(String id, String uri) => PlaybackItem(
  id: id,
  title: 'Remote $id',
  audioAsset: AudioAsset(originalPath: uri, format: 'mp3'),
  streamUri: Uri.parse(uri),
);

void main() {
  test(
    'findDuplicateQueueIndices keeps current track in a duplicate group and first occurrence otherwise',
    () {
      final state = PlaybackSessionState(
        queue: [
          _localItem('a1', r'D:\Music\Alpha.mp3'),
          _localItem('b1', 'd:/music/beta.mp3'),
          _localItem('a2', 'd:/music/alpha.mp3'),
          _localItem('b2', r'D:\Music\BETA.MP3'),
          _remoteItem('r1', 'https://example.com/song.mp3'),
          _remoteItem('r2', 'https://EXAMPLE.COM/song.mp3'),
        ],
        currentIndex: 2, // a2 is currently playing
      );

      // Keeps a2 (index 2, current), b1 (index 1, first), r1 (index 4, first).
      expect(findDuplicateQueueIndices(state), [0, 3, 5]);
    },
  );

  test(
    'DefaultPlaybackSessionService.deduplicateQueue removes duplicates, preserves current item, and supports undo',
    () async {
      final audio = _FakeAudioPlayer();
      final session = DefaultPlaybackSessionService(audio);
      addTearDown(() async {
        await session.dispose();
        await audio.close();
      });

      await session.setQueue([
        _remoteItem('a1', 'https://example.com/a.mp3'),
        _remoteItem('b1', 'https://example.com/b.mp3'),
        _remoteItem('a2', 'https://example.com/a.mp3'),
        _remoteItem('c1', 'https://example.com/c.mp3'),
        _remoteItem('b2', 'https://example.com/b.mp3'),
      ], startIndex: 2);

      final removedCount = await session.deduplicateQueue();
      expect(removedCount, 2);
      expect(session.currentState.queue.map((e) => e.id).toList(), [
        'b1',
        'a2',
        'c1',
      ]);
      expect(session.currentState.currentIndex, 1);
      expect(session.currentState.currentItem?.id, 'a2');
      expect(session.canUndoQueueChange, isTrue);

      final undone = await session.undoLastQueueChange();
      expect(undone, isTrue);
      expect(session.currentState.queue.map((e) => e.id).toList(), [
        'a1',
        'b1',
        'a2',
        'c1',
        'b2',
      ]);
      expect(session.currentState.currentIndex, 2);
    },
  );

  test(
    'DefaultPlaybackSessionService.deduplicateQueue is a no-op when queue has no duplicates',
    () async {
      final audio = _FakeAudioPlayer();
      final session = DefaultPlaybackSessionService(audio);
      addTearDown(() async {
        await session.dispose();
        await audio.close();
      });

      await session.setQueue([
        _remoteItem('a1', 'https://example.com/a.mp3'),
        _remoteItem('b1', 'https://example.com/b.mp3'),
      ]);

      expect(await session.deduplicateQueue(), 0);
      expect(session.canUndoQueueChange, isFalse);
    },
  );

  test(
    'DefaultPlaybackSessionService deduplicates identical local audio files by SHA-256 while preserving distinct versions with the same title',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('queue_hash_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final fileA = File('${tempDir.path}/song_original.mp3');
      final fileACopy = File('${tempDir.path}/song_copy.mp3');
      final fileBVersion = File('${tempDir.path}/song_live.mp3');
      await fileA.writeAsBytes(List<int>.generate(256, (i) => i % 251));
      await fileACopy.writeAsBytes(List<int>.generate(256, (i) => i % 251));
      await fileBVersion.writeAsBytes(
        List<int>.generate(256, (i) => (i * 7 + 3) % 251),
      );

      final audio = _FakeAudioPlayer();
      final session = DefaultPlaybackSessionService(audio);
      addTearDown(() async {
        await session.dispose();
        await audio.close();
      });

      PlaybackItem track(String id, String path) => PlaybackItem(
        id: id,
        title: '你說之後會找我',
        audioAsset: AudioAsset(originalPath: path, format: 'mp3'),
      );

      await session.playItem(track('orig', fileA.path));
      await session.enqueue(track('copy', fileACopy.path));
      await session.enqueue(track('live', fileBVersion.path));

      expect(session.currentState.queue.map((e) => e.id).toList(), [
        'orig',
        'live',
      ]);
    },
  );
}

class _FakeAudioPlayer implements AudioPlayerService {
  final StreamController<PlaybackState> _controller =
      StreamController<PlaybackState>.broadcast();
  PlaybackState _state = const PlaybackState.idle();

  @override
  PlaybackState get currentState => _state;

  @override
  Stream<PlaybackState> get stateStream => _controller.stream;

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Future<void> loadProjectAudio({
    required AudioAsset audioAsset,
    AudioSourceType preferredSource = AudioSourceType.original,
  }) async {
    _state = _state.copyWith(currentSource: preferredSource);
    _controller.add(_state);
  }

  @override
  Future<void> loadAudioUri({
    required Uri uri,
    AudioSourceType source = AudioSourceType.original,
  }) async {
    _state = _state.copyWith(currentSource: source);
    _controller.add(_state);
  }

  @override
  Future<void> play() async {
    _state = _state.copyWith(isPlaying: true);
    _controller.add(_state);
  }

  @override
  Future<void> pause() async {
    _state = _state.copyWith(isPlaying: false);
    _controller.add(_state);
  }

  @override
  Future<void> stop() async {
    _state = const PlaybackState.idle();
    _controller.add(_state);
  }

  @override
  Future<void> seek(Duration position) async {
    _state = _state.copyWith(position: position);
    _controller.add(_state);
  }

  Future<void> close() => _controller.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
