import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_export_encoder.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_file_export_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/controllers/lyric_editor_document_controller.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/controllers/lyric_editor_save_flow.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/controllers/lyric_export_coordinator.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_export_dialog.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';

ProjectManifest _project({required ProcessingStage stage}) => ProjectManifest(
  id: 'project',
  name: '夜航',
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
  currentStage: stage,
  lyricDocument: _document,
);

const _document = LyricDocument(
  language: 'zh',
  lines: [
    LyricLine(
      text: '夜航',
      startTime: Duration.zero,
      endTime: Duration(seconds: 2),
    ),
  ],
);

class _FakeExportService implements LyricFileExportService {
  _FakeExportService({this.path = '/music/夜航.lrc', this.error});

  final String? path;
  final Object? error;
  var calls = 0;

  @override
  String encodeLrc(
    LyricDocument document, {
    String? title,
    String? artist,
    String? album,
  }) => '';

  @override
  Future<String?> exportLrc(
    LyricDocument document, {
    required String suggestedFileName,
    String? title,
    String? artist,
    String? album,
  }) async => path;

  @override
  Future<String?> exportFile(
    LyricDocument document, {
    required LyricExportFormat format,
    required String suggestedFileName,
    LyricExportOptions options = const LyricExportOptions(),
    LyricExportMetadata metadata = const LyricExportMetadata(),
  }) async {
    calls++;
    final failure = error;
    if (failure != null) throw failure;
    return path;
  }
}

/// Lets one concurrent write land before the marker's guarded write.
class _RacingRepository extends MemoryProjectRepository {
  bool raced = false;

  @override
  Future<ProjectManifest?> getProjectById(String id) async {
    final project = await super.getProjectById(id);
    if (project != null && !raced) {
      raced = true;
      await updateProject(project.copyWith(name: '并发改动'));
    }
    return project;
  }
}

Future<LyricExportRequest?> _accept(
  BuildContext context, {
  required LyricDocument document,
  LyricExportFormat initialFormat = LyricExportFormat.lrc,
  LyricExportOptions initialOptions = const LyricExportOptions(),
  Duration? audioDuration,
  LyricExportMetadata metadata = const LyricExportMetadata(),
}) async => const LyricExportRequest(
  format: LyricExportFormat.lrc,
  options: LyricExportOptions(lrcEndMarkers: true),
);

Future<LyricExportRequest?> _cancel(
  BuildContext context, {
  required LyricDocument document,
  LyricExportFormat initialFormat = LyricExportFormat.lrc,
  LyricExportOptions initialOptions = const LyricExportOptions(),
  Duration? audioDuration,
  LyricExportMetadata metadata = const LyricExportMetadata(),
}) async => null;

Future<BuildContext> _host(WidgetTester tester) async {
  late BuildContext context;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (value) {
            context = value;
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  return context;
}

Future<void> _flushSnackbars(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 31));
  await tester.pumpAndSettle();
}

void main() {
  group('LyricExportCoordinator records the exported stage (D-089)', () {
    testWidgets('取消对话框不写文件也不动阶段', (tester) async {
      final context = await _host(tester);
      final repository = MemoryProjectRepository();
      final service = _FakeExportService();
      final coordinator = LyricExportCoordinator(showRequest: _cancel);

      final updated = await coordinator.export(
        context,
        service: service,
        projects: repository,
        project: _project(stage: ProcessingStage.lyricsEdited),
        document: _document,
      );

      expect(updated, isNull);
      expect(service.calls, 0);
    });

    testWidgets('导出成功把校对完成的工程标成已导出', (tester) async {
      final context = await _host(tester);
      final repository = MemoryProjectRepository();
      await repository.restoreProject(
        _project(stage: ProcessingStage.lyricsEdited),
      );
      final service = _FakeExportService();
      final coordinator = LyricExportCoordinator(showRequest: _accept);

      final updated = await coordinator.export(
        context,
        service: service,
        projects: repository,
        project: _project(stage: ProcessingStage.lyricsEdited),
        document: _document,
      );

      expect(updated, isNotNull);
      expect(updated!.currentStage, ProcessingStage.exported);
      expect(updated.revision, 1);
      final saved = await repository.getProjectById('project');
      expect(saved!.currentStage, ProcessingStage.exported);
      await tester.pump();
      expect(find.textContaining('已导出：/music/夜航.lrc'), findsOneWidget);
      expect(find.textContaining('制作进度'), findsNothing);
      await _flushSnackbars(tester);
    });

    testWidgets('草稿导出只出文件，不标已导出', (tester) async {
      final context = await _host(tester);
      final repository = MemoryProjectRepository();
      await repository.restoreProject(
        _project(stage: ProcessingStage.transcriptionComplete),
      );
      final service = _FakeExportService();
      final coordinator = LyricExportCoordinator(showRequest: _accept);

      final updated = await coordinator.export(
        context,
        service: service,
        projects: repository,
        project: _project(stage: ProcessingStage.transcriptionComplete),
        document: _document,
      );

      expect(updated, isNull);
      final saved = await repository.getProjectById('project');
      expect(saved!.currentStage, ProcessingStage.transcriptionComplete);
      await tester.pump();
      expect(find.textContaining('已导出：/music/夜航.lrc'), findsOneWidget);
      expect(find.textContaining('制作进度'), findsNothing);
      await _flushSnackbars(tester);
    });

    testWidgets('阶段记录冲突时保留成功消息并如实注明', (tester) async {
      final context = await _host(tester);
      final repository = _RacingRepository();
      await repository.restoreProject(
        _project(stage: ProcessingStage.lyricsEdited),
      );
      final service = _FakeExportService();
      final coordinator = LyricExportCoordinator(showRequest: _accept);

      final updated = await coordinator.export(
        context,
        service: service,
        projects: repository,
        project: _project(stage: ProcessingStage.lyricsEdited),
        document: _document,
      );

      expect(updated, isNull);
      await tester.pump();
      expect(find.textContaining('已导出：/music/夜航.lrc'), findsOneWidget);
      expect(find.textContaining('制作进度未记录'), findsOneWidget);
      await _flushSnackbars(tester);
    });

    testWidgets('写文件失败必须显示错误', (tester) async {
      final context = await _host(tester);
      final repository = MemoryProjectRepository();
      await repository.restoreProject(
        _project(stage: ProcessingStage.lyricsEdited),
      );
      final service = _FakeExportService(
        error: const LyricExportException('磁盘已满'),
      );
      final coordinator = LyricExportCoordinator(showRequest: _accept);

      final updated = await coordinator.export(
        context,
        service: service,
        projects: repository,
        project: _project(stage: ProcessingStage.lyricsEdited),
        document: _document,
      );

      expect(updated, isNull);
      final saved = await repository.getProjectById('project');
      expect(saved!.currentStage, ProcessingStage.lyricsEdited);
      await tester.pump();
      expect(find.textContaining('磁盘已满'), findsOneWidget);
      await _flushSnackbars(tester);
    });

    testWidgets('另存为取消时安静返回', (tester) async {
      final context = await _host(tester);
      final repository = MemoryProjectRepository();
      final service = _FakeExportService(path: null);
      final coordinator = LyricExportCoordinator(showRequest: _accept);

      final updated = await coordinator.export(
        context,
        service: service,
        projects: repository,
        project: _project(stage: ProcessingStage.lyricsEdited),
        document: _document,
      );

      expect(updated, isNull);
      expect(service.calls, 1);
      await tester.pump();
      expect(find.textContaining('已导出'), findsNothing);
      await _flushSnackbars(tester);
    });
  });

  group('保存把导出过的工程退回校对完成（需重新导出）', () {
    testWidgets('save returns exported to lyricsEdited', (tester) async {
      final context = await _host(tester);
      final repository = MemoryProjectRepository();
      final exported = _project(stage: ProcessingStage.exported);
      await repository.restoreProject(exported);
      final editor = LyricEditorDocumentController(
        clock: () => DateTime.utc(2026, 12, 12),
      );
      editor.load(_document);
      ProjectManifest? saved;
      final flow = LyricEditorSaveFlow(
        repository: repository,
        projectId: 'project',
        editor: editor,
        context: () => context,
        isMounted: () => true,
        onProjectChanged: (project) => saved = project,
        onSavingChanged: () {},
      );
      flow.projectRevision = 0;

      final ok = await flow.save(exported);

      expect(ok, isTrue);
      expect(saved!.currentStage, ProcessingStage.lyricsEdited);
      final stored = await repository.getProjectById('project');
      expect(stored!.currentStage, ProcessingStage.lyricsEdited);
      await _flushSnackbars(tester);
    });
  });
}
