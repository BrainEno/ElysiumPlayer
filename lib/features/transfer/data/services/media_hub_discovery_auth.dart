import 'dart:convert';

// crypto is already present in the app's resolved dependency graph. Keep the
// discovery implementation dependency-local until the next dependency refresh.
// ignore: depend_on_referenced_packages
import 'package:crypto/crypto.dart';

String mediaHubDiscoveryRequestProof({
  required String key,
  required String deviceId,
  required String requestId,
}) {
  return _hmac(key, 'discover\n$deviceId\n$requestId');
}

String mediaHubDiscoveryOfferProof({
  required String key,
  required String deviceId,
  required String requestId,
  required int port,
  required String token,
  required String tlsFingerprint,
}) {
  return _hmac(
    key,
    'offer\n$deviceId\n$requestId\n$port\n$token\n$tlsFingerprint',
  );
}

bool mediaHubConstantTimeEquals(String actual, String expected) {
  var difference = actual.length ^ expected.length;
  final length = actual.length > expected.length
      ? actual.length
      : expected.length;
  for (var index = 0; index < length; index++) {
    final actualCodeUnit = index < actual.length ? actual.codeUnitAt(index) : 0;
    final expectedCodeUnit = index < expected.length
        ? expected.codeUnitAt(index)
        : 0;
    difference |= actualCodeUnit ^ expectedCodeUnit;
  }
  return difference == 0;
}

const int mediaHubTotpPeriodSeconds = 30;

/// Computes an RFC 6238-style 6-digit TOTP code using HMAC-SHA256 and dynamic
/// truncation for the given [secret] bytes and [at] timestamp.
String mediaHubTotpCode({
  required List<int> secret,
  required DateTime at,
  int periodSeconds = mediaHubTotpPeriodSeconds,
  int stepOffset = 0,
}) {
  final unixSeconds = at.toUtc().millisecondsSinceEpoch ~/ 1000;
  final counter = (unixSeconds ~/ periodSeconds) + stepOffset;
  final counterBytes = List<int>.filled(8, 0);
  var remaining = counter;
  for (var i = 7; i >= 0; i--) {
    counterBytes[i] = remaining & 0xff;
    remaining = remaining >> 8;
  }

  final digest = Hmac(sha256, secret).convert(counterBytes).bytes;
  final offset = digest[digest.length - 1] & 0x0f;
  final binary =
      ((digest[offset] & 0x7f) << 24) |
      ((digest[offset + 1] & 0xff) << 16) |
      ((digest[offset + 2] & 0xff) << 8) |
      (digest[offset + 3] & 0xff);
  final code = binary % 1000000;
  return code.toString().padLeft(6, '0');
}

/// Returns the end time of the current TOTP window containing [at].
DateTime mediaHubTotpWindowEnd({
  required DateTime at,
  int periodSeconds = mediaHubTotpPeriodSeconds,
}) {
  final unixSeconds = at.toUtc().millisecondsSinceEpoch ~/ 1000;
  final nextWindowSeconds =
      ((unixSeconds ~/ periodSeconds) + 1) * periodSeconds;
  return DateTime.fromMillisecondsSinceEpoch(
    nextWindowSeconds * 1000,
    isUtc: true,
  );
}

bool mediaHubDiscoveryProofMatches(String actual, String expected) =>
    mediaHubConstantTimeEquals(actual, expected);

String _hmac(String key, String message) {
  final mac = Hmac(sha256, utf8.encode(key));
  return mac.convert(utf8.encode(message)).toString();
}
