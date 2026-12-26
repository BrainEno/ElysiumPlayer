import '../../../player/domain/models/local_media_library_entry.dart';
import '../models/collector_wishlist_models.dart';

/// Precision-first pure-Dart matcher that compares collector wishlist entries
/// against the user's local media library.
///
/// Design invariants:
/// - Never marks an item as [CollectorWishlistMatchStatus.owned] from loose
///   substring inclusion alone.
/// - Prefers exact Title + Artist (or Album + Artist) matches on embedded
///   metadata, folding Latin diacritics and fullwidth CJK punctuation.
/// - Detects recording/edition differences (Live, Demo, Remaster, Compilation,
///   Acoustic, Remix, different release years) and routes ambiguous,
///   abbreviated, cross-language, multi-candidate, or path-vs-tag-conflicting
///   hits to [CollectorWishlistMatchStatus.needsReview] with confidence scores.
class CollectorWishlistMatcher {
  static const Map<String, String> _diacriticMap = <String, String>{
    'á': 'a',
    'à': 'a',
    'â': 'a',
    'ä': 'a',
    'ã': 'a',
    'å': 'a',
    'ā': 'a',
    'ă': 'a',
    'ą': 'a',
    'æ': 'ae',
    'ç': 'c',
    'ć': 'c',
    'č': 'c',
    'ď': 'd',
    'đ': 'd',
    'é': 'e',
    'è': 'e',
    'ê': 'e',
    'ë': 'e',
    'ē': 'e',
    'ė': 'e',
    'ę': 'e',
    'ě': 'e',
    'ğ': 'g',
    'í': 'i',
    'ì': 'i',
    'î': 'i',
    'ï': 'i',
    'ī': 'i',
    'į': 'i',
    'ı': 'i',
    'ł': 'l',
    'ń': 'n',
    'ñ': 'n',
    'ň': 'n',
    'ó': 'o',
    'ò': 'o',
    'ô': 'o',
    'ö': 'o',
    'õ': 'o',
    'ø': 'o',
    'ō': 'o',
    'ő': 'o',
    'œ': 'oe',
    'ŕ': 'r',
    'ř': 'r',
    'ś': 's',
    'š': 's',
    'ş': 's',
    'ß': 'ss',
    'ť': 't',
    'ţ': 't',
    'ú': 'u',
    'ù': 'u',
    'û': 'u',
    'ü': 'u',
    'ū': 'u',
    'ů': 'u',
    'ű': 'u',
    'ý': 'y',
    'ÿ': 'y',
    'ź': 'z',
    'ż': 'z',
    'ž': 'z',
  };

  static const Map<String, List<String>> _editionKeywords =
      <String, List<String>>{
        'live': <String>[
          'live',
          'concert',
          'in concert',
          'bootleg',
          '现场',
          'ライブ',
          '公演',
        ],
        'demo': <String>['demo', 'demos', 'rough mix', '试听版', 'デモ'],
        'remaster': <String>[
          'remaster',
          'remastered',
          'reissue',
          'anniversary',
          '再版',
          '重制',
          'リマスター',
        ],
        'compilation': <String>[
          'compilation',
          'best of',
          'greatest hits',
          'anthology',
          'collection',
          '精选',
          '合辑',
          'ベスト',
        ],
        'acoustic': <String>['acoustic', 'unplugged', '不插电', 'アコースティック'],
        'remix': <String>['remix', 'mix', 'dub', '混音', 'リミックス'],
        'instrumental': <String>['instrumental', '伴奏', 'インスト'],
        'deluxe': <String>['deluxe', 'expanded', 'bonus', '豪华版'],
      };

  static const Set<String> _substantiveEditions = <String>{
    'live',
    'demo',
    'compilation',
    'acoustic',
    'remix',
    'instrumental',
  };

  static CollectorWishlistSummary matchAgainstLibrary({
    required List<CollectorWishlistItem> items,
    required List<LocalMediaLibraryEntry> libraryEntries,
  }) {
    final indexed = libraryEntries
        .where((e) => !e.isMissing)
        .map(_IndexedTrack.fromEntry)
        .toList(growable: false);

    final matched = <CollectorWishlistItem>[];
    var ownedCount = 0;
    var needsReviewCount = 0;

    for (final item in items) {
      final result = _evaluateItem(item, indexed);
      if (result.isOwned) {
        ownedCount++;
      } else if (result.needsReview) {
        needsReviewCount++;
      }
      matched.add(result);
    }

    return CollectorWishlistSummary(
      items: List<CollectorWishlistItem>.unmodifiable(matched),
      ownedCount: ownedCount,
      needsReviewCount: needsReviewCount,
      missingCount: matched.length - ownedCount - needsReviewCount,
    );
  }

  static CollectorWishlistItem _evaluateItem(
    CollectorWishlistItem item,
    List<_IndexedTrack> library,
  ) {
    final targetTitle = normalizeText(item.title);
    final targetAlbum = normalizeText(item.album);
    final targetArtist = normalizeText(item.artist);
    final targetEditions = extractEditions(
      '${item.title} ${item.album} ${item.edition}',
    );
    final targetYear =
        _extractYear(item.year) ??
        _extractYear('${item.title} ${item.album} ${item.edition}');
    final targetAltTitles = _extractAlternateSegments(item.title);

    if (targetTitle.isEmpty && targetAlbum.isEmpty && targetArtist.isEmpty) {
      return _missing(item);
    }

    final rawCandidates = <_ScoredCandidate>[];

    for (final track in library) {
      final eval = _scoreTrack(
        item: item,
        track: track,
        targetTitle: targetTitle,
        targetAlbum: targetAlbum,
        targetArtist: targetArtist,
        targetEditions: targetEditions,
        targetYear: targetYear,
        targetAltTitles: targetAltTitles,
      );
      if (eval != null) {
        rawCandidates.add(eval);
      }
    }

    if (rawCandidates.isEmpty) {
      return _missing(item);
    }

    // Group candidates that represent tracks of the exact same album/edition
    // so an owned multi-track album is not misclassified as ambiguous.
    final grouped = _deduplicateCandidates(rawCandidates, item.kind);
    grouped.sort((a, b) => b.confidence.compareTo(a.confidence));

    final best = grouped.first;
    final strongCompetitors = grouped
        .skip(1)
        .where((c) => c.confidence >= 0.55)
        .toList(growable: false);

    final candidateModels = grouped
        .take(5)
        .map(
          (c) => CollectorWishlistMatchCandidate(
            localPath: c.track.sourcePath,
            title: c.track.rawTitle,
            artist: c.track.rawArtist,
            album: c.track.rawAlbum,
            year: c.track.year ?? '',
            edition: c.track.editions.join(', '),
            confidence: double.parse(c.confidence.toStringAsFixed(2)),
            reason: c.reason,
          ),
        )
        .toList(growable: false);

    // Multiple distinct local candidates -> always ask user to confirm.
    if (strongCompetitors.isNotEmpty) {
      return item.copyWith(
        clearMatchedLocalPath: true,
        matchStatus: CollectorWishlistMatchStatus.needsReview,
        matchConfidence: double.parse(
          (best.confidence * 0.9).clamp(0.0, 0.89).toStringAsFixed(2),
        ),
        matchReason: '发现 ${grouped.length} 个候选版本/条目，请人工确认',
        matchCandidates: candidateModels,
      );
    }

    if (best.allowOwned && best.confidence >= 0.90) {
      return item.copyWith(
        matchedLocalPath: best.track.sourcePath,
        matchStatus: CollectorWishlistMatchStatus.owned,
        matchConfidence: double.parse(best.confidence.toStringAsFixed(2)),
        matchReason: best.reason,
        matchCandidates: candidateModels,
      );
    }

    return item.copyWith(
      clearMatchedLocalPath: true,
      matchStatus: CollectorWishlistMatchStatus.needsReview,
      matchConfidence: double.parse(best.confidence.toStringAsFixed(2)),
      matchReason: best.reason,
      matchCandidates: candidateModels,
    );
  }

  static CollectorWishlistItem _missing(CollectorWishlistItem item) {
    return item.copyWith(
      clearMatchedLocalPath: true,
      matchStatus: CollectorWishlistMatchStatus.missing,
      clearMatchConfidence: true,
      clearMatchReason: true,
      matchCandidates: const <CollectorWishlistMatchCandidate>[],
    );
  }

  static _ScoredCandidate? _scoreTrack({
    required CollectorWishlistItem item,
    required _IndexedTrack track,
    required String targetTitle,
    required String targetAlbum,
    required String targetArtist,
    required Set<String> targetEditions,
    required String? targetYear,
    required Set<String> targetAltTitles,
  }) {
    // Artist-only wishlist item.
    if (item.kind == CollectorWishlistItemKind.artist &&
        targetTitle.isEmpty &&
        targetAlbum.isEmpty &&
        targetArtist.isNotEmpty) {
      final artistMatch = _matchArtist(targetArtist, track);
      if (artistMatch.kind == _ArtistMatchKind.none) return null;
      return _ScoredCandidate(
        track: track,
        confidence: artistMatch.kind == _ArtistMatchKind.exact ? 0.92 : 0.72,
        allowOwned: artistMatch.kind == _ArtistMatchKind.exact,
        reason: artistMatch.kind == _ArtistMatchKind.exact
            ? '艺人精确匹配'
            : '艺人候选匹配（${artistMatch.reason}）',
        groupKey: 'artist:${track.artist}',
      );
    }

    // 1. Evaluate artist match first to eliminate same-title different-artist.
    final artistMatch = _matchArtist(targetArtist, track);
    if (targetArtist.isNotEmpty && artistMatch.kind == _ArtistMatchKind.none) {
      // Check if path mentions target artist while embedded metadata disagrees.
      final pathHasArtist = _containsTokenPhrase(
        track.pathNormalized,
        targetArtist,
      );
      final pathHasTitle =
          targetTitle.isNotEmpty &&
          _containsTokenPhrase(track.pathStem, targetTitle);
      if (pathHasArtist && pathHasTitle && track.hasEmbeddedArtist) {
        return _ScoredCandidate(
          track: track,
          confidence: 0.48,
          allowOwned: false,
          reason: '路径与内嵌元数据艺人不一致（内嵌：${track.rawArtist}）',
          groupKey: track.sourcePath,
        );
      }
      return null;
    }

    // 2. Evaluate title / album match against embedded metadata first.
    final exactEmbeddedTitle =
        targetTitle.isNotEmpty &&
        track.hasEmbeddedTitle &&
        track.title == targetTitle;
    final exactEmbeddedAlbum =
        (targetAlbum.isNotEmpty &&
            track.hasEmbeddedAlbum &&
            track.album == targetAlbum) ||
        (targetTitle.isNotEmpty &&
            item.kind != CollectorWishlistItemKind.track &&
            track.hasEmbeddedAlbum &&
            track.album == targetTitle);
    final exactFallbackTitle =
        !track.hasEmbeddedTitle &&
        targetTitle.isNotEmpty &&
        (track.title == targetTitle || track.pathTitle == targetTitle);

    final altLanguageHit =
        !exactEmbeddedTitle &&
        !exactEmbeddedAlbum &&
        !exactFallbackTitle &&
        _matchesAlternateSegment(
          targetAltTitles,
          track.altTitleSegments,
          track.title,
          track.album,
        );

    final pathOnlyTitleHit =
        !exactEmbeddedTitle &&
        !exactEmbeddedAlbum &&
        !exactFallbackTitle &&
        !altLanguageHit &&
        targetTitle.isNotEmpty &&
        (track.pathTitle == targetTitle ||
            (targetTitle.length >= 4 &&
                _containsTokenPhrase(track.pathStem, targetTitle)));

    if (!exactEmbeddedTitle &&
        !exactEmbeddedAlbum &&
        !exactFallbackTitle &&
        !altLanguageHit &&
        !pathOnlyTitleHit) {
      return null;
    }

    // Detect path-vs-embedded-metadata conflict.
    if (pathOnlyTitleHit && track.hasEmbeddedTitle) {
      return _ScoredCandidate(
        track: track,
        confidence: 0.50,
        allowOwned: false,
        reason: '文件路径与内嵌标题不一致（内嵌：${track.rawTitle}）',
        groupKey: track.sourcePath,
      );
    }

    // For album-only requests, require album match (not merely an unrelated track).
    if (item.kind == CollectorWishlistItemKind.album &&
        !exactEmbeddedAlbum &&
        !exactFallbackTitle &&
        !altLanguageHit) {
      return _ScoredCandidate(
        track: track,
        confidence: 0.65,
        allowOwned: false,
        reason: '仅匹配到单曲标题，未确认整张专辑归属',
        groupKey: track.sourcePath,
      );
    }

    // 3. Check edition & year compatibility.
    final editionCheck = _checkEditionCompatibility(
      targetEditions: targetEditions,
      trackEditions: track.editions,
      exactCleanAlbumMatch:
          exactEmbeddedAlbum &&
          track.albumEditions.isEmpty &&
          targetEditions.isEmpty,
    );

    final yearConflict =
        targetYear != null && track.year != null && targetYear != track.year;

    // 4. Compute confidence and owned eligibility.
    var confidence = 0.96;
    var allowOwned = true;
    final reasons = <String>[];

    if (exactEmbeddedTitle || exactEmbeddedAlbum) {
      reasons.add(exactEmbeddedAlbum ? '艺人+专辑精确匹配' : '艺人+曲名精确匹配');
    } else if (exactFallbackTitle) {
      confidence = 0.92;
      reasons.add('文件名精确匹配');
    } else if (altLanguageHit) {
      confidence = 0.78;
      allowOwned = false;
      reasons.add('多语言/副标题候选匹配');
    } else {
      confidence = 0.62;
      allowOwned = false;
      reasons.add('路径模糊候选匹配');
    }

    if (targetArtist.isEmpty) {
      confidence = confidence.clamp(0.0, 0.72);
      allowOwned = false;
      reasons.add('清单未指定艺人，需人工确认');
    } else if (artistMatch.kind == _ArtistMatchKind.abbreviation) {
      confidence = confidence.clamp(0.0, 0.82);
      allowOwned = false;
      reasons.add('艺人名称缩写匹配（${artistMatch.reason}）');
    } else if (artistMatch.kind == _ArtistMatchKind.pathOnly) {
      confidence = confidence.clamp(0.0, 0.74);
      allowOwned = false;
      reasons.add('艺人仅在路径中出现，内嵌标签缺失');
    }

    if (editionCheck.conflict) {
      confidence = confidence.clamp(0.0, 0.74);
      allowOwned = false;
      reasons.add(editionCheck.reason);
    }

    if (yearConflict) {
      confidence = confidence.clamp(0.0, 0.70);
      allowOwned = false;
      reasons.add('发行年份不一致（清单 $targetYear vs 本地 ${track.year}）');
    }

    final groupKey = exactEmbeddedAlbum
        ? 'album:${track.artist}::${track.album}::${track.year ?? ''}::${track.editions.join(',')}'
        : 'track:${track.artist}::${track.title}::${track.year ?? ''}::${track.editions.join(',')}';

    return _ScoredCandidate(
      track: track,
      confidence: confidence,
      allowOwned: allowOwned,
      reason: reasons.join('；'),
      groupKey: groupKey,
    );
  }

  static List<_ScoredCandidate> _deduplicateCandidates(
    List<_ScoredCandidate> candidates,
    CollectorWishlistItemKind kind,
  ) {
    final byGroup = <String, _ScoredCandidate>{};
    for (final c in candidates) {
      final existing = byGroup[c.groupKey];
      if (existing == null || c.confidence > existing.confidence) {
        byGroup[c.groupKey] = c;
      }
    }
    return byGroup.values.toList(growable: true);
  }

  static _ArtistMatch _matchArtist(String targetArtist, _IndexedTrack track) {
    if (targetArtist.isEmpty) {
      return const _ArtistMatch(_ArtistMatchKind.unspecified, '');
    }

    final candidateArtist = track.hasEmbeddedArtist
        ? track.artist
        : track.pathArtist;

    if (candidateArtist.isNotEmpty) {
      if (candidateArtist == targetArtist) {
        return const _ArtistMatch(_ArtistMatchKind.exact, '精确');
      }
      if (_isArtistAbbreviationMatch(targetArtist, candidateArtist)) {
        return _ArtistMatch(
          _ArtistMatchKind.abbreviation,
          '$targetArtist ≈ $candidateArtist',
        );
      }
      // If embedded artist is explicitly present and does NOT match, reject!
      if (track.hasEmbeddedArtist) {
        return const _ArtistMatch(_ArtistMatchKind.none, '');
      }
    }

    // Fallback: only when embedded artist is absent, check path tokens.
    if (!track.hasEmbeddedArtist &&
        _containsTokenPhrase(track.pathNormalized, targetArtist)) {
      return const _ArtistMatch(_ArtistMatchKind.pathOnly, '路径命中');
    }

    return const _ArtistMatch(_ArtistMatchKind.none, '');
  }

  /// Checks whether one artist string is a plausible abbreviation or acronym of
  /// the other (e.g., `b eno` <-> `brian eno`, `gybe` <-> `godspeed you black emperor`).
  static bool _isArtistAbbreviationMatch(String a, String b) {
    final tokensA = a.split(' ').where((t) => t.isNotEmpty).toList();
    final tokensB = b.split(' ').where((t) => t.isNotEmpty).toList();
    if (tokensA.isEmpty || tokensB.isEmpty) return false;

    // Initial + surname match: "b eno" vs "brian eno"
    if (tokensA.length == tokensB.length && tokensA.length >= 2) {
      var allMatch = true;
      var hasAbbrev = false;
      for (var i = 0; i < tokensA.length; i++) {
        final ta = tokensA[i];
        final tb = tokensB[i];
        if (ta == tb) continue;
        if (ta.length == 1 && tb.startsWith(ta)) {
          hasAbbrev = true;
          continue;
        }
        if (tb.length == 1 && ta.startsWith(tb)) {
          hasAbbrev = true;
          continue;
        }
        allMatch = false;
        break;
      }
      if (allMatch && hasAbbrev) return true;
    }

    // Acronym match: "gybe" vs "godspeed you black emperor"
    if (tokensA.length == 1 && tokensB.length >= 2) {
      final acronym = tokensB.map((t) => t[0]).join();
      if (tokensA.first == acronym && acronym.length >= 3) return true;
    }
    if (tokensB.length == 1 && tokensA.length >= 2) {
      final acronym = tokensA.map((t) => t[0]).join();
      if (tokensB.first == acronym && acronym.length >= 3) return true;
    }

    return false;
  }

  static _EditionCheck _checkEditionCompatibility({
    required Set<String> targetEditions,
    required Set<String> trackEditions,
    required bool exactCleanAlbumMatch,
  }) {
    final targetSubstantive = targetEditions.intersection(_substantiveEditions);
    final trackSubstantive = trackEditions.intersection(_substantiveEditions);

    if (targetSubstantive.length != trackSubstantive.length ||
        !targetSubstantive.containsAll(trackSubstantive)) {
      if (targetSubstantive.contains('live') ||
          trackSubstantive.contains('live')) {
        return const _EditionCheck(true, '版本差异：现场版与录音室版');
      }
      if (targetSubstantive.contains('demo') ||
          trackSubstantive.contains('demo')) {
        return const _EditionCheck(true, '版本差异：Demo 与正式版');
      }
      if (targetSubstantive.contains('compilation') ||
          trackSubstantive.contains('compilation')) {
        return const _EditionCheck(true, '版本差异：合辑与原版专辑');
      }
      return const _EditionCheck(true, '录音版本存在差异');
    }

    // Non-substantive editions (remaster/deluxe):
    // If wishlist explicitly specifies remaster/deluxe, require it on local track.
    if (targetEditions.isNotEmpty &&
        !trackEditions.containsAll(targetEditions)) {
      return const _EditionCheck(true, '发行版本不一致（如重制版/豪华版）');
    }
    // If local track is a remaster/deluxe while wishlist did not ask for it,
    // allow exact clean album matches (e.g. album="Machine Gun", track="Machine Gun (Remastered)")
    // while flagging pure track-only mismatches as needsReview.
    if (targetEditions.isEmpty &&
        trackEditions.isNotEmpty &&
        !exactCleanAlbumMatch) {
      return const _EditionCheck(true, '本地为重制/扩展版本，请确认是否为同一版本');
    }

    return const _EditionCheck(false, '');
  }

  static bool _matchesAlternateSegment(
    Set<String> targetAlts,
    Set<String> trackAlts,
    String trackTitle,
    String trackAlbum,
  ) {
    if (targetAlts.isEmpty && trackAlts.isEmpty) return false;
    final trackPool = <String>{
      ...trackAlts,
      if (trackTitle.isNotEmpty) trackTitle,
      if (trackAlbum.isNotEmpty) trackAlbum,
    };
    for (final seg in targetAlts) {
      if (seg.length >= 2 && trackPool.contains(seg)) {
        return true;
      }
    }
    return false;
  }

  static Set<String> _extractAlternateSegments(String raw) {
    final result = <String>{};
    // Split bilingual slash titles like "風の谷のナウシカ / Nausicaa"
    for (final part in raw.split(RegExp(r'\s*[/|／]\s*'))) {
      final norm = normalizeText(part);
      if (norm.isNotEmpty) result.add(norm);
    }
    // Extract non-edition parenthetical translations like "夜曲 (Nocturne)"
    for (final m in RegExp(
      r'[\(\[（【]([^)\]）】]{2,60})[\)\]）】]',
    ).allMatches(raw)) {
      final inner = m.group(1) ?? '';
      if (extractEditions(inner).isEmpty && _extractYear(inner) == null) {
        final norm = normalizeText(inner);
        if (norm.isNotEmpty) result.add(norm);
      }
    }
    return result;
  }

  static bool _containsTokenPhrase(String haystack, String needle) {
    if (haystack.isEmpty || needle.isEmpty) return false;
    if (haystack == needle) return true;
    return ' $haystack '.contains(' $needle ');
  }

  /// Extracts canonical edition/version tags (`live`, `remaster`, `demo`,
  /// `compilation`, `acoustic`, `remix`, `instrumental`, `deluxe`).
  static Set<String> extractEditions(String raw) {
    final lowered = _foldDiacritics(_foldFullwidth(raw)).toLowerCase();
    final found = <String>{};
    for (final entry in _editionKeywords.entries) {
      for (final kw in entry.value) {
        final isAscii = RegExp(r'^[a-z0-9 ]+$').hasMatch(kw);
        final matched = isAscii
            ? RegExp(
                '(^|[^a-z0-9])${RegExp.escape(kw)}([^a-z0-9]|\$)',
              ).hasMatch(lowered)
            : lowered.contains(kw);
        if (matched) {
          found.add(entry.key);
          break;
        }
      }
    }
    return found;
  }

  static String? _extractYear(String raw) {
    final match = RegExp(r'\b(19\d{2}|20\d{2})\b').firstMatch(raw);
    return match?.group(1);
  }

  /// Normalizes strings for resilient matching across Japanese, Chinese,
  /// accented Latin, fullwidth characters, and parenthetical edition/year tags.
  static String normalizeText(String raw) {
    var s = _foldFullwidth(raw).trim().toLowerCase();
    s = _foldDiacritics(s);
    // Strip parenthetical edition/format/year tags while keeping core title.
    s = s.replaceAll(RegExp(r'[\(\[（【][^)\]）】]{1,48}[\)\]）】]'), ' ');
    // Strip punctuation while preserving CJK, Hiragana/Katakana, and alphanumerics.
    s = s.replaceAll(RegExp(r'''[^\p{L}\p{N}]+''', unicode: true), ' ');
    return s.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String _foldFullwidth(String input) {
    final buf = StringBuffer();
    for (final codeUnit in input.codeUnits) {
      if (codeUnit == 0x3000) {
        buf.writeCharCode(0x20);
      } else if (codeUnit >= 0xFF01 && codeUnit <= 0xFF5E) {
        buf.writeCharCode(codeUnit - 0xFEE0);
      } else {
        buf.writeCharCode(codeUnit);
      }
    }
    return buf.toString();
  }

  static String _foldDiacritics(String input) {
    final buf = StringBuffer();
    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      buf.write(_diacriticMap[ch] ?? ch);
    }
    return buf.toString();
  }
}

enum _ArtistMatchKind { exact, abbreviation, pathOnly, unspecified, none }

class _ArtistMatch {
  final _ArtistMatchKind kind;
  final String reason;

  const _ArtistMatch(this.kind, this.reason);
}

class _EditionCheck {
  final bool conflict;
  final String reason;

  const _EditionCheck(this.conflict, this.reason);
}

class _ScoredCandidate {
  final _IndexedTrack track;
  final double confidence;
  final bool allowOwned;
  final String reason;
  final String groupKey;

  const _ScoredCandidate({
    required this.track,
    required this.confidence,
    required this.allowOwned,
    required this.reason,
    required this.groupKey,
  });
}

class _IndexedTrack {
  final String sourcePath;
  final String rawTitle;
  final String rawArtist;
  final String rawAlbum;
  final bool hasEmbeddedTitle;
  final bool hasEmbeddedArtist;
  final bool hasEmbeddedAlbum;
  final String title;
  final String artist;
  final String album;
  final String pathArtist;
  final String pathTitle;
  final String pathStem;
  final String pathNormalized;
  final String? year;
  final Set<String> editions;
  final Set<String> albumEditions;
  final Set<String> altTitleSegments;

  const _IndexedTrack({
    required this.sourcePath,
    required this.rawTitle,
    required this.rawArtist,
    required this.rawAlbum,
    required this.hasEmbeddedTitle,
    required this.hasEmbeddedArtist,
    required this.hasEmbeddedAlbum,
    required this.title,
    required this.artist,
    required this.album,
    required this.pathArtist,
    required this.pathTitle,
    required this.pathStem,
    required this.pathNormalized,
    required this.year,
    required this.editions,
    required this.albumEditions,
    required this.altTitleSegments,
  });

  factory _IndexedTrack.fromEntry(LocalMediaLibraryEntry entry) {
    final normalizedPath = entry.sourcePath.replaceAll('\\', '/');
    final fileName = normalizedPath.split('/').last;
    final dot = fileName.lastIndexOf('.');
    final stem = dot > 0 ? fileName.substring(0, dot) : fileName;

    var pathArtistRaw = '';
    var pathTitleRaw = stem;
    final dashIdx = stem.indexOf(' - ');
    if (dashIdx > 0 && dashIdx + 3 < stem.length) {
      pathArtistRaw = stem.substring(0, dashIdx).trim();
      pathTitleRaw = stem.substring(dashIdx + 3).trim();
    }

    final embTitle = (entry.embeddedTitle ?? '').trim();
    final embArtist = (entry.embeddedArtist ?? '').trim();
    final embAlbum = (entry.embeddedAlbum ?? '').trim();
    final rawTitle = embTitle.isNotEmpty ? embTitle : pathTitleRaw;
    final rawArtist = embArtist.isNotEmpty ? embArtist : pathArtistRaw;

    final year =
        entry.embeddedYear?.toString() ??
        CollectorWishlistMatcher._extractYear(
          '$embTitle $embAlbum $normalizedPath',
        );
    final editions = CollectorWishlistMatcher.extractEditions(
      '$rawTitle $embAlbum ${embTitle.isEmpty ? stem : ''}',
    );
    final albumEditions = CollectorWishlistMatcher.extractEditions(embAlbum);

    return _IndexedTrack(
      sourcePath: entry.sourcePath,
      rawTitle: rawTitle,
      rawArtist: rawArtist,
      rawAlbum: embAlbum,
      hasEmbeddedTitle: embTitle.isNotEmpty,
      hasEmbeddedArtist: embArtist.isNotEmpty,
      hasEmbeddedAlbum: embAlbum.isNotEmpty,
      title: CollectorWishlistMatcher.normalizeText(rawTitle),
      artist: CollectorWishlistMatcher.normalizeText(rawArtist),
      album: CollectorWishlistMatcher.normalizeText(embAlbum),
      pathArtist: CollectorWishlistMatcher.normalizeText(pathArtistRaw),
      pathTitle: CollectorWishlistMatcher.normalizeText(pathTitleRaw),
      pathStem: CollectorWishlistMatcher.normalizeText(stem),
      pathNormalized: CollectorWishlistMatcher.normalizeText(normalizedPath),
      year: year,
      editions: editions,
      albumEditions: albumEditions,
      altTitleSegments: CollectorWishlistMatcher._extractAlternateSegments(
        rawTitle,
      ),
    );
  }
}
