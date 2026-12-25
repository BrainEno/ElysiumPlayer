import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/local_track_fingerprint.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';

void main() {
  group('LocalTrackFingerprint', () {
    test(
      'normalizes filenames, remaster tags, diacritics, and CJK scripts',
      () {
        final fp1 = LocalTrackFingerprint.fromTrack(
          title: '01 - Roadhouse Blues (2020 Remaster).flac',
          artist: 'The Doors',
          duration: const Duration(minutes: 4, seconds: 4),
        );
        final fp2 = LocalTrackFingerprint.fromTrack(
          title: 'Roadhouse Blues',
          artist: 'The Doors',
          duration: const Duration(minutes: 4, seconds: 5),
        );

        expect(fp1.isValid, isTrue);
        expect(fp1.normalizedTitle, 'roadhouse blues');
        expect(fp1.normalizedArtist, 'the doors');
        expect(fp1.cacheKey, fp2.cacheKey);
        expect(fp1.editionTags, isEmpty);

        final cjkTrad = LocalTrackFingerprint.fromTrack(
          title: '晴天',
          artist: '周杰倫',
          duration: const Duration(minutes: 4, seconds: 29),
        );
        final cjkSimp = LocalTrackFingerprint.fromTrack(
          title: '晴天',
          artist: '周杰伦',
          duration: const Duration(minutes: 4, seconds: 29),
        );
        expect(cjkTrad.cacheKey, cjkSimp.cacheKey);

        final accented = LocalTrackFingerprint.fromTrack(
          title: 'Déjà Vu',
          artist: 'Beyoncé',
        );
        expect(accented.normalizedTitle, 'deja vu');
        expect(accented.normalizedArtist, 'beyonce');
      },
    );

    test('extracts edition tags and keeps live/remix separate from studio', () {
      final studio = LocalTrackFingerprint.fromTrack(
        title: 'Moonlight Drive',
        artist: 'The Doors',
        duration: const Duration(minutes: 3, seconds: 4),
      );
      final live = LocalTrackFingerprint.fromTrack(
        title: 'Moonlight Drive (Live at Hollywood Bowl)',
        artist: 'The Doors',
        duration: const Duration(minutes: 3, seconds: 4),
      );
      final remix = LocalTrackFingerprint.fromTrack(
        title: 'Moonlight Drive [DJ Remix]',
        artist: 'The Doors',
        duration: const Duration(minutes: 3, seconds: 4),
      );

      expect(studio.editionTags, isEmpty);
      expect(live.editionTags, contains(TrackEditionTag.live));
      expect(
        remix.editionTags,
        containsAll([TrackEditionTag.remix, TrackEditionTag.dj]),
      );
      expect(studio.cacheKey, isNot(live.cacheKey));
      expect(studio.cacheKey, isNot(remix.cacheKey));
    });

    test('scores exact studio match as high-confidence auto-match', () {
      final fp = LocalTrackFingerprint.fromTrack(
        title: 'Riders on the Storm',
        artist: 'The Doors',
        duration: const Duration(minutes: 7, seconds: 14),
      );
      const candidate = OnlineLyricCandidate(
        source: OnlineLyricSourceKind.lrclib,
        sourceId: '101',
        title: 'Riders on the Storm',
        artist: 'The Doors',
        duration: Duration(minutes: 7, seconds: 15),
        lyricText: '[00:25.00] Riders on the storm',
      );

      final sim = fp.similarityTo(candidate);
      expect(sim.titleSimilarity, 1.0);
      expect(sim.artistSimilarity, 1.0);
      expect(sim.durationDelta, const Duration(seconds: 1));
      expect(sim.editionPenalty, 0.0);
      expect(sim.overallScore, greaterThan(0.95));
      expect(sim.isHighConfidenceAutoMatch, isTrue);
    });

    test('rejects auto-match when duration diverges or edition mismatches', () {
      final fp = LocalTrackFingerprint.fromTrack(
        title: 'Roadhouse Blues',
        artist: 'The Doors',
        duration: const Duration(minutes: 4, seconds: 4),
      );

      const liveCandidate = OnlineLyricCandidate(
        source: OnlineLyricSourceKind.lrclib,
        sourceId: 'live-1',
        title: 'Roadhouse Blues (Live)',
        artist: 'The Doors',
        duration: Duration(minutes: 4, seconds: 4),
        lyricText: '[00:10.00] Keep your eyes on the road',
      );
      final liveSim = fp.similarityTo(liveCandidate);
      expect(liveSim.editionPenalty, greaterThan(0.15));
      expect(liveSim.isHighConfidenceAutoMatch, isFalse);

      const longCandidate = OnlineLyricCandidate(
        source: OnlineLyricSourceKind.netease,
        sourceId: 'long-1',
        title: 'Roadhouse Blues',
        artist: 'The Doors',
        duration: Duration(minutes: 5, seconds: 20),
        lyricText: '[00:10.00] Keep your eyes on the road',
      );
      final longSim = fp.similarityTo(longCandidate);
      expect(longSim.durationDelta, const Duration(seconds: 76));
      expect(longSim.isHighConfidenceAutoMatch, isFalse);
    });

    test('rejects auto-match when artist does not match', () {
      final fp = LocalTrackFingerprint.fromTrack(
        title: 'Hello',
        artist: 'Adele',
        duration: const Duration(minutes: 4, seconds: 55),
      );
      const wrongArtist = OnlineLyricCandidate(
        source: OnlineLyricSourceKind.lrclib,
        sourceId: 'lionel-1',
        title: 'Hello',
        artist: 'Lionel Richie',
        duration: Duration(minutes: 4, seconds: 55),
        lyricText: '[00:15.00] Hello is it me you are looking for',
      );

      final sim = fp.similarityTo(wrongArtist);
      expect(sim.artistSimilarity, lessThan(0.3));
      expect(sim.isHighConfidenceAutoMatch, isFalse);
    });

    test(
      'fromQuery mirrors fromTrack and handles missing artist gracefully',
      () {
        const query = OnlineLyricQuery(
          title: '七里香',
          duration: Duration(minutes: 4, seconds: 59),
        );
        final fp = LocalTrackFingerprint.fromQuery(query);
        expect(fp.isValid, isTrue);
        expect(fp.normalizedArtist, isEmpty);
        expect(fp.titleTokens, containsAll(['七', '里', '香']));

        const candidate = OnlineLyricCandidate(
          source: OnlineLyricSourceKind.netease,
          sourceId: 'n-1',
          title: '七里香',
          artist: '周杰伦',
          duration: Duration(minutes: 4, seconds: 59),
          lyricText: '[00:20.00] 窗外的麻雀',
        );
        final sim = fp.similarityTo(candidate);
        expect(sim.titleSimilarity, 1.0);
        expect(sim.isHighConfidenceAutoMatch, isTrue);
      },
    );
  });
}
