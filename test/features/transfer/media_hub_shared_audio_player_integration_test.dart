import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/data/services/default_playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/data/services/remote_rebinding_playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/remote_playback_item_resolver.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/transfer/data/services/http_media_hub_client_service.dart';
import 'package:lyric_forge_ktv/features/transfer/data/services/http_media_hub_service.dart';
import 'package:lyric_forge_ktv/features/transfer/data/services/media_hub_rebinding_audio_player_service.dart';
import 'package:lyric_forge_ktv/features/transfer/data/services/media_hub_remote_playback_item_resolver.dart';
import 'package:lyric_forge_ktv/features/transfer/data/services/media_hub_tls_identity_store.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/media_hub_connection.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/shared_audio_track.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/services/media_hub_connection_store.dart';

/// End-to-end integration tests for Media Hub remote playback and local
/// playback sharing one [AudioPlayerService] (#223).
///
/// Wires the real production stack:
/// [HttpMediaHubService] -> [HttpMediaHubClientService] ->
/// [MediaHubRebindingAudioPlayerService] -> [MediaHubRemotePlaybackItemResolver]
/// -> [RemoteRebindingPlaybackSessionService] -> [DefaultPlaybackSessionService]
///
/// Covers:
/// 1. Local <-> Remote playback switching on a shared AudioPlayerService
///    (including proxy target invalidation and local stem switchSource).
/// 2. HTTP Range seek (206 Partial Content, HEAD, 416) through the loopback
///    TLS-pinned proxy with zero query-token leakage.
/// 3. Disconnect & reconnect across hub port/token rotation preserving queue
///    item identity and resume position.
/// 4. Mid-session hub shutdown (502 Bad Gateway on proxy, local playback still
///    healthy).
/// 5. Downloaded-cache offline fallback after hub shutdown.
void main() {
  group('Media Hub + local shared AudioPlayerService integration (#223)', () {
    late Directory tempDir;
    late File remoteSourceFile;
    late File localOriginalFile;
    late File localInstrumentalFile;
    late Uint8List remotePayload;
    late HttpMediaHubService hub;
    late HttpMediaHubClientService client;
    late _MemoryConnectionStore connectionStore;
    late _RecordingAudioPlayer rawPlayer;
    late MediaHubRebindingAudioPlayerService sharedPlayer;
    late DefaultPlaybackSessionService baseSession;
    late RemoteRebindingPlaybackSessionService session;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp(
        'elysium_shared_player_hub_',
      );
      remotePayload = Uint8List.fromList(
        List<int>.generate(32 * 1024, (i) => (i * 19 + 3) & 0xFF),
      );
      remoteSourceFile = File(
        '${tempDir.path}${Platform.pathSeparator}remote_track.flac',
      );
      await remoteSourceFile.writeAsBytes(remotePayload, flush: true);

      localOriginalFile = File(
        '${tempDir.path}${Platform.pathSeparator}local_orig.mp3',
      );
      localInstrumentalFile = File(
        '${tempDir.path}${Platform.pathSeparator}local_inst.mp3',
      );
      await localOriginalFile.writeAsBytes(const [10, 20, 30], flush: true);
      await localInstrumentalFile.writeAsBytes(const [40, 50, 60], flush: true);

      hub = HttpMediaHubService(
        tlsIdentityStore: MediaHubTlsIdentityStore(
          rootDirectory: Directory(
            '${tempDir.path}${Platform.pathSeparator}tls',
          ),
        ),
      );
      client = HttpMediaHubClientService();
      connectionStore = _MemoryConnectionStore();
      rawPlayer = _RecordingAudioPlayer();
      sharedPlayer = MediaHubRebindingAudioPlayerService(
        delegate: rawPlayer,
        client: client,
        connectionStore: connectionStore,
      );
      baseSession = DefaultPlaybackSessionService(sharedPlayer);
      final resolver = MediaHubRemotePlaybackItemResolver(
        client: client,
        connectionStore: connectionStore,
      );
      session = RemoteRebindingPlaybackSessionService(
        delegate: baseSession,
        resolver: resolver,
      );
    });

    tearDown(() async {
      await session.dispose();
      await sharedPlayer.dispose();
      await client.dispose();
      await hub.dispose();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    Future<MediaHubConnection> startHubAndConnect({
      HttpMediaHubService? targetHub,
    }) async {
      final activeHub = targetHub ?? hub;
      final hubSession = await activeHub.startSharing([
        SharedAudioTrack(
          id: 'track-1',
          title: 'Remote Symphony',
          artist: 'Desktop Artist',
          localPath: remoteSourceFile.path,
          format: 'flac',
          byteLength: remotePayload.length,
        ),
      ]);
      final conn = MediaHubConnection(
        host: InternetAddress.loopbackIPv4.address,
        port: hubSession.port,
        token: hubSession.token,
        tlsFingerprint: hubSession.tlsFingerprint,
      );
      await connectionStore.saveConnection(conn);
      await client.connectTo(conn);
      return conn;
    }

    PlaybackItem buildLocalProjectItem() {
      return PlaybackItem(
        id: 'local:proj-1',
        title: 'Local KTV Song',
        projectId: 'proj-1',
        audioAsset: AudioAsset(
          originalPath: localOriginalFile.path,
          instrumentalPath: localInstrumentalFile.path,
          format: 'mp3',
          duration: const Duration(minutes: 3),
        ),
      );
    }

    PlaybackItem buildRemoteItem(Uri streamUri) {
      return PlaybackItem(
        id: 'remote:desktop:track-1',
        title: 'Remote Symphony',
        artist: 'Desktop Artist',
        streamUri: streamUri,
        audioAsset: AudioAsset(
          originalPath: streamUri.toString(),
          format: 'flac',
          duration: const Duration(minutes: 4),
          metadata: const {
            'transferSource': 'media-hub-stream',
            'remoteTrackId': 'track-1',
          },
        ),
      );
    }

    test(
      'shares one AudioPlayerService cleanly across local project, remote stream, and back to local',
      () async {
        final conn = await startHubAndConnect();
        final localItem = buildLocalProjectItem();
        final remoteItem = buildRemoteItem(
          conn.resolve('/v1/tracks/track-1/audio'),
        );

        await session.setQueue([localItem, remoteItem], startIndex: 0);
        expect(rawPlayer.loadProjectCalls, 1);
        expect(rawPlayer.loadUriCalls, 0);

        // Local stem switching works on the shared player.
        await sharedPlayer.switchSource(AudioSourceType.original);
        expect(rawPlayer.currentState.currentSource, AudioSourceType.original);

        // Switch to remote track via skipNext -> loopback proxy is loaded.
        await session.skipNext();
        expect(rawPlayer.loadUriCalls, 1);
        final proxyUri = rawPlayer.lastLoadedUri!;
        expect(proxyUri.host, InternetAddress.loopbackIPv4.address);
        expect(proxyUri.queryParameters.containsKey('token'), isFalse);

        // Verify loopback proxy serves real bytes from HttpMediaHubService.
        final bytes = await _httpGetBytes(proxyUri);
        expect(bytes.statusCode, HttpStatus.ok);
        expect(bytes.body, remotePayload);

        // Switch back to local project -> old loopback proxy target is cleared (404).
        await session.playAt(0);
        expect(rawPlayer.loadProjectCalls, 2);

        final staleProxyRes = await _httpGetBytes(proxyUri);
        expect(
          staleProxyRes.statusCode,
          HttpStatus.notFound,
          reason:
              'switching back to local audio must invalidate prior proxy target',
        );

        await sharedPlayer.switchSource(AudioSourceType.instrumental);
        expect(
          rawPlayer.currentState.currentSource,
          AudioSourceType.instrumental,
        );
      },
    );

    test(
      'preserves HTTP 206 Range seek, HEAD, and 416 boundary through loopback TLS proxy',
      () async {
        final conn = await startHubAndConnect();
        final remoteItem = buildRemoteItem(
          conn.resolve('/v1/tracks/track-1/audio?token=should-be-stripped'),
        );

        await session.playItem(remoteItem);
        final proxyUri = rawPlayer.lastLoadedUri!;
        expect(proxyUri.queryParameters.containsKey('token'), isFalse);

        // HEAD returns content-length and accept-ranges without body.
        final headRes = await _httpRequest('HEAD', proxyUri);
        expect(headRes.statusCode, HttpStatus.ok);
        expect(headRes.acceptRanges, 'bytes');
        expect(headRes.body, isEmpty);

        // 206 Partial Content byte-range seek
        final rangeRes = await _httpGetBytes(
          proxyUri,
          range: 'bytes=4096-12287',
        );
        expect(rangeRes.statusCode, HttpStatus.partialContent);
        expect(
          rangeRes.contentRange,
          'bytes 4096-12287/${remotePayload.length}',
        );
        expect(rangeRes.body, remotePayload.sublist(4096, 12288));

        // 416 out-of-bounds Range seek
        final oobRes = await _httpGetBytes(
          proxyUri,
          range: 'bytes=${remotePayload.length + 500}-',
        );
        expect(oobRes.statusCode, HttpStatus.requestedRangeNotSatisfiable);
      },
    );

    test(
      'handles disconnect cleanly and rebinds on reconnect after port/token rotation',
      () async {
        final conn1 = await startHubAndConnect();
        final remoteItem = buildRemoteItem(
          conn1.resolve('/v1/tracks/track-1/audio'),
        );

        await session.playItem(remoteItem);
        await session.seek(const Duration(seconds: 37));
        await session.togglePlayPause(); // Pause at 00:37
        expect(rawPlayer.currentState.isPlaying, isFalse);

        // Simulate disconnect: stop hub and clear active client connection.
        await hub.stopSharing();
        await client.disconnect();

        // Attempting to resume while hub is offline must fail cleanly without
        // corrupting the queue or starting playback.
        await expectLater(
          session.togglePlayPause(),
          throwsA(isA<RemotePlaybackResolutionException>()),
        );
        expect(session.currentState.currentItem?.id, remoteItem.id);
        expect(rawPlayer.currentState.isPlaying, isFalse);

        // Hub restarts with a fresh pairing token; connection store updates.
        final hub2 = HttpMediaHubService(
          tlsIdentityStore: MediaHubTlsIdentityStore(
            rootDirectory: Directory(
              '${tempDir.path}${Platform.pathSeparator}tls',
            ),
          ),
        );
        addTearDown(hub2.dispose);
        final conn2 = await startHubAndConnect(targetHub: hub2);
        expect(conn2.token, isNot(conn1.token));

        // Resume triggers rebinding to conn2 and resumes cleanly at 00:37.
        await session.togglePlayPause();
        expect(session.currentState.currentItem?.id, remoteItem.id);
        expect(session.currentState.currentItem?.streamUri?.port, conn2.port);
        expect(rawPlayer.currentState.position, const Duration(seconds: 37));
        expect(rawPlayer.currentState.isPlaying, isTrue);

        // Loopback proxy seamlessly uses the rotated token from conn2 (not 401).
        final res = await _httpGetBytes(
          rawPlayer.lastLoadedUri!,
          range: 'bytes=0-1023',
        );
        expect(res.statusCode, HttpStatus.partialContent);
        expect(res.body, remotePayload.sublist(0, 1024));
      },
    );

    test(
      'returns 502 Bad Gateway when hub stops mid-stream and keeps local playback working',
      () async {
        final conn = await startHubAndConnect();
        final remoteItem = buildRemoteItem(
          conn.resolve('/v1/tracks/track-1/audio'),
        );
        final localItem = buildLocalProjectItem();

        await session.setQueue([remoteItem, localItem], startIndex: 0);
        final proxyUri = rawPlayer.lastLoadedUri!;

        // Stop hub while proxy target is still active.
        await hub.stopSharing();

        final stoppedRes = await _httpGetBytes(proxyUri);
        expect(stoppedRes.statusCode, HttpStatus.badGateway);

        // Shared AudioPlayerService can still play local tracks immediately.
        await session.playAt(1);
        expect(session.currentState.currentItem?.id, localItem.id);
        expect(rawPlayer.loadProjectCalls, 1);
        expect(rawPlayer.currentState.isPlaying, isTrue);
      },
    );

    test(
      'falls back to downloaded local cache cleanly after Media Hub shuts down',
      () async {
        await startHubAndConnect();
        final tracks = await client.fetchTracks();
        expect(tracks, hasLength(1));

        final cachedPath =
            '${tempDir.path}${Platform.pathSeparator}downloaded_track_1.flac';
        await client.downloadTrack(
          track: tracks.single,
          destinationPath: cachedPath,
        );
        expect(await File(cachedPath).readAsBytes(), remotePayload);

        // Completely stop the hub and disconnect the client.
        await hub.stopSharing();
        await client.disconnect();
        await connectionStore.clear();

        // Playing the downloaded local cache on the same shared AudioPlayerService
        // works completely offline.
        final offlineItem = PlaybackItem(
          id: 'local:downloaded:track-1',
          title: tracks.single.title,
          artist: tracks.single.artist,
          audioAsset: AudioAsset(
            originalPath: cachedPath,
            format: tracks.single.format,
            duration: const Duration(minutes: 4),
          ),
        );
        await session.playItem(offlineItem);

        expect(rawPlayer.loadProjectCalls, 1);
        expect(rawPlayer.lastLoadedAsset?.originalPath, cachedPath);
        expect(rawPlayer.currentState.isPlaying, isTrue);
        expect(await File(cachedPath).readAsBytes(), remotePayload);
      },
    );
  });
}

class _HttpResult {
  final int statusCode;
  final Uint8List body;
  final String? contentRange;
  final String? acceptRanges;

  const _HttpResult({
    required this.statusCode,
    required this.body,
    this.contentRange,
    this.acceptRanges,
  });
}

Future<_HttpResult> _httpGetBytes(Uri uri, {String? range}) =>
    _httpRequest('GET', uri, range: range);

Future<_HttpResult> _httpRequest(
  String method,
  Uri uri, {
  String? range,
}) async {
  final http = HttpClient();
  try {
    final req = await http.openUrl(method, uri);
    if (range != null) {
      req.headers.set(HttpHeaders.rangeHeader, range);
    }
    final res = await req.close();
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res) {
      builder.add(chunk);
    }
    return _HttpResult(
      statusCode: res.statusCode,
      body: builder.toBytes(),
      contentRange: res.headers.value(HttpHeaders.contentRangeHeader),
      acceptRanges: res.headers.value(HttpHeaders.acceptRangesHeader),
    );
  } finally {
    http.close(force: true);
  }
}

class _MemoryConnectionStore implements MediaHubConnectionStore {
  MediaHubConnection? _value;

  @override
  Future<MediaHubConnection?> loadLastConnection() async => _value;

  @override
  Future<void> saveConnection(MediaHubConnection connection) async {
    _value = connection;
  }

  @override
  Future<void> clear() async {
    _value = null;
  }
}

class _RecordingAudioPlayer implements AudioPlayerService {
  final _stateController = StreamController<PlaybackState>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();

  PlaybackState _state = const PlaybackState.idle();
  int loadProjectCalls = 0;
  int loadUriCalls = 0;
  AudioAsset? lastLoadedAsset;
  Uri? lastLoadedUri;
  final List<Duration> seeks = [];

  @override
  PlaybackState get currentState => _state;

  @override
  Stream<PlaybackState> get stateStream => _stateController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration?> get durationStream => _durationController.stream;

  void _emit(PlaybackState next) {
    _state = next;
    _stateController.add(_state);
  }

  @override
  Future<void> loadProjectAudio({
    required AudioAsset audioAsset,
    AudioSourceType preferredSource = AudioSourceType.instrumental,
  }) async {
    loadProjectCalls++;
    lastLoadedAsset = audioAsset;
    _emit(
      PlaybackState(
        isPlaying: false,
        isBuffering: false,
        isCompleted: false,
        isLoading: false,
        position: Duration.zero,
        duration: audioAsset.duration ?? const Duration(minutes: 3),
        bufferedPosition: Duration.zero,
        speed: _state.speed,
        volume: _state.volume,
        currentSource: preferredSource,
      ),
    );
  }

  @override
  Future<void> loadAudioUri({
    required Uri uri,
    AudioSourceType source = AudioSourceType.original,
  }) async {
    loadUriCalls++;
    lastLoadedUri = uri;
    _emit(
      PlaybackState(
        isPlaying: false,
        isBuffering: false,
        isCompleted: false,
        isLoading: false,
        position: Duration.zero,
        duration: const Duration(minutes: 4),
        bufferedPosition: Duration.zero,
        speed: _state.speed,
        volume: _state.volume,
        currentSource: source,
      ),
    );
  }

  @override
  Future<void> play() async {
    _emit(_state.copyWith(isPlaying: true, isCompleted: false));
  }

  @override
  Future<void> pause() async {
    _emit(_state.copyWith(isPlaying: false));
  }

  @override
  Future<void> stop() async {
    _emit(const PlaybackState.idle());
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    _emit(_state.copyWith(position: position, isCompleted: false));
    _positionController.add(position);
  }

  @override
  Future<void> switchSource(AudioSourceType source) async {
    _emit(_state.copyWith(currentSource: source));
  }

  @override
  Future<void> setSpeed(double speed) async {
    _emit(_state.copyWith(speed: speed));
  }

  @override
  Future<void> setVolume(double volume) async {
    _emit(_state.copyWith(volume: volume));
  }

  @override
  Future<void> dispose() async {
    await _stateController.close();
    await _positionController.close();
    await _durationController.close();
  }
}
