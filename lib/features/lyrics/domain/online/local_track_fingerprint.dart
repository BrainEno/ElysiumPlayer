import 'dart:math' as math;

import '../text/chinese_script_converter.dart';
import 'online_lyric_candidate.dart';
import 'online_lyric_query.dart';

/// Similarity breakdown between a local track's [LocalTrackFingerprint] and an
/// [OnlineLyricCandidate] returned by a lyric source.
class TrackCandidateSimilarity {
  /// Token + character similarity for the normalized song title (0.0–1.0).
  final double titleSimilarity;

  /// Token + character similarity for the normalized artist (0.0–1.0).
  /// When the local track has no artist metadata, this is neutral (0.5).
  final double artistSimilarity;

  /// Absolute duration difference, or null when either side lacks duration.
  final Duration? durationDelta;

  /// Penalty applied when one side is a live/remix/instrumental/acoustic
  /// edition and the other side is not (0.0–0.35).
  final double editionPenalty;

  /// Composite confidence score in [0.0, 1.0].
  final double overallScore;

  /// Whether the candidate is strong enough to auto-apply without prompting
  /// the user on mobile.
  final bool isHighConfidenceAutoMatch;

  const TrackCandidateSimilarity({
    required this.titleSimilarity,
    required this.artistSimilarity,
    required this.durationDelta,
    required this.editionPenalty,
    required this.overallScore,
    required this.isHighConfidenceAutoMatch,
  });
}

/// Edition qualifiers that distinguish incompatible recordings of the same
/// composition (a live recording or remix rarely shares LRC timestamps with
/// the studio cut).
enum TrackEditionTag {
  live,
  remix,
  acoustic,
  instrumental,
  karaoke,
  demo,
  radioEdit,
  dj,
}

/// Normalized identity and token fingerprint of a local audio track.
///
/// Used for:
/// 1. Stable offline cache keys across minor filename/tag formatting changes
///    (e.g. `01 - Roadhouse Blues (2020 Remaster).flac` vs `Roadhouse Blues`).
/// 2. Computing deterministic similarity scores against online candidates
///    without touching audio bytes or leaking raw file paths.
class LocalTrackFingerprint {
  final String normalizedTitle;
  final String normalizedArtist;
  final Duration? duration;
  final Set<String> titleTokens;
  final Set<String> artistTokens;
  final Set<TrackEditionTag> editionTags;

  /// Primary cache key incorporating normalized title, artist, edition tags
  /// and a coarse duration bucket (4-second buckets).
  final String cacheKey;

  /// Title-only fallback cache key when artist metadata is absent or noisy.
  final String relaxedKey;

  const LocalTrackFingerprint({
    required this.normalizedTitle,
    required this.normalizedArtist,
    required this.duration,
    required this.titleTokens,
    required this.artistTokens,
    required this.editionTags,
    required this.cacheKey,
    required this.relaxedKey,
  });

  bool get isValid => normalizedTitle.isNotEmpty;

  /// Builds a fingerprint from local track metadata or a raw file name.
  factory LocalTrackFingerprint.fromTrack({
    required String title,
    String? artist,
    Duration? duration,
    String? fileName,
  }) {
    final rawName = title.trim().isNotEmpty ? title : (fileName ?? '');
    final query = OnlineLyricQuery.fromProject(
      name: rawName,
      artist: artist,
      duration: duration,
    );
    final editions = extractEditionTags('$rawName ${artist ?? ''}');
    final normTitle = normalizeText(stripEditionNoise(query.title));
    final normArtist = normalizeText(stripEditionNoise(query.artist));
    final safeDuration = duration != null && duration > Duration.zero
        ? duration
        : null;
    final titleTokens = tokenize(normTitle);
    final artistTokens = tokenize(normArtist);
    final durationBucket = safeDuration == null
        ? 'nodur'
        : '${(safeDuration.inSeconds / 4).round()}';
    final editionKey = editions.isEmpty
        ? ''
        : (editions.map((e) => e.name).toList()..sort()).join(',');

    final keyParts = <String>[
      'v1',
      compactKey(normTitle),
      compactKey(normArtist),
      durationBucket,
      if (editionKey.isNotEmpty) editionKey,
    ];

    return LocalTrackFingerprint(
      normalizedTitle: normTitle,
      normalizedArtist: normArtist,
      duration: safeDuration,
      titleTokens: Set.unmodifiable(titleTokens),
      artistTokens: Set.unmodifiable(artistTokens),
      editionTags: Set.unmodifiable(editions),
      cacheKey: keyParts.join('|'),
      relaxedKey: 'v1r|${compactKey(normTitle)}|$durationBucket',
    );
  }

  /// Builds a fingerprint directly from an [OnlineLyricQuery].
  factory LocalTrackFingerprint.fromQuery(OnlineLyricQuery query) {
    return LocalTrackFingerprint.fromTrack(
      title: query.title,
      artist: query.artist,
      duration: query.duration,
    );
  }

  /// Scores how closely [candidate] matches this local track.
  TrackCandidateSimilarity similarityTo(
    OnlineLyricCandidate candidate, {
    Duration autoApplyMaxDurationDelta = const Duration(seconds: 4),
    double autoApplyMinScore = 0.78,
  }) {
    final candTitleRaw = OnlineLyricQuery.cleanTitle(candidate.title);
    final candTitle = normalizeText(stripEditionNoise(candTitleRaw));
    final candArtist = normalizeText(stripEditionNoise(candidate.artist));
    final candEditions = extractEditionTags(
      '${candidate.title} ${candidate.artist}',
    );

    final titleSim = _fieldSimilarity(
      normalizedTitle,
      titleTokens,
      candTitle,
      tokenize(candTitle),
    );

    final double artistSim;
    if (normalizedArtist.isEmpty) {
      artistSim = candArtist.isEmpty ? 0.5 : 0.6;
    } else if (candArtist.isEmpty) {
      artistSim = 0.25;
    } else {
      artistSim = _fieldSimilarity(
        normalizedArtist,
        artistTokens,
        candArtist,
        tokenize(candArtist),
      );
    }

    Duration? durationDelta;
    var durationScore = 0.5;
    if (duration != null &&
        candidate.duration != null &&
        candidate.duration! > Duration.zero) {
      durationDelta = (candidate.duration! - duration!).abs();
      final seconds = durationDelta.inMilliseconds / 1000.0;
      if (seconds <= 1.5) {
        durationScore = 1.0;
      } else if (seconds <= 4.0) {
        durationScore = 0.88;
      } else if (seconds <= 8.0) {
        durationScore = 0.65;
      } else if (seconds <= 15.0) {
        durationScore = 0.35;
      } else if (seconds <= 30.0) {
        durationScore = 0.15;
      } else {
        durationScore = 0.0;
      }
    }

    final editionPenalty = _editionPenalty(editionTags, candEditions);

    final rawScore =
        titleSim * 0.52 +
        artistSim * 0.28 +
        durationScore * 0.20 -
        editionPenalty;
    final overall = rawScore.clamp(0.0, 1.0);

    final durationSafe =
        durationDelta == null || durationDelta <= autoApplyMaxDurationDelta;
    final artistSafe = normalizedArtist.isEmpty || artistSim >= 0.55;
    final highConfidence =
        overall >= autoApplyMinScore &&
        titleSim >= 0.78 &&
        artistSafe &&
        durationSafe &&
        editionPenalty == 0.0;

    return TrackCandidateSimilarity(
      titleSimilarity: titleSim,
      artistSimilarity: artistSim,
      durationDelta: durationDelta,
      editionPenalty: editionPenalty,
      overallScore: overall,
      isHighConfidenceAutoMatch: highConfidence,
    );
  }

  /// Strips remaster/year/audio-quality tags that do not change lyric timing
  /// significantly, while preserving core song title words.
  static String stripEditionNoise(String raw) {
    var text = raw.trim();
    text = text.replaceAll(_remasterNoise, ' ');
    text = text.replaceAll(_qualityNoise, ' ');
    text = text.replaceAll(_featNoise, ' ');
    return text.replaceAll(_spaces, ' ').trim();
  }

  /// Detects edition tags (live, remix, acoustic, instrumental, etc.) from a
  /// raw title or filename string.
  static Set<TrackEditionTag> extractEditionTags(String raw) {
    final lower = raw.toLowerCase();
    final tags = <TrackEditionTag>{};
    if (_livePattern.hasMatch(lower)) tags.add(TrackEditionTag.live);
    if (_remixPattern.hasMatch(lower)) tags.add(TrackEditionTag.remix);
    if (_acousticPattern.hasMatch(lower)) tags.add(TrackEditionTag.acoustic);
    if (_instrumentalPattern.hasMatch(lower)) {
      tags.add(TrackEditionTag.instrumental);
    }
    if (_karaokePattern.hasMatch(lower)) tags.add(TrackEditionTag.karaoke);
    if (_demoPattern.hasMatch(lower)) tags.add(TrackEditionTag.demo);
    if (_radioEditPattern.hasMatch(lower)) tags.add(TrackEditionTag.radioEdit);
    if (_djPattern.hasMatch(lower)) tags.add(TrackEditionTag.dj);
    return tags;
  }

  /// Normalizes CJK script (Traditional -> Simplified fold), Latin case,
  /// common diacritics, and punctuation into clean space-separated text.
  static String normalizeText(String raw) {
    if (raw.trim().isEmpty) return '';
    var text = const ChineseScriptConverter().foldForComparison(
      raw.toLowerCase(),
    );
    text = _foldDiacritics(text);
    text = text.replaceAll(_apostrophes, '');
    text = text.replaceAll(_separators, ' ');
    text = text.replaceAll(_nonWord, ' ');
    return text.replaceAll(_spaces, ' ').trim();
  }

  /// Compact punctuation- and space-free key for exact identity comparisons.
  static String compactKey(String normalized) =>
      normalized.replaceAll(_spaces, '');

  /// Splits normalized text into word tokens (Latin words + individual CJK
  /// characters so Chinese/Japanese partial matches score accurately).
  static Set<String> tokenize(String normalized) {
    if (normalized.isEmpty) return const {};
    final tokens = <String>{};
    final buffer = StringBuffer();
    void flushBuffer() {
      if (buffer.isNotEmpty) {
        final word = buffer.toString();
        if (!_stopWords.contains(word)) {
          tokens.add(word);
        }
        buffer.clear();
      }
    }

    for (final rune in normalized.runes) {
      if (_isCjkRune(rune)) {
        flushBuffer();
        tokens.add(String.fromCharCode(rune));
      } else if (_isAsciiAlphaNum(rune)) {
        buffer.writeCharCode(rune);
      } else {
        flushBuffer();
      }
    }
    flushBuffer();
    if (tokens.isEmpty && normalized.isNotEmpty) {
      tokens.add(compactKey(normalized));
    }
    return tokens;
  }

  static double _fieldSimilarity(
    String a,
    Set<String> aTokens,
    String b,
    Set<String> bTokens,
  ) {
    if (a.isEmpty || b.isEmpty) return 0.0;
    final compactA = compactKey(a);
    final compactB = compactKey(b);
    if (compactA == compactB) return 1.0;

    final jaccard = _tokenJaccard(aTokens, bTokens);
    final containment = _containmentScore(compactA, compactB);
    final dice = _bigramDice(compactA, compactB);
    return (jaccard * 0.45 + dice * 0.35 + containment * 0.20).clamp(0.0, 1.0);
  }

  static double _tokenJaccard(Set<String> a, Set<String> b) {
    if (a.isEmpty || b.isEmpty) return 0.0;
    final intersection = a.intersection(b).length;
    final union = a.union(b).length;
    return union == 0 ? 0.0 : intersection / union;
  }

  static double _containmentScore(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0.0;
    if (a.contains(b) || b.contains(a)) {
      final shorter = math.min(a.length, b.length);
      final longer = math.max(a.length, b.length);
      return 0.65 + 0.35 * (shorter / longer);
    }
    return 0.0;
  }

  static double _bigramDice(String a, String b) {
    if (a.length < 2 || b.length < 2) {
      return a == b ? 1.0 : 0.0;
    }
    final aGrams = <String, int>{};
    for (var i = 0; i < a.length - 1; i++) {
      final gram = a.substring(i, i + 2);
      aGrams[gram] = (aGrams[gram] ?? 0) + 1;
    }
    var overlap = 0;
    for (var i = 0; i < b.length - 1; i++) {
      final gram = b.substring(i, i + 2);
      final count = aGrams[gram] ?? 0;
      if (count > 0) {
        overlap++;
        aGrams[gram] = count - 1;
      }
    }
    return (2.0 * overlap) / ((a.length - 1) + (b.length - 1));
  }

  static double _editionPenalty(
    Set<TrackEditionTag> local,
    Set<TrackEditionTag> candidate,
  ) {
    if (local.isEmpty && candidate.isEmpty) return 0.0;
    final diff = local.difference(candidate).union(candidate.difference(local));
    if (diff.isEmpty) return 0.0;
    if (diff.contains(TrackEditionTag.instrumental) ||
        diff.contains(TrackEditionTag.karaoke)) {
      return 0.35;
    }
    if (diff.contains(TrackEditionTag.live) ||
        diff.contains(TrackEditionTag.remix) ||
        diff.contains(TrackEditionTag.dj)) {
      return 0.22;
    }
    return 0.12;
  }

  static bool _isCjkRune(int rune) =>
      (rune >= 0x4E00 && rune <= 0x9FFF) ||
      (rune >= 0x3400 && rune <= 0x4DBF) ||
      (rune >= 0x3040 && rune <= 0x30FF) ||
      (rune >= 0xAC00 && rune <= 0xD7AF);

  static bool _isAsciiAlphaNum(int rune) =>
      (rune >= 0x30 && rune <= 0x39) ||
      (rune >= 0x61 && rune <= 0x7A) ||
      (rune >= 0x41 && rune <= 0x5A);

  static String _foldDiacritics(String input) {
    final buffer = StringBuffer();
    for (final rune in input.runes) {
      final mapped = _diacriticMap[rune];
      if (mapped != null) {
        buffer.write(mapped);
      } else {
        buffer.writeCharCode(rune);
      }
    }
    return buffer.toString();
  }

  static const Set<String> _stopWords = {'the', 'a', 'an', 'of', 'and'};

  static const Map<int, String> _diacriticMap = {
    0x00E0: 'a',
    0x00E1: 'a',
    0x00E2: 'a',
    0x00E3: 'a',
    0x00E4: 'a',
    0x00E5: 'a',
    0x00E7: 'c',
    0x00E8: 'e',
    0x00E9: 'e',
    0x00EA: 'e',
    0x00EB: 'e',
    0x00EC: 'i',
    0x00ED: 'i',
    0x00EE: 'i',
    0x00EF: 'i',
    0x00F1: 'n',
    0x00F2: 'o',
    0x00F3: 'o',
    0x00F4: 'o',
    0x00F5: 'o',
    0x00F6: 'o',
    0x00F9: 'u',
    0x00FA: 'u',
    0x00FB: 'u',
    0x00FC: 'u',
    0x00FD: 'y',
    0x00FF: 'y',
  };

  static final RegExp _remasterNoise = RegExp(
    r'\b(\d{4}\s+)?(remaster(ed)?|deluxe(\s+edition)?|explicit|clean|mono|stereo|anniversary(\s+edition)?|bonus\s+track|version|ver\.?)\b',
    caseSensitive: false,
  );
  static final RegExp _qualityNoise = RegExp(
    r'\b(flac|mp3|320k|hq|hi-?res|lossless|24bit|16bit|mv|official\s+(audio|video))\b',
    caseSensitive: false,
  );
  static final RegExp _featNoise = RegExp(
    r'\b(feat\.?|ft\.?|featuring|with)\s+[^\-()\[\]]+$',
    caseSensitive: false,
  );
  static final RegExp _apostrophes = RegExp(r"['’`]");
  static final RegExp _separators = RegExp(r'[&/\\+,_~·•\-–—－]+');
  static final RegExp _nonWord = RegExp(r'[\p{P}\p{S}]', unicode: true);
  static final RegExp _spaces = RegExp(r'\s+');

  static final RegExp _livePattern = RegExp(
    r'(\blive\b|现场版?|演唱会|unplugged)',
    caseSensitive: false,
  );
  static final RegExp _remixPattern = RegExp(
    r'(\bremix\b|\bmix\b|混音)',
    caseSensitive: false,
  );
  static final RegExp _acousticPattern = RegExp(
    r'(\bacoustic\b|不插电|木吉他版)',
    caseSensitive: false,
  );
  static final RegExp _instrumentalPattern = RegExp(
    r'(\binstrumental\b|纯音乐|伴奏)',
    caseSensitive: false,
  );
  static final RegExp _karaokePattern = RegExp(
    r'(\bkaraoke\b|消音版|卡拉ok)',
    caseSensitive: false,
  );
  static final RegExp _demoPattern = RegExp(r'\bdemo\b', caseSensitive: false);
  static final RegExp _radioEditPattern = RegExp(
    r'\bradio\s+edit\b',
    caseSensitive: false,
  );
  static final RegExp _djPattern = RegExp(
    r'(\bdj\b|dj版)',
    caseSensitive: false,
  );
}
