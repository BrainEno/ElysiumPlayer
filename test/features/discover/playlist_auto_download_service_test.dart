import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/discover/domain/models/open_audio_models.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/music_resource_provider.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/niche_music_query_expander.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/open_audio_discovery_service.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/playlist_auto_download_service.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/playlist_import_parser.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_library_entry.dart';

class _FakeProvider implements MusicResourceProvider {
  @override
  final String providerId;
  @override
  final String displayName;
  final Map<String, List<OpenAudioTrack>> tracksByQuery;
  final bool failDownload;
  final Duration delay;
  int activeDownloads = 0;
  int maxObservedConcurrency = 0;
  int searchCalls = 0;

  _FakeProvider({
    required this.providerId,
    required this.displayName,
    required this.tracksByQuery,
    this.failDownload = false,
    this.delay = Duration.zero,
  });

  @override
  Set<MusicResourceKind> get supportedKinds => const {
    MusicResourceKind.track,
    MusicResourceKind.album,
  };

  @override
  Future<MusicSearchPage> searchResources(
    MusicResourceSearchQuery query,
  ) async {
    searchCalls++;
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    final kw = query.keyword.toLowerCase();
    final matchedReleases = <OpenAudioRelease>[];
    for (final entry in tracksByQuery.entries) {
      if (kw.contains(entry.key.toLowerCase())) {
        matchedReleases.add(
          OpenAudioRelease(
            id: entry.key,
            title: entry.key,
            creator: entry.value.first.artist,
            providerId: providerId,
            sourceName: displayName,
          ),
        );
      }
    }
    return MusicSearchPage(releases: matchedReleases, page: 1, hasMore: false);
  }

  @override
  Future<List<OpenAudioTrack>> fetchReleaseTracks(
    OpenAudioRelease release,
  ) async {
    return tracksByQuery[release.id] ?? const <OpenAudioTrack>[];
  }

  @override
  Uri resolveDownloadUri(OpenAudioTrack track) => track.downloadUri;

  @override
  Future<String> downloadTrack({
    required OpenAudioTrack track,
    OpenAudioDownloadProgress? onProgress,
  }) async {
    activeDownloads++;
    if (activeDownloads > maxObservedConcurrency) {
      maxObservedConcurrency = activeDownloads;
    }
    try {
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      if (failDownload) {
        throw StateError('Simulated download failure on $providerId');
      }
      return '/downloads/$providerId/${track.fileName}';
    } finally {
      activeDownloads--;
    }
  }

  @override
  Future<void> dispose() async {}
}

OpenAudioTrack _track({
  required String providerId,
  required String releaseId,
  required String title,
  required String artist,
  String format = 'flac',
}) => OpenAudioTrack(
  releaseId: releaseId,
  fileName: '$title.$format',
  title: title,
  artist: artist,
  format: format,
  downloadUri: Uri.parse(
    'https://example.org/$providerId/$releaseId/$title.$format',
  ),
  providerId: providerId,
);

void main() {
  group('PlaylistImportParser', () {
    test('parses MusicFree JSON sheet and deduplicates tracks', () {
      final raw = jsonEncode({
        'title': '日本地下与先锋收藏',
        'musicList': [
          {
            'title': 'White Awakening',
            'artist': '裸のラリーズ',
            'album': 'Heavier Than a Death in the Family',
            'duration': 520,
            'platform': 'archive',
          },
          {'title': 'White Awakening', 'artist': '裸のラリーズ', 'duration': 520},
          {'title': '鼻からちょうちん (1973, Live)', 'artist': '村八分'},
        ],
      });

      final parsed = PlaylistImportParser.parseAuto(
        raw,
        fileName: 'sheet.json',
      );
      expect(parsed.format, ImportedPlaylistFormat.musicFreeJson);
      expect(parsed.name, '日本地下与先锋收藏');
      expect(parsed.tracks.length, 2);
      expect(parsed.duplicateCount, 1);
      expect(parsed.tracks[1].year, '1973');
      expect(parsed.tracks[1].edition, 'live');
    });

    test('parses numbered plain-text list with edition annotations', () {
      const text = '''
01. 非常階段 - King of Noise
02. 浅川マキ - 夜が明けたら (1969)
03. Can - Paperhouse
''';
      final parsed = PlaylistImportParser.parseAuto(text, playlistName: '深夜歌单');
      expect(parsed.format, ImportedPlaylistFormat.plainText);
      expect(parsed.tracks.length, 3);
      expect(parsed.tracks[0].artist, '非常階段');
      expect(parsed.tracks[0].title, 'King of Noise');
      expect(parsed.tracks[1].year, '1969');
    });
  });

  group('NicheMusicQueryExpander', () {
    test(
      'expands Japanese underground aliases and guards short band names',
      () {
        final expander = NicheMusicQueryExpander();
        final queries = expander.expandQueries(
          artist: '非常階段',
          title: 'King of Noise (1985, Remaster)',
        );
        expect(
          queries.any((q) => q.keyword.toLowerCase().contains('hijokaidan')),
          isTrue,
        );
        // Short band name "Can" must NOT match "Canadian Podcast".
        expect(expander.artistsMatch('Can', 'Can'), isTrue);
        expect(expander.artistsMatch('Can', 'The Can Band'), isTrue);
        expect(expander.artistsMatch('Can', 'Canadian Podcast'), isFalse);
        expect(expander.artistsMatch('非常階段', 'Hijokaidan'), isTrue);
        expect(expander.artistsMatch('裸のラリーズ', 'Les Rallizes Denudes'), isTrue);
      },
    );
  });

  group('PlaylistAutoDownloadService', () {
    test(
      'handles cross-script alias download, multi-source fallback, local dedup, short-band guard, edition review, and wishlist fallback',
      () async {
        final primary = _FakeProvider(
          providerId: 'internet_archive',
          displayName: 'Internet Archive',
          failDownload: true, // Forces fallback ("换源") to secondary!
          tracksByQuery: {
            'hijokaidan': [
              _track(
                providerId: 'internet_archive',
                releaseId: 'hijokaidan',
                title: 'King of Noise',
                artist: 'Hijokaidan',
                format: 'mp3',
              ),
            ],
            'can': [
              _track(
                providerId: 'internet_archive',
                releaseId: 'can',
                title: 'Paperhouse',
                artist: 'Canadian Podcast', // False artist trap!
                format: 'mp3',
              ),
            ],
            'jagatara': [
              _track(
                providerId: 'internet_archive',
                releaseId: 'jagatara',
                title: 'Tango (Live 1989)', // Edition mismatch -> needsReview
                artist: 'JAGATARA',
                format: 'flac',
              ),
            ],
          },
        );
        final secondary = _FakeProvider(
          providerId: 'ubuweb_sound',
          displayName: 'UbuWeb Sound',
          tracksByQuery: {
            'hijokaidan': [
              _track(
                providerId: 'ubuweb_sound',
                releaseId: 'hijokaidan',
                title: 'King of Noise',
                artist: 'Hijokaidan',
                format: 'flac',
              ),
            ],
          },
        );

        final service = PlaylistAutoDownloadService(
          providers: [primary, secondary],
          maxConcurrency: 2,
        );

        final playlist = ImportedPlaylist(
          name: '地下精选',
          format: ImportedPlaylistFormat.plainText,
          tracks: const [
            // 1. Already owned locally -> skip with zero downloads
            PlaylistTrackSpec(artist: '村八分', title: 'あッ!!'),
            // 2. Kanji artist -> matched via Romaji alias + fallback to UbuWeb FLAC
            PlaylistTrackSpec(artist: '非常階段', title: 'King of Noise'),
            // 3. Short band name trap -> MUST NOT download "Canadian Podcast"
            PlaylistTrackSpec(artist: 'Can', title: 'Paperhouse'),
            // 4. Studio entry hitting Live recording -> needsReview
            PlaylistTrackSpec(artist: 'じゃがたら', title: 'Tango'),
            // 5. Ultra-obscure tape release not found anywhere -> wishlist
            PlaylistTrackSpec(
              artist: 'Karma Detonation',
              title: 'Lost Tape 1983',
            ),
          ],
        );

        final localLibrary = [
          LocalMediaLibraryEntry(
            sourcePath: '/music/村八分 - あッ!!.flac',
            format: 'flac',
            addedAt: DateTime.utc(2026, 1, 1),
            lastSeenAt: DateTime.utc(2026, 1, 1),
            embeddedTitle: 'あッ!!',
            embeddedArtist: '村八分',
          ),
        ];

        final report = await service.run(
          playlist: playlist,
          localLibrary: localLibrary,
        );

        expect(report.alreadyOwnedCount, 1);
        expect(report.items[0].status, PlaylistDownloadItemStatus.alreadyOwned);

        expect(report.downloadedCount, 1);
        expect(report.items[1].status, PlaylistDownloadItemStatus.downloaded);
        expect(report.items[1].usedProviderId, 'ubuweb_sound');
        expect(report.items[1].localPath, contains('King of Noise.flac'));

        // Short band name "Can" did NOT match "Canadian Podcast"
        expect(
          report.items[2].status,
          PlaylistDownloadItemStatus.unmatchedWishlist,
        );
        expect(report.items[2].wishlistFallback, isNotNull);

        // Edition mismatch routed to review instead of blind download
        expect(report.items[3].status, PlaylistDownloadItemStatus.needsReview);
        expect(report.items[3].candidates.first.editionMismatch, isTrue);

        // Unmatched obscure tape routed to wishlist
        expect(
          report.items[4].status,
          PlaylistDownloadItemStatus.unmatchedWishlist,
        );
        expect(report.wishlistCount, 2);
      },
    );

    test('respects maxConcurrency and cooperative cancellation', () async {
      final provider = _FakeProvider(
        providerId: 'internet_archive',
        displayName: 'Internet Archive',
        delay: const Duration(milliseconds: 25),
        tracksByQuery: {
          for (var i = 0; i < 6; i++)
            'track$i': [
              _track(
                providerId: 'internet_archive',
                releaseId: 'track$i',
                title: 'track$i',
                artist: 'Phew',
              ),
            ],
        },
      );

      final token = PlaylistDownloadCancellationToken();
      final service = PlaylistAutoDownloadService(
        providers: [provider],
        maxConcurrency: 2,
      );
      final playlist = ImportedPlaylist(
        name: '并发与取消测试',
        format: ImportedPlaylistFormat.plainText,
        tracks: [
          for (var i = 0; i < 6; i++)
            PlaylistTrackSpec(artist: 'Phew', title: 'track$i'),
        ],
      );

      final report = await service.run(
        playlist: playlist,
        cancellationToken: token,
        onProgress: (p) {
          if (p.completed >= 2) token.cancel();
        },
      );

      expect(provider.maxObservedConcurrency, lessThanOrEqualTo(2));
      expect(report.cancelled, isTrue);
      expect(report.downloadedCount, greaterThanOrEqualTo(2));
      expect(
        report.items.any(
          (i) => i.status == PlaylistDownloadItemStatus.cancelled,
        ),
        isTrue,
      );
    });
  });
}
