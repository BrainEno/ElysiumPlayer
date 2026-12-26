import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/core/network/http_range_downloader.dart';
import 'package:lyric_forge_ktv/features/transfer/data/services/file_unified_download_manager.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/unified_download_task.dart';

void main() {
  final payload = Uint8List.fromList(
    List<int>.generate(4096, (i) => (i * 31 + 7) & 0xff),
  );

  group('HttpRangeDownloader hardening', () {
    test(
      'verifies 206 Content-Range start byte and falls back to full download on offset mismatch',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'range_mismatch_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final dest = '${tempDir.path}/track.mp3';
        await File('$dest.part').writeAsBytes(payload.sublist(0, 1024));

        var requests = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          requests++;
          if (requests == 1 &&
              req.headers.value(HttpHeaders.rangeHeader) != null) {
            // Misbehaving server sends 206 starting at 0 instead of 1024.
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes 0-${payload.length - 1}/${payload.length}',
            );
            req.response.contentLength = payload.length;
            req.response.add(payload);
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.contentLength = payload.length;
          req.response.add(payload);
          await req.response.close();
        });

        final client = HttpClient();
        addTearDown(() => client.close(force: true));
        final downloader = HttpRangeDownloader(httpClient: client);
        final result = await downloader.download(
          uri: Uri.parse('http://127.0.0.1:${server.port}/track.mp3'),
          destinationPath: dest,
        );

        expect(requests, 2);
        expect(result.resumed, isFalse);
        expect(await File(dest).readAsBytes(), payload);
      },
    );

    test(
      'handles 416 Range Not Satisfiable by clearing stale .part and retrying full download',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('range_416_');
        addTearDown(() => tempDir.delete(recursive: true));
        final dest = '${tempDir.path}/track.mp3';
        await File('$dest.part').writeAsBytes(List<int>.filled(8192, 0xaa));

        var saw416 = false;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          if (req.headers.value(HttpHeaders.rangeHeader) != null) {
            saw416 = true;
            req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.contentLength = payload.length;
          req.response.add(payload);
          await req.response.close();
        });

        final client = HttpClient();
        addTearDown(() => client.close(force: true));
        final downloader = HttpRangeDownloader(httpClient: client);
        await downloader.download(
          uri: Uri.parse('http://127.0.0.1:${server.port}/track.mp3'),
          destinationPath: dest,
        );

        expect(saw416, isTrue);
        expect(await File(dest).readAsBytes(), payload);
      },
    );

    test(
      'detects remote ETag change via If-Range / validator check and avoids corrupting file',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('range_etag_');
        addTearDown(() => tempDir.delete(recursive: true));
        final dest = '${tempDir.path}/track.mp3';
        final newPayload = Uint8List.fromList(
          List<int>.generate(4096, (i) => (i * 13 + 3) & 0xff),
        );
        await File('$dest.part').writeAsBytes(payload.sublist(0, 1024));
        await File(
          '$dest.part.meta.json',
        ).writeAsString('{"etag":"\\"v1\\"","totalBytes":4096}');

        String? receivedIfRange;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          receivedIfRange ??= req.headers.value(HttpHeaders.ifRangeHeader);
          if (req.headers.value(HttpHeaders.rangeHeader) != null) {
            // Server returns 206 with new ETag "v2" (remote file changed).
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(HttpHeaders.etagHeader, '"v2"');
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes 1024-${newPayload.length - 1}/${newPayload.length}',
            );
            req.response.contentLength = newPayload.length - 1024;
            req.response.add(newPayload.sublist(1024));
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.etagHeader, '"v2"');
          req.response.contentLength = newPayload.length;
          req.response.add(newPayload);
          await req.response.close();
        });

        final client = HttpClient();
        addTearDown(() => client.close(force: true));
        final downloader = HttpRangeDownloader(httpClient: client);
        final result = await downloader.download(
          uri: Uri.parse('http://127.0.0.1:${server.port}/track.mp3'),
          destinationPath: dest,
        );

        expect(receivedIfRange, '"v1"');
        expect(result.resumed, isFalse);
        expect(await File(dest).readAsBytes(), newPayload);
      },
    );

    test(
      'preserves already-completed destination file when a subsequent download is truncated',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('range_protect_');
        addTearDown(() => tempDir.delete(recursive: true));
        final dest = '${tempDir.path}/existing.mp3';
        final originalGoodBytes = Uint8List.fromList(<int>[9, 8, 7, 6, 5, 4]);
        await File(dest).writeAsBytes(originalGoodBytes);

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          // Send raw HTTP headers claiming 4096 bytes, then drop TCP mid-stream.
          final socket = await req.response.detachSocket(writeHeaders: false);
          socket.write(
            'HTTP/1.1 200 OK\r\n'
            'Content-Length: 4096\r\n'
            'Connection: close\r\n\r\n',
          );
          socket.add(payload.sublist(0, 512));
          await socket.flush();
          socket.destroy();
        });

        final client = HttpClient();
        addTearDown(() => client.close(force: true));
        final downloader = HttpRangeDownloader(httpClient: client);

        await expectLater(
          () => downloader.download(
            uri: Uri.parse('http://127.0.0.1:${server.port}/existing.mp3'),
            destinationPath: dest,
            expectedBytes: 4096,
          ),
          throwsA(anything),
        );

        // Existing completed file must remain completely untouched.
        expect(await File(dest).readAsBytes(), originalGoodBytes);
      },
    );
  });

  group('FileUnifiedDownloadManager', () {
    test(
      'downloads, persists, deduplicates, recovers in-flight tasks on restart, and cleans stale partials',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('unified_dl_');
        addTearDown(() => tempDir.delete(recursive: true));
        final storeFile = File('${tempDir.path}/tasks.json');
        final downloadRoot = Directory('${tempDir.path}/downloads')
          ..createSync();

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          final range = req.headers.value(HttpHeaders.rangeHeader);
          if (range != null && range.startsWith('bytes=')) {
            final start = int.parse(range.substring(6).split('-').first);
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-${payload.length - 1}/${payload.length}',
            );
            req.response.contentLength = payload.length - start;
            req.response.add(payload.sublist(start));
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.contentLength = payload.length;
          req.response.add(payload);
          await req.response.close();
        });

        final manager = FileUnifiedDownloadManager(
          storeFileResolver: () async => storeFile,
          downloadRootResolver: () async => downloadRoot,
          maxConcurrentDownloads: 2,
        );
        addTearDown(manager.dispose);
        await manager.initialize();

        final dest1 = '${downloadRoot.path}/track1.mp3';
        final uri1 = Uri.parse('http://127.0.0.1:${server.port}/track1.mp3');
        final req1 = UnifiedDownloadRequest(
          resourceName: 'Track 1',
          sourceLabel: 'Internet Archive',
          sourceType: UnifiedDownloadSourceType.internetArchive,
          sourceUri: uri1,
          destinationPath: dest1,
          totalBytes: payload.length,
        );

        final task1 = await manager.enqueue(req1);
        // Duplicate enqueue returns same task without duplicating entry.
        final dup = await manager.enqueue(req1);
        expect(dup.id, task1.id);

        // Wait for completion.
        await _waitUntil(
          () => manager.tasks.any(
            (t) =>
                t.id == task1.id && t.status == UnifiedDownloadStatus.completed,
          ),
        );
        expect(await File(dest1).readAsBytes(), payload);

        // Pure BitTorrent task (without WebSeed) fails honestly with capability message.
        final btTask = await manager.enqueue(
          UnifiedDownloadRequest(
            resourceName: 'Noisy Bootleg',
            sourceLabel: 'Magnet URI',
            sourceType: UnifiedDownloadSourceType.magnet,
            destinationPath: '${downloadRoot.path}/bootleg',
            torrentInfoHash: '0123456789abcdef0123456789abcdef01234567',
          ),
        );
        await _waitUntil(
          () => manager.tasks.any(
            (t) =>
                t.id == btTask.id && t.status == UnifiedDownloadStatus.failed,
          ),
        );
        final failedBt = manager.tasks.firstWhere((t) => t.id == btTask.id);
        expect(failedBt.errorMessage, contains('libtorrent'));

        // Simulate restart recovery of an interrupted in-flight download.
        final interruptedDest = '${downloadRoot.path}/interrupted.mp3';
        await File(
          '$interruptedDest.part',
        ).writeAsBytes(payload.sublist(0, 1024));
        await storeFile.writeAsString(
          '[{"id":"dl_interrupted","dedupKey":"k_int","resourceName":"Interrupted",'
          '"sourceLabel":"HTTP","sourceType":"httpDirect",'
          '"sourceUri":"http://127.0.0.1:${server.port}/interrupted.mp3",'
          '"destinationPath":${_jsonEscape(interruptedDest)},'
          '"totalBytes":4096,"downloadedBytes":1024,"status":"downloading",'
          '"createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}]',
        );

        final recoveredManager = FileUnifiedDownloadManager(
          storeFileResolver: () async => storeFile,
          downloadRootResolver: () async => downloadRoot,
        );
        addTearDown(recoveredManager.dispose);
        await recoveredManager.initialize();

        expect(
          recoveredManager.tasks.single.status,
          UnifiedDownloadStatus.paused,
        );
        await recoveredManager.resume('dl_interrupted');
        await _waitUntil(
          () =>
              recoveredManager.tasks.single.status ==
              UnifiedDownloadStatus.completed,
        );
        expect(await File(interruptedDest).readAsBytes(), payload);

        // Stale .part cleanup works without deleting completed audio files.
        await File(
          '${downloadRoot.path}/orphan.mp3.part',
        ).writeAsBytes(const [1, 2]);
        final removed = await recoveredManager.cleanupStaleTempFiles();
        expect(removed, 1);
        expect(await File(interruptedDest).exists(), isTrue);
      },
    );
  });
}

String _jsonEscape(String raw) =>
    '"${raw.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
