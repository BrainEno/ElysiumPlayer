import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/ktv_recording_session.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';
import 'package:lyric_forge_ktv/features/project/domain/repositories/project_repository.dart';
import 'package:lyric_forge_ktv/features/transfer/data/services/remote_project_import_service.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/remote_project.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/shared_project_summary.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/services/media_hub_client_service.dart';

class _FakeClient implements MediaHubClientService {
  _FakeClient({
    required this.detail,
    required this.fileBytes,
    this.takes = const [],
    this.takeFiles = const {},
  });

  final RemoteProjectDetail detail;
  final Map<String, List<int>> fileBytes;
  final List<RemoteProjectTake> takes;
  final Map<String, List<int>> takeFiles;
  final List<String> downloads = <String>[];

  @override
  Future<RemoteProjectDetail> fetchProject(String projectId) async => detail;

  @override
  Future<List<RemoteProjectTake>> fetchProjectTakes(String projectId) async =>
      takes;

  @override
  Future<void> downloadProjectComponent({
    required String projectId,
    required String kind,
    required String destinationPath,
    TransferProgressCallback? onProgress,
  }) async {
    downloads.add('$projectId/$kind');
    final bytes = fileBytes[kind] ?? const <int>[];
    onProgress?.call(bytes.length, bytes.length);
    await File(destinationPath).writeAsBytes(bytes);
  }

  @override
  Future<void> downloadProjectTakeFile({
    required String projectId,
    required String takeName,
    required String fileName,
    required String destinationPath,
    TransferProgressCallback? onProgress,
  }) async {
    downloads.add('$projectId/$takeName/$fileName');
    final bytes = takeFiles['$takeName/$fileName'] ?? const <int>[];
    onProgress?.call(bytes.length, bytes.length);
    await File(destinationPath).writeAsBytes(bytes);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory temp;
  late MemoryProjectRepository repository;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('lyricforge-import-');
    repository = MemoryProjectRepository();
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  /// The wire manifest the desktop would send: a real serialized manifest
  /// with every local path removed, exactly like the share catalog exports.
  Map<String, dynamic> sanitizedManifestJson({bool withAsset = true}) {
    final asset = withAsset
        ? AudioAsset(
            originalPath: '/desktop/music/original.mp3',
            thumbnailPath: '/desktop/covers/cover.png',
            format: 'mp3',
            duration: const Duration(seconds: 30),
          )
        : null;
    final manifest = ProjectManifest(
      id: 'p1',
      name: '夜航',
      artist: '歌手',
      createdAt: DateTime.utc(2026, 12, 1),
      updatedAt: DateTime.utc(2026, 12, 2),
      revision: 7,
      status: ProjectStatus.values.first,
      currentStage: ProcessingStage.values.first,
      audioAsset: asset,
      lyricDocument: LyricDocument(
        language: 'zh',
        lines: [
          LyricLine(
            text: '第一行',
            startTime: Duration.zero,
            endTime: const Duration(seconds: 2),
          ),
        ],
      ),
      projectDirectory: '/desktop/projects/p1',
      metadata: <String, dynamic>{'keep': 'v'},
    );
    final json = Map<String, dynamic>.of(manifest.toJson());
    json.remove('projectDirectory');
    final assetJson = json['audioAsset'] as Map<String, dynamic>?;
    if (assetJson != null) {
      assetJson
        ..remove('originalPath')
        ..remove('normalizedPath')
        ..remove('vocalPath')
        ..remove('instrumentalPath')
        ..remove('thumbnailPath');
    }
    return json;
  }

  RemoteProjectDetail detailFor(
    Map<String, dynamic> manifestJson, {
    bool withOriginal = true,
  }) {
    return RemoteProjectDetail(
      project: RemoteProject(
        id: 'p1',
        name: '夜航',
        artist: '歌手',
        updatedAt: DateTime.utc(2026, 12, 2),
        lyricLineCount: 1,
        components: {
          if (withOriginal)
            ProjectShareComponentKind.original: const RemoteProjectComponent(
              kind: ProjectShareComponentKind.original,
              format: 'mp3',
              byteLength: 10,
            ),
          ProjectShareComponentKind.cover: const RemoteProjectComponent(
            kind: ProjectShareComponentKind.cover,
            format: 'png',
            byteLength: 4,
          ),
        },
      ),
      manifestJson: manifestJson,
      lyricsJson: <String, dynamic>{},
    );
  }

  test(
    'import downloads components and restores the project locally',
    () async {
      final client = _FakeClient(
        detail: detailFor(sanitizedManifestJson()),
        fileBytes: {
          ProjectShareComponentKind.original: <int>[1, 2, 3],
          ProjectShareComponentKind.cover: <int>[9, 9],
        },
      );
      final service = RemoteProjectImportService(
        client: client,
        restorer: repository,
        destinationRoot: temp,
      );

      final progress = <String>[];
      final stored = await service.importProject(
        projectId: 'p1',
        onProgress: (bytes, total) => progress.add('$bytes/$total'),
      );

      expect(client.downloads, ['p1/original', 'p1/cover']);
      expect(stored.id, 'p1');
      expect(stored.revision, 7);
      expect(stored.updatedAt, DateTime.utc(2026, 12, 2));
      expect(stored.lyricDocument?.lines.single.text, '第一行');

      final asset = stored.audioAsset!;
      final original = File(asset.originalPath);
      expect(await original.exists(), isTrue);
      expect(await original.readAsBytes(), <int>[1, 2, 3]);
      expect(File(asset.thumbnailPath!).parent.path, original.parent.path);
      expect(asset.duration, const Duration(seconds: 30));
      expect(stored.projectDirectory, original.parent.path);
      expect(progress, isNotEmpty);

      final again = await repository.getProjectById('p1');
      expect(again, isNotNull);
    },
  );

  test('import never overwrites a local project with the same id', () async {
    await repository.restoreProject(
      ProjectManifest(
        id: 'p1',
        name: '本机工程',
        createdAt: DateTime.utc(2026, 1, 1),
        updatedAt: DateTime.utc(2026, 1, 1),
        status: ProjectStatus.values.first,
        currentStage: ProcessingStage.values.first,
      ),
    );
    final service = RemoteProjectImportService(
      client: _FakeClient(
        detail: detailFor(sanitizedManifestJson()),
        fileBytes: const {},
      ),
      restorer: repository,
      destinationRoot: temp,
    );

    await expectLater(
      service.importProject(projectId: 'p1'),
      throwsA(isA<ProjectRepositoryException>()),
    );
    final local = await repository.getProjectById('p1');
    expect(local!.name, '本机工程');
  });

  test('a project without its original audio imports lyrics-only', () async {
    final client = _FakeClient(
      detail: detailFor(sanitizedManifestJson(), withOriginal: false),
      fileBytes: const {},
    );
    final service = RemoteProjectImportService(
      client: client,
      restorer: repository,
      destinationRoot: temp,
    );

    final stored = await service.importProject(projectId: 'p1');
    expect(stored.audioAsset, isNull);
    expect(stored.lyricDocument?.lines.single.text, '第一行');
  });

  test('recording takes download with a rewritten session manifest', () async {
    // Exactly the sanitized wire shape: take-local paths as file names and
    // no backingPath (the importer rebuilds it from the imported asset).
    final sessionRaw = jsonEncode(<String, dynamic>{
      'id': 'take_a',
      'projectId': 'p1',
      'startedAt': '2026-12-16T10:00:00.000Z',
      'completedAt': '2026-12-16T10:03:00.000Z',
      'backingSource': 'original',
      'startPositionMs': 0,
      'durationMs': 180000,
      'micStemPath': 'voice.wav',
      'manifestPath': 'session.json',
      'mixedOutputPath': 'mix.wav',
      'backingVolume': 1,
      'monitorMicGain': 0.5,
    });
    final client = _FakeClient(
      detail: detailFor(sanitizedManifestJson()),
      fileBytes: {
        ProjectShareComponentKind.original: <int>[1, 2, 3],
        ProjectShareComponentKind.cover: <int>[9, 9],
      },
      takes: const [
        RemoteProjectTake(
          name: 'take_a',
          files: [
            RemoteProjectTakeFile(
              name: 'voice.wav',
              format: 'wav',
              byteLength: 3,
            ),
            RemoteProjectTakeFile(
              name: 'session.json',
              format: 'json',
              byteLength: 10,
            ),
            RemoteProjectTakeFile(
              name: 'mix.wav',
              format: 'wav',
              byteLength: 2,
            ),
          ],
        ),
      ],
      takeFiles: {
        'take_a/voice.wav': <int>[7, 7, 7],
        'take_a/session.json': utf8.encode(sessionRaw),
        'take_a/mix.wav': <int>[8, 8],
      },
    );
    final service = RemoteProjectImportService(
      client: client,
      restorer: repository,
      destinationRoot: temp,
    );

    final stored = await service.importProject(projectId: 'p1');

    final takeDir = Directory(
      '${stored.projectDirectory}${Platform.pathSeparator}recordings'
      '${Platform.pathSeparator}take_a',
    );
    expect(
      await File(
        '${takeDir.path}${Platform.pathSeparator}voice.wav',
      ).readAsBytes(),
      <int>[7, 7, 7],
    );

    final rewritten =
        jsonDecode(
              await File(
                '${takeDir.path}${Platform.pathSeparator}session.json',
              ).readAsString(),
            )
            as Map<String, dynamic>;
    expect(
      rewritten['micStemPath'],
      '${takeDir.path}${Platform.pathSeparator}voice.wav',
    );
    expect(
      rewritten['manifestPath'],
      '${takeDir.path}${Platform.pathSeparator}session.json',
    );
    expect(
      rewritten['mixedOutputPath'],
      '${takeDir.path}${Platform.pathSeparator}mix.wav',
    );
    expect(rewritten['backingPath'], stored.audioAsset!.originalPath);
    expect(rewritten['backingPath'], isNot('/desktop/music/original.mp3'));
    // The take history store parses the rewritten file directly.
    expect(() => KtvRecordingSession.fromJson(rewritten), returnsNormally);
  });
}
