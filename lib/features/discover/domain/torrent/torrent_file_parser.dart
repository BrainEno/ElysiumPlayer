import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'bencode_codec.dart';
import 'torrent_metadata.dart';

/// Pure-Dart BitTorrent v1 `.torrent` metadata parser.
///
/// Extracts exact SHA-1 `infoHash`, single-file and multi-file trees, tracker
/// tiers (`announce` + `announce-list`), BEP-19 `url-list` web seeds, piece
/// layout, and filters audio files for selective importing.
class TorrentFileParser {
  static Future<TorrentMetadata> parseFile(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw FileSystemException('种子文件不存在', filePath);
    }
    final bytes = await file.readAsBytes();
    return parseBytes(bytes, sourceFilePath: filePath);
  }

  static TorrentMetadata parseBytes(Uint8List bytes, {String? sourceFilePath}) {
    final decoded = BencodeCodec.decodeWithInfoSlice(bytes);
    final root = decoded.value;
    if (root is! Map<String, Object>) {
      throw const FormatException('种子文件顶层必须是 Bencode 字典');
    }
    final info = root['info'];
    if (info is! Map<String, Object> || decoded.rawInfoBytes == null) {
      throw const FormatException('种子文件缺少 info 元数据字典');
    }

    final infoHash = sha1.convert(decoded.rawInfoBytes!).toString();
    final name =
        _readString(info['name.utf-8']) ??
        _readString(info['name']) ??
        infoHash;
    final pieceLength = _readInt(info['piece length']) ?? 0;
    final piecesRaw = info['pieces'];
    final pieceCount = piecesRaw is Uint8List ? piecesRaw.length ~/ 20 : 0;
    final isPrivate = (_readInt(info['private']) ?? 0) == 1;

    final trackers = <String>{};
    final primaryAnnounce = _readString(root['announce']);
    if (primaryAnnounce != null && primaryAnnounce.isNotEmpty) {
      trackers.add(primaryAnnounce);
    }
    final announceList = root['announce-list'];
    if (announceList is List) {
      for (final tier in announceList) {
        if (tier is List) {
          for (final item in tier) {
            final url = _readString(item);
            if (url != null && url.isNotEmpty) trackers.add(url);
          }
        } else {
          final url = _readString(tier);
          if (url != null && url.isNotEmpty) trackers.add(url);
        }
      }
    }

    final webSeeds = <Uri>[];
    final urlList = root['url-list'];
    if (urlList is Uint8List) {
      final parsed = Uri.tryParse(_readString(urlList) ?? '');
      if (parsed != null &&
          (parsed.scheme == 'http' || parsed.scheme == 'https')) {
        webSeeds.add(parsed);
      }
    } else if (urlList is List) {
      for (final item in urlList) {
        final parsed = Uri.tryParse(_readString(item) ?? '');
        if (parsed != null &&
            (parsed.scheme == 'http' || parsed.scheme == 'https')) {
          webSeeds.add(parsed);
        }
      }
    }

    final files = <TorrentFileEntry>[];
    var totalBytes = 0;
    final multiFiles = info['files'];
    if (multiFiles is List && multiFiles.isNotEmpty) {
      var index = 0;
      for (final rawFile in multiFiles) {
        if (rawFile is! Map<String, Object>) continue;
        final length = _readInt(rawFile['length']) ?? 0;
        final pathParts = _readStringList(
          rawFile['path.utf-8'] ?? rawFile['path'],
        );
        if (pathParts.isEmpty) continue;
        files.add(
          TorrentFileEntry(
            index: index++,
            path: pathParts.join('/'),
            sizeBytes: length,
          ),
        );
        totalBytes += length;
      }
    } else {
      final length = _readInt(info['length']) ?? 0;
      files.add(TorrentFileEntry(index: 0, path: name, sizeBytes: length));
      totalBytes = length;
    }

    final creationSeconds = _readInt(root['creation date']);
    final creationDate = creationSeconds != null && creationSeconds > 0
        ? DateTime.fromMillisecondsSinceEpoch(
            creationSeconds * 1000,
            isUtc: true,
          )
        : null;

    return TorrentMetadata(
      infoHash: infoHash,
      name: name,
      totalBytes: totalBytes,
      pieceLength: pieceLength,
      pieceCount: pieceCount,
      trackers: List<String>.unmodifiable(trackers),
      webSeeds: List<Uri>.unmodifiable(webSeeds),
      files: List<TorrentFileEntry>.unmodifiable(files),
      comment:
          _readString(root['comment.utf-8']) ?? _readString(root['comment']),
      createdBy: _readString(root['created by']),
      creationDate: creationDate,
      isPrivate: isPrivate,
      sourceFilePath: sourceFilePath,
    );
  }

  static String? _readString(Object? value) {
    if (value is Uint8List) {
      return utf8.decode(value, allowMalformed: true).trim();
    }
    if (value is String) return value.trim();
    return null;
  }

  static int? _readInt(Object? value) => value is int ? value : null;

  static List<String> _readStringList(Object? value) {
    if (value is! List) return const <String>[];
    final result = <String>[];
    for (final item in value) {
      final str = _readString(item);
      if (str != null && str.isNotEmpty) result.add(str);
    }
    return result;
  }
}
