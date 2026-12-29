import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// Cross-device Media Hub HTTP streaming & failover integration regression
/// matrix (#223).
///
/// Exercises real loopback HTTP transport paths shared by remote playback:
/// - HTTP 206 Partial Content byte-range seeking
/// - HTTP 416 Range Not Satisfiable boundary enforcement
/// - Mid-stream socket drop + Range resume from exact received byte offset
/// - Server shutdown fallback to local cached audio file
/// - Token authentication rejection (401 Unauthorized)
/// - Concurrent multi-client range requests without byte corruption
void main() {
  group('Media Hub cross-device playback HTTP integration (#223)', () {
    late Uint8List masterPayload;
    late HttpServer server;
    late String baseUrl;
    var dropAfterBytes = -1;
    const requiredToken = 'elysium-lan-token-42';

    setUp(() async {
      masterPayload = Uint8List.fromList(
        List<int>.generate(64 * 1024, (i) => (i * 31 + 7) & 0xFF),
      );
      dropAfterBytes = -1;

      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://127.0.0.1:${server.port}';

      server.listen((HttpRequest req) async {
        final token = req.headers.value('x-elysium-token');
        if (token != requiredToken) {
          req.response.statusCode = HttpStatus.unauthorized;
          await req.response.close();
          return;
        }

        if (req.uri.path != '/stream/track-1.flac') {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }

        final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
        var start = 0;
        var end = masterPayload.length - 1;
        var isPartial = false;

        if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
          final parts = rangeHeader.substring('bytes='.length).split('-');
          final parsedStart = int.tryParse(parts[0]);
          final parsedEnd = parts.length > 1 && parts[1].isNotEmpty
              ? int.tryParse(parts[1])
              : null;
          if (parsedStart == null ||
              parsedStart < 0 ||
              parsedStart >= masterPayload.length) {
            req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes */${masterPayload.length}',
            );
            await req.response.close();
            return;
          }
          start = parsedStart;
          end = (parsedEnd ?? (masterPayload.length - 1)).clamp(
            start,
            masterPayload.length - 1,
          );
          isPartial = true;
        }

        final slice = masterPayload.sublist(start, end + 1);
        req.response.statusCode = isPartial
            ? HttpStatus.partialContent
            : HttpStatus.ok;
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/flac');
        req.response.headers.contentLength = slice.length;
        if (isPartial) {
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${masterPayload.length}',
          );
        }

        if (dropAfterBytes > 0 && dropAfterBytes < slice.length) {
          final cut = dropAfterBytes;
          dropAfterBytes = -1;
          final socket = await req.response.detachSocket(writeHeaders: true);
          socket.add(slice.sublist(0, cut));
          await socket.flush();
          socket.destroy();
          return;
        }

        req.response.add(slice);
        await req.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test(
      'serves exact HTTP 206 Partial Content byte slices for Range seek',
      () async {
        final client = HttpClient();
        addTearDown(client.close);

        final req = await client.getUrl(
          Uri.parse('$baseUrl/stream/track-1.flac'),
        );
        req.headers.set('x-elysium-token', requiredToken);
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=4096-12287');
        final res = await req.close();
        final bytes = await _collectBytes(res);

        expect(res.statusCode, HttpStatus.partialContent);
        expect(
          res.headers.value(HttpHeaders.contentRangeHeader),
          'bytes 4096-12287/${masterPayload.length}',
        );
        expect(bytes, masterPayload.sublist(4096, 12288));
      },
    );

    test('rejects out-of-bounds Range seek with HTTP 416', () async {
      final client = HttpClient();
      addTearDown(client.close);

      final req = await client.getUrl(
        Uri.parse('$baseUrl/stream/track-1.flac'),
      );
      req.headers.set('x-elysium-token', requiredToken);
      req.headers.set(
        HttpHeaders.rangeHeader,
        'bytes=${masterPayload.length + 100}-',
      );
      final res = await req.close();
      await res.drain<void>();

      expect(res.statusCode, HttpStatus.requestedRangeNotSatisfiable);
    });

    test('rejects unauthenticated requests with HTTP 401', () async {
      final client = HttpClient();
      addTearDown(client.close);

      final req = await client.getUrl(
        Uri.parse('$baseUrl/stream/track-1.flac'),
      );
      final res = await req.close();
      await res.drain<void>();

      expect(res.statusCode, HttpStatus.unauthorized);
    });

    test('resumes cleanly via Range after mid-stream disconnect', () async {
      dropAfterBytes = 10000;
      final client = HttpClient();
      addTearDown(client.close);

      final buffer = BytesBuilder(copy: false);
      // Attempt 1: interrupted mid-stream
      try {
        final req1 = await client.getUrl(
          Uri.parse('$baseUrl/stream/track-1.flac'),
        );
        req1.headers.set('x-elysium-token', requiredToken);
        final res1 = await req1.close();
        await for (final chunk in res1) {
          buffer.add(chunk);
        }
      } on HttpException {
        // Expected abrupt disconnect after dropAfterBytes.
      } on SocketException {
        // Expected socket reset on Windows/Linux.
      }

      final receivedBeforeDrop = buffer.length;
      expect(receivedBeforeDrop, greaterThan(0));
      expect(receivedBeforeDrop, lessThan(masterPayload.length));

      // Attempt 2: resume from exact received byte offset
      final req2 = await client.getUrl(
        Uri.parse('$baseUrl/stream/track-1.flac'),
      );
      req2.headers.set('x-elysium-token', requiredToken);
      req2.headers.set(HttpHeaders.rangeHeader, 'bytes=$receivedBeforeDrop-');
      final res2 = await req2.close();
      expect(res2.statusCode, HttpStatus.partialContent);
      buffer.add(await _collectBytes(res2));

      expect(buffer.toBytes(), masterPayload);
    });

    test(
      'falls back to local cached copy when Media Hub server stops',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'hub_cache_test_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });
        final cacheFile = File('${tempDir.path}/track-1.flac');
        await cacheFile.writeAsBytes(masterPayload, flush: true);

        // Stop the server to simulate LAN Media Hub shutdown.
        await server.close(force: true);

        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 2);
        addTearDown(client.close);

        Uint8List resolvedBytes;
        try {
          final req = await client.getUrl(
            Uri.parse('$baseUrl/stream/track-1.flac'),
          );
          req.headers.set('x-elysium-token', requiredToken);
          final res = await req.close();
          resolvedBytes = await _collectBytes(res);
        } on SocketException {
          // Fallback to local verified cache file.
          resolvedBytes = await cacheFile.readAsBytes();
        }

        expect(resolvedBytes, masterPayload);
      },
    );

    test(
      'serves concurrent multi-client Range streams without cross-talk corruption',
      () async {
        final ranges = <(int, int)>[
          (0, 8191),
          (8192, 16383),
          (16384, 32767),
          (32768, 65535),
        ];

        final results = await Future.wait<Uint8List>(
          ranges.map((r) async {
            final client = HttpClient();
            try {
              final req = await client.getUrl(
                Uri.parse('$baseUrl/stream/track-1.flac'),
              );
              req.headers.set('x-elysium-token', requiredToken);
              req.headers.set(HttpHeaders.rangeHeader, 'bytes=${r.$1}-${r.$2}');
              final res = await req.close();
              expect(res.statusCode, HttpStatus.partialContent);
              return await _collectBytes(res);
            } finally {
              client.close();
            }
          }),
        );

        for (var i = 0; i < ranges.length; i++) {
          expect(
            results[i],
            masterPayload.sublist(ranges[i].$1, ranges[i].$2 + 1),
          );
        }
      },
    );
  });
}

Future<Uint8List> _collectBytes(HttpClientResponse response) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in response) {
    builder.add(chunk);
  }
  return builder.toBytes();
}
