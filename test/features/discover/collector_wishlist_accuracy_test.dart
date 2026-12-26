import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/discover/domain/models/collector_wishlist_models.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/collector_wishlist_matcher.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_library_entry.dart';

void main() {
  final now = DateTime.utc(2026, 1, 1);

  LocalMediaLibraryEntry track({
    required String path,
    String? title,
    String? artist,
    String? album,
    int? year,
  }) {
    return LocalMediaLibraryEntry(
      sourcePath: path,
      embeddedTitle: title,
      embeddedArtist: artist,
      embeddedAlbum: album,
      embeddedYear: year,
      format: 'flac',
      addedAt: now,
      lastSeenAt: now,
    );
  }

  CollectorWishlistItem wish({
    required String id,
    required String title,
    String artist = '',
    String album = '',
    String year = '',
    String edition = '',
    CollectorWishlistItemKind kind = CollectorWishlistItemKind.release,
  }) {
    return CollectorWishlistItem(
      id: id,
      title: title,
      artist: artist,
      album: album,
      year: year,
      edition: edition,
      kind: kind,
      addedAt: now,
    );
  }

  group('CollectorWishlistMatcher precision & anti-false-positive', () {
    test('rejects same-title track by a different artist', () {
      final summary = CollectorWishlistMatcher.matchAgainstLibrary(
        items: <CollectorWishlistItem>[
          wish(
            id: '1',
            title: 'Time',
            artist: 'Pink Floyd',
            kind: CollectorWishlistItemKind.track,
          ),
        ],
        libraryEntries: <LocalMediaLibraryEntry>[
          track(
            path: '/music/Hans Zimmer - Time.flac',
            title: 'Time',
            artist: 'Hans Zimmer',
            album: 'Inception',
          ),
        ],
      );

      expect(summary.ownedCount, 0);
      expect(summary.needsReviewCount, 0);
      expect(summary.missingCount, 1);
      expect(
        summary.items.single.matchStatus,
        CollectorWishlistMatchStatus.missing,
      );
    });

    test('never marks owned purely from fuzzy substring containment', () {
      final summary = CollectorWishlistMatcher.matchAgainstLibrary(
        items: <CollectorWishlistItem>[
          wish(
            id: '1',
            title: 'Ambient',
            artist: 'Brian Eno',
            kind: CollectorWishlistItemKind.track,
          ),
        ],
        libraryEntries: <LocalMediaLibraryEntry>[
          track(
            path: '/music/Brian Eno - Ambient 1 Music for Airports.flac',
            title: 'Ambient 1 Music for Airports',
            artist: 'Brian Eno',
            album: 'Ambient 1',
          ),
        ],
      );

      expect(summary.items.single.isOwned, isFalse);
    });

    test(
      'flags Live vs Studio, Demo vs Studio, and Compilation vs Studio as needsReview',
      () {
        final summary = CollectorWishlistMatcher.matchAgainstLibrary(
          items: <CollectorWishlistItem>[
            wish(
              id: 'live_vs_studio',
              title: 'Heroin',
              artist: 'The Velvet Underground',
              kind: CollectorWishlistItemKind.track,
            ),
            wish(
              id: 'demo_vs_studio',
              title: 'Kosmische',
              artist: 'Neu!',
              edition: 'Demo',
              kind: CollectorWishlistItemKind.track,
            ),
            wish(
              id: 'comp_vs_album',
              title: 'Selected Works',
              artist: 'Aphex Twin',
              album: 'Selected Works',
              kind: CollectorWishlistItemKind.album,
            ),
          ],
          libraryEntries: <LocalMediaLibraryEntry>[
            track(
              path: '/music/Velvet Underground - Heroin (Live 1969).flac',
              title: 'Heroin (Live 1969)',
              artist: 'The Velvet Underground',
              album: '1969 Live',
            ),
            track(
              path: '/music/Neu! - Kosmische.flac',
              title: 'Kosmische',
              artist: 'Neu!',
              album: 'Neu!',
            ),
            track(
              path: '/music/Aphex Twin - Selected Works (Compilation).flac',
              title: 'Track 1',
              artist: 'Aphex Twin',
              album: 'Selected Works (Compilation)',
            ),
          ],
        );

        expect(summary.ownedCount, 0);
        expect(summary.needsReviewCount, 3);
        expect(summary.items[0].needsReview, isTrue);
        expect(summary.items[0].matchReason, contains('现场'));
        expect(summary.items[1].needsReview, isTrue);
        expect(summary.items[1].matchReason, contains('Demo'));
        expect(summary.items[2].needsReview, isTrue);
        expect(summary.items[2].matchReason, contains('合辑'));
      },
    );

    test(
      'flags same-name album with different release year as needsReview',
      () {
        final summary = CollectorWishlistMatcher.matchAgainstLibrary(
          items: <CollectorWishlistItem>[
            wish(
              id: 'year_conflict',
              title: 'Another Green World',
              artist: 'Brian Eno',
              album: 'Another Green World',
              year: '1975',
              kind: CollectorWishlistItemKind.album,
            ),
          ],
          libraryEntries: <LocalMediaLibraryEntry>[
            track(
              path: '/music/Brian Eno - Another Green World (2004).flac',
              title: 'Sky Saw',
              artist: 'Brian Eno',
              album: 'Another Green World',
              year: 2004,
            ),
          ],
        );

        expect(summary.ownedCount, 0);
        expect(summary.needsReviewCount, 1);
        expect(summary.items.single.matchReason, contains('年份不一致'));
      },
    );

    test(
      'matches Japanese, Chinese, fullwidth, and accented Latin artist/album names accurately',
      () {
        final summary = CollectorWishlistMatcher.matchAgainstLibrary(
          items: <CollectorWishlistItem>[
            wish(
              id: 'diacritic',
              title: 'Machine Gun',
              artist: 'Peter Brötzmann',
              album: 'Machine Gun',
            ),
            wish(id: 'jp', title: '臓六の奇病', artist: '非常階段', album: '臓六の奇病'),
            wish(id: 'cn', title: '万能青年旅店', artist: '万能青年旅店', album: '万能青年旅店'),
          ],
          libraryEntries: <LocalMediaLibraryEntry>[
            track(
              path: '/music/Peter Brotzmann - Machine Gun.flac',
              title: 'Machine Gun',
              artist: 'Peter Brotzmann',
              album: 'Machine Gun',
            ),
            track(
              path: '/music/非常階段 - 臓六の奇病.flac',
              title: '臓六の奇病',
              artist: '非常階段',
              album: '臓六の奇病',
            ),
            track(
              path: '/music/万能青年旅店 - 万能青年旅店.flac',
              title: '万能青年旅店',
              artist: '万能青年旅店',
              album: '万能青年旅店',
            ),
          ],
        );

        expect(summary.ownedCount, 3);
        expect(summary.needsReviewCount, 0);
        expect(summary.missingCount, 0);
      },
    );

    test(
      'routes artist name abbreviations and acronyms to needsReview with confidence',
      () {
        final summary = CollectorWishlistMatcher.matchAgainstLibrary(
          items: <CollectorWishlistItem>[
            wish(
              id: 'initial',
              title: 'Discreet Music',
              artist: 'B. Eno',
              album: 'Discreet Music',
            ),
            wish(
              id: 'acronym',
              title: 'Lift Your Skinny Fists',
              artist: 'GYBE',
              album: 'Lift Your Skinny Fists',
            ),
          ],
          libraryEntries: <LocalMediaLibraryEntry>[
            track(
              path: '/music/Brian Eno - Discreet Music.flac',
              title: 'Discreet Music',
              artist: 'Brian Eno',
              album: 'Discreet Music',
            ),
            track(
              path: '/music/GYBE - Lift Your Skinny Fists.flac',
              title: 'Lift Your Skinny Fists',
              artist: 'Godspeed You! Black Emperor',
              album: 'Lift Your Skinny Fists',
            ),
          ],
        );

        expect(summary.ownedCount, 0);
        expect(summary.needsReviewCount, 2);
        expect(summary.items[0].matchConfidence, greaterThanOrEqualTo(0.7));
        expect(summary.items[1].matchConfidence, greaterThanOrEqualTo(0.7));
      },
    );

    test('routes bilingual / cross-language title matches to needsReview', () {
      final summary = CollectorWishlistMatcher.matchAgainstLibrary(
        items: <CollectorWishlistItem>[
          wish(
            id: 'bilingual',
            title: '風の谷のナウシカ / Nausicaa',
            artist: 'Joe Hisaishi',
            kind: CollectorWishlistItemKind.track,
          ),
        ],
        libraryEntries: <LocalMediaLibraryEntry>[
          track(
            path: '/music/Joe Hisaishi - Nausicaa.flac',
            title: 'Nausicaa',
            artist: 'Joe Hisaishi',
          ),
        ],
      );

      expect(summary.ownedCount, 0);
      expect(summary.needsReviewCount, 1);
      expect(summary.items.single.matchReason, contains('多语言'));
    });

    test(
      'flags path vs embedded metadata disagreement as needsReview instead of owned',
      () {
        final summary = CollectorWishlistMatcher.matchAgainstLibrary(
          items: <CollectorWishlistItem>[
            wish(
              id: 'conflict',
              title: 'Ambient 1',
              artist: 'Brian Eno',
              kind: CollectorWishlistItemKind.track,
            ),
          ],
          libraryEntries: <LocalMediaLibraryEntry>[
            track(
              path: '/music/Brian Eno - Ambient 1.flac',
              title: 'Roygbiv',
              artist: 'Boards of Canada',
              album: 'Music Has the Right to Children',
            ),
          ],
        );

        expect(summary.ownedCount, 0);
        expect(summary.needsReviewCount, 1);
        expect(summary.items.single.matchReason, contains('不一致'));
      },
    );

    test(
      'marks multiple distinct local recording versions as needsReview with all candidates',
      () {
        final summary = CollectorWishlistMatcher.matchAgainstLibrary(
          items: <CollectorWishlistItem>[
            wish(
              id: 'multi',
              title: 'Sister Ray',
              artist: 'The Velvet Underground',
              kind: CollectorWishlistItemKind.track,
            ),
          ],
          libraryEntries: <LocalMediaLibraryEntry>[
            track(
              path: '/music/VU - Sister Ray (1968).flac',
              title: 'Sister Ray',
              artist: 'The Velvet Underground',
              album: 'White Light/White Heat',
              year: 1968,
            ),
            track(
              path: '/music/VU - Sister Ray (Live 1969).flac',
              title: 'Sister Ray (Live)',
              artist: 'The Velvet Underground',
              album: '1969 Live',
              year: 1969,
            ),
          ],
        );

        expect(summary.ownedCount, 0);
        expect(summary.needsReviewCount, 1);
        expect(summary.items.single.matchCandidates.length, 2);
      },
    );
  });
}
