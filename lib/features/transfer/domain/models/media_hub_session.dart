enum MediaHubEndpointKind { tailscale, lan, other }

class MediaHubEndpoint {
  final String host;
  final int port;
  final MediaHubEndpointKind kind;

  const MediaHubEndpoint({
    required this.host,
    required this.port,
    required this.kind,
  });

  bool get isRemoteCapable => kind == MediaHubEndpointKind.tailscale;

  Uri get baseUri => Uri(scheme: 'https', host: host, port: port);

  Map<String, dynamic> toJson() {
    return {
      'host': host,
      'port': port,
      'kind': kind.name,
      'remoteCapable': isRemoteCapable,
    };
  }
}

class MediaHubSession {
  final String host;
  final int port;
  final String token;
  final DateTime startedAt;
  final int trackCount;
  final List<MediaHubEndpoint> endpoints;
  final String? tlsFingerprint;

  /// Stable identity of this desktop installation. Older sessions can leave it
  /// null; once present it lets paired clients recognize the same computer even
  /// when its address changes.
  final String? deviceId;

  /// Long-lived discovery secret delivered only by explicit QR/manual pairing.
  /// Discovery uses HMAC proof; this raw key is never transmitted over UDP.
  final String? discoveryKey;

  /// Short-lived 6-digit pairing code for quick LAN pairing without QR scanning.
  /// Verified server-side over TLS with rate limiting and expiration.
  final String? pairingCode;

  /// Expiration timestamp for [pairingCode].
  final DateTime? pairingCodeExpiresAt;

  const MediaHubSession({
    required this.host,
    required this.port,
    required this.token,
    required this.startedAt,
    required this.trackCount,
    this.endpoints = const [],
    this.tlsFingerprint,
    this.deviceId,
    this.discoveryKey,
    this.pairingCode,
    this.pairingCodeExpiresAt,
  });

  /// Returns [pairingCode] formatted as `123 456` for readability.
  String? get formattedPairingCode {
    final code = pairingCode?.trim();
    if (code == null || code.length != 6) return code;
    return '${code.substring(0, 3)} ${code.substring(3)}';
  }

  Uri get baseUri => Uri(
    scheme: tlsFingerprint == null ? 'http' : 'https',
    host: host,
    port: port,
  );

  MediaHubEndpoint? get tailscaleEndpoint {
    for (final endpoint in endpoints) {
      if (endpoint.kind == MediaHubEndpointKind.tailscale) {
        return endpoint;
      }
    }
    return null;
  }

  bool get remoteAccessAvailable => tailscaleEndpoint != null;

  Uri get pairingUri => Uri(
    scheme: 'lyricforge',
    host: 'media-hub',
    path: '/connect',
    queryParameters: {
      'v': tlsFingerprint == null ? '1' : '2',
      'host': host,
      'port': port.toString(),
      'token': token,
      if (tlsFingerprint != null) 'tlsFingerprint': tlsFingerprint,
      'transport': remoteAccessAvailable ? 'tailscale' : 'lan',
      if (deviceId?.trim().isNotEmpty == true) 'deviceId': deviceId!.trim(),
      if (discoveryKey?.trim().isNotEmpty == true)
        'discoveryKey': discoveryKey!.trim(),
    },
  );
}

enum MediaHubStatus { stopped, starting, running, failed }

class MediaHubState {
  final MediaHubStatus status;
  final MediaHubSession? session;
  final String? error;

  const MediaHubState({required this.status, this.session, this.error});

  const MediaHubState.stopped()
    : status = MediaHubStatus.stopped,
      session = null,
      error = null;

  bool get isRunning => status == MediaHubStatus.running && session != null;
}
