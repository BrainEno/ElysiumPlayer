import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:uuid/uuid.dart';

import '../../domain/models/media_hub_connection.dart';
import '../../domain/models/media_hub_discovery.dart';
import '../../domain/services/media_hub_discovery_service.dart';
import 'media_hub_discovery_auth.dart';

class MediaHubPairingCandidate {
  final String host;
  final int port;
  final String tlsFingerprint;
  final String? deviceName;

  const MediaHubPairingCandidate({
    required this.host,
    required this.port,
    required this.tlsFingerprint,
    this.deviceName,
  });

  String get key => '${host.toLowerCase()}:$port';
}

class UdpMediaHubDiscoveryService implements MediaHubDiscoveryService {
  static const int discoveryPort = 48518;
  static const int protocolVersion = 2;
  static const String serviceName = 'elysium-player-media-hub';

  final Uuid _uuid;

  UdpMediaHubDiscoveryService({Uuid? uuid}) : _uuid = uuid ?? const Uuid();

  @override
  Future<MediaHubDiscoveryResult?> discover(
    MediaHubConnection knownConnection, {
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final deviceId = knownConnection.deviceId?.trim();
    final discoveryKey = knownConnection.discoveryKey?.trim();
    if (deviceId == null ||
        deviceId.isEmpty ||
        discoveryKey == null ||
        discoveryKey.isEmpty) {
      return null;
    }

    RawDatagramSocket? socket;
    StreamSubscription<RawSocketEvent>? subscription;
    Timer? retryTimer;
    Timer? timeoutTimer;
    final completer = Completer<MediaHubDiscoveryResult?>();
    final requestId = _uuid.v4();
    final requestProof = mediaHubDiscoveryRequestProof(
      key: discoveryKey,
      deviceId: deviceId,
      requestId: requestId,
    );
    final payload = utf8.encode(
      jsonEncode({
        'service': serviceName,
        'version': protocolVersion,
        'type': 'discover',
        'deviceId': deviceId,
        'requestId': requestId,
        'proof': requestProof,
      }),
    );

    void finish(MediaHubDiscoveryResult? result) {
      if (!completer.isCompleted) completer.complete(result);
    }

    Future<void> sendProbe() async {
      final current = socket;
      if (current == null || completer.isCompleted) return;

      try {
        current.send(
          payload,
          InternetAddress('255.255.255.255'),
          discoveryPort,
        );
      } catch (_) {
        // Some network stacks reject global broadcast; the known-host probe
        // below can still recover fixed/Tailscale endpoints.
      }

      try {
        final addresses = await InternetAddress.lookup(
          knownConnection.host,
          type: InternetAddressType.IPv4,
        );
        for (final address in addresses) {
          current.send(payload, address, discoveryPort);
        }
      } catch (_) {
        // Stale DHCP hostnames/IPs are expected during recovery.
      }
    }

    try {
      final boundSocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      );
      socket = boundSocket;
      boundSocket.broadcastEnabled = true;

      subscription = boundSocket.listen((event) {
        if (event != RawSocketEvent.read || completer.isCompleted) return;
        Datagram? datagram;
        while ((datagram = boundSocket.receive()) != null) {
          try {
            final currentDatagram = datagram!;
            final decoded = jsonDecode(utf8.decode(currentDatagram.data));
            if (decoded is! Map) continue;
            final body = Map<String, dynamic>.from(decoded);
            if (body['service'] != serviceName ||
                body['version'] != protocolVersion ||
                body['type'] != 'offer' ||
                body['deviceId'] != deviceId ||
                body['requestId'] != requestId) {
              continue;
            }

            final port = body['port'];
            final token = body['token'];
            final fingerprint = body['tlsFingerprint'];
            final proof = body['proof'];
            if (port is! num ||
                port.toInt() <= 0 ||
                token is! String ||
                token.trim().isEmpty ||
                fingerprint is! String ||
                !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(fingerprint) ||
                proof is! String ||
                proof.trim().isEmpty) {
              continue;
            }

            final expectedProof = mediaHubDiscoveryOfferProof(
              key: discoveryKey,
              deviceId: deviceId,
              requestId: requestId,
              port: port.toInt(),
              token: token.trim(),
              tlsFingerprint: fingerprint.toLowerCase(),
            );
            if (!mediaHubDiscoveryProofMatches(proof, expectedProof)) {
              continue;
            }

            finish(
              MediaHubDiscoveryResult(
                deviceId: deviceId,
                host: currentDatagram.address.address,
                port: port.toInt(),
                token: token.trim(),
                tlsFingerprint: fingerprint.toLowerCase(),
              ),
            );
            break;
          } catch (_) {
            // Ignore unrelated or malformed UDP traffic.
          }
        }
      });

      await sendProbe();
      retryTimer = Timer.periodic(
        const Duration(milliseconds: 400),
        (_) => unawaited(sendProbe()),
      );
      timeoutTimer = Timer(timeout, () => finish(null));
      return await completer.future;
    } catch (_) {
      return null;
    } finally {
      retryTimer?.cancel();
      timeoutTimer?.cancel();
      await subscription?.cancel();
      socket?.close();
    }
  }

  /// Discovers nearby desktops advertising an active 6-digit pairing code.
  /// Probes both LAN broadcast and loopback (for iOS Simulator -> macOS host).
  Future<List<MediaHubPairingCandidate>> discoverPairingCandidates({
    Duration timeout = const Duration(milliseconds: 1800),
  }) async {
    RawDatagramSocket? socket;
    StreamSubscription<RawSocketEvent>? subscription;
    Timer? retryTimer;
    Timer? timeoutTimer;
    final completer = Completer<void>();
    final requestId = _uuid.v4();
    final candidates = <String, MediaHubPairingCandidate>{};
    final payload = utf8.encode(
      jsonEncode({
        'service': serviceName,
        'version': protocolVersion,
        'type': 'pair_discover',
        'requestId': requestId,
      }),
    );

    void finish() {
      if (!completer.isCompleted) completer.complete();
    }

    Future<void> sendProbe() async {
      final current = socket;
      if (current == null || completer.isCompleted) return;
      for (final target in const ['255.255.255.255', '127.0.0.1']) {
        try {
          current.send(payload, InternetAddress(target), discoveryPort);
        } catch (_) {
          // Ignore networks that block broadcast.
        }
      }
    }

    try {
      final boundSocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      );
      socket = boundSocket;
      boundSocket.broadcastEnabled = true;

      subscription = boundSocket.listen((event) {
        if (event != RawSocketEvent.read || completer.isCompleted) return;
        Datagram? datagram;
        while ((datagram = boundSocket.receive()) != null) {
          try {
            final currentDatagram = datagram!;
            final decoded = jsonDecode(utf8.decode(currentDatagram.data));
            if (decoded is! Map) continue;
            final body = Map<String, dynamic>.from(decoded);
            if (body['service'] != serviceName ||
                body['version'] != protocolVersion ||
                body['type'] != 'pair_offer' ||
                body['requestId'] != requestId) {
              continue;
            }
            final port = body['port'];
            final fingerprint = body['tlsFingerprint'];
            if (port is! num ||
                port.toInt() <= 0 ||
                fingerprint is! String ||
                !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(fingerprint)) {
              continue;
            }
            final deviceName = body['deviceName'] is String
                ? (body['deviceName'] as String).trim()
                : null;
            final candidate = MediaHubPairingCandidate(
              host: currentDatagram.address.address,
              port: port.toInt(),
              tlsFingerprint: fingerprint.toLowerCase(),
              deviceName: deviceName != null && deviceName.isNotEmpty
                  ? deviceName
                  : null,
            );
            candidates[candidate.key] = candidate;
          } catch (_) {
            // Ignore malformed UDP packets.
          }
        }
      });

      await sendProbe();
      retryTimer = Timer.periodic(
        const Duration(milliseconds: 450),
        (_) => unawaited(sendProbe()),
      );
      timeoutTimer = Timer(timeout, finish);
      await completer.future;
      return candidates.values.toList(growable: false);
    } catch (_) {
      return const <MediaHubPairingCandidate>[];
    } finally {
      retryTimer?.cancel();
      timeoutTimer?.cancel();
      await subscription?.cancel();
      socket?.close();
    }
  }
}
