import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';
import 'package:lyric_forge_ktv/features/project/domain/repositories/project_repository.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/remote_project.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/shared_project_summary.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/services/media_hub_client_service.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/services/media_hub_connection_store.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/services/media_transfer_queue_service.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/services/project_import_service.dart';
import 'package:lyric_forge_ktv/features/transfer/presentation/screens/mobile_remote_projects_screen.dart';
import 'package:lyric_forge_ktv/features/transfer/presentation/transfer_screen_dependencies.dart';
import 'package:lyric_forge_ktv/features/transfer/presentation/widgets/remote_projects_text.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_library_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';

class _FakeClient implements MediaHubClientService {
  _FakeClient(this.projects);

  final List<RemoteProject> projects;

  @override
  Future<List<RemoteProject>> fetchProjects() async => projects;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeImport implements ProjectImportService {
  _FakeImport({this.error});

  final Object? error;
  int calls = 0;

  @override
  Future<ProjectManifest> importProject({
    required String projectId,
    TransferProgressCallback? onProgress,
  }) async {
    calls++;
    onProgress?.call(5, 10);
    if (error != null) throw error!;
    return ProjectManifest(
      id: projectId,
      name: '夜航',
      createdAt: DateTime.utc(2026, 12, 1),
      updatedAt: DateTime.utc(2026, 12, 2),
    );
  }
}

class _FakeStore implements MediaHubConnectionStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeQueue implements MediaTransferQueueService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLibrary implements LocalMediaLibraryRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSession implements PlaybackSessionService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  RemoteProject project() {
    return RemoteProject(
      id: 'p1',
      name: '夜航',
      artist: '歌手',
      updatedAt: DateTime.utc(2026, 12, 2),
      lyricLineCount: 3,
      takeCount: 2,
      components: const {
        ProjectShareComponentKind.original: RemoteProjectComponent(
          kind: ProjectShareComponentKind.original,
          format: 'mp3',
          byteLength: 10,
        ),
      },
    );
  }

  Widget host(MediaHubClientService client, ProjectImportService importer) {
    return MaterialApp(
      home: MobileRemoteProjectsScreen(
        dependencies: MobileRemoteLibraryDependencies(
          client: client,
          connectionStore: _FakeStore(),
          transferQueue: _FakeQueue(),
          localLibrary: _FakeLibrary(),
          playbackSession: _FakeSession(),
          projectImport: importer,
        ),
      ),
    );
  }

  testWidgets('lists the projects the desktop offers', (tester) async {
    await tester.pumpWidget(host(_FakeClient([project()]), _FakeImport()));
    await tester.pumpAndSettle();

    expect(find.text('夜航'), findsOneWidget);
    expect(
      find.textContaining('2 ${RemoteProjectsText.recordingCountLabel}'),
      findsOneWidget,
    );
    expect(find.byTooltip(RemoteProjectsText.downloadTooltip), findsOneWidget);
  });

  testWidgets('an empty desktop shows the shared empty state', (tester) async {
    await tester.pumpWidget(host(_FakeClient(const []), _FakeImport()));
    await tester.pumpAndSettle();

    expect(find.text(RemoteProjectsText.emptyTitle), findsOneWidget);
  });

  testWidgets('downloading imports the project and reports it', (tester) async {
    final importer = _FakeImport();
    await tester.pumpWidget(host(_FakeClient([project()]), importer));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(RemoteProjectsText.downloadTooltip));
    await tester.pumpAndSettle();

    expect(importer.calls, 1);
    expect(find.text(RemoteProjectsText.imported), findsOneWidget);
  });

  testWidgets('an id clash with a local project is reported, not applied', (
    tester,
  ) async {
    final importer = _FakeImport(
      error: const ProjectRepositoryException('Project exists: p1'),
    );
    await tester.pumpWidget(host(_FakeClient([project()]), importer));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(RemoteProjectsText.downloadTooltip));
    await tester.pumpAndSettle();

    expect(
      find.textContaining(RemoteProjectsText.projectExists),
      findsOneWidget,
    );
  });
}
