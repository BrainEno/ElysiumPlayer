import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/lyric_review_queue.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/recognition_review_summary.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_draft_health_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/project_lyric_retranscription.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_alignment_restore_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/controllers/lyric_editor_document_controller.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/controllers/lyric_editor_retranscribe_flow.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/auto_proofread_dialogs.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_editor_actions.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_editor_content.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_editor_review_controls.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_editor_toolbar.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_recognition_summary_card.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';

class _FakeRetranscriber implements ProjectLyricRetranscriber {
  final StreamController<LyricRetranscriptionProgress> _controller =
      StreamController<LyricRetranscriptionProgress>.broadcast();
  final Completer<void> completer = Completer<void>();
  int calls = 0;
  int cancelCalls = 0;

  @override
  Stream<LyricRetranscriptionProgress> get progressStream => _controller.stream;

  void emit(LyricRetranscriptionProgress progress) => _controller.add(progress);

  @override
  Future<void> retranscribeProject(String projectId) {
    calls++;
    return completer.future;
  }

  @override
  Future<void> cancel() async {
    cancelCalls++;
    if (!completer.isCompleted) {
      completer.completeError(const LyricRetranscriptionCancelledException());
    }
  }

  Future<void> dispose() => _controller.close();
}

ProjectManifest _project() => ProjectManifest(
  id: 'p1',
  name: 'The Doors - Roadhouse Blues',
  createdAt: DateTime(2026, 12, 22),
  updatedAt: DateTime(2026, 12, 22),
  audioAsset: const AudioAsset(
    originalPath: r'C:\tmp\roadhouse.wav',
    format: 'wav',
    duration: Duration(minutes: 4),
  ),
);

LyricDocument _sampleDocument() => LyricDocument(
  language: 'en',
  globalOffset: const Duration(milliseconds: 250),
  lines: const [
    LyricLine(
      id: 'l1',
      text: 'Thank you.',
      startTime: Duration(seconds: 0),
      endTime: Duration(seconds: 10),
    ),
    LyricLine(
      id: 'l2',
      text: 'Thank you.',
      startTime: Duration(seconds: 10),
      endTime: Duration(seconds: 20),
    ),
    LyricLine(
      id: 'l3',
      text: 'Thank you.',
      startTime: Duration(seconds: 20),
      endTime: Duration(seconds: 30),
    ),
  ],
  metadata: const {
    'recognitionSummary': {
      'primaryEngine': 'whisper',
      'secondaryEngine': 'qwen',
      'ranTwoEngines': true,
      'totalLines': 3,
    },
    'fallbackCandidates': [
      {'lineIndex': 0, 'qwenText': 'Keep your eyes on the road'},
    ],
    'alignmentBackup': {'lines': <dynamic>[]},
  },
);

void main() {
  test('clearLines 清空歌词与陈旧诊断元数据，保留备份且支持撤销恢复', () {
    final controller = LyricEditorDocumentController();
    controller.load(_sampleDocument());

    final result = controller.clearLines();
    expect(result.applied, isTrue);
    expect(result.clearsAudition, isTrue);
    expect(controller.hasChanges, isTrue);
    expect(controller.document!.lines, isEmpty);
    expect(controller.document!.globalOffset, Duration.zero);
    expect(
      controller.document!.metadata.containsKey('recognitionSummary'),
      isFalse,
    );
    expect(
      controller.document!.metadata.containsKey('fallbackCandidates'),
      isFalse,
    );
    expect(
      controller.document!.metadata.containsKey('alignmentBackup'),
      isTrue,
    );
    expect(controller.selectedLineIndex, isNull);
    expect(controller.canUndo, isTrue);

    final undo = controller.undo();
    expect(undo.applied, isTrue);
    expect(controller.document!.lines, hasLength(3));
    expect(
      controller.document!.globalOffset,
      const Duration(milliseconds: 250),
    );
    expect(
      controller.document!.metadata.containsKey('recognitionSummary'),
      isTrue,
    );
  });

  testWidgets('摘要卡片展示重新识别按钮，并在宽屏隐藏重复的一键校对修复按钮', (tester) async {
    var retranscribeCalls = 0;
    final summary = RecognitionReviewSummary.fromDocument(
      _sampleDocument(),
      LyricReviewQueue.empty,
    );
    const health = LyricDraftHealth(
      captionRows: 0,
      repetitionGroups: 0,
      longLines: 0,
      fragments: 0,
      loopRows: 3,
      timelineRows: 2,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LyricRecognitionSummaryCard(
            summary: summary,
            health: health,
            onStartReview: () {},
            onOpenBatchTool: (_) {},
            onAutoProofread: () {},
            onRetranscribe: () => retranscribeCalls++,
            showAutoProofreadButton: false,
          ),
        ),
      ),
    );

    expect(
      find.byKey(const ValueKey('lyric_recognition_summary_retranscribe')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('lyric_health_auto_proofread')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('lyric_recognition_summary_auto_fix_hint')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('lyric_recognition_summary_retranscribe')),
    );
    await tester.pumpAndSettle();
    expect(retranscribeCalls, 1);
  });

  testWidgets('编辑器在宽屏与窄屏下无溢出且校对去重策略正确', (tester) async {
    for (final size in const [
      Size(1920, 1080),
      Size(1280, 800),
      Size(390, 844),
    ]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: LyricEditorContent(
            project: _project(),
            document: _sampleDocument(),
            hasChanges: false,
            onSave: () async => true,
            player: LyricPlaybackControls(
              state: const PlaybackState.idle(),
              belongsToProject: false,
              onSeek: (_) {},
              onToggle: () {},
            ),
            review: LyricReviewControls(
              queue: LyricReviewQueue.empty,
              priorityByIndex: const {},
              filter: LyricReviewFilter.all,
              selectedLineIndex: 0,
              followPlayback: true,
              onFilterChanged: (_) {},
              onFollowPlaybackChanged: (_) {},
              onSelectLine: (_) {},
              onDecision: (_, _) {},
            ),
            history: LyricUndoRedoControls(onUndo: () {}, onRedo: () {}),
            proofread: LyricProofreadActions.forDocument(
              hasLines: true,
              referenceAlignment: () {},
              smartProofread: () {},
              autoProofread: () {},
              agentWorkbench: () {},
              undoAlignment: () {},
              viewComparison: () {},
              restoreAlignment: () {},
              batchTextTool: (_) {},
            ),
            edits: LyricLineEditActions(
              onAddLine: () {},
              onInsertAtPlayback: () {},
              onUpdateLine: (_, _) {},
              onDeleteLine: (_) {},
              onUpdateOffset: (_) {},
              onSetStartFromPlayback: (_) {},
              onSetEndFromPlayback: (_) {},
            ),
            audition: LyricAuditionControls(
              onPreviewLine: (_) {},
              onLoopCurrentLineChanged: (_) {},
            ),
            onExport: () {},
            onRetranscribe: () {},
            onClearLyrics: () {},
            focusRequestId: 0,
            focusLineIndex: null,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'overflow at $size');

      if (size.width >= 840) {
        expect(find.text(AutoProofreadStrings.actionTitle), findsOneWidget);
        expect(find.text('AI 代理校对'), findsOneWidget);
        await tester.tap(find.text('校对'));
        await tester.pumpAndSettle();
        expect(find.text('本地代理校对（MCP）'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
      } else {
        await tester.tap(find.byTooltip('校对'));
        await tester.pumpAndSettle();
        expect(find.text(AutoProofreadStrings.actionTitle), findsOneWidget);
        expect(find.text('本地代理校对（MCP）'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
      }
    }
  });

  testWidgets('重新识别流程支持进度展示与完成后回调', (tester) async {
    final retranscriber = _FakeRetranscriber();
    addTearDown(retranscriber.dispose);
    var paused = false;
    var completed = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => unawaited(
                runLyricEditorRetranscribe(
                  context: context,
                  project: _project(),
                  hasLines: true,
                  hasChanges: true,
                  retranscriber: retranscriber,
                  pauseAudio: () async => paused = true,
                  onCompleted: () async => completed = true,
                ),
              ),
              child: const Text('触发重识'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('触发重识'));
    await tester.pumpAndSettle();
    expect(find.text('重新识别整首歌词？'), findsOneWidget);
    expect(find.textContaining('当前未保存的修改会被替换'), findsOneWidget);

    await tester.tap(find.text('备份并重新识别'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(paused, isTrue);
    expect(retranscriber.calls, 1);
    expect(find.text('正在重新识别歌词'), findsOneWidget);

    retranscriber.emit(
      const LyricRetranscriptionProgress(
        fraction: 0.45,
        stageLabel: '识别歌词与对齐时间',
        message: '正在运行 Whisper 模型…',
      ),
    );
    await tester.pump();
    expect(find.text('识别歌词与对齐时间'), findsOneWidget);
    expect(find.text('45%'), findsOneWidget);

    retranscriber.completer.complete();
    await tester.pumpAndSettle();
    expect(completed, isTrue);
    expect(find.text('正在重新识别歌词'), findsNothing);
    expect(find.text('已重新识别并载入最新歌词草稿。'), findsOneWidget);
  });

  testWidgets('清空歌词确认弹窗支持取消与确认', (tester) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await confirmClearCurrentLyrics(context, lineCount: 8);
              },
              child: const Text('打开清空弹窗'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开清空弹窗'));
    await tester.pumpAndSettle();
    expect(find.text('清空当前歌词？'), findsOneWidget);
    expect(find.textContaining('8 行歌词'), findsOneWidget);

    await tester.tap(find.text('清空歌词'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  test('replaceDocument 替换文档、保存备份并支持撤销恢复', () {
    final controller = LyricEditorDocumentController();
    controller.load(_sampleDocument());

    const replacement = LyricDocument(
      language: 'en',
      lines: [
        LyricLine(
          text: 'Keep your eyes on the road',
          startTime: Duration(seconds: 12),
          endTime: Duration(seconds: 16),
        ),
        LyricLine(
          text: 'Your hand upon the wheel',
          startTime: Duration(seconds: 16),
          endTime: Duration(seconds: 20),
        ),
      ],
      metadata: {'onlineSource': 'lrclib'},
    );

    final res = controller.replaceWithBackup(replacement, label: '联网替换整首歌词');
    expect(res.applied, isTrue);
    expect(res.clearsAudition, isTrue);
    expect(controller.hasChanges, isTrue);
    expect(controller.document!.lines, hasLength(2));
    expect(controller.document!.lines.first.id, isNotNull);
    expect(
      controller.document!.metadata.containsKey(kReferenceAlignmentBackupKey),
      isTrue,
    );

    final probe = const ReferenceAlignmentRestoreService().probeBackup(
      controller.document!,
    );
    expect(probe, isA<ReferenceAlignmentBackupAvailable>());

    final undone = controller.undo();
    expect(undone.applied, isTrue);
    expect(controller.document!.lines, hasLength(3));
  });

  testWidgets('工具栏支持原曲/人声一键切换与联网换词并避免校对菜单重复', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final switched = <AudioSourceType>[];
    var replacedOnline = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LyricEditorToolbar(
            document: _sampleDocument(),
            player: LyricPlaybackControls(
              state: const PlaybackState.idle(),
              belongsToProject: false,
              onSeek: (_) {},
              onToggle: () {},
            ),
            review: LyricReviewControls(
              queue: LyricReviewQueue.empty,
              priorityByIndex: const {},
              filter: LyricReviewFilter.all,
              selectedLineIndex: 0,
              followPlayback: true,
              onFilterChanged: (_) {},
              onFollowPlaybackChanged: (_) {},
              onSelectLine: (_) {},
              onDecision: (_, _) {},
            ),
            onUpdateOffset: (_) {},
            audition: LyricAuditionControls(
              onPreviewLine: (_) {},
              onLoopCurrentLineChanged: (_) {},
              auditionSource: AudioSourceType.original,
              onAuditionSourceChanged: switched.add,
            ),
            proofread: LyricProofreadActions.forDocument(
              hasLines: true,
              replaceOnlineLyrics: () => replacedOnline++,
              referenceAlignment: () {},
              smartProofread: () {},
              autoProofread: () {},
              agentWorkbench: () {},
              undoAlignment: () {},
              viewComparison: () {},
              restoreAlignment: () {},
              batchTextTool: (_) {},
            ),
          ),
        ),
      ),
    );

    expect(find.text('原曲试听'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('lyric_editor_audition_source_toggle')),
    );
    await tester.pumpAndSettle();
    expect(switched, [AudioSourceType.vocals]);

    expect(find.text('联网换词'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('lyric_editor_online_replace_action')),
    );
    await tester.pumpAndSettle();
    expect(replacedOnline, 1);

    await tester.tap(find.text('校对'));
    await tester.pumpAndSettle();
    expect(find.text('联网替换整首歌词'), findsNothing);
    expect(find.text(AutoProofreadStrings.actionTitle), findsOneWidget);
    expect(find.text('本地代理校对（MCP）'), findsNothing);
  });

  testWidgets('空歌词页把联网一键配词作为主操作按钮', (tester) async {
    var onlineClicks = 0;
    var retranscribeClicks = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: LyricEditorContent(
          project: _project(),
          document: const LyricDocument(language: 'zh', lines: []),
          hasChanges: false,
          onSave: () async => true,
          player: LyricPlaybackControls(
            state: const PlaybackState.idle(),
            belongsToProject: false,
            onSeek: (_) {},
            onToggle: () {},
          ),
          review: LyricReviewControls(
            queue: LyricReviewQueue.empty,
            priorityByIndex: const {},
            filter: LyricReviewFilter.all,
            selectedLineIndex: null,
            followPlayback: true,
            onFilterChanged: (_) {},
            onFollowPlaybackChanged: (_) {},
            onSelectLine: (_) {},
            onDecision: (_, _) {},
          ),
          history: LyricUndoRedoControls(onUndo: () {}, onRedo: () {}),
          proofread: LyricProofreadActions.forDocument(
            hasLines: false,
            replaceOnlineLyrics: () => onlineClicks++,
            referenceAlignment: () {},
            smartProofread: () {},
            undoAlignment: () {},
            viewComparison: () {},
            restoreAlignment: () {},
            batchTextTool: (_) {},
          ),
          edits: LyricLineEditActions(
            onAddLine: () {},
            onInsertAtPlayback: () {},
            onUpdateLine: (_, _) {},
            onDeleteLine: (_) {},
            onUpdateOffset: (_) {},
            onSetStartFromPlayback: (_) {},
            onSetEndFromPlayback: (_) {},
          ),
          audition: LyricAuditionControls(
            onPreviewLine: (_) {},
            onLoopCurrentLineChanged: (_) {},
          ),
          onExport: () {},
          onRetranscribe: () => retranscribeClicks++,
          focusRequestId: 0,
          focusLineIndex: null,
        ),
      ),
    );

    expect(
      find.byKey(const ValueKey('lyric_editor_empty_online_lyrics')),
      findsOneWidget,
    );
    expect(find.text('联网一键配词'), findsOneWidget);
    expect(find.text('本地识别歌词'), findsOneWidget);
    expect(find.text('添加第一行'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('lyric_editor_empty_online_lyrics')),
    );
    await tester.tap(
      find.byKey(const ValueKey('lyric_editor_empty_retranscribe')),
    );
    expect(onlineClicks, 1);
    expect(retranscribeClicks, 1);
  });

  testWidgets('顶部栏提供常驻撤销与重做按钮且上方进度条精确到百分之一秒', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var undoCalls = 0;
    var redoCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: LyricEditorContent(
          project: _project(),
          document: _sampleDocument(),
          hasChanges: true,
          onSave: () async => true,
          player: LyricPlaybackControls(
            state: const PlaybackState.idle().copyWith(
              position: const Duration(
                minutes: 3,
                seconds: 47,
                milliseconds: 250,
              ),
              duration: const Duration(
                minutes: 4,
                seconds: 4,
                milliseconds: 870,
              ),
              isPlaying: true,
            ),
            belongsToProject: true,
            onSeek: (_) {},
            onToggle: () {},
          ),
          review: LyricReviewControls(
            queue: LyricReviewQueue.empty,
            priorityByIndex: const {},
            filter: LyricReviewFilter.all,
            selectedLineIndex: 0,
            followPlayback: true,
            onFilterChanged: (_) {},
            onFollowPlaybackChanged: (_) {},
            onSelectLine: (_) {},
            onDecision: (_, _) {},
          ),
          history: LyricUndoRedoControls(
            onUndo: () => undoCalls++,
            onRedo: () => redoCalls++,
            canUndo: true,
            canRedo: false,
            undoLabel: '删除第 19 行',
          ),
          proofread: LyricProofreadActions.forDocument(
            hasLines: true,
            replaceOnlineLyrics: () {},
            referenceAlignment: () {},
            smartProofread: () {},
            autoProofread: () {},
            agentWorkbench: () {},
            undoAlignment: () {},
            viewComparison: () {},
            restoreAlignment: () {},
            batchTextTool: (_) {},
          ),
          edits: LyricLineEditActions(
            onAddLine: () {},
            onInsertAtPlayback: () {},
            onUpdateLine: (_, _) {},
            onDeleteLine: (_) {},
            onUpdateOffset: (_) {},
            onSetStartFromPlayback: (_) {},
            onSetEndFromPlayback: (_) {},
          ),
          audition: LyricAuditionControls(
            onPreviewLine: (_) {},
            onLoopCurrentLineChanged: (_) {},
          ),
          onExport: () {},
          focusRequestId: 0,
          focusLineIndex: null,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final undoButton = tester.widget<IconButton>(
      find.byKey(const ValueKey('lyric_editor_appbar_undo')),
    );
    final redoButton = tester.widget<IconButton>(
      find.byKey(const ValueKey('lyric_editor_appbar_redo')),
    );
    expect(undoButton.onPressed, isNotNull);
    expect(redoButton.onPressed, isNull);
    expect(find.text('03:47.25'), findsOneWidget);
    expect(find.text('04:04.87'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('lyric_editor_appbar_undo')));
    await tester.pumpAndSettle();
    expect(undoCalls, 1);
    expect(redoCalls, 0);

    await tester.tap(find.text('校对'));
    await tester.pumpAndSettle();
    expect(find.text('智能校对'), findsNothing);
    expect(find.text('单项检查'), findsNothing);
    expect(find.text('粘贴参考歌词校对'), findsOneWidget);
  });
}
