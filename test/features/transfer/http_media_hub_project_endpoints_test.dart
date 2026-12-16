import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/transfer/data/services/http_media_hub_service.dart';
import 'package:lyric_forge_ktv/features/transfer/data/services/media_hub_tls_identity_store.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/media_hub_session.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/shared_project_package.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/shared_project_summary.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/services/project_share_catalog.dart';

class _FakeProjectCatalog implements ProjectShareCatalog {
  _FakeProjectCatalog(this.package);

  SharedProjectPackage? package;

  @override
  Future<List<SharedProjectSummary>> listProjects() async {
    final current = package;
    return current == null ? const [] : [current.summary];
  }

  @override
  Future<SharedProjectPackage?> packageFor(String id) async {
    return id == 'p1' ? package : null;
  }
}

void main() {
  late Directory temp;
  late HttpMediaHubService service;
  late _FakeProjectCatalog catalog;

  HttpMediaHubService createService({ProjectShareCatalog? projectCatalog}) {
    return HttpMediaHubService(
      incomingDirectory: Directory(
        temp.path + Platform.pathSeparator + 'incoming',
      ),
      tlsIdentityStore: MediaHubTlsIdentityStore(
        rootDirectory: Directory(temp.path + Platform.pathSeparator + 'tls'),
      ),
      diskSpaceProbe: (Directory _) async => 8 * 1024 * 1024 * 1024,
      projectCatalog: projectCatalog,
    );
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('lyricforge-projects-');
    final original = File(temp.path + Platform.pathSeparator + 'original.mp3');
    await original.writeAsString('0123456789');
    final takeDir = Directory('${temp.path}${Platform.pathSeparator}take_a');
    await takeDir.create(recursive: true);
    final voice = File('${takeDir.path}${Platform.pathSeparator}voice.wav');
    await voice.writeAsString('wav-bytes');
    catalog = _FakeProjectCatalog(
      SharedProjectPackage(
        summary: SharedProjectSummary(
          id: 'p1',
          name: '夜航',
          artist: '测试歌手',
          updatedAt: DateTime.utc(2026, 12, 1),
          lyricLineCount: 2,
          takeCount: 1,
          components: const {
            ProjectShareComponentKind.original: SharedProjectComponent(
              kind: ProjectShareComponentKind.original,
              format: 'mp3',
              byteLength: 10,
            ),
          },
        ),
        manifestJson: <String, dynamic>{
          'id': 'p1',
          'name': '夜航',
          'audioAsset': <String, dynamic>{'format': 'mp3'},
        },
        lyricsJson: <String, dynamic>{
          'lines': [
            {'text': '第一行'},
          ],
        },
        files: {
          ProjectShareComponentKind.original: SharedProjectFile(
            kind: ProjectShareComponentKind.original,
            localPath: original.path,
            format: 'mp3',
            byteLength: 10,
          ),
        },
        takes: [
          SharedProjectTake(
            name: 'take_a',
            sessionJson:
                '{"micStemPath":"voice.wav","backingSource":"original"}',
            files: {
              'voice.wav': SharedProjectFile(
                kind: 'voice.wav',
                localPath: voice.path,
                format: 'wav',
                byteLength: 9,
              ),
              'session.json': SharedProjectFile(
                kind: 'session.json',
                localPath:
                    '${takeDir.path}${Platform.pathSeparator}session.json',
                format: 'json',
                byteLength: 56,
              ),
            },
          ),
        ],
      ),
    );
    service = createService(projectCatalog: catalog);
  });

  tearDown(() async {
    await service.stopSharing();
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  Future<HttpClientResponse> get(
    MediaHubSession session,
    String path, {
    String? range,
    bool auth = true,
  }) async {
    final client = HttpClient(
      context: SecurityContext(withTrustedRoots: false),
    );
    addTearDown(() => client.close(force: true));
    client.badCertificateCallback = (certificate, host, port) =>
        mediaHubTlsFingerprint(certificate.der) ==
        session.tlsFingerprint!.toLowerCase();
    final request = await client.getUrl(
      Uri(
        scheme: 'https',
        host: InternetAddress.loopbackIPv4.address,
        port: session.port,
        path: path,
      ),
    );
    if (auth) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${session.token}',
      );
    }
    if (range != null) {
      request.headers.set(HttpHeaders.rangeHeader, range);
    }
    return request.close();
  }

  test('project list and manifest carry no desktop paths', () async {
    final session = await service.startSharing(const []);

    final listResponse = await get(session, '/v1/projects');
    final listBody = await utf8.decoder.bind(listResponse).join();
    expect(listResponse.statusCode, HttpStatus.ok);
    expect(listBody, contains('夜航'));
    expect(listBody, contains('original'));
    expect(listBody, isNot(contains(temp.path)));

    final manifestResponse = await get(session, '/v1/projects/p1/manifest');
    final manifestBody = await utf8.decoder.bind(manifestResponse).join();
    expect(manifestResponse.statusCode, HttpStatus.ok);
    final decoded = jsonDecode(manifestBody) as Map<String, dynamic>;
    expect((decoded['project'] as Map)['id'], 'p1');
    expect((decoded['manifest'] as Map)['name'], '夜航');
    expect(manifestBody, isNot(contains('originalPath')));
    expect(manifestBody, isNot(contains(temp.path)));
  });

  test('lyrics endpoint returns the lyric document', () async {
    final session = await service.startSharing(const []);
    final response = await get(session, '/v1/projects/p1/lyrics');
    final body = await utf8.decoder.bind(response).join();
    expect(response.statusCode, HttpStatus.ok);
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    final lyrics = decoded['lyrics'] as Map;
    expect((lyrics['lines'] as List), hasLength(1));
  });

  test('project files stream with Range semantics like tracks', () async {
    final session = await service.startSharing(const []);

    final full = await get(session, '/v1/projects/p1/files/original');
    expect(full.statusCode, HttpStatus.ok);
    expect(await utf8.decoder.bind(full).join(), '0123456789');

    final ranged = await get(
      session,
      '/v1/projects/p1/files/original',
      range: 'bytes=0-3',
    );
    expect(ranged.statusCode, HttpStatus.partialContent);
    expect(
      ranged.headers.value(HttpHeaders.contentRangeHeader),
      'bytes 0-3/10',
    );
    expect(await utf8.decoder.bind(ranged).join(), '0123');

    final invalid = await get(
      session,
      '/v1/projects/p1/files/original',
      range: 'bytes=999-',
    );
    expect(invalid.statusCode, HttpStatus.requestedRangeNotSatisfiable);
    await invalid.drain<void>();
  });

  test(
    'take lists and files travel; session.json is the sanitized copy',
    () async {
      final session = await service.startSharing(const []);

      final list = await get(session, '/v1/projects/p1/takes');
      final listBody = await utf8.decoder.bind(list).join();
      expect(list.statusCode, HttpStatus.ok);
      expect(listBody, contains('take_a'));
      expect(listBody, contains('voice.wav'));

      final voice = await get(
        session,
        '/v1/projects/p1/takes/take_a/voice.wav',
      );
      expect(voice.statusCode, HttpStatus.ok);
      expect(await utf8.decoder.bind(voice).join(), 'wav-bytes');

      final ranged = await get(
        session,
        '/v1/projects/p1/takes/take_a/voice.wav',
        range: 'bytes=0-2',
      );
      expect(ranged.statusCode, HttpStatus.partialContent);
      expect(await utf8.decoder.bind(ranged).join(), 'wav');

      final sessionJson = await get(
        session,
        '/v1/projects/p1/takes/take_a/session.json',
      );
      expect(sessionJson.statusCode, HttpStatus.ok);
      expect(
        await utf8.decoder.bind(sessionJson).join(),
        '{"micStemPath":"voice.wav","backingSource":"original"}',
      );

      final missingFile = await get(
        session,
        '/v1/projects/p1/takes/take_a/mix.wav',
      );
      final missingFileBody = await utf8.decoder.bind(missingFile).join();
      expect(missingFile.statusCode, HttpStatus.notFound);
      expect(missingFileBody, contains('take_file_not_found'));

      final missingTake = await get(
        session,
        '/v1/projects/p1/takes/take_z/voice.wav',
      );
      await missingTake.drain<void>();
      expect(missingTake.statusCode, HttpStatus.notFound);
    },
  );

  test('unknown project, component and kind return fixed 404s', () async {
    final session = await service.startSharing(const []);

    final missingProject = await get(session, '/v1/projects/p9/manifest');
    final missingProjectBody = await utf8.decoder.bind(missingProject).join();
    expect(missingProject.statusCode, HttpStatus.notFound);
    expect(missingProjectBody, contains('project_not_found'));

    final missingComponent = await get(session, '/v1/projects/p1/files/vocals');
    final missingComponentBody = await utf8.decoder
        .bind(missingComponent)
        .join();
    expect(missingComponent.statusCode, HttpStatus.notFound);
    expect(missingComponentBody, contains('component_not_found'));

    final unknownKind = await get(session, '/v1/projects/p1/files/manifesto');
    final unknownKindBody = await utf8.decoder.bind(unknownKind).join();
    expect(unknownKind.statusCode, HttpStatus.notFound);
    expect(unknownKindBody, contains('component_not_found'));
  });

  test('requests without a token are rejected', () async {
    final session = await service.startSharing(const []);
    final response = await get(session, '/v1/projects', auth: false);
    final body = await utf8.decoder.bind(response).join();
    expect(response.statusCode, HttpStatus.unauthorized);
    expect(body, contains('unauthorized'));
  });

  test('without a project catalog the endpoints stay absent', () async {
    await service.stopSharing();
    service = createService();
    final session = await service.startSharing(const []);
    final response = await get(session, '/v1/projects');
    final body = await utf8.decoder.bind(response).join();
    expect(response.statusCode, HttpStatus.notFound);
    expect(body, contains('not_found'));
  });
}
