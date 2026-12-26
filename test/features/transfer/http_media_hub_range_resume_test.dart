import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/transfer/data/services/http_media_hub_client_service.dart';
import 'package:lyric_forge_ktv/features/transfer/data/services/http_media_hub_service.dart';
import 'package:lyric_forge_ktv/features/transfer/data/services/media_hub_tls_identity_store.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/media_hub_connection.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/remote_audio_track.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/shared_audio_track.dart';

void main() {
  group('HttpMediaHubClientService Range resume (end-to-end TLS)', () {
    late Directory tempDir;
    late HttpMediaHubService hub;
    final payload = List<int>.generate(16 * 1024, (i) => (i * 17 + 5) & 0xff);

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('elysium-range-test-');
      hub = HttpMediaHubService(
        incomingDirectory: tempDir,
        tlsIdentityStore: MediaHubTlsIdentityStore(
          rootDirectory: Directory(
            '${tempDir.path}${Platform.pathSeparator}tls',
          ),
        ),
      );
    });

    tearDown(() async {
      await hub.stopSharing();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('resumes an existing .part file via HTTP 206 Range header', () async {
      final sourceFile = File(
        '${tempDir.path}${Platform.pathSeparator}source_noise.mp3',
      );
      await sourceFile.writeAsBytes(payload);

      final session = await hub.startSharing([
        SharedAudioTrack(
          id: 't1',
          title: 'Noise Study',
          localPath: sourceFile.path,
          format: 'mp3',
          byteLength: payload.length,
        ),
      ]);

      final client = HttpMediaHubClientService();
      addTearDown(client.dispose);
      await client.connectTo(
        MediaHubConnection(
          host: InternetAddress.loopbackIPv4.address,
          port: session.port,
          token: session.token,
          tlsFingerprint: session.tlsFingerprint,
          transport: MediaHubTransport.lan,
        ),
      );

      final tracks = await client.fetchTracks();
      expect(tracks, hasLength(1));

      final destPath = '${tempDir.path}${Platform.pathSeparator}downloaded.mp3';
      final partFile = File('$destPath.part');
      await partFile.writeAsBytes(payload.sublist(0, 4096));

      var sawInitialResumeProgress = false;
      var lastTransferred = 0;
      int? lastTotal;
      await client.downloadTrack(
        track: tracks.single,
        destinationPath: destPath,
        onProgress: (transferred, total) {
          if (transferred >= 4096) sawInitialResumeProgress = true;
          lastTransferred = transferred;
          lastTotal = total;
        },
      );

      expect(sawInitialResumeProgress, isTrue);
      expect(await File(destPath).readAsBytes(), payload);
      expect(await partFile.exists(), isFalse);
      expect(lastTransferred, payload.length);
      expect(lastTotal, payload.length);
    });

    test(
      'recovers cleanly when .part is oversized (HTTP 416 fallback)',
      () async {
        final sourceFile = File(
          '${tempDir.path}${Platform.pathSeparator}source_jazz.mp3',
        );
        await sourceFile.writeAsBytes(payload);

        final session = await hub.startSharing([
          SharedAudioTrack(
            id: 't2',
            title: 'Free Jazz Live',
            localPath: sourceFile.path,
            format: 'mp3',
            byteLength: payload.length,
          ),
        ]);

        final client = HttpMediaHubClientService();
        addTearDown(client.dispose);
        await client.connectTo(
          MediaHubConnection(
            host: InternetAddress.loopbackIPv4.address,
            port: session.port,
            token: session.token,
            tlsFingerprint: session.tlsFingerprint,
            transport: MediaHubTransport.lan,
          ),
        );

        final tracks = await client.fetchTracks();
        final unknownLenTrack = RemoteAudioTrack(
          id: tracks.single.id,
          title: tracks.single.title,
          format: tracks.single.format,
          byteLength: 0,
          streamPath: tracks.single.streamPath,
          downloadPath: tracks.single.downloadPath,
        );

        final destPath = '${tempDir.path}${Platform.pathSeparator}jazz.mp3';
        final partFile = File('$destPath.part');
        await partFile.writeAsBytes(List<int>.filled(payload.length + 128, 7));

        await client.downloadTrack(
          track: unknownLenTrack,
          destinationPath: destPath,
        );

        expect(await File(destPath).readAsBytes(), payload);
        expect(await partFile.exists(), isFalse);
      },
    );
  });
}
