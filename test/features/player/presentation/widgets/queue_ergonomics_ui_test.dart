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

  testWidgets(
    'PlaybackQueuePanel shows dedup button for duplicates, removes them, and supports undo',
    (tester) async {
      final dupA = PlaybackItem(
        id: 'a-dup',
        title: 'Song A (Copy)',
        audioAsset: const AudioAsset(
          originalPath: '/music/a.mp3',
          format: 'mp3',
        ),
      );
      final session = _FakeErgonomicsSession(
        PlaybackSessionState(
          queue: [_item('a', 'Song A'), _item('b', 'Song B'), dupA],
          currentIndex: 2,
        ),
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

      final dedupButton = find.byKey(const ValueKey('queue-panel:deduplicate'));
      expect(dedupButton, findsOneWidget);

      await tester.tap(dedupButton);
      await tester.pumpAndSettle();

      expect(session.deduplicateCalls, 1);
      expect(session.currentState.queue.map((e) => e.id).toList(), [
        'b',
        'a-dup',
      ]);
      expect(session.currentState.currentIndex, 1);
      expect(find.text('已清理 1 首重复歌曲'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('queue-panel:deduplicate')),
        findsNothing,
      );

      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();

      expect(session.undoCalls, 1);
      expect(session.currentState.queue.length, 3);
      expect(session.currentState.currentIndex, 2);
    },
  );

  testWidgets(
    'PlaybackQueuePanel locates current playing track in a scrollable queue',
    (tester) async {
      final items = [for (var i = 0; i < 25; i++) _item('t$i', 'Track $i')];
      final session = _FakeErgonomicsSession(
        PlaybackSessionState(queue: items, currentIndex: 20),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlaybackQueuePanel(
              session: session,
              height: 280,
              collectionRepository: _UnusedCollectionRepository(),
            ),
          ),
        ),
      );

      final locateButton = find.byKey(
        const ValueKey('queue-panel:locate-current'),
      );
      expect(locateButton, findsOneWidget);
      expect(find.text('Track 20'), findsNothing);

      await tester.tap(locateButton);
      await tester.pumpAndSettle();

      expect(find.text('Track 20'), findsOneWidget);
    },
  );

  testWidgets(
    'PlaybackQueuePanel fits all header actions without overflow at 320px width',
    (tester) async {
      final dupA = PlaybackItem(
        id: 'a-dup',
        title: 'Song A Copy',
        audioAsset: const AudioAsset(
          originalPath: '/music/a.mp3',
          format: 'mp3',
        ),
      );
      final session = _FakeErgonomicsSession(
        PlaybackSessionState(
          queue: [_item('a', 'Song A'), _item('b', 'Song B'), dupA],
          currentIndex: 0,
        ),
        canUndo: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: PlaybackQueuePanel(
                session: session,
                allowClearAll: true,
                collectionRepository: _UnusedCollectionRepository(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('queue-panel:locate-current')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('queue-panel:deduplicate')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('queue-panel:undo')), findsOneWidget);
    },
  );
}

class _FakeErgonomicsSession
    implements PlaybackSessionService, QueueErgonomicsController {
  PlaybackSessionState _state;
  bool _canUndo;
  int undoCalls = 0;
  int deduplicateCalls = 0;
  PlaybackSessionState? _snapshot;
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
    if (_snapshot != null) {
      _state = _snapshot!;
      _snapshot = null;
    }
    _controller.add(_state);
    return true;
  }

  @override
  Future<int> deduplicateQueue() async {
    deduplicateCalls++;
    final duplicateIndices = findDuplicateQueueIndices(_state).toSet();
    if (duplicateIndices.isEmpty) return 0;
    _snapshot = _state;
    final nextQueue = [
      for (var i = 0; i < _state.queue.length; i++)
        if (!duplicateIndices.contains(i)) _state.queue[i],
    ];
    final removedBefore = _state.currentIndex < 0
        ? 0
        : duplicateIndices.where((i) => i < _state.currentIndex).length;
    _state = _state.copyWith(
      queue: nextQueue,
      currentIndex: _state.currentIndex < 0
          ? -1
          : _state.currentIndex - removedBefore,
    );
    _canUndo = true;
    _controller.add(_state);
    return duplicateIndices.length;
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
