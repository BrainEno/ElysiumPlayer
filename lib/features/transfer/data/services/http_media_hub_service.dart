import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:uuid/uuid.dart';

import '../../domain/models/media_hub_session.dart';
import '../../domain/models/shared_audio_track.dart';
import '../../domain/models/shared_project_package.dart';
import '../../domain/models/shared_project_summary.dart';
import '../../domain/services/media_hub_service.dart';
import '../../domain/services/media_share_catalog.dart';
import '../../domain/services/project_share_catalog.dart';
import '../../../../core/diagnostics/app_logger.dart';
import 'http_media_hub_disk_space_probe.dart';
import 'http_media_hub_incoming_upload_handler.dart';
import 'http_media_hub_media_responder.dart';
import 'media_hub_discovery_auth.dart';
import 'media_hub_tls_identity_store.dart';

export 'http_media_hub_disk_space_probe.dart'
    show mediaHubWindowsDiskSpaceProbeScript;
export 'http_media_hub_incoming_upload_handler.dart'
    show IncomingDiskSpaceProbe, IncomingMediaCallback;

class HttpMediaHubService implements MediaHubService {
  static const String _logTag = 'transfer.hub';

  static const int preferredPort = 48517;
  static const Duration defaultPairingCodePeriod = Duration(
    seconds: mediaHubTotpPeriodSeconds,
  );
  static const Duration defaultPairingLockoutDuration = Duration(seconds: 60);
  static const int maxPairingFailuresPerIp = 5;
  static const int maxPairingFailuresGlobal = 10;
  static const int defaultMaxIncomingAudioBytes = 2 * 1024 * 1024 * 1024;
  static const Duration defaultIncomingUploadIdleTimeout = Duration(
    seconds: 30,
  );
  static const Duration defaultIncomingUploadTotalTimeout = Duration(
    minutes: 45,
  );
  static const int defaultMinimumFreeSpaceBytes = 256 * 1024 * 1024;

  /// How long a rejected upload's remaining body is read and discarded after
  /// the error response was sent. Closing a TLS connection while request bytes
  /// are still unread makes the kernel reset it, and a reset can destroy a
  /// response the client had not yet read; draining briefly lets the client
  /// see why its upload was refused (#441).
  static const Duration defaultIncomingRejectionDrainGrace = Duration(
    seconds: 1,
  );

  final Uuid _uuid;
  final MediaHubTlsIdentityStore _tlsIdentityStore;
  final Directory? incomingDirectory;
  final IncomingMediaCallback? onIncomingFile;

  /// KTV projects the session can transfer (Slice F of the Media Hub plan).
  /// Read live per request; null keeps the projects endpoints absent.
  final ProjectShareCatalog? projectCatalog;

  /// Optional live library catalog. When provided, `GET /v1/tracks` and
  /// `GET /v1/health` re-read newly added desktop library songs without
  /// stopping the session or invalidating the pairing token.
  final MediaShareCatalog? shareCatalog;
  Future<void>? _activeCatalogRefresh;
  final int maxIncomingAudioBytes;
  final Duration incomingUploadIdleTimeout;
  final Duration incomingUploadTotalTimeout;
  final Duration incomingRejectionDrainGrace;
  final int minimumFreeSpaceBytes;
  final IncomingDiskSpaceProbe _diskSpaceProbe;
  late final HttpMediaHubIncomingUploadHandler _incomingUploadHandler =
      HttpMediaHubIncomingUploadHandler(
        logTag: _logTag,
        uuid: _uuid,
        incomingDirectory: incomingDirectory,
        onIncomingFile: onIncomingFile,
        maxIncomingAudioBytes: maxIncomingAudioBytes,
        incomingUploadIdleTimeout: incomingUploadIdleTimeout,
        incomingUploadTotalTimeout: incomingUploadTotalTimeout,
        incomingRejectionDrainGrace: incomingRejectionDrainGrace,
        minimumFreeSpaceBytes: minimumFreeSpaceBytes,
        diskSpaceProbe: _diskSpaceProbe,
        writeJson: _writeJson,
      );
  late final HttpMediaHubMediaResponder _mediaResponder =
      HttpMediaHubMediaResponder(writeJson: _writeJson);
  final StreamController<MediaHubState> _stateController =
      StreamController<MediaHubState>.broadcast();

  final List<HttpServer> _servers = <HttpServer>[];
  // Start/stop requests run one at a time so overlapping calls cannot both
  // bind servers or both attach listeners to the same server.
  Future<void> _lifecycleQueue = Future<void>.value();
  Map<String, SharedAudioTrack> _tracks = const {};
  MediaHubState _state = const MediaHubState.stopped();

  final Random _secureRandom = Random.secure();
  List<int>? _pairingTotpSecret;
  String? _pairingCode;
  DateTime? _pairingCodeExpiresAt;
  Timer? _pairingTotpTimer;
  final Map<String, int> _pairingFailuresByIp = <String, int>{};
  final Map<String, DateTime> _pairingLockedUntilByIp = <String, DateTime>{};
  int _pairingFailuresGlobal = 0;
  String? _discoveryDeviceId;
  String? _discoveryKey;

  /// Attaches the stable discovery identity so `POST /v1/pair` returns the
  /// same LAN auto-reconnect credentials as the QR code.
  void attachDiscoveryIdentity({
    required String deviceId,
    required String discoveryKey,
  }) {
    _discoveryDeviceId = deviceId.trim().isNotEmpty ? deviceId.trim() : null;
    _discoveryKey = discoveryKey.trim().isNotEmpty ? discoveryKey.trim() : null;
  }

  /// Generates a fresh 32-byte CSPRNG TOTP secret and computes the current
  /// 30-second pairing code. Clears brute-force counters.
  void _resetPairingCode() {
    _pairingTotpSecret = List<int>.generate(
      32,
      (_) => _secureRandom.nextInt(256),
      growable: false,
    );
    _refreshTotpWindow();
    _pairingFailuresByIp.clear();
    _pairingLockedUntilByIp.clear();
    _pairingFailuresGlobal = 0;
  }

  /// Recomputes the current 6-digit TOTP code and window expiration.
  /// Returns true when the code or window rotated.
  bool _refreshTotpWindow() {
    final secret = _pairingTotpSecret;
    if (secret == null) return false;
    final now = DateTime.now();
    final nextCode = mediaHubTotpCode(secret: secret, at: now);
    final nextExpires = mediaHubTotpWindowEnd(at: now);
    final changed =
        nextCode != _pairingCode || nextExpires != _pairingCodeExpiresAt;
    _pairingCode = nextCode;
    _pairingCodeExpiresAt = nextExpires;
    return changed;
  }

  void _startPairingTotpTimer() {
    _pairingTotpTimer?.cancel();
    _pairingTotpTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final current = _state.session;
      if (!_state.isRunning || current == null || _pairingTotpSecret == null) {
        return;
      }
      if (!_refreshTotpWindow()) return;
      final updated = MediaHubSession(
        host: current.host,
        port: current.port,
        token: current.token,
        startedAt: current.startedAt,
        trackCount: current.trackCount,
        endpoints: current.endpoints,
        tlsFingerprint: current.tlsFingerprint,
        deviceId: current.deviceId ?? _discoveryDeviceId,
        discoveryKey: current.discoveryKey ?? _discoveryKey,
        pairingCode: _pairingCode,
        pairingCodeExpiresAt: _pairingCodeExpiresAt,
      );
      _emit(MediaHubState(status: MediaHubStatus.running, session: updated));
    });
  }

  void _stopPairingTotpTimer() {
    _pairingTotpTimer?.cancel();
    _pairingTotpTimer = null;
  }

  HttpMediaHubService({
    Uuid? uuid,
    MediaHubTlsIdentityStore? tlsIdentityStore,
    this.incomingDirectory,
    this.onIncomingFile,
    this.projectCatalog,
    this.shareCatalog,
    this.maxIncomingAudioBytes = defaultMaxIncomingAudioBytes,
    this.incomingUploadIdleTimeout = defaultIncomingUploadIdleTimeout,
    this.incomingUploadTotalTimeout = defaultIncomingUploadTotalTimeout,
    this.incomingRejectionDrainGrace = defaultIncomingRejectionDrainGrace,
    this.minimumFreeSpaceBytes = defaultMinimumFreeSpaceBytes,
    IncomingDiskSpaceProbe? diskSpaceProbe,
  }) : _uuid = uuid ?? const Uuid(),
       _tlsIdentityStore = tlsIdentityStore ?? MediaHubTlsIdentityStore(),
       _diskSpaceProbe = diskSpaceProbe ?? probeAvailableDiskSpaceBytes {
    if (maxIncomingAudioBytes <= 0) {
      throw ArgumentError.value(
        maxIncomingAudioBytes,
        'maxIncomingAudioBytes',
        'Must be greater than zero.',
      );
    }
    if (incomingUploadIdleTimeout <= Duration.zero ||
        incomingUploadTotalTimeout <= Duration.zero) {
      throw ArgumentError('Upload timeouts must be greater than zero.');
    }
    if (incomingRejectionDrainGrace < Duration.zero) {
      throw ArgumentError.value(
        incomingRejectionDrainGrace,
        'incomingRejectionDrainGrace',
        'Must not be negative.',
      );
    }
    if (minimumFreeSpaceBytes < 0) {
      throw ArgumentError.value(
        minimumFreeSpaceBytes,
        'minimumFreeSpaceBytes',
        'Must not be negative.',
      );
    }
  }

  @override
  Stream<MediaHubState> get stateStream => _stateController.stream;

  @override
  MediaHubState get currentState => _state;

  @override
  MediaHubSession? get currentSession => _state.session;

  @override
  bool get isRunning => _servers.isNotEmpty && _state.isRunning;

  @override
  Future<MediaHubSession> startSharing(List<SharedAudioTrack> tracks) {
    return _serialized(() => _startSharingLocked(tracks));
  }

  Future<T> _serialized<T>(Future<T> Function() action) {
    final run = _lifecycleQueue.then((_) => action());
    _lifecycleQueue = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  Future<MediaHubSession> _startSharingLocked(
    List<SharedAudioTrack> tracks,
  ) async {
    await _stopSharingLocked();
    _emit(const MediaHubState(status: MediaHubStatus.starting));

    try {
      final validated = await _validateTracks(tracks);

      final tlsIdentity = await _tlsIdentityStore.loadOrCreate();
      final bound = await _bindServers(tlsIdentity);
      _servers.addAll(bound.servers);
      final endpoints = bound.endpoints;
      final preferredEndpoint = endpoints.first;
      _resetPairingCode();
      final session = MediaHubSession(
        host: preferredEndpoint.host,
        port: preferredEndpoint.port,
        token: _uuid.v4().replaceAll('-', ''),
        startedAt: DateTime.now(),
        trackCount: validated.length,
        endpoints: endpoints,
        tlsFingerprint: tlsIdentity.fingerprint,
        deviceId: _discoveryDeviceId,
        discoveryKey: _discoveryKey,
        pairingCode: _pairingCode,
        pairingCodeExpiresAt: _pairingCodeExpiresAt,
      );

      _tracks = Map.unmodifiable(validated);
      _startPairingTotpTimer();
      _emit(MediaHubState(status: MediaHubStatus.running, session: session));

      for (final server in _servers) {
        server.listen((request) {
          unawaited(_handleRequest(request, session));
        });
      }

      return session;
    } catch (error) {
      await Future.wait(_servers.map((server) => server.close(force: true)));
      _servers.clear();
      _tracks = const {};
      _emit(
        MediaHubState(status: MediaHubStatus.failed, error: error.toString()),
      );
      rethrow;
    }
  }

  @override
  Future<void> stopSharing() => _serialized(_stopSharingLocked);

  Future<void> _stopSharingLocked() async {
    final servers = List<HttpServer>.from(_servers);
    _servers.clear();
    _tracks = const {};
    _stopPairingTotpTimer();
    _pairingTotpSecret = null;
    _pairingCode = null;
    _pairingCodeExpiresAt = null;
    _pairingFailuresByIp.clear();
    _pairingLockedUntilByIp.clear();
    _pairingFailuresGlobal = 0;
    await Future.wait(servers.map((server) => server.close(force: true)));
    _emit(const MediaHubState.stopped());
  }

  Future<Map<String, SharedAudioTrack>> _validateTracks(
    List<SharedAudioTrack> tracks, {
    bool skipMissing = false,
  }) async {
    final validated = <String, SharedAudioTrack>{};
    for (final track in tracks) {
      if (validated.containsKey(track.id)) {
        if (skipMissing) continue;
        throw MediaHubException('存在重复的曲目 ID: ${track.id}');
      }

      final file = File(track.localPath);
      if (!await file.exists()) {
        if (skipMissing) continue;
        throw MediaHubException('音频文件不存在: ${track.title}');
      }

      String? artworkPath;
      final requestedArtwork = track.artworkPath?.trim();
      if (requestedArtwork != null && requestedArtwork.isNotEmpty) {
        final artwork = File(requestedArtwork);
        if (await artwork.exists()) artworkPath = artwork.path;
      }

      final actualLength = await file.length();
      validated[track.id] = SharedAudioTrack(
        id: track.id,
        title: track.title,
        artist: track.artist,
        album: track.album,
        localPath: track.localPath,
        artworkPath: artworkPath,
        format: track.format,
        byteLength: actualLength,
        duration: track.duration,
        lyrics: track.lyrics,
      );
    }
    return validated;
  }

  Future<void> _refreshTracksFromCatalog() async {
    final catalog = shareCatalog;
    if (catalog == null || !isRunning) return;
    final inFlight = _activeCatalogRefresh;
    if (inFlight != null) {
      await inFlight;
      return;
    }

    final future = () async {
      try {
        final built = await catalog.build();
        final validated = await _validateTracks(built, skipMissing: true);
        if (!isRunning) return;
        _tracks = Map.unmodifiable(validated);
        final current = _state.session;
        if (current != null && current.trackCount != validated.length) {
          _emit(
            MediaHubState(
              status: MediaHubStatus.running,
              session: MediaHubSession(
                host: current.host,
                port: current.port,
                token: current.token,
                startedAt: current.startedAt,
                trackCount: validated.length,
                endpoints: current.endpoints,
                tlsFingerprint: current.tlsFingerprint,
                deviceId: current.deviceId ?? _discoveryDeviceId,
                discoveryKey: current.discoveryKey ?? _discoveryKey,
                pairingCode: current.pairingCode,
                pairingCodeExpiresAt: current.pairingCodeExpiresAt,
              ),
            ),
          );
        }
      } catch (error) {
        appLog.warning(
          _logTag,
          'Failed to live-refresh shared catalog: $error',
        );
      }
    }();

    _activeCatalogRefresh = future;
    try {
      await future;
    } finally {
      if (identical(_activeCatalogRefresh, future)) {
        _activeCatalogRefresh = null;
      }
    }
  }

  Future<void> dispose() async {
    await stopSharing();
    await _stateController.close();
  }

  Future<_BoundMediaHubServers> _bindServers(
    MediaHubTlsIdentity tlsIdentity,
  ) async {
    final servers = <HttpServer>[];
    final endpoints = <MediaHubEndpoint>[];

    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
        includeLinkLocal: false,
      );

      final tailscaleHosts = <String>{};
      final lanHosts = <String>{};
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          final value = address.address;
          if (_isTailscaleIpv4(value)) {
            tailscaleHosts.add(value);
          } else if (_isPrivateLanIpv4(value)) {
            lanHosts.add(value);
          }
          // Do not bind to public or otherwise unclassified interfaces.
        }
      }

      for (final host in tailscaleHosts) {
        await _tryBindEndpoint(
          host,
          MediaHubEndpointKind.tailscale,
          servers,
          endpoints,
          tlsIdentity,
        );
      }
      for (final host in lanHosts) {
        await _tryBindEndpoint(
          host,
          MediaHubEndpointKind.lan,
          servers,
          endpoints,
          tlsIdentity,
        );
      }

      if (endpoints.isEmpty) {
        final loopback = await _bindWithPortFallback(
          InternetAddress.loopbackIPv4.address,
          tlsIdentity,
        );
        servers.add(loopback);
        endpoints.add(
          MediaHubEndpoint(
            host: InternetAddress.loopbackIPv4.address,
            port: loopback.port,
            kind: MediaHubEndpointKind.other,
          ),
        );
      } else {
        // Preserve local-loopback access for desktop callers and tests without
        // exposing the listener on arbitrary network interfaces.
        final primary = endpoints.first;
        try {
          servers.add(
            await HttpServer.bindSecure(
              InternetAddress.loopbackIPv4,
              primary.port,
              tlsIdentity.createServerContext(),
            ),
          );
        } on SocketException {
          // The advertised LAN/Tailscale endpoint remains usable if loopback
          // is unavailable or that local port is occupied.
        }
      }

      return _BoundMediaHubServers(
        servers: List<HttpServer>.unmodifiable(servers),
        endpoints: List<MediaHubEndpoint>.unmodifiable(endpoints),
      );
    } catch (_) {
      await Future.wait(servers.map((server) => server.close(force: true)));
      rethrow;
    }
  }

  Future<void> _tryBindEndpoint(
    String host,
    MediaHubEndpointKind kind,
    List<HttpServer> servers,
    List<MediaHubEndpoint> endpoints,
    MediaHubTlsIdentity tlsIdentity,
  ) async {
    try {
      final server = await _bindWithPortFallback(host, tlsIdentity);
      servers.add(server);
      endpoints.add(
        MediaHubEndpoint(host: host, port: server.port, kind: kind),
      );
    } on SocketException {
      // Skip an unavailable interface; keep successfully bound endpoints.
    }
  }

  Future<HttpServer> _bindWithPortFallback(
    String host,
    MediaHubTlsIdentity tlsIdentity,
  ) async {
    Future<HttpServer> bind(int port) => HttpServer.bindSecure(
      InternetAddress(host),
      port,
      tlsIdentity.createServerContext(),
    );

    try {
      return await bind(preferredPort);
    } on SocketException {
      return bind(0);
    }
  }

  Future<void> _handleRequest(
    HttpRequest request,
    MediaHubSession session,
  ) async {
    _applyCommonHeaders(request.response);

    if (request.method == 'OPTIONS') {
      await _writeJson(request.response, HttpStatus.methodNotAllowed, {
        'error': 'browser_preflight_not_supported',
      });
      return;
    }

    try {
      final segments = request.uri.pathSegments;
      if (request.method == 'POST' &&
          segments.length == 2 &&
          segments[0] == 'v1' &&
          segments[1] == 'pair') {
        await _handlePairRequest(request, session);
        return;
      }

      if (!_isAuthorized(request, session.token)) {
        await _writeJson(request.response, HttpStatus.unauthorized, {
          'error': 'unauthorized',
        });
        return;
      }

      if (request.method == 'GET' &&
          segments.length == 2 &&
          segments[0] == 'v1' &&
          segments[1] == 'health') {
        await _refreshTracksFromCatalog();
        await _writeJson(request.response, HttpStatus.ok, {
          'status': 'ok',
          'protocolVersion': 2,
          'startedAt': session.startedAt.toIso8601String(),
          'trackCount': _tracks.length,
          'acceptsUploads': true,
          'remoteAccessAvailable': session.remoteAccessAvailable,
          'endpoints': session.endpoints
              .map((endpoint) => endpoint.toJson())
              .toList(),
        });
        return;
      }

      if (request.method == 'GET' &&
          segments.length == 2 &&
          segments[0] == 'v1' &&
          segments[1] == 'tracks') {
        await _refreshTracksFromCatalog();
        await _writeJson(request.response, HttpStatus.ok, {
          'tracks': _tracks.values.map(_trackPublicJson).toList(),
        });
        return;
      }

      final isIncomingAudio =
          request.method == 'POST' &&
          segments.length == 3 &&
          segments[0] == 'v1' &&
          segments[1] == 'incoming' &&
          segments[2] == 'audio';
      if (isIncomingAudio) {
        await _incomingUploadHandler.receiveIncomingAudio(request, session);
        return;
      }

      final isLyricsRequest =
          request.method == 'GET' &&
          segments.length == 4 &&
          segments[0] == 'v1' &&
          segments[1] == 'tracks' &&
          segments[3] == 'lyrics';

      if (isLyricsRequest) {
        final track = _tracks[segments[2]];
        if (track == null) {
          await _writeJson(request.response, HttpStatus.notFound, {
            'error': 'track_not_found',
          });
          return;
        }

        final lyrics = track.lyrics;
        if (lyrics == null || lyrics.lines.isEmpty) {
          await _writeJson(request.response, HttpStatus.notFound, {
            'error': 'lyrics_not_found',
          });
          return;
        }

        await _writeJson(request.response, HttpStatus.ok, {
          'lyrics': lyrics.toJson(),
        });
        return;
      }

      final isArtworkRequest =
          (request.method == 'GET' || request.method == 'HEAD') &&
          segments.length == 4 &&
          segments[0] == 'v1' &&
          segments[1] == 'tracks' &&
          segments[3] == 'artwork';

      if (isArtworkRequest) {
        final track = _tracks[segments[2]];
        if (track == null) {
          await _writeJson(request.response, HttpStatus.notFound, {
            'error': 'track_not_found',
          });
          return;
        }
        await _mediaResponder.serveArtwork(request, track);
        return;
      }

      final isAudioRequest =
          (request.method == 'GET' || request.method == 'HEAD') &&
          segments.length == 4 &&
          segments[0] == 'v1' &&
          segments[1] == 'tracks' &&
          segments[3] == 'audio';

      if (isAudioRequest) {
        final track = _tracks[segments[2]];
        if (track == null) {
          await _writeJson(request.response, HttpStatus.notFound, {
            'error': 'track_not_found',
          });
          return;
        }

        await _mediaResponder.serveAudio(request, track);
        return;
      }

      final isProjectsRequest =
          segments.length >= 2 &&
          segments[0] == 'v1' &&
          segments[1] == 'projects';

      if (isProjectsRequest) {
        await _handleProjectsRequest(request, segments);
        return;
      }

      await _writeJson(request.response, HttpStatus.notFound, {
        'error': 'not_found',
      });
    } catch (error, stackTrace) {
      // The detail stays in the local log; the authenticated peer only gets a
      // fixed error code.
      appLog.warning(
        'media_hub',
        'request failed',
        error: error,
        stackTrace: stackTrace,
      );
      try {
        await _writeJson(request.response, HttpStatus.internalServerError, {
          'error': 'internal_error',
        });
      } catch (_) {
        await request.response.close();
      }
    }
  }

  /// KTV project transfer endpoints (Slice F of the Media Hub plan):
  /// `GET /v1/projects`, `GET /v1/projects/{id}/manifest`,
  /// `GET /v1/projects/{id}/lyrics` and `GET|HEAD /v1/projects/{id}/files/{kind}`.
  /// Reads the catalog live, so projects saved while sharing stays on are
  /// immediately visible; the wire never carries desktop file paths.
  Future<void> _handleProjectsRequest(
    HttpRequest request,
    List<String> segments,
  ) async {
    final catalog = projectCatalog;
    if (catalog == null) {
      await _writeJson(request.response, HttpStatus.notFound, {
        'error': 'not_found',
      });
      return;
    }

    if (request.method == 'GET' && segments.length == 2) {
      final projects = await catalog.listProjects();
      await _writeJson(request.response, HttpStatus.ok, {
        'projects': [for (final project in projects) project.toJson()],
      });
      return;
    }

    if (segments.length < 4 || segments.length > 6) {
      await _writeJson(request.response, HttpStatus.notFound, {
        'error': 'not_found',
      });
      return;
    }

    final package = await catalog.packageFor(segments[2]);
    if (package == null) {
      await _writeJson(request.response, HttpStatus.notFound, {
        'error': 'project_not_found',
      });
      return;
    }

    if (request.method == 'GET' &&
        segments.length == 4 &&
        segments[3] == 'manifest') {
      await _writeJson(request.response, HttpStatus.ok, {
        'project': package.summary.toJson(),
        'manifest': package.manifestJson,
      });
      return;
    }

    if (request.method == 'GET' &&
        segments.length == 4 &&
        segments[3] == 'lyrics') {
      await _writeJson(request.response, HttpStatus.ok, {
        'lyrics': package.lyricsJson,
      });
      return;
    }

    if (request.method == 'GET' &&
        segments.length == 4 &&
        segments[3] == 'takes') {
      await _writeJson(request.response, HttpStatus.ok, {
        'takes': [for (final take in package.takes) take.toJson()],
      });
      return;
    }

    final isTakeFileRequest =
        (request.method == 'GET' || request.method == 'HEAD') &&
        segments.length == 6 &&
        segments[3] == 'takes';

    if (isTakeFileRequest) {
      SharedProjectTake? take;
      for (final candidate in package.takes) {
        if (candidate.name == segments[4]) {
          take = candidate;
          break;
        }
      }
      final fileName = segments[5];
      final file = take?.files[fileName];
      if (take == null || file == null) {
        await _writeJson(request.response, HttpStatus.notFound, {
          'error': 'take_file_not_found',
        });
        return;
      }
      if (fileName == 'session.json') {
        // Served from the sanitized copy so the wire never carries the
        // desktop's absolute paths; the bytes match the listed size.
        final sessionJson = take.sessionJson;
        if (sessionJson == null) {
          await _writeJson(request.response, HttpStatus.notFound, {
            'error': 'take_file_not_found',
          });
          return;
        }
        final bytes = utf8.encode(sessionJson);
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentType = ContentType.json;
        request.response.headers.set(
          HttpHeaders.cacheControlHeader,
          'private, no-store',
        );
        request.response.contentLength = bytes.length;
        if (request.method == 'HEAD') {
          await request.response.close();
          return;
        }
        request.response.add(bytes);
        await request.response.close();
        return;
      }
      await _mediaResponder.serveProjectFile(
        request,
        path: file.localPath,
        format: file.format,
      );
      return;
    }

    final isFilesRequest =
        (request.method == 'GET' || request.method == 'HEAD') &&
        segments.length == 5 &&
        segments[3] == 'files';

    if (isFilesRequest) {
      final kind = segments[4];
      final file = ProjectShareComponentKind.all.contains(kind)
          ? package.files[kind]
          : null;
      if (file == null) {
        await _writeJson(request.response, HttpStatus.notFound, {
          'error': 'component_not_found',
        });
        return;
      }
      await _mediaResponder.serveProjectFile(
        request,
        path: file.localPath,
        format: file.format,
        isImage: kind == ProjectShareComponentKind.cover,
      );
      return;
    }

    await _writeJson(request.response, HttpStatus.notFound, {
      'error': 'not_found',
    });
  }

  Map<String, dynamic> _trackPublicJson(SharedAudioTrack track) {
    final encodedId = Uri.encodeComponent(track.id);
    return {
      ...track.toPublicJson(),
      'streamPath': '/v1/tracks/$encodedId/audio',
      'downloadPath': '/v1/tracks/$encodedId/audio?download=1',
      if (track.hasLyrics) 'lyricsPath': '/v1/tracks/$encodedId/lyrics',
      if (track.hasArtwork) 'artworkPath': '/v1/tracks/$encodedId/artwork',
    };
  }

  /// Rotates the active 6-digit pairing code while sharing is running.
  MediaHubSession? rotatePairingCode() {
    final current = _state.session;
    if (!_state.isRunning || current == null) return null;
    _resetPairingCode();
    final updated = MediaHubSession(
      host: current.host,
      port: current.port,
      token: current.token,
      startedAt: current.startedAt,
      trackCount: current.trackCount,
      endpoints: current.endpoints,
      tlsFingerprint: current.tlsFingerprint,
      deviceId: current.deviceId ?? _discoveryDeviceId,
      discoveryKey: current.discoveryKey ?? _discoveryKey,
      pairingCode: _pairingCode,
      pairingCodeExpiresAt: _pairingCodeExpiresAt,
    );
    _emit(MediaHubState(status: MediaHubStatus.running, session: updated));
    return updated;
  }

  Future<void> _handlePairRequest(
    HttpRequest request,
    MediaHubSession session,
  ) async {
    final clientIp = request.connectionInfo?.remoteAddress.address ?? 'unknown';
    final now = DateTime.now();

    final lockedUntil = _pairingLockedUntilByIp[clientIp];
    if (lockedUntil != null && now.isBefore(lockedUntil)) {
      await _writeJson(request.response, HttpStatus.tooManyRequests, {
        'error': 'pairing_rate_limited',
      });
      return;
    }

    final secret = _pairingTotpSecret;
    if (secret == null) {
      await _writeJson(request.response, HttpStatus.gone, {
        'error': 'pairing_code_expired',
      });
      return;
    }

    String rawBody;
    try {
      final bytes = <int>[];
      await for (final chunk in request) {
        bytes.addAll(chunk);
        if (bytes.length > 2048) {
          await _writeJson(request.response, HttpStatus.requestEntityTooLarge, {
            'error': 'payload_too_large',
          });
          return;
        }
      }
      rawBody = utf8.decode(bytes);
    } on FormatException {
      await _writeJson(request.response, HttpStatus.badRequest, {
        'error': 'invalid_utf8',
      });
      return;
    }

    String? submitted;
    try {
      final decoded = jsonDecode(rawBody);
      if (decoded is Map && decoded['code'] is String) {
        submitted = (decoded['code'] as String).replaceAll(RegExp(r'\s+'), '');
      }
    } on FormatException {
      // Fall through to 400 below.
    }

    if (submitted == null || !RegExp(r'^\d{6}$').hasMatch(submitted)) {
      await _writeJson(request.response, HttpStatus.badRequest, {
        'error': 'invalid_pairing_code',
      });
      return;
    }

    // Accept current 30s window and previous window (t - 1) so submitting
    // right as the code rotates on desktop still succeeds.
    final currentCode = mediaHubTotpCode(secret: secret, at: now);
    final previousCode = mediaHubTotpCode(
      secret: secret,
      at: now,
      stepOffset: -1,
    );
    final matchesCurrent = mediaHubConstantTimeEquals(submitted, currentCode);
    final matchesPrevious = mediaHubConstantTimeEquals(submitted, previousCode);
    if (!matchesCurrent && !matchesPrevious) {
      final ipFailures = (_pairingFailuresByIp[clientIp] ?? 0) + 1;
      _pairingFailuresByIp[clientIp] = ipFailures;
      _pairingFailuresGlobal += 1;

      if (ipFailures >= maxPairingFailuresPerIp) {
        _pairingLockedUntilByIp[clientIp] = now.add(
          defaultPairingLockoutDuration,
        );
      }

      if (_pairingFailuresGlobal >= maxPairingFailuresGlobal) {
        _stopPairingTotpTimer();
        _pairingTotpSecret = null;
        _pairingCode = null;
        _pairingCodeExpiresAt = null;
        _emit(
          MediaHubState(
            status: MediaHubStatus.running,
            session: MediaHubSession(
              host: session.host,
              port: session.port,
              token: session.token,
              startedAt: session.startedAt,
              trackCount: session.trackCount,
              endpoints: session.endpoints,
              tlsFingerprint: session.tlsFingerprint,
              deviceId: session.deviceId ?? _discoveryDeviceId,
              discoveryKey: session.discoveryKey ?? _discoveryKey,
            ),
          ),
        );
        await _writeJson(request.response, HttpStatus.tooManyRequests, {
          'error': 'pairing_code_locked',
        });
        return;
      }

      await _writeJson(request.response, HttpStatus.unauthorized, {
        'error': 'pairing_code_mismatch',
      });
      return;
    }

    _pairingFailuresByIp.remove(clientIp);
    _pairingLockedUntilByIp.remove(clientIp);
    _pairingFailuresGlobal = 0;

    final deviceId = session.deviceId ?? _discoveryDeviceId;
    final discoveryKey = session.discoveryKey ?? _discoveryKey;
    final localAddress = request.connectionInfo?.localPort == session.port
        ? request.requestedUri.host
        : session.host;
    final resolvedHost = localAddress.trim().isNotEmpty
        ? localAddress.trim()
        : session.host;

    await _writeJson(request.response, HttpStatus.ok, {
      'host': resolvedHost,
      'port': session.port,
      'token': session.token,
      if (session.tlsFingerprint != null)
        'tlsFingerprint': session.tlsFingerprint,
      'transport': session.remoteAccessAvailable ? 'tailscale' : 'lan',
      'deviceId': ?deviceId,
      'discoveryKey': ?discoveryKey,
    });
  }

  bool _isAuthorized(HttpRequest request, String token) {
    final authorization = request.headers.value(
      HttpHeaders.authorizationHeader,
    );
    if (authorization == null) return false;

    const prefix = 'Bearer ';
    return authorization.startsWith(prefix) &&
        mediaHubConstantTimeEquals(
          authorization.substring(prefix.length),
          token,
        );
  }

  bool _isTailscaleIpv4(String address) {
    final parts = _parseIpv4(address);
    if (parts == null) return false;

    final first = parts[0];
    final second = parts[1];
    return first == 100 && second >= 64 && second <= 127;
  }

  bool _isPrivateLanIpv4(String address) {
    final parts = _parseIpv4(address);
    if (parts == null) return false;

    final first = parts[0];
    final second = parts[1];

    if (first == 10) return true;
    if (first == 192 && second == 168) return true;
    return first == 172 && second >= 16 && second <= 31;
  }

  List<int>? _parseIpv4(String address) {
    final parts = address.split('.');
    if (parts.length != 4) return null;

    final parsed = <int>[];
    for (final part in parts) {
      final value = int.tryParse(part);
      if (value == null || value < 0 || value > 255) return null;
      parsed.add(value);
    }
    return parsed;
  }

  void _applyCommonHeaders(HttpResponse response) {
    // Media Hub is consumed by the native app over pinned HTTPS. It has no
    // browser client, so do not grant cross-origin JavaScript access.
    response.headers.set('X-LyricForge-Protocol', '1');
  }

  Future<void> _writeJson(
    HttpResponse response,
    int statusCode,
    Map<String, dynamic> body,
  ) async {
    response.statusCode = statusCode;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
    await response.close();
  }

  void _emit(MediaHubState state) {
    _state = state;
    if (!_stateController.isClosed) {
      _stateController.add(state);
    }
  }
}

class _BoundMediaHubServers {
  final List<HttpServer> servers;
  final List<MediaHubEndpoint> endpoints;

  const _BoundMediaHubServers({required this.servers, required this.endpoints});
}

class MediaHubException implements Exception {
  final String message;

  const MediaHubException(this.message);

  @override
  String toString() => 'MediaHubException: $message';
}
