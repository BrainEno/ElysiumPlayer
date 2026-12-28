import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../domain/models/transcription_models.dart';
import 'asr_download_http_client_factory.dart';
import 'asr_endpoints.dart';
import 'hugging_face_file_metadata.dart';
import 'resumable_file_download.dart';

/// Injectable URI builders for managed model downloads.
///
/// Production uses the official Hugging Face and ModelScope endpoints. Tests
/// can point the same HTTP implementation at a local server to exercise HEAD,
/// GET, Range, manifest, fallback and checksum behavior without live gigabyte
/// downloads.
class AsrModelDownloadEndpoints {
  final Uri Function(String modelId, String fileName) huggingFaceFileUri;
  final Uri Function(String modelId) modelScopeManifestUri;
  final Uri Function(String modelId, String fileName) modelScopeFileUri;

  const AsrModelDownloadEndpoints({
    required this.huggingFaceFileUri,
    required this.modelScopeManifestUri,
    required this.modelScopeFileUri,
  });

  static const official = AsrModelDownloadEndpoints(
    huggingFaceFileUri: AsrEndpoints.huggingFaceFile,
    modelScopeManifestUri: AsrEndpoints.modelScopeManifest,
    modelScopeFileUri: AsrEndpoints.modelScopeFile,
  );
}

/// Fetches and caches remote model file metadata from Hugging Face and
/// ModelScope, and formats redacted HTTP diagnostics for download failures.
class AsrModelMetadataClient {
  final AsrDownloadHttpClientFactory httpClientFactory;
  final AsrModelDownloadEndpoints downloadEndpoints;
  final AsrTransferCancellation transfer;
  final Duration timeout;
  final String Function(String modelId) modelLabel;

  final Map<String, Future<Map<String, HuggingFaceFileMetadata>>>
  _modelScopeManifestCache = {};

  AsrModelMetadataClient({
    required this.httpClientFactory,
    required this.downloadEndpoints,
    required this.transfer,
    required this.timeout,
    required this.modelLabel,
  });

  /// Clears the per-attempt ModelScope manifest cache so a later retry
  /// re-reads official remote metadata.
  void clearManifestCache() => _modelScopeManifestCache.clear();

  Future<HuggingFaceFileMetadata> fetchModelFileMetadata({
    required String modelId,
    required String fileName,
    required String proxyOverride,
    void Function()? onFallbackToModelScope,
  }) async {
    Object? huggingFaceError;
    try {
      final hfMetadata = await fetchHuggingFaceModelFileMetadata(
        modelId: modelId,
        fileName: fileName,
        proxyOverride: proxyOverride,
      );
      if (hfMetadata.sha256 != null) return hfMetadata;
      return await _tryEnrichTrustedSha256FromModelScope(
        hfMetadata: hfMetadata,
        modelId: modelId,
        fileName: fileName,
        proxyOverride: proxyOverride,
      );
    } catch (error) {
      transfer.throwIfRequested();
      huggingFaceError = error;
    }

    onFallbackToModelScope?.call();
    try {
      return await fetchModelScopeFileMetadata(
        modelId: modelId,
        fileName: fileName,
        proxyOverride: proxyOverride,
      );
    } catch (modelScopeError) {
      transfer.throwIfRequested();
      throw TranscriptionException(
        '无法读取 ${modelLabel(modelId)} 文件元数据：Hugging Face 与 ModelScope 均失败',
        details:
            'Hugging Face: $huggingFaceError\nModelScope: $modelScopeError',
      );
    }
  }

  Future<HuggingFaceFileMetadata> _tryEnrichTrustedSha256FromModelScope({
    required HuggingFaceFileMetadata hfMetadata,
    required String modelId,
    required String fileName,
    required String proxyOverride,
  }) async {
    try {
      final mirror = await fetchModelScopeFileMetadata(
        modelId: modelId,
        fileName: fileName,
        proxyOverride: proxyOverride,
      );
      if (mirror.sizeBytes == hfMetadata.sizeBytes && mirror.sha256 != null) {
        return HuggingFaceFileMetadata(
          etag: hfMetadata.etag,
          sizeBytes: hfMetadata.sizeBytes,
          sha256: mirror.sha256,
          source: hfMetadata.source,
        );
      }
      return hfMetadata;
    } catch (_) {
      transfer.throwIfRequested();
      return hfMetadata;
    }
  }

  Future<HuggingFaceFileMetadata> fetchHuggingFaceModelFileMetadata({
    required String modelId,
    required String fileName,
    required String proxyOverride,
  }) async {
    transfer.throwIfRequested();
    final uri = downloadEndpoints.huggingFaceFileUri(modelId, fileName);
    final client = await httpClientFactory.create(manualProxy: proxyOverride);
    client.userAgent = 'LyricForge/1.0';
    transfer.track(client);

    try {
      transfer.throwIfRequested();
      final request = await client.headUrl(uri);
      transfer.track(client, request);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await request.close().timeout(timeout);
      transfer.requestDone();

      if (response.statusCode < 200 || response.statusCode >= 400) {
        await response.drain<void>().timeout(timeout);
        throw TranscriptionException(
          '无法读取 ${modelLabel(modelId)} 文件元数据',
          details: '$fileName: HTTP ${response.statusCode}',
        );
      }

      final headers = <String, String>{};
      response.headers.forEach((name, values) {
        headers[name.toLowerCase()] = values.join(',');
      });
      await response.drain<void>().timeout(timeout);

      try {
        return HuggingFaceFileMetadata.fromHeaders(headers);
      } on FormatException catch (error) {
        throw TranscriptionException(
          '${modelLabel(modelId)} 缺少可信的远端完整性元数据',
          details: '$fileName: ${error.message}',
        );
      }
    } on TranscriptionException {
      rethrow;
    } catch (error) {
      transfer.throwIfRequested();
      throw TranscriptionException(
        '无法读取 ${modelLabel(modelId)} 文件元数据',
        details: '$fileName: $error',
      );
    } finally {
      transfer.release(client);
      client.close(force: true);
    }
  }

  Future<HuggingFaceFileMetadata> fetchModelScopeFileMetadata({
    required String modelId,
    required String fileName,
    required String proxyOverride,
  }) async {
    final manifestFuture = _modelScopeManifestCache.putIfAbsent(
      modelId,
      () => fetchModelScopeFileManifest(
        modelId: modelId,
        proxyOverride: proxyOverride,
      ),
    );

    late Map<String, HuggingFaceFileMetadata> manifest;
    try {
      manifest = await manifestFuture;
    } catch (_) {
      if (identical(_modelScopeManifestCache[modelId], manifestFuture)) {
        _modelScopeManifestCache.remove(modelId);
      }
      rethrow;
    }

    final metadata = manifest[fileName];
    if (metadata == null) {
      throw TranscriptionException(
        'ModelScope 模型清单中缺少 $fileName',
        details: 'model=$modelId, revision=master',
      );
    }
    return metadata;
  }

  Future<Map<String, HuggingFaceFileMetadata>> fetchModelScopeFileManifest({
    required String modelId,
    required String proxyOverride,
  }) async {
    transfer.throwIfRequested();
    final uri = downloadEndpoints.modelScopeManifestUri(modelId);
    final client = await httpClientFactory.create(manualProxy: proxyOverride);
    client.userAgent = 'LyricForge/1.0';
    transfer.track(client);

    try {
      transfer.throwIfRequested();
      final request = await client.getUrl(uri);
      transfer.track(client, request);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await request.close().timeout(timeout);
      transfer.requestDone();
      if (response.statusCode != HttpStatus.ok) {
        final body = await utf8.decoder.bind(response).join().timeout(timeout);
        throw TranscriptionException(
          'ModelScope 无法读取模型文件清单',
          details: 'model=$modelId, HTTP ${response.statusCode}: $body',
        );
      }

      final body = await utf8.decoder.bind(response).join().timeout(timeout);
      try {
        return HuggingFaceFileMetadata.fromModelScopeManifest(jsonDecode(body));
      } on FormatException catch (error) {
        throw TranscriptionException(
          'ModelScope 返回的模型文件清单无效',
          details: error.message,
        );
      }
    } on TranscriptionException {
      rethrow;
    } catch (error) {
      transfer.throwIfRequested();
      throw TranscriptionException('无法连接 ModelScope 模型文件清单', details: '$error');
    } finally {
      transfer.release(client);
      client.close(force: true);
    }
  }

  String redactDownloadUri(Uri uri) {
    // Redirects may contain signed CDN query parameters. Keep the host/path
    // for diagnosis but never surface transient credentials or signatures.
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
    ).toString();
  }

  String downloadResponseDiagnostics(
    Uri requestedUri,
    HttpClientResponse response,
  ) {
    final redirects = response.redirects
        .map(
          (redirect) =>
              'HTTP ${redirect.statusCode} ${redirect.method} -> '
              '${redactDownloadUri(redirect.location)}',
        )
        .join(' | ');
    return 'requested=${redactDownloadUri(requestedUri)}; '
        'redirects=${redirects.isEmpty ? 'none' : redirects}; '
        'response=HTTP ${response.statusCode} ${response.reasonPhrase}; '
        'content-type=${response.headers.value('content-type') ?? 'unknown'}; '
        'content-length=${response.contentLength}; '
        'content-range=${response.headers.value('content-range') ?? 'none'}';
  }
}
