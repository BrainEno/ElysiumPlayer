import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/internet_archive_audio_service.dart';
import 'package:lyric_forge_ktv/features/discover/domain/models/open_audio_models.dart';

void main() {
  group('InternetArchiveAudioService', () {
    test(
      'buildSearchQuery constructs experimental noise and free jazz queries',
      () {
        final noiseQuery = InternetArchiveAudioService.buildSearchQuery(
          query: 'Merzbow',
          preset: OpenAudioPreset.experimentalNoise,
        );
        expect(noiseQuery, contains('mediatype:audio'));
        expect(noiseQuery, contains('noise'));
        expect(noiseQuery, contains('Merzbow'));

        final jazzQuery = InternetArchiveAudioService.buildSearchQuery(
          query: '',
          preset: OpenAudioPreset.freeJazz,
        );
        expect(jazzQuery, contains('mediatype:audio'));
        expect(jazzQuery, contains('free jazz'));
      },
    );

    test(
      'search, fetchReleaseTracks, and resumable downloadTrack work end-to-end',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'elysium-discover-test-',
        );
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final audioBytes = List<int>.generate(2048, (i) => (i * 13 + 7) & 0xff);
        final seenRanges = <String?>[];

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((request) async {
          if (request.uri.path == '/advancedsearch.php') {
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'response': {
                    'docs': [
                      {
                        'identifier': 'tape-collage-01',
                        'title': 'Tape Collage Vol. 1',
                        'creator': 'Underground Unit',
                        'year': '1994',
                        'downloads': 420,
                      },
                    ],
                  },
                }),
              );
            await request.response.close();
            return;
          }
          if (request.uri.path == '/metadata/tape-collage-01') {
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'files': [
                    {
                      'name': '01_feedback.mp3',
                      'title': 'Feedback Study',
                      'artist': 'Underground Unit',
                      'size': '${audioBytes.length}',
                      'length': '125.4',
                    },
                    {'name': 'cover.jpg', 'size': '100'},
                  ],
                }),
              );
            await request.response.close();
            return;
          }
          if (request.uri.path == '/download/tape-collage-01/01_feedback.mp3') {
            final range = request.headers.value(HttpHeaders.rangeHeader);
            seenRanges.add(range);
            if (range != null && range.startsWith('bytes=')) {
              final start = int.parse(range.substring(6).split('-').first);
              final slice = audioBytes.sublist(start);
              request.response
                ..statusCode = HttpStatus.partialContent
                ..headers.set(
                  HttpHeaders.contentRangeHeader,
                  'bytes $start-${audioBytes.length - 1}/${audioBytes.length}',
                )
                ..contentLength = slice.length
                ..add(slice);
              await request.response.close();
              return;
            }
            request.response
              ..statusCode = HttpStatus.ok
              ..contentLength = audioBytes.length
              ..add(audioBytes);
            await request.response.close();
            return;
          }
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
        });

        final service = InternetArchiveAudioService(
          downloadRoot: tempDir,
          baseUri: Uri.http(
            InternetAddress.loopbackIPv4.address,
            '',
            null,
          ).replace(port: server.port),
        );
        addTearDown(service.dispose);

        final releases = await service.search(
          preset: OpenAudioPreset.experimentalNoise,
        );
        expect(releases, hasLength(1));
        expect(releases.single.id, 'tape-collage-01');
        expect(releases.single.title, 'Tape Collage Vol. 1');

        final tracks = await service.fetchReleaseTracks(releases.single);
        expect(tracks, hasLength(1));
        expect(tracks.single.format, 'mp3');
        expect(tracks.single.title, 'Feedback Study');

        // Pre-seed a 512-byte partial file to verify Range resumption.
        final partDir = Directory(
          '${tempDir.path}${Platform.pathSeparator}tape-collage-01',
        );
        await partDir.create(recursive: true);
        final partFile = File(
          '${partDir.path}${Platform.pathSeparator}01_feedback.mp3.part',
        );
        await partFile.writeAsBytes(audioBytes.sublist(0, 512));

        final downloadedPath = await service.downloadTrack(
          track: tracks.single,
        );
        expect(seenRanges, ['bytes=512-']);
        expect(await File(downloadedPath).readAsBytes(), audioBytes);
        expect(await partFile.exists(), isFalse);
      },
    );
  });
}
