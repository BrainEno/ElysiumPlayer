import 'dart:async';
import 'dart:convert';
import 'dart:io';

typedef HttpRangeProgressCallback = void Function(int received, int? total);

class HttpRangeDownloadException implements Exception {
  final String message;
  final int? statusCode;
  final Uri? uri;
  final bool isCancelled;

  const HttpRangeDownloadException(
    this.message, {
    this.statusCode,
    this.uri,
    this.isCancelled = false,
  });

  @override
  String toString() => message;
}

class HttpRangeCancellationToken {
  bool _cancelled = false;
  bool _deletePartialOnCancel = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;
  bool get deletePartialOnCancel => _deletePartialOnCancel;

  void cancel({bool deletePartial = false}) {
    if (_cancelled) return;
    _cancelled = true;
    _deletePartialOnCancel = deletePartial;
    final copy = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final listener in copy) {
      listener();
    }
  }

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }
}

class ParsedContentRange {
  final int start;
  final int end;
  final int? total;

  const ParsedContentRange({
    required this.start,
    required this.end,
    required this.total,
  });

  int get sliceLength => end - start + 1;

  /// Parses standard HTTP `Content-Range: bytes <start>-<end>/<total|*>` header.
  static ParsedContentRange? parse(String? raw) {
    if (raw == null) return null;
    final match = RegExp(
      r'^\s*bytes\s+(\d+)-(\d+)/(\d+|\*)\s*$',
      caseSensitive: false,
    ).firstMatch(raw);
    if (match == null) return null;
    final start = int.tryParse(match.group(1)!);
    final end = int.tryParse(match.group(2)!);
    final totalRaw = match.group(3)!;
    final total = totalRaw == '*' ? null : int.tryParse(totalRaw);
    if (start == null || end == null || start < 0 || end < start) return null;
    if (total != null && total <= end) return null;
    return ParsedContentRange(start: start, end: end, total: total);
  }
}

class HttpRangeDownloadResult {
  final String path;
  final int bytes;
  final bool resumed;
  final bool skippedExisting;
  final String? etag;
  final String? lastModified;

  const HttpRangeDownloadResult({
    required this.path,
    required this.bytes,
    required this.resumed,
    required this.skippedExisting,
    this.etag,
    this.lastModified,
  });
}

class _PartialMeta {
  final String? etag;
  final String? lastModified;
  final int? totalBytes;
  final String? uri;

  const _PartialMeta({this.etag, this.lastModified, this.totalBytes, this.uri});

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (etag != null) 'etag': etag,
    if (lastModified != null) 'lastModified': lastModified,
    if (totalBytes != null) 'totalBytes': totalBytes,
    if (uri != null) 'uri': uri,
  };

  static Future<_PartialMeta?> read(File file) async {
    try {
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      return _PartialMeta(
        etag: decoded['etag'] is String ? decoded['etag'] as String : null,
        lastModified: decoded['lastModified'] is String
            ? decoded['lastModified'] as String
            : null,
        totalBytes: decoded['totalBytes'] is int
            ? decoded['totalBytes'] as int
            : null,
        uri: decoded['uri'] is String ? decoded['uri'] as String : null,
      );
    } catch (_) {
      // Corrupt sidecar metadata is treated as absent so resume validates
      // conservatively or restarts cleanly.
      return null;
    }
  }

  Future<void> write(File file) async {
    try {
      await file.writeAsString(jsonEncode(toJson()), flush: true);
    } catch (_) {
      // Best-effort sidecar persistence; download itself continues safely.
    }
  }
}

/// Production-hardened HTTP downloader with verified Range resumption,
/// `ETag`/`Last-Modified` (`If-Range`) validation, `Content-Range` offset
/// checking, `416` fallback, `Content-Length` integrity checks, per-path
/// concurrency protection, and atomic promotion so completed files are never
/// corrupted by interrupted retries.
class HttpRangeDownloader {
  static final Set<String> _inFlightPaths = <String>{};

  final HttpClient _httpClient;
  final Duration requestTimeout;

  HttpRangeDownloader({
    required HttpClient httpClient,
    this.requestTimeout = const Duration(seconds: 30),
  }) : _httpClient = httpClient;

  static File partialFileFor(String destinationPath) =>
      File('$destinationPath.part');

  static File metaFileFor(String destinationPath) =>
      File('$destinationPath.part.meta.json');

  /// Removes any leftover `.part` and `.part.meta.json` temporary files for
  /// [destinationPath]. Never deletes [destinationPath] itself.
  static Future<void> cleanupPartialFiles(String destinationPath) async {
    for (final file in <File>[
      partialFileFor(destinationPath),
      metaFileFor(destinationPath),
    ]) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {
        // Ignore best-effort cleanup errors when files are already gone.
      }
    }
  }

  /// Cleans up stale `.part` and `.part.meta.json` files inside [directory].
  static Future<int> cleanupStalePartialsInDirectory(
    Directory directory, {
    Duration maxAge = Duration.zero,
  }) async {
    if (!await directory.exists()) return 0;
    final cutoff = DateTime.now().subtract(maxAge);
    var removed = 0;
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) continue;
      final p = entity.path;
      if (!p.endsWith('.part') && !p.endsWith('.part.meta.json')) continue;
      final basePath = p.endsWith('.part.meta.json')
          ? p.substring(0, p.length - '.part.meta.json'.length)
          : p.substring(0, p.length - '.part'.length);
      if (_inFlightPaths.contains(_normalizeKey(basePath))) continue;
      try {
        if (maxAge > Duration.zero) {
          final stat = await entity.stat();
          if (stat.modified.isAfter(cutoff)) continue;
        }
        await entity.delete();
        removed++;
      } catch (_) {
        // Ignore concurrent deletion or permission issues during sweep.
      }
    }
    return removed;
  }

  Future<HttpRangeDownloadResult> download({
    required Uri uri,
    required String destinationPath,
    Map<String, String>? headers,
    int? expectedBytes,
    HttpRangeProgressCallback? onProgress,
    HttpRangeCancellationToken? cancelToken,
    bool Function(Uri targetUri)? redirectValidator,
    int maxRedirects = 5,
  }) async {
    final lockKey = _normalizeKey(destinationPath);
    if (!_inFlightPaths.add(lockKey)) {
      throw HttpRangeDownloadException('该目标文件已有下载任务正在进行中', uri: uri);
    }

    try {
      final destination = File(destinationPath);
      final partial = partialFileFor(destinationPath);
      final metaFile = metaFileFor(destinationPath);
      await destination.parent.create(recursive: true);

      if (await destination.exists()) {
        final existingDestLen = await destination.length();
        if (expectedBytes != null &&
            expectedBytes > 0 &&
            existingDestLen == expectedBytes) {
          await cleanupPartialFiles(destinationPath);
          onProgress?.call(existingDestLen, existingDestLen);
          return HttpRangeDownloadResult(
            path: destination.path,
            bytes: existingDestLen,
            resumed: false,
            skippedExisting: true,
          );
        }
      }

      var existingBytes = 0;
      var savedMeta = await _PartialMeta.read(metaFile);
      if (await partial.exists()) {
        existingBytes = await partial.length();
        final uriMismatch =
            savedMeta?.uri != null && savedMeta!.uri != uri.toString();
        final oversize =
            expectedBytes != null &&
            expectedBytes > 0 &&
            existingBytes > expectedBytes;
        if (uriMismatch || oversize) {
          await cleanupPartialFiles(destinationPath);
          existingBytes = 0;
          savedMeta = null;
        } else if (expectedBytes != null &&
            expectedBytes > 0 &&
            existingBytes == expectedBytes) {
          await _promotePartial(partial, destination, metaFile);
          onProgress?.call(existingBytes, existingBytes);
          return HttpRangeDownloadResult(
            path: destination.path,
            bytes: existingBytes,
            resumed: true,
            skippedExisting: false,
            etag: savedMeta?.etag,
            lastModified: savedMeta?.lastModified,
          );
        }
      } else {
        savedMeta = null;
      }

      var allowRange = existingBytes > 0;
      var retriedFull = false;

      while (true) {
        _checkCancelled(cancelToken, uri);
        final response = await _openRequest(
          uri: uri,
          headers: headers,
          rangeStart: allowRange ? existingBytes : null,
          ifRange: allowRange
              ? (savedMeta?.etag ?? savedMeta?.lastModified)
              : null,
          redirectValidator: redirectValidator,
          maxRedirects: maxRedirects,
        );

        if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable &&
            allowRange &&
            !retriedFull) {
          await response.drain<void>();
          await cleanupPartialFiles(destinationPath);
          existingBytes = 0;
          savedMeta = null;
          allowRange = false;
          retriedFull = true;
          continue;
        }

        if (response.statusCode != HttpStatus.ok &&
            response.statusCode != HttpStatus.partialContent) {
          await response.drain<void>();
          throw HttpRangeDownloadException(
            '下载失败，HTTP ${response.statusCode}',
            statusCode: response.statusCode,
            uri: uri,
          );
        }

        final respEtag = response.headers.value(HttpHeaders.etagHeader);
        final respLastModified = response.headers.value(
          HttpHeaders.lastModifiedHeader,
        );

        var resuming = false;
        int? totalBytes;

        if (response.statusCode == HttpStatus.partialContent && allowRange) {
          final parsedRange = ParsedContentRange.parse(
            response.headers.value(HttpHeaders.contentRangeHeader),
          );
          final validatorChanged = _hasRemoteValidatorChanged(
            saved: savedMeta,
            responseEtag: respEtag,
            responseLastModified: respLastModified,
          );
          final contentLengthMismatch =
              response.contentLength > 0 &&
              parsedRange != null &&
              response.contentLength != parsedRange.sliceLength;
          final expectedTotalMismatch =
              expectedBytes != null &&
              expectedBytes > 0 &&
              parsedRange?.total != null &&
              parsedRange!.total != expectedBytes;

          if (parsedRange == null ||
              parsedRange.start != existingBytes ||
              validatorChanged ||
              contentLengthMismatch ||
              expectedTotalMismatch) {
            await response.drain<void>();
            if (!retriedFull) {
              await cleanupPartialFiles(destinationPath);
              existingBytes = 0;
              savedMeta = null;
              allowRange = false;
              retriedFull = true;
              continue;
            }
            throw HttpRangeDownloadException(
              '服务端返回的 Content-Range 与本地续传偏移不一致',
              statusCode: response.statusCode,
              uri: uri,
            );
          }

          resuming = true;
          totalBytes =
              parsedRange.total ??
              (response.contentLength > 0
                  ? existingBytes + response.contentLength
                  : expectedBytes);
        } else {
          // 200 OK (either fresh download, server ignored Range, or If-Range
          // detected remote modification). Safely overwrite partial from 0.
          if (existingBytes > 0) {
            existingBytes = 0;
          }
          totalBytes = response.contentLength > 0
              ? response.contentLength
              : expectedBytes;
        }

        await _PartialMeta(
          etag: respEtag ?? savedMeta?.etag,
          lastModified: respLastModified ?? savedMeta?.lastModified,
          totalBytes: totalBytes,
          uri: uri.toString(),
        ).write(metaFile);

        final sink = partial.openWrite(
          mode: resuming ? FileMode.append : FileMode.write,
        );
        var received = resuming ? existingBytes : 0;
        var chunkBytes = 0;
        if (resuming) {
          onProgress?.call(received, totalBytes);
        }

        try {
          await for (final chunk in response) {
            if (cancelToken?.isCancelled == true) {
              await sink.flush();
              await sink.close();
              if (cancelToken!.deletePartialOnCancel) {
                await cleanupPartialFiles(destinationPath);
              }
              throw HttpRangeDownloadException(
                '下载已取消',
                uri: uri,
                isCancelled: true,
              );
            }
            sink.add(chunk);
            chunkBytes += chunk.length;
            received += chunk.length;
            onProgress?.call(received, totalBytes);
          }
          await sink.flush();
          await sink.close();
        } catch (error) {
          try {
            await sink.flush();
          } catch (_) {
            // Best-effort flush before closing an interrupted stream so valid
            // bytes remain on disk for a subsequent Range resume.
          }
          try {
            await sink.close();
          } catch (_) {
            // Ignore double-close errors after cancellation.
          }
          if (cancelToken?.isCancelled == true &&
              cancelToken!.deletePartialOnCancel) {
            await cleanupPartialFiles(destinationPath);
          }
          rethrow;
        }

        // Integrity verification before touching the final destination file.
        if (response.contentLength > 0 &&
            chunkBytes != response.contentLength) {
          throw HttpRangeDownloadException(
            '下载数据不完整（期望 ${response.contentLength} 字节，实际接收 $chunkBytes 字节）',
            uri: uri,
          );
        }
        final actualPartialSize = await partial.length();
        if (totalBytes != null &&
            totalBytes > 0 &&
            actualPartialSize != totalBytes) {
          throw HttpRangeDownloadException(
            '文件完整性校验失败（期望 $totalBytes 字节，实际 $actualPartialSize 字节）',
            uri: uri,
          );
        }

        await _promotePartial(partial, destination, metaFile);
        return HttpRangeDownloadResult(
          path: destination.path,
          bytes: actualPartialSize,
          resumed: resuming,
          skippedExisting: false,
          etag: respEtag,
          lastModified: respLastModified,
        );
      }
    } finally {
      _inFlightPaths.remove(lockKey);
    }
  }

  Future<HttpClientResponse> _openRequest({
    required Uri uri,
    Map<String, String>? headers,
    int? rangeStart,
    String? ifRange,
    bool Function(Uri targetUri)? redirectValidator,
    int maxRedirects = 5,
  }) async {
    var currentUri = uri;
    var hops = 0;

    while (true) {
      if (redirectValidator != null && !redirectValidator(currentUri)) {
        throw HttpRangeDownloadException(
          '下载目标地址未通过安全来源校验：$currentUri',
          uri: currentUri,
        );
      }

      final request = await _httpClient
          .getUrl(currentUri)
          .timeout(requestTimeout);
      if (redirectValidator != null) {
        request.followRedirects = false;
      }
      headers?.forEach((key, value) {
        request.headers.set(key, value);
      });
      if (rangeStart != null && rangeStart > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$rangeStart-');
        if (ifRange != null && ifRange.trim().isNotEmpty) {
          request.headers.set(HttpHeaders.ifRangeHeader, ifRange.trim());
        }
      }
      final response = await request.close().timeout(requestTimeout);

      final isRedirect =
          response.statusCode == HttpStatus.movedPermanently ||
          response.statusCode == HttpStatus.found ||
          response.statusCode == HttpStatus.seeOther ||
          response.statusCode == HttpStatus.temporaryRedirect ||
          response.statusCode == HttpStatus.permanentRedirect;

      if (redirectValidator != null && isRedirect) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (location == null || location.trim().isEmpty) {
          throw HttpRangeDownloadException(
            '下载重定向缺少 Location 头',
            statusCode: response.statusCode,
            uri: currentUri,
          );
        }
        hops++;
        if (hops > maxRedirects) {
          throw HttpRangeDownloadException(
            '下载重定向次数超过上限（$maxRedirects 次）',
            statusCode: response.statusCode,
            uri: currentUri,
          );
        }
        currentUri = currentUri.resolve(location.trim());
        continue;
      }

      return response;
    }
  }

  static bool _hasRemoteValidatorChanged({
    required _PartialMeta? saved,
    required String? responseEtag,
    required String? responseLastModified,
  }) {
    if (saved == null) return false;
    if (saved.etag != null &&
        responseEtag != null &&
        saved.etag != responseEtag) {
      return true;
    }
    if (saved.lastModified != null &&
        responseLastModified != null &&
        saved.lastModified != responseLastModified) {
      return true;
    }
    return false;
  }

  static Future<void> _promotePartial(
    File partial,
    File destination,
    File metaFile,
  ) async {
    if (await destination.exists()) {
      await destination.delete();
    }
    await partial.rename(destination.path);
    try {
      if (await metaFile.exists()) await metaFile.delete();
    } catch (_) {
      // Best-effort removal of sidecar metadata after successful promotion.
    }
  }

  static void _checkCancelled(HttpRangeCancellationToken? token, Uri uri) {
    if (token?.isCancelled == true) {
      throw HttpRangeDownloadException('下载已取消', uri: uri, isCancelled: true);
    }
  }

  static String _normalizeKey(String path) =>
      path.replaceAll('\\', '/').toLowerCase();
}
