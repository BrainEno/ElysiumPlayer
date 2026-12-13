import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/reference_lyric_input.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_matcher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/auto_proofread_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_result.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_lyric_text_parser.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/controllers/line_audition_controller.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/controllers/lyric_auto_proofread_flow.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/controllers/lyric_editor_proofreading_coordinator.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_proofread_dialog.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';

import '../../domain/online/online_lyric_test_support.dart';

void main() {
  final matcher = OnlineLyricMatcher(
    parser: ReferenceLyricTextParser(LocalLyricFileImportService()),
  );
  final manifest = ProjectManifest(
    id: 'p1',
    name: '林小雨 - 夜航.mp3',
    artist: '林小雨',
    createdAt: DateTime.utc(2026, 12, 1),
    updatedAt: DateTime.utc(2026, 12, 1),
  );
  final filler = [for (var i = 0; i < 24; i++) '灯塔守望第$i夜的风声'];

  AutoProofreadService serviceWith(OnlineLyricCandidate lyric) {
    final source = FakeLyricSource(
      OnlineLyricSourceKind.netease,
      results: [lyric],
    );
    return AutoProofreadService(
      search: OnlineLyricSearchService(sources: [source]),
      matcher: matcher,
    );
  }

  Future<_Harness> pumpFlow(
    WidgetTester tester,
    AutoProofreadService service,
  ) async {
    final reviewedRevisions = <int>[];
    Future<void> review({
      required LyricDocument document,
      required int revision,
      required ReferenceLyricInput input,
    }) async {
      reviewedRevisions.add(revision);
    }

    Future<void> paste({
      required LyricDocument document,
      required int revision,
    }) async {}

    late _FakeProofreadHost host;
    late LyricAutoProofreadFlow flow;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              host = _FakeProofreadHost(context);
              flow = LyricAutoProofreadFlow(
                host: host,
                service: service,
                reviewReference: review,
                pasteReference: paste,
              );
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    return _Harness(host, flow, reviewedRevisions);
  }

  Future<void> flushSnackbars(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
  }

  Future<void> dismissUncertainDialog(WidgetTester tester) async {
    if (find.text('稍后').evaluate().isNotEmpty) {
      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();
    }
  }

  testWidgets('一键校对先出应用前预览，确认后一次落盘', (tester) async {
    final harness = await pumpFlow(tester, serviceWith(candidate()));
    final run = harness.flow.run(
      project: manifest,
      document: nightFlightDraft(),
      revision: 1,
    );
    await tester.pumpAndSettle();
    expect(find.text('应用前预览'), findsOneWidget);
    expect(find.textContaining('将改正 3 行'), findsOneWidget);
    expect(find.textContaining('原文第 1 行'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('auto_proofread_preview_row_0')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('auto_proofread_preview_apply')),
    );
    await tester.pumpAndSettle();
    expect(harness.host.applied, hasLength(1));
    await dismissUncertainDialog(tester);
    await run;
    await flushSnackbars(tester);
  });

  testWidgets('取消应用前预览则什么都不改', (tester) async {
    final harness = await pumpFlow(tester, serviceWith(candidate()));
    final run = harness.flow.run(
      project: manifest,
      document: nightFlightDraft(),
      revision: 1,
    );
    await tester.pumpAndSettle();
    expect(find.text('应用前预览'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('auto_proofread_preview_cancel')),
    );
    await tester.pumpAndSettle();
    expect(harness.host.applied, isEmpty);
    expect(find.text('已取消，未做任何更改。'), findsOneWidget);
    await run;
    await flushSnackbars(tester);
  });

  testWidgets('回退框可以只应用高置信改动', (tester) async {
    final lyric = candidate(
      lyricText: [...kNightFlightLyric, ...filler].join('\n'),
    );
    final harness = await pumpFlow(tester, serviceWith(lyric));
    final run = harness.flow.run(
      project: manifest,
      document: nightFlightDraft(),
      revision: 1,
    );
    await tester.pumpAndSettle();
    expect(find.text('找到的歌词与识别结果对不上'), findsOneWidget);
    await tester.tap(find.text('仅应用高置信改动'));
    await tester.pumpAndSettle();
    expect(find.text('应用前预览'), findsOneWidget);
    expect(find.textContaining('将改正 3 行'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('auto_proofread_preview_apply')),
    );
    await tester.pumpAndSettle();
    expect(harness.host.applied, hasLength(1));
    expect(harness.host.messages.single, contains('（仅应用高置信改动）'));
    await dismissUncertainDialog(tester);
    await run;
    await flushSnackbars(tester);
  });

  testWidgets('灰区批次屏接受并保存=第二条可撤销变更', (tester) async {
    final harness = await pumpFlow(tester, serviceWith(candidate()));
    final run = harness.flow.run(
      project: manifest,
      document: greyNightFlightDraft(),
      revision: 1,
    );
    await tester.pumpAndSettle();
    expect(find.text('应用前预览'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('auto_proofread_preview_apply')),
    );
    await tester.pumpAndSettle();
    expect(find.text('灰区建议'), findsOneWidget);
    expect(harness.host.applied, hasLength(1));
    await tester.tap(find.text('接受并保存'));
    await tester.pumpAndSettle();
    expect(harness.host.applied, hasLength(2));
    expect(harness.host.messages.last, contains('灰区建议已应用（2 条）'));
    expect(harness.reviewedRevisions, isEmpty);
    final merged = harness.host.applied.last;
    final texts = merged.lines.map((line) => line.text).toList();
    expect(texts, contains('城市的灯一盏盏亮起'));
    expect(texts, contains('我们说好不再分离'));
    await run;
    await flushSnackbars(tester);
  });

  testWidgets('批次屏暂不处理=保持原状且不再逐行复核', (tester) async {
    final harness = await pumpFlow(tester, serviceWith(candidate()));
    final run = harness.flow.run(
      project: manifest,
      document: greyNightFlightDraft(),
      revision: 1,
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('auto_proofread_preview_apply')),
    );
    await tester.pumpAndSettle();
    expect(find.text('灰区建议'), findsOneWidget);
    await tester.tap(find.text('暂不处理'));
    await tester.pumpAndSettle();
    expect(harness.host.applied, hasLength(1));
    expect(harness.reviewedRevisions, isEmpty);
    await run;
    await flushSnackbars(tester);
  });
}

class _Harness {
  const _Harness(this.host, this.flow, this.reviewedRevisions);

  final _FakeProofreadHost host;
  final LyricAutoProofreadFlow flow;
  final List<int> reviewedRevisions;
}

class _FakeProofreadHost implements LyricEditorProofreadFlowHost {
  _FakeProofreadHost(this.context);

  final BuildContext context;
  int documentRevision = 1;
  final List<LyricDocument> applied = [];
  final List<String> messages = [];

  @override
  BuildContext get proofreadContext => context;

  @override
  bool get proofreadIsMounted => true;

  @override
  int get proofreadDocumentRevision => documentRevision;

  @override
  int? get proofreadSelectedLineIndex => null;

  @override
  Set<int> get proofreadManuallyEditedLineIndices => const {};

  @override
  AudioPlayerService get proofreadAudioService => throw UnimplementedError();

  @override
  PlaybackSessionService get proofreadPlaybackSession =>
      throw UnimplementedError();

  @override
  LineAuditionController get proofreadAudition => throw UnimplementedError();

  @override
  bool proofreadIsCurrent(int revision) => revision == documentRevision;

  @override
  Future<void> previewProofreadLine(ProjectManifest project, int index) async {}

  @override
  Future<ProofreadTimedLinePreviewResult> previewProofreadTimedLine(
    ProjectManifest project,
    int index,
    LyricLine line,
    Duration globalOffset,
  ) => throw UnimplementedError();

  @override
  Future<void> previewProofreadToken(
    ProjectManifest project,
    int index,
    TimedLyricToken token,
  ) async {}

  @override
  void applyProofreadDocument({
    required LyricDocument document,
    required String label,
    required int? selectedLineIndex,
    required bool isReferenceProofread,
    required String message,
    Set<String> markManuallyEditedLineIds = const {},
  }) {
    applied.add(document);
    messages.add(message);
    documentRevision++;
  }
}
