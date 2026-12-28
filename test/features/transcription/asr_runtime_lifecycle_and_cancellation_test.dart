import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/asr_download_http_client_factory.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/asr_model_metadata_client.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/hugging_face_file_metadata.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/managed_asr_archive_verifier.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/managed_model_asr_runtime_manager.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/resumable_file_download.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/runtime_sha256.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/zip_bundle_extractor.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/asr_runtime_manager.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/transcription_profile_resolver.dart';

const _hardware = TranscriptionHardwareInfo(
  operatingSystem: 'macos',
  architecture: 'x86_64',
);

const _hqConfig = TranscriptionConfig(
  mode: TranscriptionMode.highestQuality,
  profilePreference: TranscriptionProfilePreference.intelMacHighQuality,
  whisperExecutable: 'whisper-cli',
  modelPath: 'whisper-model.bin',
);

const _customConfig = TranscriptionConfig(
  mode: TranscriptionMode.whisperOnly,
  profilePreference: TranscriptionProfilePreference.custom,
  whisperExecutable: 'whisper-cli',
  modelPath: 'whisper-model.bin',
);

class _FixedProfileResolver implements TranscriptionProfileResolver {
  final TranscriptionProfilePreference profile;
  const _FixedProfileResolver(this.profile);

  @override
  Future<TranscriptionHardwareInfo> detectHardware() async => _hardware;

  @override
  Future<ResolvedTranscriptionProfile> resolve(
    TranscriptionConfig config,
  ) async {
    return ResolvedTranscriptionProfile(
      profile: profile,
      label: 'Local HTTP test profile',
      description: 'Test profile resolver',
      hardware: _hardware,
      config: config,
    );
  }
}

class _FakeDelegateManager implements AsrRuntimeManager {
  final _progress = StreamController<AsrRuntimeInstallProgress>.broadcast();
  final Completer<void>? blockInstall;
  int installCalls = 0;
  bool throwOnInstall = false;

  _FakeDelegateManager({this.blockInstall});

  @override
  Stream<AsrRuntimeInstallProgress> get progressStream => _progress.stream;

  @override
  bool get isInstalling => false;

  @override
  Future<AsrRuntimeStatus> inspect(TranscriptionConfig config) async {
    return AsrRuntimeStatus(
      profile: ResolvedTranscriptionProfile(
        profile: config.profilePreference,
        label: 'Local HTTP test profile',
        description: 'Fake delegate reports runtime prerequisites as ready.',
        hardware: _hardware,
        config: config,
      ),
      components: const [
        AsrRuntimeComponentStatus(
          component: AsrRuntimeComponent.whisperRuntime,
          label: 'Whisper',
          state: AsrRuntimeComponentState.ready,
          detail: 'ready',
        ),
        AsrRuntimeComponentStatus(
          component: AsrRuntimeComponent.qwenRuntime,
          label: 'Qwen',
          state: AsrRuntimeComponentState.ready,
          detail: 'ready',
        ),
      ],
      managedRoot: '',
    );
  }

  @override
  Future<TranscriptionConfig> repair(TranscriptionConfig config) async =>
      config;

  @override
  Future<TranscriptionConfig> installRecommended(
    TranscriptionConfig config,
  ) async {
    installCalls++;
    if (blockInstall != null && !blockInstall!.isCompleted) {
      await blockInstall!.future;
    }
    if (throwOnInstall) {
      throw const TranscriptionException('模拟底层安装失败');
    }
    return config;
  }

  @override
  Future<void> cancel() async {}
}

AsrDownloadHttpClientFactory _directClientFactory() =>
    AsrDownloadHttpClientFactory(
      environment: () => const <String, String>{},
      systemProxyLookup: () async => null,
    );

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('asr_lifecycle_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('Phase 2 & 3 HTTP metadata enrichment and cross-source resume', () {
    test(
      'enriches HF plain ETag metadata with trustworthy SHA-256 from ModelScope manifest',
      () async {
        final payload = utf8.encode('model-weights-v1');
        final digest = sha256.convert(payload).toString();
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          if (req.uri.path.startsWith('/hf/')) {
            req.response.headers.set('etag', '"plain-etag-not-sha256"');
            req.response.headers.set('content-length', '${payload.length}');
            await req.response.close();
          } else if (req.uri.path.startsWith('/ms-manifest/')) {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'Success': true,
                'Data': {
                  'Files': [
                    {
                      'Type': 'blob',
                      'Path': 'model.safetensors',
                      'Size': payload.length,
                      'Sha256': digest,
                    },
                  ],
                },
              }),
            );
            await req.response.close();
          }
        });

        final base = Uri.parse('http://127.0.0.1:${server.port}');
        final client = AsrModelMetadataClient(
          httpClientFactory: _directClientFactory(),
          downloadEndpoints: AsrModelDownloadEndpoints(
            huggingFaceFileUri: (m, f) => base.resolve('/hf/$f'),
            modelScopeManifestUri: (m) => base.resolve('/ms-manifest/$m'),
            modelScopeFileUri: (m, f) => base.resolve('/ms/$f'),
          ),
          transfer: AsrTransferCancellation(),
          timeout: const Duration(seconds: 5),
          modelLabel: (m) => m,
        );

        final meta = await client.fetchModelFileMetadata(
          modelId: 'Qwen/Qwen3-ASR-0.6B',
          fileName: 'model.safetensors',
          proxyOverride: '',
        );
        expect(meta.source, AsrModelDownloadSource.huggingFace);
        expect(meta.etag, 'plain-etag-not-sha256');
        expect(meta.sizeBytes, payload.length);
        expect(meta.sha256, digest);
      },
    );

    test(
      'HF failure switches to ModelScope, carries verified partial bytes, resumes via Range, and repairs single tampered file',
      () async {
        final modelFiles = [
          'chat_template.json',
          'config.json',
          'generation_config.json',
          'merges.txt',
          'model.safetensors',
          'preprocessor_config.json',
          'tokenizer_config.json',
          'vocab.json',
        ];
        final payloads = <String, List<int>>{
          for (final f in modelFiles)
            f: utf8.encode('content-for-$f-1234567890'),
        };
        final digests = <String, String>{
          for (final e in payloads.entries)
            e.key: sha256.convert(e.value).toString(),
        };

        var msRangeReceived = false;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          final path = req.uri.path;
          if (path.startsWith('/ms-manifest/')) {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'Success': true,
                'Data': {
                  'Files': [
                    for (final f in modelFiles)
                      {
                        'Type': 'blob',
                        'Path': f,
                        'Size': payloads[f]!.length,
                        'Sha256': digests[f],
                      },
                  ],
                },
              }),
            );
            await req.response.close();
            return;
          }
          final fileName = path.split('/').last;
          final bytes = payloads[fileName]!;
          final digest = digests[fileName]!;
          if (req.method == 'HEAD' && path.startsWith('/hf/')) {
            req.response.headers.set('x-linked-etag', '"$digest"');
            req.response.headers.set('x-linked-size', '${bytes.length}');
            await req.response.close();
            return;
          }
          if (path.startsWith('/hf/')) {
            if (fileName == 'model.safetensors') {
              req.response.statusCode = HttpStatus.serviceUnavailable;
              await req.response.close();
              return;
            }
            req.response.headers.set('content-length', '${bytes.length}');
            req.response.add(bytes);
            await req.response.close();
            return;
          }
          if (path.startsWith('/ms/')) {
            final range = req.headers.value(HttpHeaders.rangeHeader);
            if (range != null && range.startsWith('bytes=')) {
              final start = int.parse(range.substring(6).split('-').first);
              msRangeReceived = true;
              req.response.statusCode = HttpStatus.partialContent;
              final slice = bytes.sublist(start);
              req.response.headers.set(
                'content-range',
                'bytes $start-${bytes.length - 1}/${bytes.length}',
              );
              req.response.headers.set('content-length', '${slice.length}');
              req.response.add(slice);
              await req.response.close();
              return;
            }
            req.response.headers.set('content-length', '${bytes.length}');
            req.response.add(bytes);
            await req.response.close();
          }
        });

        final base = Uri.parse('http://127.0.0.1:${server.port}');
        final delegate = _FakeDelegateManager();
        final manager = ManagedModelAsrRuntimeManager(
          delegate: delegate,
          profileResolver: const _FixedProfileResolver(
            TranscriptionProfilePreference.intelMacHighQuality,
          ),
          managedRootResolver: () async => tempDir,
          httpClientFactory: _directClientFactory(),
          downloadRetryDelay: Duration.zero,
          downloadEndpoints: AsrModelDownloadEndpoints(
            huggingFaceFileUri: (m, f) => base.resolve('/hf/$m/$f'),
            modelScopeManifestUri: (m) => base.resolve('/ms-manifest/$m'),
            modelScopeFileUri: (m, f) => base.resolve('/ms/$m/$f'),
          ),
        );

        final qwenDir = Directory(
          '${tempDir.path}/models/qwen/Qwen--Qwen3-ASR-0.6B',
        )..createSync(recursive: true);
        final partialBytes = payloads['model.safetensors']!.sublist(0, 8);
        File(
          '${qwenDir.path}/model.safetensors.part',
        ).writeAsBytesSync(partialBytes);

        final messages = <String>[];
        final sub = manager.progressStream.listen(
          (p) => messages.add(p.message),
        );
        addTearDown(sub.cancel);

        final result = await manager.installRecommended(_hqConfig);
        expect(msRangeReceived, isTrue);
        expect(
          File('${result.qwenModelPath}/model.safetensors').readAsBytesSync(),
          payloads['model.safetensors'],
        );
        expect(messages.any((m) => m.contains('从断点继续')), isTrue);

        // Re-running after completion reuses verified model without downloading
        final reuseMessages = <String>[];
        final sub2 = manager.progressStream.listen(
          (p) => reuseMessages.add(p.message),
        );
        addTearDown(sub2.cancel);
        await manager.installRecommended(result);
        expect(
          reuseMessages.any((m) => m.contains('已通过本地 SHA-256 校验，将直接复用')),
          isTrue,
        );

        // Tamper one file (same size) -> only that file is re-downloaded
        final targetConfig = File('${result.qwenModelPath}/config.json');
        final originalLen = targetConfig.lengthSync();
        targetConfig.writeAsBytesSync(List<int>.filled(originalLen, 0x58));
        final repairMessages = <String>[];
        final sub3 = manager.progressStream.listen(
          (p) => repairMessages.add(p.message),
        );
        addTearDown(sub3.cancel);
        await manager.installRecommended(result);
        expect(
          repairMessages.any(
            (m) => m.contains('config.json') && m.contains('未通过 SHA-256 校验'),
          ),
          isTrue,
        );
        expect(targetConfig.readAsBytesSync(), payloads['config.json']);
      },
    );

    test(
      'honestly reports size-only verification when neither HF nor ModelScope provides SHA-256',
      () async {
        final modelFiles = [
          'chat_template.json',
          'config.json',
          'generation_config.json',
          'merges.txt',
          'model.safetensors',
          'preprocessor_config.json',
          'tokenizer_config.json',
          'vocab.json',
        ];
        final payloads = <String, List<int>>{
          for (final f in modelFiles) f: utf8.encode('plain-etag-$f'),
        };

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          final path = req.uri.path;
          if (path.startsWith('/ms-manifest/')) {
            req.response.statusCode = HttpStatus.serviceUnavailable;
            await req.response.close();
            return;
          }
          final fileName = path.split('/').last;
          final bytes = payloads[fileName]!;
          if (req.method == 'HEAD') {
            req.response.headers.set('etag', '"non-sha256-$fileName"');
            req.response.headers.set('content-length', '${bytes.length}');
            await req.response.close();
            return;
          }
          req.response.headers.set('content-length', '${bytes.length}');
          req.response.add(bytes);
          await req.response.close();
        });

        final base = Uri.parse('http://127.0.0.1:${server.port}');
        final manager = ManagedModelAsrRuntimeManager(
          delegate: _FakeDelegateManager(),
          profileResolver: const _FixedProfileResolver(
            TranscriptionProfilePreference.intelMacHighQuality,
          ),
          managedRootResolver: () async => tempDir,
          httpClientFactory: _directClientFactory(),
          downloadRetryDelay: Duration.zero,
          downloadEndpoints: AsrModelDownloadEndpoints(
            huggingFaceFileUri: (m, f) => base.resolve('/hf/$m/$f'),
            modelScopeManifestUri: (m) => base.resolve('/ms-manifest/$m'),
            modelScopeFileUri: (m, f) => base.resolve('/ms/$m/$f'),
          ),
        );

        final installed = await manager.installRecommended(_hqConfig);

        final reuseMessages = <String>[];
        final sub = manager.progressStream.listen(
          (p) => reuseMessages.add(p.message),
        );
        addTearDown(sub.cancel);
        await manager.installRecommended(installed);

        expect(
          reuseMessages.any((m) => m.contains('已通过本地 SHA-256 校验')),
          isFalse,
        );
        expect(reuseMessages.any((m) => m.contains('未宣称 SHA-256 通过')), isTrue);
      },
    );
  });

  group('Phase 4 cancellation, concurrency, and recovery lifecycle', () {
    test(
      'cancels in-flight HTTP metadata request and response stream promptly',
      () async {
        final requestReceived = Completer<void>();
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          if (!requestReceived.isCompleted) requestReceived.complete();
          req.response.bufferOutput = false;
          req.response.statusCode = HttpStatus.ok;
          req.response.write('{"partial":');
          await req.response.flush();
        });

        final transfer = AsrTransferCancellation();
        final verifier = ManagedAsrArchiveVerifier(
          httpClientFactory: _directClientFactory(),
          transfer: transfer,
          zipExtractor: ZipBundleExtractor(),
          downloadTimeout: const Duration(seconds: 10),
          runtimeReleaseTag: 'v-test',
          whisperModelSha256: '0' * 64,
          releaseMetadataUriBuilder: (_) =>
              Uri.parse('http://127.0.0.1:${server.port}/release'),
        );

        final future = verifier.fetchRuntimeReleaseAssetMetadata(
          TranscriptionProfilePreference.rtx5080HighQuality,
          proxyOverride: '',
        );
        await requestReceived.future;
        transfer.cancel();

        await expectLater(
          future,
          throwsA(
            isA<TranscriptionException>().having(
              (e) => e.kind,
              'kind',
              TranscriptionFailureKind.cancelled,
            ),
          ),
        );
      },
    );

    test('cancels mid-SHA-256 hashing cleanly', () async {
      final largeFile = File('${tempDir.path}/chunked.bin');
      await largeFile.writeAsBytes(List<int>.filled(256 * 1024, 0x41));
      var checks = 0;
      await expectLater(
        verifyFileSha256(
          largeFile,
          '0' * 64,
          checkCancelled: () {
            checks++;
            if (checks >= 2) {
              throw const TranscriptionException.cancelled('识别环境安装已取消');
            }
          },
        ),
        throwsA(
          isA<TranscriptionException>().having(
            (e) => e.kind,
            'kind',
            TranscriptionFailureKind.cancelled,
          ),
        ),
      );
    });

    test('cancels before ZIP extraction', () async {
      final transfer = AsrTransferCancellation()..cancel();
      final verifier = ManagedAsrArchiveVerifier(
        httpClientFactory: _directClientFactory(),
        transfer: transfer,
        zipExtractor: ZipBundleExtractor(),
        downloadTimeout: const Duration(seconds: 5),
        runtimeReleaseTag: 'v-test',
        whisperModelSha256: '0' * 64,
      );
      await expectLater(
        verifier.extractZip('${tempDir.path}/a.zip', '${tempDir.path}/out'),
        throwsA(
          isA<TranscriptionException>().having(
            (e) => e.kind,
            'kind',
            TranscriptionFailureKind.cancelled,
          ),
        ),
      );
    });

    test(
      'rejects concurrent installRecommended calls and recovers cleanly after failure',
      () async {
        final gate = Completer<void>();
        final delegate = _FakeDelegateManager(blockInstall: gate);
        final manager = ManagedModelAsrRuntimeManager(
          delegate: delegate,
          profileResolver: const _FixedProfileResolver(
            TranscriptionProfilePreference.custom,
          ),
          managedRootResolver: () async => tempDir,
          httpClientFactory: _directClientFactory(),
        );

        final first = manager.installRecommended(_customConfig);
        await expectLater(
          manager.installRecommended(_customConfig),
          throwsA(
            isA<TranscriptionException>().having(
              (e) => e.message,
              'message',
              '识别环境正在安装，请稍候',
            ),
          ),
        );

        gate.complete();
        await first;
        expect(manager.isInstalling, isFalse);

        delegate.throwOnInstall = true;
        await expectLater(
          manager.installRecommended(_customConfig),
          throwsA(isA<TranscriptionException>()),
        );
        expect(manager.isInstalling, isFalse);

        delegate.throwOnInstall = false;
        await manager.installRecommended(_customConfig);
        expect(delegate.installCalls, 3);
      },
    );
  });
}
