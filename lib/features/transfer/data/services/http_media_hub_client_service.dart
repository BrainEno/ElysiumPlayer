import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../../core/network/http_range_downloader.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../domain/models/media_hub_connection.dart';
import '../../domain/models/remote_audio_track.dart';
import '../../domain/models/remote_project.dart';
import '../../domain/services/media_hub_client_service.dart';
import '../../domain/services/media_hub_discovery_service.dart';
import 'media_hub_tls_identity_store.dart';
import 'udp_media_hub_discovery_service.dart';

typedef MediaHubConnectionResolvedCallback =
    FutureOr<void> Function(MediaHubConnection connection);

class HttpMediaHubClientService
    implements MediaHubClientService, PairingCodeMediaHubClient {
  final HttpClient _httpClient;
  final MediaHubDiscoveryService? discoveryService;
  final MediaHubConnectionResolvedCallback? onConnectionResolved;
  MediaHubConnection? _connection;
  // TLS fingerprints are pinned per host:port so that connecting to one
  // desktop never replaces the pin of another desktop on the same client.
  final Map<String, String> _pinnedTlsFingerprints = <String, String>{};

  HttpMediaHubClientService({
    HttpClient? httpClient,
    this.discoveryService,
    this.onConnectionResolved,
  }) : _httpClient =
           httpClient ??
           HttpClient(context: SecurityContext(withTrustedRoots: false)) {
    _httpClient.badCertificateCallback = (certificate, host, port) {
      final expected = _pinnedTlsFingerprints[_pinKey(host, port)];
      return expected != null &&
          mediaHubTlsFingerprint(certificate.der) == expected;
    };
  }

  static String _pinKey(String host, int port) => '${host.toLowerCase()}:$port';

  @override
  MediaHubConnection? get currentConnection => _connection;

  @override
  bool get isConnected => _connection != null;

  @override
  Future<MediaHubConnection> connect(Uri pairingUri) async {
    final connection = MediaHubConnection.fromPairingUri(pairingUri);
    await connectTo(connection);
    return _connection ?? connection;
  }

  /// Pairs with a desktop Media Hub on the same LAN using its 6-digit code.
  ///
  /// Discovers active desktops via UDP `pair_discover` (carrying only
  /// non-secret host, port, and TLS fingerprint), then exchanges the 6-digit
  /// code over certificate-pinned HTTPS `POST /v1/pair`.
  @override
  Future<MediaHubConnection> connectWithPairingCode({
    required String code,
    UdpMediaHubDiscoveryService? pairingDiscovery,
  }) async {
    final normalized = code.replaceAll(RegExp(r'\s+'), '');
    if (!RegExp(r'^\d{6}$').hasMatch(normalized)) {
      throw const MediaHubClientException('请输入 6 位数字配对码。');
    }

    final discovery =
        pairingDiscovery ??
        (discoveryService is UdpMediaHubDiscoveryService
            ? discoveryService as UdpMediaHubDiscoveryService
            : UdpMediaHubDiscoveryService());
    final candidates = await discovery.discoverPairingCandidates();
    if (candidates.isEmpty) {
      throw const MediaHubClientException(
        '未在局域网发现已开启传输服务的电脑，请确认电脑端已启动服务且与手机在同一网络。',
      );
    }

    MediaHubClientException? lastError;
    for (final candidate in candidates) {
      _pinnedTlsFingerprints[_pinKey(candidate.host, candidate.port)] =
          candidate.tlsFingerprint.toLowerCase();
      final uri = Uri(
        scheme: 'https',
        host: candidate.host,
        port: candidate.port,
        path: '/v1/pair',
      );

      try {
        final request = await _httpClient.postUrl(uri);
        request.headers.contentType = ContentType.json;
        final payload = utf8.encode(jsonEncode({'code': normalized}));
        request.contentLength = payload.length;
        request.add(payload);
        final response = await request.close();
        final body = await utf8.decoder.bind(response).join();

        if (response.statusCode == HttpStatus.ok) {
          final decoded = jsonDecode(body);
          if (decoded is! Map<String, dynamic>) {
            throw const MediaHubClientException('桌面端返回了无效的配对响应。');
          }
          final connection = MediaHubConnection.fromJson({
            ...decoded,
            'host': candidate.host,
            'port': candidate.port,
            'tlsFingerprint': candidate.tlsFingerprint,
          });
          await _connectExact(connection);
          return connection;
        }

        if (response.statusCode == HttpStatus.tooManyRequests) {
          lastError = const MediaHubClientException(
            '输错次数过多，配对已暂时锁定，请在电脑端刷新或重新开启传输服务。',
          );
          break;
        }
        if (response.statusCode == HttpStatus.gone) {
          lastError = const MediaHubClientException(
            '配对码已过期，请在电脑端重新开启传输服务获取新配对码。',
          );
          continue;
        }
        if (response.statusCode == HttpStatus.unauthorized) {
          lastError = const MediaHubClientException('6 位配对码不正确，请核对电脑端显示的数字。');
          continue;
        }
        lastError = MediaHubClientException('配对失败，HTTP ${response.statusCode}');
      } catch (error) {
        if (error is MediaHubClientException) {
          lastError = error;
        } else {
          lastError = MediaHubClientException('配对连接失败: $error');
        }
      }
    }

    throw lastError ?? const MediaHubClientException('6 位配对码验证失败，请重试或改用扫码配对。');
  }

  @override
  Future<void> connectTo(MediaHubConnection connection) async {
    final fingerprint = connection.tlsFingerprint;
    if (fingerprint == null ||
        !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(fingerprint)) {
      throw const MediaHubClientException(
        '保存的连接没有可验证的 TLS 证书指纹，请重新扫描桌面端配对二维码。',
      );
    }

    Object? directError;
    try {
      await _connectExact(connection);
      return;
    } catch (error) {
      directError = error;
    }

    final discovery = discoveryService;
    if (discovery != null && connection.supportsDiscovery) {
      final discovered = await discovery.discover(connection);
      if (discovered != null) {
        final recovered = connection.copyWith(
          host: discovered.host,
          port: discovered.port,
          token: discovered.token,
          tlsFingerprint: discovered.tlsFingerprint,
          deviceId: discovered.deviceId,
        );
        try {
          await _connectExact(recovered);
          return;
        } catch (error) {
          directError = error;
        }
      }
    }

    if (directError is MediaHubClientException) throw directError;
    throw MediaHubClientException('连接桌面端失败: $directError');
  }

  Future<void> _connectExact(MediaHubConnection connection) async {
    final fingerprint = connection.tlsFingerprint;
    if (fingerprint == null ||
        !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(fingerprint)) {
      throw const MediaHubClientException('当前连接没有有效的 TLS 证书指纹，请重新配对。');
    }
    _pinnedTlsFingerprints[_pinKey(connection.host, connection.port)] =
        fingerprint.toLowerCase();

    final response = await _authorizedGet(
      connection,
      connection.resolve('/v1/health'),
    );

    try {
      if (response.statusCode != HttpStatus.ok) {
        throw MediaHubClientException('连接桌面端失败，HTTP ${response.statusCode}');
      }

      final body = await utf8.decoder.bind(response).join();
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic> || decoded['status'] != 'ok') {
        throw const MediaHubClientException('桌面端返回了无效的健康检查响应');
      }
      if (decoded['protocolVersion'] != 2) {
        throw const MediaHubClientException('桌面端 Media Hub 协议版本不兼容');
      }

      _connection = connection;
      final callback = onConnectionResolved;
      if (callback != null) {
        try {
          await callback(connection);
        } catch (_) {
          // A usable live connection must not fail because its cache cannot be
          // refreshed on disk.
        }
      }
    } on FormatException catch (error) {
      throw MediaHubClientException('无法解析桌面端响应: $error');
    }
  }

  @override
  Future<void> disconnect() async {
    _connection = null;
  }

  @override
  Future<List<RemoteAudioTrack>> fetchTracks() async {
    final connection = _requireConnection();
    final response = await _authorizedGet(
      connection,
      connection.resolve('/v1/tracks'),
    );

    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw MediaHubClientException('获取桌面曲目失败，HTTP ${response.statusCode}');
    }

    try {
      final body = await utf8.decoder.bind(response).join();
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('响应不是 JSON 对象');
      }

      final tracks = decoded['tracks'];
      if (tracks is! List) {
        throw const FormatException('响应缺少 tracks');
      }

      return tracks
          .map((item) {
            if (item is! Map) {
              throw const FormatException('曲目数据格式无效');
            }
            return RemoteAudioTrack.fromJson(Map<String, dynamic>.from(item));
          })
          .toList(growable: false);
    } on FormatException catch (error) {
      throw MediaHubClientException('无法解析桌面曲目列表: $error');
    }
  }

  @override
  Uri playbackUriFor(RemoteAudioTrack track) {
    final connection = _requireConnection();
    return connection.resolve(track.streamPath);
  }

  @override
  Future<LyricDocument?> fetchLyrics(RemoteAudioTrack track) async {
    if (!track.hasLyrics || track.lyricsPath == null) return null;

    final connection = _requireConnection();
    final response = await _authorizedGet(
      connection,
      connection.resolve(track.lyricsPath!),
    );

    if (response.statusCode == HttpStatus.notFound) {
      await response.drain<void>();
      return null;
    }
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw MediaHubClientException('获取远程歌词失败，HTTP ${response.statusCode}');
    }

    try {
      final body = await utf8.decoder.bind(response).join();
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('歌词响应不是 JSON 对象');
      }
      final lyrics = decoded['lyrics'];
      if (lyrics is! Map) {
        throw const FormatException('歌词响应缺少 lyrics');
      }
      return LyricDocument.fromJson(Map<String, dynamic>.from(lyrics));
    } on FormatException catch (error) {
      throw MediaHubClientException('无法解析远程歌词: $error');
    }
  }

  @override
  Future<List<int>> fetchArtwork(RemoteAudioTrack track) async {
    if (!track.hasArtwork || track.artworkPath == null) return <int>[];
    final connection = _requireConnection();
    final response = await _authorizedGet(
      connection,
      connection.resolve(track.artworkPath!),
    );
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw MediaHubClientException('下载远程封面失败，HTTP ${response.statusCode}');
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      bytes.addAll(chunk);
    }
    return bytes;
  }

  @override
  Future<void> downloadTrack({
    required RemoteAudioTrack track,
    required String destinationPath,
    TransferProgressCallback? onProgress,
  }) async {
    final connection = _requireConnection();
    final uri = connection.resolve(track.downloadPath);
    final downloader = HttpRangeDownloader(httpClient: _httpClient);
    try {
      await downloader.download(
        uri: uri,
        destinationPath: destinationPath,
        headers: <String, String>{
          HttpHeaders.authorizationHeader: 'Bearer ${connection.token}',
        },
        expectedBytes: track.byteLength > 0 ? track.byteLength : null,
        onProgress: onProgress,
      );
    } on HttpRangeDownloadException catch (error) {
      throw MediaHubClientException(error.message);
    } on SocketException catch (error) {
      throw MediaHubClientException('下载音频时网络中断: ${error.message}');
    } on TimeoutException {
      throw const MediaHubClientException('下载音频超时，请检查局域网连接');
    } catch (error) {
      throw MediaHubClientException('下载音频失败: $error');
    }
  }

  @override
  Future<void> uploadFile({
    required String sourcePath,
    String? remoteFileName,
    TransferProgressCallback? onProgress,
  }) async {
    final connection = _requireConnection();
    final file = File(sourcePath);
    if (!await file.exists()) {
      throw const MediaHubClientException('要发送的本地音频文件不存在');
    }

    final total = await file.length();
    final fallbackName = file.uri.pathSegments.isEmpty
        ? 'audio'
        : file.uri.pathSegments.last;
    final uri = connection
        .resolve('/v1/incoming/audio')
        .replace(
          queryParameters: {
            'filename': remoteFileName?.trim().isNotEmpty == true
                ? remoteFileName!.trim()
                : fallbackName,
          },
        );

    try {
      final request = await _httpClient.postUrl(uri);
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${connection.token}',
      );
      request.headers.contentType = ContentType.binary;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.contentLength = total;

      var transferred = 0;
      await for (final chunk in file.openRead()) {
        request.add(chunk);
        transferred += chunk.length;
        onProgress?.call(transferred, total);
      }

      final response = await request.close();
      if (response.statusCode != HttpStatus.created &&
          response.statusCode != HttpStatus.ok) {
        final body = await utf8.decoder.bind(response).join();
        throw MediaHubClientException(
          '上传音频失败，HTTP ${response.statusCode}'
          '${body.isEmpty ? '' : '：$body'}',
        );
      }
      await response.drain<void>();
    } on MediaHubClientException {
      rethrow;
    } on SocketException catch (error) {
      throw MediaHubClientException('上传时无法连接桌面端: ${error.message}');
    } on HttpException catch (error) {
      throw MediaHubClientException('上传连接失败: ${error.message}');
    } catch (error) {
      throw MediaHubClientException('上传音频失败: $error');
    }
  }

  @override
  Future<List<RemoteProject>> fetchProjects() async {
    final connection = _requireConnection();
    final response = await _authorizedGet(
      connection,
      connection.resolve('/v1/projects'),
    );

    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw MediaHubClientException('获取桌面工程列表失败，HTTP ${response.statusCode}');
    }

    try {
      final body = await utf8.decoder.bind(response).join();
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('响应不是 JSON 对象');
      }

      final projects = decoded['projects'];
      if (projects is! List) {
        throw const FormatException('响应缺少 projects');
      }

      return projects
          .map((item) {
            if (item is! Map) {
              throw const FormatException('工程数据格式无效');
            }
            return RemoteProject.fromJson(Map<String, dynamic>.from(item));
          })
          .toList(growable: false);
    } on FormatException catch (error) {
      throw MediaHubClientException('无法解析桌面工程列表: $error');
    }
  }

  @override
  Future<RemoteProjectDetail> fetchProject(String projectId) async {
    final connection = _requireConnection();

    final manifestResponse = await _authorizedGet(
      connection,
      connection.resolve('/v1/projects/$projectId/manifest'),
    );
    if (manifestResponse.statusCode == HttpStatus.notFound) {
      await manifestResponse.drain<void>();
      throw const MediaHubClientException('桌面端找不到该工程');
    }
    if (manifestResponse.statusCode != HttpStatus.ok) {
      await manifestResponse.drain<void>();
      throw MediaHubClientException(
        '获取远程工程清单失败，HTTP ${manifestResponse.statusCode}',
      );
    }

    final RemoteProject project;
    final Map<String, dynamic> manifestJson;
    try {
      final body = await utf8.decoder.bind(manifestResponse).join();
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('清单响应不是 JSON 对象');
      }
      final rawProject = decoded['project'];
      final rawManifest = decoded['manifest'];
      if (rawProject is! Map || rawManifest is! Map) {
        throw const FormatException('清单响应缺少 project 或 manifest');
      }
      project = RemoteProject.fromJson(Map<String, dynamic>.from(rawProject));
      manifestJson = Map<String, dynamic>.from(rawManifest);
    } on FormatException catch (error) {
      throw MediaHubClientException('无法解析远程工程清单: $error');
    }

    final lyricsResponse = await _authorizedGet(
      connection,
      connection.resolve('/v1/projects/$projectId/lyrics'),
    );
    if (lyricsResponse.statusCode != HttpStatus.ok) {
      await lyricsResponse.drain<void>();
      throw MediaHubClientException(
        '获取远程工程歌词失败，HTTP ${lyricsResponse.statusCode}',
      );
    }

    final Map<String, dynamic> lyricsJson;
    try {
      final body = await utf8.decoder.bind(lyricsResponse).join();
      if (body.trim().isEmpty) {
        lyricsJson = <String, dynamic>{};
      } else {
        final decoded = jsonDecode(body);
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException('歌词响应不是 JSON 对象');
        }
        final lyrics = decoded['lyrics'];
        if (lyrics is! Map) {
          throw const FormatException('歌词响应缺少 lyrics');
        }
        lyricsJson = Map<String, dynamic>.from(lyrics);
      }
    } on FormatException catch (error) {
      throw MediaHubClientException('无法解析远程工程歌词: $error');
    }

    return RemoteProjectDetail(
      project: project,
      manifestJson: manifestJson,
      lyricsJson: lyricsJson,
    );
  }

  @override
  Future<void> downloadProjectComponent({
    required String projectId,
    required String kind,
    required String destinationPath,
    TransferProgressCallback? onProgress,
  }) async {
    final connection = _requireConnection();
    final uri = connection.resolve('/v1/projects/$projectId/files/$kind');
    final response = await _authorizedGet(connection, uri);

    if (response.statusCode == HttpStatus.notFound) {
      await response.drain<void>();
      throw MediaHubClientException('桌面端没有该工程组件: $kind');
    }
    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.partialContent) {
      await response.drain<void>();
      throw MediaHubClientException('下载工程组件失败，HTTP ${response.statusCode}');
    }

    final destination = File(destinationPath);
    final partial = File('$destinationPath.part');
    await partial.parent.create(recursive: true);

    if (await partial.exists()) {
      await partial.delete();
    }

    final sink = partial.openWrite();
    var transferred = 0;
    final total = response.contentLength > 0 ? response.contentLength : null;

    try {
      await for (final chunk in response) {
        sink.add(chunk);
        transferred += chunk.length;
        onProgress?.call(transferred, total);
      }
      await sink.flush();
      await sink.close();

      if (await destination.exists()) {
        await destination.delete();
      }
      await partial.rename(destination.path);
    } catch (error) {
      await sink.close();
      if (await partial.exists()) {
        await partial.delete();
      }
      throw MediaHubClientException('下载工程组件失败: $error');
    }
  }

  @override
  Future<List<RemoteProjectTake>> fetchProjectTakes(String projectId) async {
    final connection = _requireConnection();
    final response = await _authorizedGet(
      connection,
      connection.resolve('/v1/projects/$projectId/takes'),
    );

    if (response.statusCode == HttpStatus.notFound) {
      // An older desktop without the takes endpoints (or a project that
      // vanished between fetches) degrades to "no recordings" instead of
      // failing the whole import.
      await response.drain<void>();
      return const <RemoteProjectTake>[];
    }
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw MediaHubClientException('获取远程录音列表失败，HTTP ${response.statusCode}');
    }

    try {
      final body = await utf8.decoder.bind(response).join();
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('响应不是 JSON 对象');
      }

      final takes = decoded['takes'];
      if (takes is! List) {
        throw const FormatException('响应缺少 takes');
      }

      return takes
          .map((item) {
            if (item is! Map) {
              throw const FormatException('录音数据格式无效');
            }
            return RemoteProjectTake.fromJson(Map<String, dynamic>.from(item));
          })
          .toList(growable: false);
    } on FormatException catch (error) {
      throw MediaHubClientException('无法解析远程录音列表: $error');
    }
  }

  @override
  Future<void> downloadProjectTakeFile({
    required String projectId,
    required String takeName,
    required String fileName,
    required String destinationPath,
    TransferProgressCallback? onProgress,
  }) async {
    final connection = _requireConnection();
    final uri = connection.resolve(
      '/v1/projects/$projectId/takes/$takeName/$fileName',
    );
    final response = await _authorizedGet(connection, uri);

    if (response.statusCode == HttpStatus.notFound) {
      await response.drain<void>();
      throw MediaHubClientException('桌面端没有该录音文件: $takeName/$fileName');
    }
    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.partialContent) {
      await response.drain<void>();
      throw MediaHubClientException('下载录音文件失败，HTTP ${response.statusCode}');
    }

    final destination = File(destinationPath);
    final partial = File('$destinationPath.part');
    await partial.parent.create(recursive: true);

    if (await partial.exists()) {
      await partial.delete();
    }

    final sink = partial.openWrite();
    var transferred = 0;
    final total = response.contentLength > 0 ? response.contentLength : null;

    try {
      await for (final chunk in response) {
        sink.add(chunk);
        transferred += chunk.length;
        onProgress?.call(transferred, total);
      }
      await sink.flush();
      await sink.close();

      if (await destination.exists()) {
        await destination.delete();
      }
      await partial.rename(destination.path);
    } catch (error) {
      await sink.close();
      if (await partial.exists()) {
        await partial.delete();
      }
      throw MediaHubClientException('下载录音文件失败: $error');
    }
  }

  @override
  Future<void> dispose() async {
    _connection = null;
    _httpClient.close(force: true);
  }

  Future<HttpClientResponse> _authorizedGet(
    MediaHubConnection connection,
    Uri uri, {
    Map<String, String>? headers,
  }) async {
    try {
      final request = await _httpClient.getUrl(uri);
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${connection.token}',
      );
      request.headers.set(HttpHeaders.acceptHeader, 'application/json, */*');
      if (headers != null) {
        for (final entry in headers.entries) {
          request.headers.set(entry.key, entry.value);
        }
      }
      return await request.close();
    } on SocketException catch (error) {
      throw MediaHubClientException('无法连接桌面端: ${error.message}');
    } on HttpException catch (error) {
      throw MediaHubClientException('桌面端连接失败: ${error.message}');
    }
  }

  MediaHubConnection _requireConnection() {
    final connection = _connection;
    if (connection == null) {
      throw const MediaHubClientException('尚未连接桌面 Media Hub');
    }
    return connection;
  }
}

class MediaHubClientException implements Exception {
  final String message;

  const MediaHubClientException(this.message);

  @override
  String toString() => 'MediaHubClientException: $message';
}
