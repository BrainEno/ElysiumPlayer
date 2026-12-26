import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../domain/models/open_audio_models.dart';
import '../../domain/services/open_audio_discovery_service.dart';

/// Queries and downloads legally open-licensed / public-domain audio releases
/// from Internet Archive (`archive.org`) official public JSON endpoints.
class InternetArchiveAudioService implements OpenAudioDiscoveryService {
  static const String _userAgent =
      'ElysiumPlayer/1.0 (Local-First Open Audio Client)';
  static const Set<String> _supportedAudioExtensions = <String>{
    'mp3',
    'flac',
    'ogg',
    'wav',
    'm4a',
  };

  final HttpClient _httpClient;
  final Directory? downloadRoot;
  final Uri _baseUri;

  InternetArchiveAudioService({
    HttpClient? httpClient,
    this.downloadRoot,
    Uri? baseUri,
  }) : _httpClient = httpClient ?? HttpClient(),
       _baseUri = baseUri ?? Uri.https('archive.org') {
    _httpClient.connectionTimeout = const Duration(seconds: 15);
  }

  Uri _endpoint(String path, [Map<String, dynamic>? queryParameters]) {
    return _baseUri.replace(path: path, queryParameters: queryParameters);
  }

  static String buildSearchQuery({
    required String query,
    required OpenAudioPreset preset,
  }) {
    final parts = <String>['mediatype:audio'];
    if (preset.queryExpression.isNotEmpty) {
      parts.add(preset.queryExpression);
    }
    final trimmed = query.trim();
    if (trimmed.isNotEmpty) {
      final sanitized = trimmed.replaceAll('"', '');
      parts.add(
        '(title:("$sanitized") OR creator:("$sanitized") OR subject:("$sanitized") OR description:("$sanitized"))',
      );
    }
    return parts.join(' AND ');
  }

  @override
  Future<List<OpenAudioRelease>> search({
    String query = '',
    OpenAudioPreset preset = OpenAudioPreset.experimentalNoise,
    int page = 1,
    int pageSize = 24,
  }) async {
    final q = buildSearchQuery(query: query, preset: preset);
    final uri = _endpoint('/advancedsearch.php', <String, dynamic>{
      'q': q,
      'fl[]': const <String>[
        'identifier',
        'title',
        'creator',
        'year',
        'description',
        'downloads',
        'licenseurl',
      ],
      'sort[]': 'downloads desc',
      'rows': '$pageSize',
      'page': '$page',
      'output': 'json',
    });

    final decoded = await _getJson(uri);
    final response = decoded['response'];
    if (response is! Map) return const <OpenAudioRelease>[];
    final docs = response['docs'];
    if (docs is! List) return const <OpenAudioRelease>[];

    final releases = <OpenAudioRelease>[];
    for (final raw in docs) {
      if (raw is! Map) continue;
      final id = _firstString(raw['identifier']);
      if (id == null || id.isEmpty) continue;
      final title = _firstString(raw['title']) ?? id;
      releases.add(
        OpenAudioRelease(
          id: id,
          title: title,
          creator: _firstString(raw['creator']),
          year: _firstString(raw['year']),
          description: _firstString(raw['description']),
          downloads: _parseInt(raw['downloads']) ?? 0,
          licenseUrl: _firstString(raw['licenseurl']),
          artworkUri: _endpoint('/services/img/$id'),
        ),
      );
    }
    return List<OpenAudioRelease>.unmodifiable(releases);
  }

  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(
    OpenAudioRelease release,
  ) async {
    final uri = _endpoint('/metadata/${release.id}');
    final decoded = await _getJson(uri);
    final files = decoded['files'];
    if (files is! List) return const <OpenAudioTrack>[];

    final tracks = <OpenAudioTrack>[];
    for (final raw in files) {
      if (raw is! Map) continue;
      final name = _firstString(raw['name']);
      if (name == null || name.isEmpty) continue;
      final ext = _extensionOf(name);
      if (ext == null || !_supportedAudioExtensions.contains(ext)) continue;

      final title = _firstString(raw['title']) ?? _baseName(name);
      final artist = _firstString(raw['artist']) ?? release.creator;
      final album = _firstString(raw['album']) ?? release.title;
      final sizeBytes = _parseInt(raw['size']);
      final duration = _parseDuration(raw['length']);
      final encodedSegments = name
          .split('/')
          .where((segment) => segment.isNotEmpty)
          .toList(growable: false);
      final downloadUri = _endpoint(
        '/download/${release.id}/${encodedSegments.map(Uri.encodeComponent).join('/')}',
      );

      tracks.add(
        OpenAudioTrack(
          releaseId: release.id,
          fileName: name,
          title: title,
          artist: artist,
          album: album,
          format: ext,
          sizeBytes: sizeBytes,
          duration: duration,
          downloadUri: downloadUri,
        ),
      );
    }

    tracks.sort((a, b) => a.fileName.compareTo(b.fileName));
    return List<OpenAudioTrack>.unmodifiable(tracks);
  }

  @override
  Future<String> downloadTrack({
    required OpenAudioTrack track,
    OpenAudioDownloadProgress? onProgress,
  }) async {
    final root = await _resolveDownloadRoot();
    final releaseDir = Directory(
      '${root.path}${Platform.pathSeparator}${_safeSegment(track.releaseId)}',
    );
    await releaseDir.create(recursive: true);

    final leafName = track.fileName.split('/').last;
    final safeFileName = _safeFileName(leafName, fallbackFormat: track.format);
    final destination = File(
      '${releaseDir.path}${Platform.pathSeparator}$safeFileName',
    );
    if (await destination.exists()) {
      final length = await destination.length();
      if (track.sizeBytes == null || length == track.sizeBytes) {
        onProgress?.call(length, length);
        return destination.path;
      }
    }

    final partial = File('${destination.path}.part');
    var existingBytes = 0;
    if (await partial.exists()) {
      existingBytes = await partial.length();
      if (track.sizeBytes != null && existingBytes >= track.sizeBytes!) {
        await partial.delete();
        existingBytes = 0;
      }
    }

    final request = await _httpClient.getUrl(track.downloadUri);
    request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
    if (existingBytes > 0) {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$existingBytes-');
    }
    var response = await request.close();

    if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable &&
        existingBytes > 0) {
      await response.drain<void>();
      if (await partial.exists()) await partial.delete();
      existingBytes = 0;
      final retryRequest = await _httpClient.getUrl(track.downloadUri);
      retryRequest.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      response = await retryRequest.close();
    }

    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.partialContent) {
      await response.drain<void>();
      throw HttpException(
        '下载音频失败，HTTP ${response.statusCode}',
        uri: track.downloadUri,
      );
    }

    final resuming =
        response.statusCode == HttpStatus.partialContent && existingBytes > 0;
    final sink = partial.openWrite(
      mode: resuming ? FileMode.append : FileMode.write,
    );
    var received = resuming ? existingBytes : 0;
    final total = response.contentLength > 0
        ? (resuming
              ? existingBytes + response.contentLength
              : response.contentLength)
        : track.sizeBytes;
    if (resuming) {
      onProgress?.call(received, total);
    }

    try {
      await for (final chunk in response) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
      await sink.close();
      if (await destination.exists()) await destination.delete();
      await partial.rename(destination.path);
      return destination.path;
    } catch (error) {
      try {
        await sink.flush();
      } catch (_) {
        // Best-effort flush before closing an already-failed stream; the
        // original download error is rethrown below and the partial file stays
        // on disk for Range resumption.
      }
      await sink.close();
      rethrow;
    }
  }

  @override
  Future<void> dispose() async {
    _httpClient.close(force: true);
  }

  Future<Map<String, dynamic>> _getJson(Uri uri) async {
    final request = await _httpClient.getUrl(uri);
    request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw HttpException('请求失败，HTTP ${response.statusCode}', uri: uri);
    }
    final body = await utf8.decoder.bind(response).join();
    final decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('开放音频接口返回格式异常');
    }
    return Map<String, dynamic>.from(decoded);
  }

  Future<Directory> _resolveDownloadRoot() async {
    if (downloadRoot != null) {
      await downloadRoot!.create(recursive: true);
      return downloadRoot!;
    }
    final support = await getApplicationSupportDirectory();
    final dir = Directory(
      '${support.path}${Platform.pathSeparator}LyricForge${Platform.pathSeparator}OpenAudioDownloads',
    );
    await dir.create(recursive: true);
    return dir;
  }

  static String? _firstString(Object? value) {
    if (value is String) {
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }
    if (value is num) return value.toString();
    if (value is List && value.isNotEmpty) {
      return _firstString(value.first);
    }
    return null;
  }

  static int? _parseInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  static Duration? _parseDuration(Object? value) {
    final text = _firstString(value);
    if (text == null) return null;
    final asDouble = double.tryParse(text);
    if (asDouble != null && asDouble > 0) {
      return Duration(milliseconds: (asDouble * 1000).round());
    }
    final parts = text.split(':').map(int.tryParse).toList(growable: false);
    if (parts.any((p) => p == null)) return null;
    if (parts.length == 2) {
      return Duration(minutes: parts[0]!, seconds: parts[1]!);
    }
    if (parts.length == 3) {
      return Duration(hours: parts[0]!, minutes: parts[1]!, seconds: parts[2]!);
    }
    return null;
  }

  static String? _extensionOf(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot <= 0 || dot == fileName.length - 1) return null;
    return fileName.substring(dot + 1).toLowerCase();
  }

  static String _baseName(String fileName) {
    final leaf = fileName.split('/').last;
    final dot = leaf.lastIndexOf('.');
    return dot > 0 ? leaf.substring(0, dot) : leaf;
  }

  static String _safeSegment(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return cleaned.isEmpty ? 'release' : cleaned;
  }

  static String _safeFileName(String raw, {required String fallbackFormat}) {
    final cleaned = raw
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .trim();
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
      return 'track.$fallbackFormat';
    }
    return cleaned;
  }
}
