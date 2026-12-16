import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transfer/data/services/local_project_share_catalog.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/shared_project_summary.dart';

void main() {
  late Directory temp;
  late MemoryProjectRepository repository;
  late LocalProjectShareCatalog catalog;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('lyricforge-sharecat-');
    repository = MemoryProjectRepository();
    catalog = LocalProjectShareCatalog(projectRepository: repository);
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  Future<File> file(String name, String content) async {
    final f = File(temp.path + Platform.pathSeparator + name);
    await f.writeAsString(content);
    return f;
  }

  test('summaries carry counts and only existing components', () async {
    final original = await file('original.mp3', '0123456789');
    final vocals = await file('vocals.wav', 'abcd');
    final project = await repository.createProject(name: '夜航', artist: '歌手');
    await repository.updateProject(
      project.copyWith(
        audioAsset: AudioAsset(
          originalPath: original.path,
          vocalPath: vocals.path,
          instrumentalPath: temp.path + Platform.pathSeparator + 'nope.mp3',
          format: 'mp3',
        ),
        projectDirectory: temp.path,
        lyricDocument: LyricDocument(language: '', lines: []),
      ),
    );

    final summaries = await catalog.listProjects();
    expect(summaries, hasLength(1));
    final summary = summaries.single;
    expect(summary.name, '夜航');
    expect(summary.components.keys, {
      ProjectShareComponentKind.original,
      ProjectShareComponentKind.vocals,
    });
    expect(
      summary.components[ProjectShareComponentKind.original]!.byteLength,
      10,
    );
    expect(summary.components[ProjectShareComponentKind.vocals]!.format, 'wav');
  });

  test('exported manifest never carries local file paths', () async {
    final original = await file('original.mp3', '0123456789');
    final project = await repository.createProject(name: '夜航');
    await repository.updateProject(
      project.copyWith(
        audioAsset: AudioAsset(originalPath: original.path, format: 'mp3'),
        projectDirectory: temp.path,
        metadata: <String, dynamic>{
          'takeDirectory': temp.path + Platform.pathSeparator + 'takes',
          'recording': temp.path + Platform.pathSeparator + 'take1.wav',
          'nested': <String, dynamic>{
            'coverPath': temp.path + Platform.pathSeparator + 'c.png',
            'keep': 1,
          },
          'keep': 'v',
        },
      ),
    );

    final package = await catalog.packageFor(project.id);
    expect(package, isNotNull);
    final encoded = jsonEncode(package!.manifestJson);
    expect(encoded, isNot(contains(temp.path)));

    final manifest = package.manifestJson;
    expect(manifest.containsKey('projectDirectory'), isFalse);
    final asset = manifest['audioAsset'] as Map;
    expect(asset.containsKey('originalPath'), isFalse);
    expect(asset['format'], 'mp3');
    final metadata = manifest['metadata'] as Map;
    expect(metadata.containsKey('takeDirectory'), isFalse);
    expect(metadata.containsKey('recording'), isFalse);
    final nested = metadata['nested'] as Map;
    expect(nested.containsKey('coverPath'), isFalse);
    expect(nested['keep'], 1);
    expect(metadata['keep'], 'v');

    expect(package.files.keys, {ProjectShareComponentKind.original});
    expect(package.lyricsJson, isEmpty);
  });

  test('unknown project ids resolve to no package', () async {
    expect(await catalog.packageFor('missing'), isNull);
    expect(await catalog.listProjects(), isEmpty);
  });

  test('recording travels sanitized and path-free', () async {
    final original = await file('original.mp3', '0123456789');
    final project = await repository.createProject(name: '夜航');
    await repository.updateProject(
      project.copyWith(
        audioAsset: AudioAsset(
          originalPath: original.path,
          instrumentalPath: original.path,
          format: 'mp3',
        ),
        projectDirectory: temp.path,
      ),
    );

    final takeDir = Directory(
      '${temp.path}${Platform.pathSeparator}recordings'
      '${Platform.pathSeparator}take_2026-12-16T10-00-00-000Z',
    );
    await takeDir.create(recursive: true);
    await File(
      '${takeDir.path}${Platform.pathSeparator}voice.wav',
    ).writeAsString('wav-bytes');
    await File(
      '${takeDir.path}${Platform.pathSeparator}mix.wav',
    ).writeAsString('mix-bytes');
    await File(
      '${takeDir.path}${Platform.pathSeparator}session.json',
    ).writeAsString(
      jsonEncode(<String, dynamic>{
        'id': 'take_2026-12-16T10-00-00-000Z',
        'projectId': project.id,
        'startedAt': '2026-12-16T10:00:00.000Z',
        'completedAt': '2026-12-16T10:03:00.000Z',
        'backingSource': 'instrumental',
        'backingPath': original.path,
        'startPositionMs': 0,
        'durationMs': 180000,
        'micStemPath': '${takeDir.path}${Platform.pathSeparator}voice.wav',
        'manifestPath': '${takeDir.path}${Platform.pathSeparator}session.json',
        'mixedOutputPath': '${takeDir.path}${Platform.pathSeparator}mix.wav',
        'backingVolume': 1,
        'monitorMicGain': 0.5,
      }),
    );

    final package = await catalog.packageFor(project.id);
    expect(package, isNotNull);
    expect(package!.summary.takeCount, 1);

    final take = package.takes.single;
    expect(take.name, 'take_2026-12-16T10-00-00-000Z');
    expect(take.files.keys, {'voice.wav', 'mix.wav', 'session.json'});

    final session = take.sessionJson;
    expect(session, isNotNull);
    expect(session!, isNot(contains(temp.path)));
    expect(session, isNot(contains('backingPath')));
    final decoded = jsonDecode(session) as Map<String, dynamic>;
    expect(decoded['micStemPath'], 'voice.wav');
    expect(decoded['manifestPath'], 'session.json');
    expect(decoded['mixedOutputPath'], 'mix.wav');
    expect(decoded['backingSource'], 'instrumental');
    expect(take.files['session.json']!.byteLength, utf8.encode(session).length);
  });

  test('an unparseable session.json is dropped, not served raw', () async {
    final project = await repository.createProject(name: '夜航');
    await repository.updateProject(
      project.copyWith(projectDirectory: temp.path),
    );

    final takeDir = Directory(
      '${temp.path}${Platform.pathSeparator}recordings'
      '${Platform.pathSeparator}take_broken',
    );
    await takeDir.create(recursive: true);
    await File(
      '${takeDir.path}${Platform.pathSeparator}voice.wav',
    ).writeAsString('wav');
    await File(
      '${takeDir.path}${Platform.pathSeparator}session.json',
    ).writeAsString('not json ${temp.path}');

    final package = await catalog.packageFor(project.id);
    final take = package!.takes.single;
    expect(take.sessionJson, isNull);
    expect(take.files.keys, {'voice.wav'});
  });
}
