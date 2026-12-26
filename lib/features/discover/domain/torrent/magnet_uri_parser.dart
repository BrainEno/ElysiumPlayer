import 'torrent_metadata.dart';

/// Pure-Dart parser for BitTorrent Magnet URIs (`magnet:?xt=urn:btih:...`).
///
/// Supports both 40-character hexadecimal BTIH and 32-character RFC-4648 Base32
/// BTIH (normalized to lowercase 40-char hex), plus BitTorrent v2
/// (`urn:btmh:1220...`), `dn`, repeated `tr` trackers, `xl` exact length, and
/// `ws` web seeds.
class MagnetUriParser {
  static const String _base32Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

  static bool looksLikeMagnet(String raw) =>
      raw.trim().toLowerCase().startsWith('magnet:?');

  static MagnetMetadata parse(String raw) {
    final trimmed = raw.trim();
    if (!looksLikeMagnet(trimmed)) {
      throw const FormatException('不是有效的 Magnet URI（需以 magnet:? 开头）');
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme.toLowerCase() != 'magnet') {
      throw const FormatException('Magnet URI 格式无法解析');
    }

    final params = uri.queryParametersAll;
    final xtList = params['xt'] ?? const <String>[];

    String? infoHash;
    var isV2 = false;
    for (final xt in xtList) {
      final lower = xt.trim().toLowerCase();
      if (lower.startsWith('urn:btih:')) {
        final rawHash = xt.trim().substring('urn:btih:'.length).trim();
        infoHash = normalizeBtih(rawHash);
        isV2 = false;
        break;
      }
      if (lower.startsWith('urn:btmh:1220')) {
        final rawHash = lower.substring('urn:btmh:1220'.length).trim();
        if (RegExp(r'^[0-9a-f]{64}$').hasMatch(rawHash)) {
          infoHash = rawHash;
          isV2 = true;
        }
      }
    }

    if (infoHash == null) {
      throw const FormatException('Magnet URI 缺少有效的 BTIH / Info Hash');
    }

    final dn = params['dn']?.firstWhere(
      (s) => s.trim().isNotEmpty,
      orElse: () => '',
    );
    final trackers = <String>{
      for (final tr in params['tr'] ?? const <String>[])
        if (tr.trim().isNotEmpty) tr.trim(),
    }.toList(growable: false);

    final xlRaw = params['xl']?.isNotEmpty == true ? params['xl']!.first : null;
    final exactLength = xlRaw != null ? int.tryParse(xlRaw.trim()) : null;

    final webSeeds = <Uri>[];
    for (final ws in params['ws'] ?? const <String>[]) {
      final parsed = Uri.tryParse(ws.trim());
      if (parsed != null &&
          (parsed.scheme == 'http' || parsed.scheme == 'https')) {
        webSeeds.add(parsed);
      }
    }

    return MagnetMetadata(
      infoHash: infoHash,
      isV2Hash: isV2,
      displayName: dn != null && dn.trim().isNotEmpty ? dn.trim() : null,
      trackers: trackers,
      exactLength: exactLength != null && exactLength > 0 ? exactLength : null,
      webSeeds: List<Uri>.unmodifiable(webSeeds),
      rawUri: trimmed,
    );
  }

  /// Normalizes a 40-char hex or 32-char Base32 BitTorrent v1 Info Hash to
  /// lowercase 40-char hex.
  static String normalizeBtih(String raw) {
    final cleaned = raw.trim();
    if (RegExp(r'^[0-9a-fA-F]{40}$').hasMatch(cleaned)) {
      return cleaned.toLowerCase();
    }
    if (RegExp(r'^[A-Za-z2-7]{32}$').hasMatch(cleaned)) {
      return _base32ToHex(cleaned.toUpperCase());
    }
    throw FormatException('无效的 BTIH Info Hash：$cleaned');
  }

  static String _base32ToHex(String base32) {
    var buffer = 0;
    var bitsLeft = 0;
    final bytes = <int>[];
    for (var i = 0; i < base32.length; i++) {
      final val = _base32Alphabet.indexOf(base32[i]);
      if (val < 0) {
        throw FormatException('无效的 Base32 字符：${base32[i]}');
      }
      buffer = (buffer << 5) | val;
      bitsLeft += 5;
      if (bitsLeft >= 8) {
        bitsLeft -= 8;
        bytes.add((buffer >> bitsLeft) & 0xff);
      }
    }
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}
