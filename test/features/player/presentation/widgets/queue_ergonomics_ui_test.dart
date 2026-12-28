import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_collection_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/local_collection_widgets.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/playback_queue_panel.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';

PlaybackItem _item(String id, String title) => PlaybackItem(
  id: id,
  title: title,
  audioAsset: AudioAsset(originalPath: '/music/$id.mp3', format: 'mp3'),
);

void main() {
  testWidgets(
    'PlaybackQueuePanel shows header undo button and calls atomic undo',
    (tester) async {
      final session = _FakeErgonomicsSession(
        PlaybackSessionState(
          queue: [_item('a', 'Song A'), _item('b', 'Song B')],
          currentIndex: 0,
        ),
        canUndo: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlaybackQueuePanel(
              session: session,
              collectionRepository: _UnusedCollectionRepository(),
            ),
          ),
        ),
      );

      final undoButton = find.byKey(const ValueKey('queue-panel:undo'));
      expect(undoButton, findsOneWidget);

      await tester.tap(undoButton);
      await tester.pump();
      expect(session.undoCalls, 1);
    },
  );

  testWidgets('FavoriteCollectionSongActions triggers onPlayNext', (
    tester,
  ) async {
    var playNextCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FavoriteCollectionSongActions(
            compact: false,
            canPlay: true,
            onPlayNext: () => playNextCount++,
            onEnqueue: () {},
            onRemoveFavorite: () {},
            onAddToPlaylist: () {},
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('下一首播放'));
    await tester.pump();
    expect(playNextCount, 1);
  });

  testWidgets('PlaylistCollectionSongActions triggers onPlayNext', (
    tester,
  ) async {
    var playNextCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReorderableListView(
            onReorder: (_, _) {},
            children: [
              ListTile(
                key: const ValueKey('row-0'),
                title: const Text('Track'),
                trailing: PlaylistCollectionSongActions(
                  index: 0,
                  compact: false,
                  canPlay: true,
                  onPlayNext: () => playNextCount++,
                  onEnqueue: () {},
                  onRemove: () {},
                ),
              ),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('下一首播放'));
    await tester.pump();
    expect(playNextCount, 1);
  });
}

class _FakeErgonomicsSession
    implements PlaybackSessionService, QueueErgonomicsController {
  PlaybackSessionState _state;
  bool _canUndo;
  int undoCalls = 0;
  final List<PlaybackItem> playNextItems = [];
  final StreamController<PlaybackSessionState> _controller =
      StreamController<PlaybackSessionState>.broadcast();

  _FakeErgonomicsSession(this._state, {bool canUndo = false})
    : _canUndo = canUndo;

  @override
  PlaybackSessionState get currentState => _state;

  @override
  Stream<PlaybackSessionState> get stateStream => _controller.stream;

  @override
  bool get canUndoQueueChange => _canUndo;

  @override
  Future<bool> undoLastQueueChange() async {
    undoCalls++;
    _canUndo = false;
    _controller.add(_state);
    return true;
  }

  @override
  Future<void> playNext(PlaybackItem item) async {
    playNextItems.add(item);
  }

  @override
  Future<void> setQueue(
    List<PlaybackItem> items, {
    int startIndex = 0,
    bool autoPlay = true,
  }) async {
    _state = _state.copyWith(queue: items, currentIndex: startIndex);
    _controller.add(_state);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedCollectionRepository implements LocalMediaCollectionRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
