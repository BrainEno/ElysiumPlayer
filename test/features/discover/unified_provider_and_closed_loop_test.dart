import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/core/audio/audio_file_integrity_validator.dart';
import 'package:lyric_forge_ktv/core/network/http_range_downloader.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/compliant_catalog_providers.dart';
import 'package:lyric_forge_ktv/features/discover/domain/models/open_audio_models.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/music_resource_provider.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/open_audio_discovery_service.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/playlist_auto_download_service.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/playlist_import_parser.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/unified_music_provider.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_library_entry.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_library_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/playback_source_failover_service.dart';
import 'package:lyric_forge_ktv/features/transfer/data/services/file_unified_download_manager.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/models/unified_download_task.dart';

Uint8List _fakeFlacBytes([int totalLength = 256]) {
  final bytes = Uint8List(totalLength);
  // "fLaC" magic header
  bytes[0] = 0x66;
  bytes[1] = 0x4C;
  bytes[2] = 0x61;
  bytes[3] = 0x43;
  return bytes;
}

Uint8List _fakeMp3Id3Bytes([int totalLength = 256]) {
  final bytes = Uint8List(totalLength);
  bytes[0] = 0x49; // 'I'
  bytes[1] = 0x44; // 'D'
  bytes[2] = 0x33; // '3'
  return bytes;
}

Uint8List _fakeWavBytes([int totalLength = 256]) {
  final bytes = Uint8List(totalLength);
  bytes.setRange(0, 4, utf8.encode('RIFF'));
  bytes.setRange(8, 12, utf8.encode('WAVE'));
  return bytes;
}

class _InMemoryLibraryRepository implements LocalMediaLibraryRepository {
  final List<LocalMediaLibraryEntry> _entries = <LocalMediaLibraryEntry>[];

  @override
  Future<List<LocalMediaLibraryEntry>> getAll() async =>
      List<LocalMediaLibraryEntry>.unmodifiable(_entries);

  @override
  Future<LocalMediaLibraryEntry?> getByPath(String sourcePath) async {
    for (final e in _entries) {
      if (e.sourcePath == sourcePath) return e;
    }
    return null;
  }

  @override
  Future<List<LocalMediaLibraryEntry>> addPaths(Iterable<String> paths) async {
    final added = <LocalMediaLibraryEntry>[];
    for (final p in paths) {
      final leaf = p.replaceAll('\\', '/').split('/').last;
      final now = DateTime.now().toUtc();
      final entry = LocalMediaLibraryEntry(
        sourcePath: p,
        format: 'flac',
        addedAt: now,
        lastSeenAt: now,
        embeddedTitle: leaf.replaceAll(RegExp(r'\.[^.]+$'), ''),
      );
      _entries.add(entry);
      added.add(entry);
    }
    return added;
  }

  @override
  Future<List<String>> getRoots() async => const <String>[];

  @override
  Future<void> addRoot(String rootPath) async {}

  @override
  Future<List<LocalMediaLibraryEntry>> refreshAvailability() async => getAll();

  @override
  Future<List<LocalMediaLibraryEntry>> refreshFromRoots(
    Iterable<String> supportedExtensions,
  ) async => getAll();

  @override
  Future<List<LocalMediaLibraryEntry>> refreshMetadata({
    bool force = false,
  }) async => getAll();

  @override
  Future<void> remove(String sourcePath) async {
    _entries.removeWhere((e) => e.sourcePath == sourcePath);
  }

  @override
  Future<void> removeMissing() async {
    _entries.removeWhere((e) => e.isMissing);
  }
}

class _RecordingPlaybackSession extends PlaybackSessionService {
  final List<PlaybackItem> playedItems = <PlaybackItem>[];
  final List<PlaybackItem> enqueuedItems = <PlaybackItem>[];
  final Set<String> failStreamHosts;

  _RecordingPlaybackSession({this.failStreamHosts = const <String>{}});

  @override
  Future<void> playItem(PlaybackItem item, {Duration? resumeFrom}) async {
    if (item.streamUri != null &&
        failStreamHosts.contains(item.streamUri!.host)) {
      throw StateError('stream host unreachable: ${item.streamUri!.host}');
    }
    playedItems.add(item);
  }

  @override
  Future<void> enqueue(PlaybackItem item) async {
    enqueuedItems.add(item);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubUnifiedProvider extends UnifiedMusicProvider {
  @override
  final String providerId;
  @override
  final String displayName;
  final Map<TrackAudioQuality, ResolvedPlaybackSource> sourcesByQuality;
  final Set<TrackAudioQuality> failingQualities;
  int resolveCalls = 0;

  _StubUnifiedProvider({
    required this.providerId,
    required this.displayName,
    required this.sourcesByQuality,
    this.failingQualities = const <TrackAudioQuality>{},
  });

  @override
  MusicProviderCapabilities getCapabilities() => MusicProviderCapabilities(
    providerId: providerId,
    displayName: displayName,
    capabilities: const <MusicProviderCapability>{
      MusicProviderCapability.getCapabilities,
      MusicProviderCapability.searchTracks,
      MusicProviderCapability.resolvePlaybackSource,
    },
    supportsOfflineDownload: false,
  );

  @override
  Future<List<NormalizedTrackCandidate>> searchTracks(
    String query, {
    int page = 1,
    int pageSize = 20,
  }) async => const <NormalizedTrackCandidate>[];

  @override
  Future<NormalizedTrackCandidate?> getTrackDetails(
    String nativeTrackId,
  ) async => null;

  @override
  Future<ResolvedPlaybackSource> resolvePlaybackSource(
    NormalizedTrackCandidate track, {
    TrackAudioQuality preferredQuality = TrackAudioQuality.losslessFlac,
  }) async {
    resolveCalls++;
    if (failingQualities.contains(preferredQuality)) {
      throw StateError('quality unavailable: $preferredQuality');
    }
    final source = sourcesByQuality[preferredQuality];
    if (source == null) {
      throw StateError('no source for $preferredQuality');
    }
    return source;
  }

  @override
  Future<String> downloadTrack({
    required NormalizedTrackCandidate track,
    HttpRangeCancellationToken? cancelToken,
    OpenAudioDownloadProgress? onProgress,
  }) async => throw UnsupportedError('not downloadable');
}

class _DiskWritingLegacyProvider implements MusicResourceProvider {
  @override
  final String providerId;
  @override
  final String displayName;
  final Directory targetDir;
  final Uint8List payloadBytes;
  final String trackTitle;
  final String trackArtist;

  _DiskWritingLegacyProvider({
    required this.providerId,
    required this.displayName,
    required this.targetDir,
    required this.payloadBytes,
    required this.trackTitle,
    required this.trackArtist,
  });

  @override
  Set<MusicResourceKind> get supportedKinds => const {MusicResourceKind.track};

  @override
  Future<MusicSearchPage> searchResources(
    MusicResourceSearchQuery query,
  ) async {
    return MusicSearchPage(
      releases: <OpenAudioRelease>[
        OpenAudioRelease(
          id: 'rel_1',
          title: trackTitle,
          creator: trackArtist,
          providerId: providerId,
          sourceName: displayName,
        ),
      ],
      page: 1,
      hasMore: false,
    );
  }

  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(
    OpenAudioRelease release,
  ) async {
    return <OpenAudioTrack>[
      OpenAudioTrack(
        releaseId: release.id,
        title: trackTitle,
        artist: trackArtist,
        fileName: '$providerId.flac',
        format: 'flac',
        downloadUri: Uri.parse('https://example.org/$providerId.flac'),
        providerId: providerId,
      ),
    ];
  }

  @override
  Uri resolveDownloadUri(OpenAudioTrack track) => track.downloadUri;

  @override
  Future<String> downloadTrack({
    required OpenAudioTrack track,
    OpenAudioDownloadProgress? onProgress,
  }) async {
    final out = File(
      '${targetDir.path}${Platform.pathSeparator}$providerId.flac',
    );
    await out.writeAsBytes(payloadBytes, flush: true);
    return out.path;
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  group('AudioFileIntegrityValidator', () {
    late Directory tempDir;
    const validator = AudioFileIntegrityValidator();

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('elysium_validator_');
    });

    tearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test('accepts valid FLAC, MP3 ID3, and WAV audio headers', () async {
      final flac = File('${tempDir.path}/a.flac')
        ..writeAsBytesSync(_fakeFlacBytes());
      final mp3 = File('${tempDir.path}/b.mp3')
        ..writeAsBytesSync(_fakeMp3Id3Bytes());
      final wav = File('${tempDir.path}/c.wav')
        ..writeAsBytesSync(_fakeWavBytes());

      expect((await validator.verify(flac.path)).detectedFormat, 'flac');
      expect((await validator.verify(mp3.path)).detectedFormat, 'mp3');
      expect((await validator.verify(wav.path)).detectedFormat, 'wav');
    });

    test(
      'rejects HTML 403 error pages, JSON payloads, and empty files',
      () async {
        final html = File('${tempDir.path}/fake.mp3')
          ..writeAsStringSync(
            '<!DOCTYPE html><html><body><h1>403 Forbidden</h1>'
            'Access Denied to restricted stream resource.</body></html>',
          );
        final jsonErr = File('${tempDir.path}/err.flac')
          ..writeAsStringSync(
            '{"error":"unauthorized","message":"VIP membership required for this track"}',
          );
        final empty = File('${tempDir.path}/empty.mp3')..writeAsBytesSync([]);

        final rHtml = await validator.verify(html.path);
        final rJson = await validator.verify(jsonErr.path);
        final rEmpty = await validator.verify(empty.path);

        expect(rHtml.isValid, isFalse);
        expect(rHtml.failureReason, contains('HTML/JSON/XML'));
        expect(rJson.isValid, isFalse);
        expect(rEmpty.isValid, isFalse);
      },
    );
  });

  group('Compliant Providers & Namespace Isolation', () {
    test(
      'QQ Music, Netease, Bandcamp declare honest legal boundaries and namespace IDs',
      () async {
        final qq = QqMusicCatalogProvider();
        final netease = NeteaseMusicCatalogProvider();
        final bandcamp = BandcampCatalogProvider();
        final registry = UnifiedMusicProviderRegistry([qq, netease, bandcamp]);

        expect(qq.getCapabilities().supportsOfflineDownload, isFalse);
        expect(netease.getCapabilities().supportsOfflineDownload, isFalse);
        expect(bandcamp.getCapabilities().supportsLossless, isTrue);

        final qqTracks = await qq.searchTracks('Can Tago Mago');
        expect(qqTracks.single.namespacedTrackId, startsWith('qq_music:'));
        expect(
          qqTracks.single.playbackAvailability,
          TrackAvailability.requiresAuth,
        );
        expect(
          () => qq.resolvePlaybackSource(qqTracks.single),
          throwsA(isA<ProviderOperationException>()),
        );

        final neTracks = await netease.searchTracks('浅川マキ');
        expect(neTracks.single.namespacedTrackId, startsWith('netease_music:'));
        expect(
          registry.providerForNamespacedId(neTracks.single.namespacedTrackId),
          same(netease),
        );

        final bcTracks = await bandcamp.searchTracks('Hijokaidan');
        expect(
          bcTracks.single.playbackAvailability,
          TrackAvailability.requiresPurchase,
        );
        expect(
          bcTracks.single.officialHandoffUri.toString(),
          contains('bandcamp.com'),
        );
      },
    );

    test('Freesound verifies Creative Commons open licenses strictly', () {
      expect(
        FreesoundOpenAudioProvider.isOpenLicense(
          'https://creativecommons.org/publicdomain/zero/1.0/',
        ),
        isTrue,
      );
      expect(
        FreesoundOpenAudioProvider.isOpenLicense(
          'https://creativecommons.org/licenses/by/4.0/',
        ),
        isTrue,
      );
      expect(
        FreesoundOpenAudioProvider.isOpenLicense(
          'https://example.com/all-rights-reserved',
        ),
        isFalse,
      );
    });
  });

  group('FileUnifiedDownloadManager + Closed-Loop Library & Playback', () {
    late Directory tempDir;
    late HttpServer server;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('elysium_dl_loop_');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        if (req.uri.path == '/valid.flac') {
          final bytes = _fakeFlacBytes(4096);
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(
            HttpHeaders.contentLengthHeader,
            bytes.length,
          );
          req.response.add(bytes);
          await req.response.close();
        } else if (req.uri.path == '/fake_html.mp3') {
          final html = utf8.encode(
            '<!DOCTYPE html><html><body>403 Forbidden - Login Required '
            'to access audio stream resource</body></html>',
          );
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(
            HttpHeaders.contentLengthHeader,
            html.length,
          );
          req.response.add(html);
          await req.response.close();
        } else if (req.uri.path == '/slow_cancel.flac') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.contentLengthHeader, 65536);
          req.response.add(_fakeFlacBytes(1024));
          await req.response.flush();
          await Future<void>.delayed(const Duration(seconds: 5));
          try {
            await req.response.close();
          } catch (_) {}
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });
    });

    tearDown(() async {
      await server.close(force: true);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test(
      'full closed loop: HTTP download -> audio header verify -> library register -> offline playback',
      () async {
        final library = _InMemoryLibraryRepository();
        final session = _RecordingPlaybackSession();
        final manager = FileUnifiedDownloadManager(
          localLibrary: library,
          fileValidator: const AudioFileIntegrityValidator(),
          storeFileResolver: () async => File('${tempDir.path}/tasks.json'),
          downloadRootResolver: () async => tempDir,
        );

        final dest = '${tempDir.path}/tago_mago.flac';
        final done = Completer<UnifiedDownloadTask>();
        final sub = manager.tasksStream.listen((tasks) {
          for (final t in tasks) {
            if (t.status == UnifiedDownloadStatus.completed ||
                t.status == UnifiedDownloadStatus.failed) {
              if (!done.isCompleted) done.complete(t);
            }
          }
        });

        await manager.enqueue(
          UnifiedDownloadRequest(
            resourceName: 'Tago Mago',
            sourceLabel: 'Internet Archive',
            sourceType: UnifiedDownloadSourceType.httpDirect,
            sourceUri: Uri.http(
              '${server.address.address}:${server.port}',
              '/valid.flac',
            ),
            destinationPath: dest,
          ),
        );

        final finished = await done.future.timeout(const Duration(seconds: 5));
        await sub.cancel();
        await manager.dispose();

        expect(finished.status, UnifiedDownloadStatus.completed);
        expect(await File(dest).exists(), isTrue);
        final entries = await library.getAll();
        expect(entries.length, 1);
        expect(entries.single.sourcePath, dest);

        // Verify offline-only playback succeeds directly from the registered file
        final failover = PlaybackSourceFailoverService(
          providerRegistry: UnifiedMusicProviderRegistry(),
          playbackSession: session,
          localLibrary: library,
        );
        final playResult = await failover.playWithFailover(
          candidates: const <NormalizedTrackCandidate>[],
          localPath: dest,
          offlineOnly: true,
        );
        expect(playResult.succeeded, isTrue);
        expect(playResult.activeSource?.isLocalFile, isTrue);
        expect(session.playedItems.single.audioAsset.originalPath, dest);
      },
    );

    test(
      'rejects fake HTML payload served at .mp3 URL, deletes file, and blocks library registration',
      () async {
        final library = _InMemoryLibraryRepository();
        final manager = FileUnifiedDownloadManager(
          localLibrary: library,
          fileValidator: const AudioFileIntegrityValidator(),
          storeFileResolver: () async =>
              File('${tempDir.path}/tasks_html.json'),
          downloadRootResolver: () async => tempDir,
        );

        final dest = '${tempDir.path}/blocked.mp3';
        final done = Completer<UnifiedDownloadTask>();
        final sub = manager.tasksStream.listen((tasks) {
          for (final t in tasks) {
            if (t.status == UnifiedDownloadStatus.completed ||
                t.status == UnifiedDownloadStatus.failed) {
              if (!done.isCompleted) done.complete(t);
            }
          }
        });

        await manager.enqueue(
          UnifiedDownloadRequest(
            resourceName: 'Blocked Track',
            sourceLabel: 'Test',
            sourceType: UnifiedDownloadSourceType.httpDirect,
            sourceUri: Uri.http(
              '${server.address.address}:${server.port}',
              '/fake_html.mp3',
            ),
            destinationPath: dest,
          ),
        );

        final finished = await done.future.timeout(const Duration(seconds: 5));
        await sub.cancel();
        await manager.dispose();

        expect(finished.status, UnifiedDownloadStatus.failed);
        expect(finished.errorMessage, contains('音频文件完整性校验失败'));
        expect(await File(dest).exists(), isFalse);
        expect(await library.getAll(), isEmpty);
      },
    );

    test(
      'cancelling an in-flight download aborts transfer, cleans partial, and never registers in library',
      () async {
        final library = _InMemoryLibraryRepository();
        final manager = FileUnifiedDownloadManager(
          localLibrary: library,
          fileValidator: const AudioFileIntegrityValidator(),
          storeFileResolver: () async =>
              File('${tempDir.path}/tasks_cancel.json'),
          downloadRootResolver: () async => tempDir,
        );

        final dest = '${tempDir.path}/cancelled_track.flac';
        final started = Completer<String>();
        final sub = manager.tasksStream.listen((tasks) {
          for (final t in tasks) {
            if (t.status == UnifiedDownloadStatus.downloading &&
                !started.isCompleted) {
              started.complete(t.id);
            }
          }
        });

        final task = await manager.enqueue(
          UnifiedDownloadRequest(
            resourceName: 'Slow Track',
            sourceLabel: 'Test',
            sourceType: UnifiedDownloadSourceType.httpDirect,
            sourceUri: Uri.http(
              '${server.address.address}:${server.port}',
              '/slow_cancel.flac',
            ),
            destinationPath: dest,
          ),
        );

        await started.future.timeout(const Duration(seconds: 3));
        await manager.cancel(task.id, deletePartial: true);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await sub.cancel();
        await manager.dispose();

        expect(await File(dest).exists(), isFalse);
        expect(
          await HttpRangeDownloader.partialFileFor(dest).exists(),
          isFalse,
        );
        expect(await library.getAll(), isEmpty);
      },
    );
  });

  group('PlaybackSourceFailoverService & PlaylistAutoDownload Failover', () {
    test(
      'automatically fails over across providers, downgrades quality, and refreshes expired URLs',
      () async {
        var now = DateTime.utc(2026, 12, 29, 12, 0, 0);
        final primary = _StubUnifiedProvider(
          providerId: 'prov_a',
          displayName: 'Provider A',
          failingQualities: const <TrackAudioQuality>{
            TrackAudioQuality.losslessFlac,
          },
          sourcesByQuality: <TrackAudioQuality, ResolvedPlaybackSource>{
            TrackAudioQuality.highBitrate: ResolvedPlaybackSource(
              providerId: 'prov_a',
              namespacedTrackId: 'prov_a:1',
              uri: Uri.parse('https://dead.example.org/track.mp3'),
              format: 'mp3',
              quality: TrackAudioQuality.highBitrate,
              expiresAt: now.add(const Duration(minutes: 5)),
            ),
            TrackAudioQuality.standard: ResolvedPlaybackSource(
              providerId: 'prov_a',
              namespacedTrackId: 'prov_a:1',
              uri: Uri.parse('https://dead.example.org/track_std.mp3'),
              format: 'mp3',
              quality: TrackAudioQuality.standard,
              expiresAt: now.add(const Duration(minutes: 5)),
            ),
          },
        );
        final backup = _StubUnifiedProvider(
          providerId: 'prov_b',
          displayName: 'Provider B',
          sourcesByQuality: <TrackAudioQuality, ResolvedPlaybackSource>{
            TrackAudioQuality.losslessFlac: ResolvedPlaybackSource(
              providerId: 'prov_b',
              namespacedTrackId: 'prov_b:1',
              uri: Uri.parse('https://ok.example.org/track.flac'),
              format: 'flac',
              quality: TrackAudioQuality.losslessFlac,
              expiresAt: now.add(const Duration(minutes: 1)),
            ),
          },
        );

        final session = _RecordingPlaybackSession(
          failStreamHosts: const <String>{'dead.example.org'},
        );
        final failover = PlaybackSourceFailoverService(
          providerRegistry: UnifiedMusicProviderRegistry([primary, backup]),
          playbackSession: session,
          clock: () => now,
        );

        final candidates = <NormalizedTrackCandidate>[
          const NormalizedTrackCandidate(
            providerId: 'prov_a',
            nativeTrackId: '1',
            title: 'Halleluwah',
            artist: 'Can',
            format: 'flac',
            quality: TrackAudioQuality.losslessFlac,
            playbackAvailability: TrackAvailability.playable,
            downloadAvailability: TrackAvailability.playable,
            licenseOrSourceInfo: 'Open',
          ),
          const NormalizedTrackCandidate(
            providerId: 'prov_b',
            nativeTrackId: '1',
            title: 'Halleluwah',
            artist: 'Can',
            format: 'flac',
            quality: TrackAudioQuality.losslessFlac,
            playbackAvailability: TrackAvailability.playable,
            downloadAvailability: TrackAvailability.playable,
            licenseOrSourceInfo: 'Open',
          ),
        ];

        final res1 = await failover.playWithFailover(candidates: candidates);
        expect(res1.succeeded, isTrue);
        expect(res1.activeSource?.providerId, 'prov_b');
        expect(backup.resolveCalls, 1);

        // Advance clock past expiresAt -> must re-resolve instead of using stale URL!
        now = now.add(const Duration(minutes: 5));
        final res2 = await failover.playWithFailover(
          candidates: <NormalizedTrackCandidate>[candidates[1]],
        );
        expect(res2.succeeded, isTrue);
        expect(backup.resolveCalls, 2);
      },
    );

    test(
      'PlaylistAutoDownloadService rejects corrupt HTML from provider 1 and auto-fails over to valid FLAC on provider 2 with library registration',
      () async {
        final dir = await Directory.systemTemp.createTemp('elysium_pl_fail_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        final corruptProvider = _DiskWritingLegacyProvider(
          providerId: 'bad_mirror',
          displayName: 'Bad Mirror',
          targetDir: dir,
          payloadBytes: Uint8List.fromList(
            utf8.encode(
              '<!DOCTYPE html><html><body>502 Bad Gateway error page from CDN</body></html>',
            ),
          ),
          trackTitle: 'Halleluwah',
          trackArtist: 'Can',
        );
        final goodProvider = _DiskWritingLegacyProvider(
          providerId: 'good_archive',
          displayName: 'Good Archive',
          targetDir: dir,
          payloadBytes: _fakeFlacBytes(512),
          trackTitle: 'Halleluwah',
          trackArtist: 'Can',
        );

        final library = _InMemoryLibraryRepository();
        final service = PlaylistAutoDownloadService(
          providers: <MusicResourceProvider>[corruptProvider, goodProvider],
          fileValidator: const AudioFileIntegrityValidator(),
          localLibraryRepository: library,
          deleteInvalidFile: (p) async {
            final f = File(p);
            if (await f.exists()) await f.delete();
          },
        );

        final report = await service.run(
          playlist: ImportedPlaylist(
            name: 'Krautrock',
            format: ImportedPlaylistFormat.plainText,
            tracks: <PlaylistTrackSpec>[
              const PlaylistTrackSpec(artist: 'Can', title: 'Halleluwah'),
            ],
          ),
        );

        expect(report.downloadedCount, 1);
        final item = report.items.single;
        expect(item.usedProviderId, 'good_archive');
        expect(item.failedProviders.length, 1);
        expect(item.failedProviders.single, contains('音频校验失败'));
        expect(await File('${dir.path}/bad_mirror.flac').exists(), isFalse);
        expect(await File('${dir.path}/good_archive.flac').exists(), isTrue);
        final registered = await library.getAll();
        expect(registered.length, 1);
        expect(
          registered.single.sourcePath,
          '${dir.path}${Platform.pathSeparator}good_archive.flac',
        );
      },
    );
  });
}
