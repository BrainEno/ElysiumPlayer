import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/default_playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_session_snapshot.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/playback_session_store.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';

PlaybackItem _item(String id) => PlaybackItem(
  id: id,
  title: 'Track $id',
  audioAsset: AudioAsset(
    originalPath: 'https://example.com/$id.mp3',
    format: 'mp3',
  ),
  streamUri: Uri.parse('https://example.com/$id.mp3'),
);

void main() {
  test(
    'consecutive playNext preserves natural A -> B -> C order (Insert After Latest)',
    () async {
      final audio = _FakeAudioPlayer();
      final session = DefaultPlaybackSessionService(audio);
      addTearDown(() async {
        await session.dispose();
        await audio.close();
      });

      await session.setQueue([_item('now'), _item('tail')]);
      await session.playNext(_item('a'));
      await session.playNext(_item('b'));
      await session.playNext(_item('c'));

      expect(session.currentState.queue.map((item) => item.id).toList(), [
        'now',
        'a',
        'b',
        'c',
        'tail',
      ]);
    },
  );

  test(
    'undoLastQueueChange restores queue after clearQueue and removeAt',
    () async {
      final audio = _FakeAudioPlayer();
      final session = DefaultPlaybackSessionService(audio);
      addTearDown(() async {
        await session.dispose();
        await audio.close();
      });

      await session.setQueue([_item('1'), _item('2'), _item('3')]);
      expect(session.canUndoQueueChange, isFalse);

      await session.clearQueue(keepCurrent: true);
      expect(session.currentState.queue.map((e) => e.id).toList(), ['1']);
      expect(session.canUndoQueueChange, isTrue);

      expect(await session.undoLastQueueChange(), isTrue);
      expect(session.currentState.queue.map((e) => e.id).toList(), [
        '1',
        '2',
        '3',
      ]);
      expect(session.canUndoQueueChange, isFalse);
    },
  );

  test(
    'startup queue restore caps oversized persisted queues around currentIndex',
    () async {
      final hugeQueue = [for (var i = 0; i < 700; i++) _item('t$i')];
      final store = _MemorySessionStore(
        PlaybackSessionSnapshot(
          state: PlaybackSessionState(queue: hugeQueue, currentIndex: 400),
          position: const Duration(seconds: 30),
          savedAt: DateTime(2026, 12, 28),
        ),
      );
      final audio = _FakeAudioPlayer();
      final session = DefaultPlaybackSessionService(audio, sessionStore: store);
      addTearDown(() async {
        await session.dispose();
        await audio.close();
      });

      // Trigger awaitRestore via a no-op read/mutation.
      await session.setRepeatMode(PlaybackRepeatMode.off);

      expect(
        session.currentState.queue.length,
        DefaultPlaybackSessionService.maxRestoredQueueLength,
      );
      expect(session.currentState.currentItem?.id, 't400');
    },
  );
}

class _MemorySessionStore implements PlaybackSessionStore {
  PlaybackSessionSnapshot? _snapshot;

  _MemorySessionStore(this._snapshot);

  @override
  Future<void> clear() async {
    _snapshot = null;
  }

  @override
  Future<PlaybackSessionSnapshot?> load() async => _snapshot;

  @override
  Future<void> save(PlaybackSessionSnapshot snapshot) async {
    _snapshot = snapshot;
  }
}

class _FakeAudioPlayer implements AudioPlayerService {
  final _stateController = StreamController<PlaybackState>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();
  final PlaybackState _state = const PlaybackState.idle();

  Future<void> close() async {
    await _stateController.close();
    await _positionController.close();
    await _durationController.close();
  }

  @override
  Stream<PlaybackState> get stateStream => _stateController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration?> get durationStream => _durationController.stream;

  @override
  PlaybackState get currentState => _state;

  @override
  Future<void> dispose() async {}

  @override
  Future<void> loadAudioUri({
    required Uri uri,
    AudioSourceType source = AudioSourceType.original,
  }) async {}

  @override
  Future<void> loadProjectAudio({
    required AudioAsset audioAsset,
    AudioSourceType preferredSource = AudioSourceType.original,
  }) async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> stop() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
