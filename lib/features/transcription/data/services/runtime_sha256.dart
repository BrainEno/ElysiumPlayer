import 'dart:io';

import 'package:crypto/crypto.dart' show Digest, sha256;

/// Verifies a file against an explicitly pinned SHA-256 value.
///
/// When [checkCancelled] is supplied it is invoked before hashing and on every
/// streamed chunk so cancelling during a multi-gigabyte hash aborts promptly.
/// Any exception thrown by [checkCancelled] propagates to the caller.
Future<bool> verifyFileSha256(
  File file,
  String expected, {
  void Function()? checkCancelled,
}) async {
  checkCancelled?.call();
  final normalizedExpected = expected.trim().toLowerCase();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(normalizedExpected)) {
    return false;
  }

  try {
    final sink = _SingleDigestSink();
    final input = sha256.startChunkedConversion(sink);
    await for (final chunk in file.openRead()) {
      checkCancelled?.call();
      input.add(chunk);
    }
    checkCancelled?.call();
    input.close();
    final digest = sink.value;
    return digest != null &&
        digest.toString().toLowerCase() == normalizedExpected;
  } on FileSystemException {
    return false;
  }
}

class _SingleDigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
