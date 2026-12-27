import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_matcher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/agent_adjudication_tools.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/agent_mcp_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_lyric_text_parser.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/agent_mcp_workbench_dialog.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';

void main() {
  AgentMcpService buildService() => AgentMcpService(
    repository: MemoryProjectRepository(),
    search: OnlineLyricSearchService(sources: const []),
    matcher: OnlineLyricMatcher(
      parser: ReferenceLyricTextParser(LocalLyricFileImportService()),
    ),
    preferredPort: 0,
  );

  for (final size in const [Size(1280, 800), Size(844, 390), Size(390, 844)]) {
    testWidgets(
      'expands instructions with 9 tools without overflow at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final service = buildService();
        await tester.runAsync(service.start);
        addTearDown(() async {
          await tester.runAsync(service.stop);
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: AgentMcpWorkbenchDialog(service: service)),
          ),
        );
        await tester.pumpAndSettle();

        final header = find.text('怎么让本地代理开始干活');
        await tester.ensureVisible(header);
        await tester.pumpAndSettle();
        await tester.tap(header);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('agent_mcp_session_status')),
          findsOneWidget,
        );
        expect(find.text('复制 OpenCode 配置'), findsOneWidget);
        expect(find.text('复制通用 MCP 配置'), findsOneWidget);
        expect(find.text('复制 Claude 命令'), findsOneWidget);
        expect(find.text('代理操作记录'), findsOneWidget);
        expect(find.text('get_review_queue'), findsOneWidget);
        expect(find.text('auto_proofread_project'), findsOneWidget);
        expect(find.text('apply_proposal'), findsOneWidget);
        expect(find.text('undo_last_proofread'), findsOneWidget);
      },
    );
  }

  testWidgets('renders 10 activity records without overflow', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final service = buildService();
    await tester.runAsync(service.start);
    addTearDown(() async {
      await tester.runAsync(service.stop);
    });
    for (var i = 0; i < 10; i++) {
      service.activityLog.add(
        AgentActivityRecord(
          occurredAt: DateTime(2026, 12, 22, 17, 30, i),
          tool: 'auto_proofread_project',
          summary: '工程 Riders On The Storm 第 $i 次自动校对与时间轴检验已完成。',
        ),
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AgentMcpWorkbenchDialog(service: service)),
      ),
    );
    await tester.pumpAndSettle();

    final header = find.text('怎么让本地代理开始干活');
    await tester.ensureVisible(header);
    await tester.pumpAndSettle();
    await tester.tap(header);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final logHeader = find.textContaining('最近 11 条', skipOffstage: false);
    expect(logHeader, findsOneWidget);
    await tester.ensureVisible(logHeader);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('最近 11 条 · 最新在上'), findsOneWidget);

    final clearButton = find.byKey(const ValueKey('agent_mcp_clear_log'));
    expect(clearButton, findsOneWidget);
    await tester.ensureVisible(clearButton);
    await tester.tap(clearButton);
    await tester.pumpAndSettle();

    expect(service.activityLog, isEmpty);
    expect(find.text('最近 0 条 · 最新在上'), findsOneWidget);
  });
}
