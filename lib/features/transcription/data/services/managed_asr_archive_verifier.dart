import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../domain/models/transcription_models.dart';
import 'asr_download_http_client_factory.dart';
import 'asr_endpoints.dart';
import 'resumable_file_download.dart';
import 'runtime_release_asset_metadata.dart';
import 'runtime_sha256.dart';
import 'zip_bundle_extractor.dart';

/// Fetches managed ASR runtime release metadata, verifies cached archives and
/// model files, extracts ZIP bundles, and checks installed executables.
class ManagedAsrArchiveVerifier {
  static const String runtimeManifestName = 'runtime-manifest.json';

  final AsrDownloadHttpClientFactory httpClientFactory;
  final AsrTransferCancellation transfer;
  final ZipBundleExtractor zipExtractor;
  final Duration downloadTimeout;
  final String runtimeReleaseTag;
  final String whisperModelSha256;
  final Uri Function(String releaseTag) releaseMetadataUriBuilder;

  const ManagedAsrArchiveVerifier({
    required this.httpClientFactory,
    required this.transfer,
    required this.zipExtractor,
    required this.downloadTimeout,
    required this.runtimeReleaseTag,
    required this.whisperModelSha256,
    this.releaseMetadataUriBuilder = AsrEndpoints.runtimeReleaseMetadata,
  });

  bool profileSupportsManagedRuntime(TranscriptionProfilePreference profile) {
    return profile == TranscriptionProfilePreference.rtx5080HighQuality ||
        profile == TranscriptionProfilePreference.intelMacHighQuality;
  }

  String runtimeAssetName(TranscriptionProfilePreference profile) {
    return switch (profile) {
      TranscriptionProfilePreference.rtx5080HighQuality =>
        'lyricforge-asr-runtime-windows-x64-cuda.zip',
      TranscriptionProfilePreference.intelMacHighQuality =>
        'lyricforge-asr-runtime-macos-x64.zip',
      _ => throw const TranscriptionException('当前 Profile 没有自动安装包'),
    };
  }

  Future<RuntimeReleaseAssetMetadata> fetchRuntimeReleaseAssetMetadata(
    TranscriptionProfilePreference profile, {
    required String proxyOverride,
  }) async {
    transfer.throwIfRequested();
    final assetName = runtimeAssetName(profile);
    final uri = releaseMetadataUriBuilder(runtimeReleaseTag);
    final client = await httpClientFactory.create(manualProxy: proxyOverride);
    client.userAgent = 'LyricForge/1.0';
    transfer.track(client);

    try {
      transfer.throwIfRequested();
      final request = await client.getUrl(uri);
      transfer.track(client, request);
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/vnd.github+json',
      );
      final response = await request.close().timeout(downloadTimeout);
      transfer.requestDone();

      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().timeout(downloadTimeout);
        throw TranscriptionException(
          '无法读取识别引擎发布信息，请检查网络后重试',
          details: 'GitHub release API HTTP ${response.statusCode}',
        );
      }

      final body = await utf8.decoder
          .bind(response.timeout(downloadTimeout))
          .join();
      try {
        return RuntimeReleaseAssetMetadata.fromReleaseJson(
          body,
          assetName: assetName,
        );
      } on FormatException catch (error) {
        throw TranscriptionException(
          '识别引擎发布信息缺少完整性校验数据，已停止安装',
          details: error.message,
        );
      }
    } on TranscriptionException {
      rethrow;
    } catch (error) {
      transfer.throwIfRequested();
      throw TranscriptionException(
        '无法读取识别引擎发布信息，请检查网络后重试',
        details: error.toString(),
      );
    } finally {
      transfer.release(client);
      client.close(force: true);
    }
  }

  /// Whether [archive] is already the complete, verified release asset.
  Future<bool> verifiedArchiveOnDisk(
    File archive, {
    required int sizeBytes,
    required String sha256,
    void Function()? onCheckingExisting,
  }) async {
    transfer.throwIfRequested();
    try {
      if (!await archive.exists()) return false;
      if (await archive.length() != sizeBytes) {
        // An older or damaged bundle; the download replaces it.
        await archive.delete();
        return false;
      }
      onCheckingExisting?.call();
      if (await verifySha256(archive.path, sha256)) return true;
      await archive.delete();
      return false;
    } on FileSystemException {
      return false;
    }
  }

  /// Extracts with the first tool whose output matches the archive's own
  /// file list; see [ZipBundleExtractor].
  Future<ZipExtractionReport> extractZip(
    String archive,
    String destination,
  ) async {
    transfer.throwIfRequested();
    try {
      return await zipExtractor.extract(
        File(archive),
        Directory(destination),
        beforeAttempt: transfer.throwIfRequested,
      );
    } on ZipExtractionException catch (error) {
      throw TranscriptionException(
        '${error.message}。已下载并校验的安装包已保留，重试时不会重新下载；'
        '请确认磁盘空间充足，并检查杀毒软件是否拦截了识别引擎目录',
        details: error.details,
      );
    }
  }

  Future<TranscriptionException> missingManifestError(
    ZipExtractionReport extraction,
    Directory staging,
  ) async {
    final tree = await ZipBundleExtractor.describeTree(staging);
    final details = [
      'extracted with ${extraction.method}',
      ...extraction.attempts.map((attempt) => attempt.describe()),
      'staging: ${tree.isEmpty ? '(empty)' : tree.join(', ')}',
    ].join('\n');
    if (extraction.archiveContains(runtimeManifestName) == false) {
      // The release asset itself lacks the manifest: nothing a retry fixes.
      return TranscriptionException(
        '识别引擎安装包缺少运行时清单，已保留现有 runtime',
        details: details,
      );
    }
    return TranscriptionException(
      '识别引擎安装包解压后未找到运行时清单，已保留现有 runtime 和已校验的安装包。'
      '请确认磁盘空间充足、杀毒软件未拦截识别引擎目录，然后重试（不会重新下载）',
      details: details,
    );
  }

  Future<void> verifyExecutable(
    String executable,
    List<String> args,
    String label,
  ) async {
    try {
      final result = await Process.run(executable, args);
      if (result.exitCode != 0) {
        throw TranscriptionException(
          '$label 安装后无法启动',
          details: result.stderr.toString(),
        );
      }
    } on ProcessException catch (error) {
      throw TranscriptionException('$label 安装后无法启动', details: error.message);
    }
  }

  Future<bool> verifySha256(String path, String expected) async {
    return verifyFileSha256(
      File(path),
      expected,
      checkCancelled: transfer.throwIfRequested,
    );
  }

  Future<bool> validWhisperModel(String path, {bool verifyHash = false}) async {
    final file = File(path);
    if (!await file.exists()) return false;
    final length = await file.length();
    if (length <= 2 * 1024 * 1024 * 1024) return false;
    // Ordinary inspect stays cheap and reports this as a size check. The
    // install/repair decision that can skip a 3.1 GB download must perform
    // the pinned SHA-256 check, otherwise a same-sized wrong file would be
    // treated as a reusable model forever.
    return !verifyHash || await verifySha256(path, whisperModelSha256);
  }
}
