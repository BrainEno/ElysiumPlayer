import '../models/open_audio_models.dart';

/// Cross-script and underground/niche artist alias expander tailored for
/// Japanese underground, No Wave, Krautrock, Post-Punk, Free Improvisation,
/// and independent tape-label catalogs where playlists and open archives often
/// spell the same artist in Kanji, Kana, Romaji, or English.
class NicheMusicQueryExpander {
  /// Bidirectional alias groups (all entries in a group are treated as
  /// equivalent artist identities).
  static const List<List<String>> defaultAliasGroups = <List<String>>[
    ['非常階段', 'hijokaidan'],
    [
      '裸のラリーズ',
      'les rallizes dénudés',
      'les rallizes denudes',
      'hadaka no rallizes',
    ],
    ['村八分', 'murahachibu'],
    ['浅川マキ', 'maki asakawa', 'asakawa maki'],
    ['戸川純', 'jun togawa', 'togawa jun'],
    ['灰野敬二', 'keiji haino', 'haino keiji'],
    ['不失者', 'fushitsusha'],
    ['大友良英', 'otomo yoshihide', 'yoshihide otomo'],
    ['高柳昌行', 'masayuki takayanagi', 'takayanagi masayuki'],
    ['阿部薫', 'kaoru abe', 'abe kaoru'],
    ['倉橋ヨエコ', 'yoeko kurahashi', 'kurahashi yoeko'],
    ['椎名林檎', 'sheena ringo', 'ringo sheena', 'shiina ringo'],
    ['柴田聡子', 'satoko shibata', 'shibata satoko'],
    ['ゆらゆら帝国', 'yura yura teikoku'],
    ['頭脳警察', 'zuno keisatsu'],
    ['光束夜', 'kousokuya'],
    ['南條麻人', 'asahito nanjo', 'nanjo asahito'],
    ['工藤冬里', 'tori kudo', 'maher shalal hash baz'],
    ['じゃがたら', 'jagatara'],
    ['フィッシュマンズ', 'fishmans'],
    ['ナンバーガール', 'number girl'],
    ['ピチカート・ファイヴ', 'pizzicato five'],
    ['プラスチックス', 'plastics'],
    ['坂本龍一', 'ryuichi sakamoto', 'sakamoto ryuichi'],
    ['ボアダムス', 'boredoms'],
    ['public image ltd', 'pil', 'public image limited'],
    ['sun city girls', 'scg'],
    ['neu!', 'neu'],
    ['amon düül ii', 'amon duul ii', 'amon duul 2'],
  ];

  final Map<String, Set<String>> _aliasIndex;

  NicheMusicQueryExpander({
    List<List<String>> extraAliasGroups = const <List<String>>[],
  }) : _aliasIndex = _buildIndex([...defaultAliasGroups, ...extraAliasGroups]);

  static Map<String, Set<String>> _buildIndex(List<List<String>> groups) {
    final index = <String, Set<String>>{};
    for (final group in groups) {
      final norms = group
          .map(normalizeToken)
          .where((s) => s.isNotEmpty)
          .toSet();
      for (final key in norms) {
        index.putIfAbsent(key, () => <String>{}).addAll(group);
      }
    }
    return index;
  }

  /// Returns all known aliases for [artist] (always starting with [artist]
  /// itself when non-empty).
  List<String> aliasesFor(String? artist) {
    final trimmed = artist?.trim() ?? '';
    if (trimmed.isEmpty) return const <String>[];
    final key = normalizeToken(trimmed);
    final result = <String>[trimmed];
    final seen = <String>{key};
    final matches = _aliasIndex[key];
    if (matches != null) {
      for (final alias in matches) {
        final aliasKey = normalizeToken(alias);
        if (seen.add(aliasKey)) {
          result.add(alias);
        }
      }
    }
    return result;
  }

  /// Strips trailing edition/year/label parentheticals such as `(1973, Live)`
  /// or `[PSF Records Remaster]` for broader fallback searches.
  static String stripEditionAnnotations(String text) {
    return text
        .replaceAll(RegExp(r'\s*[\(\[（【][^\)\]）】]*[\)\]）】]\s*'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Generates ordered multi-stage fallback queries for a niche track:
  /// 1. Exact `artist + title`
  /// 2. Cross-script artist aliases (`alias + title`, e.g. `Hijokaidan` for `非常階段`)
  /// 3. Stripped-edition fallback when title contains `(Live ...)` / `[Remaster]`
  List<MusicResourceSearchQuery> expandQueries({
    required String title,
    String? artist,
    String? album,
    Set<String> providerIds = const <String>{},
    int pageSize = 12,
  }) {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) return const <MusicResourceSearchQuery>[];
    final strippedTitle = stripEditionAnnotations(cleanTitle);
    final artistAliases = aliasesFor(artist);

    final queries = <MusicResourceSearchQuery>[];
    final seen = <String>{};

    void addQuery(String keyword, {String? qArtist, String? qTrack}) {
      final sig =
          '${normalizeToken(keyword)}|${normalizeToken(qArtist ?? '')}|${normalizeToken(qTrack ?? '')}';
      if (!seen.add(sig)) return;
      queries.add(
        MusicResourceSearchQuery(
          keyword: keyword,
          artist: qArtist,
          album: album,
          track: qTrack,
          preset: OpenAudioPreset.all,
          providerIds: providerIds,
          page: 1,
          pageSize: pageSize,
        ),
      );
    }

    if (artistAliases.isEmpty) {
      addQuery(cleanTitle, qTrack: cleanTitle);
      if (strippedTitle.isNotEmpty && strippedTitle != cleanTitle) {
        addQuery(strippedTitle, qTrack: strippedTitle);
      }
      return queries;
    }

    // Primary + cross-script alias queries (cap at 3 aliases to avoid 429).
    for (final alias in artistAliases.take(3)) {
      addQuery('$alias $cleanTitle', qArtist: alias, qTrack: cleanTitle);
    }
    if (strippedTitle.isNotEmpty && strippedTitle != cleanTitle) {
      final primaryAlias = artistAliases.first;
      addQuery(
        '$primaryAlias $strippedTitle',
        qArtist: primaryAlias,
        qTrack: strippedTitle,
      );
    }
    return queries;
  }

  /// Strict artist matcher with short-name word-boundary guard.
  ///
  /// Prevents short band names like `Can`, `Wire`, `Phew`, `Neu!`, `Faust`
  /// from false-matching unrelated podcasts or descriptions containing common
  /// English words.
  bool artistsMatch(String? expectedArtist, String? candidateArtist) {
    final exp = expectedArtist?.trim() ?? '';
    final cand = candidateArtist?.trim() ?? '';
    if (exp.isEmpty || cand.isEmpty) return false;

    final candNorm = normalizeToken(cand);
    if (candNorm.isEmpty) return false;
    final candWords = _tokenizeWords(cand);

    for (final alias in aliasesFor(exp)) {
      final aliasNorm = normalizeToken(alias);
      if (aliasNorm.isEmpty) continue;
      if (aliasNorm == candNorm) return true;

      // Short Latin names (<= 5 chars, e.g. Can, Wire, Phew, Neu!, Faust)
      // require exact whole-token equality rather than loose substring match.
      final isShortLatin =
          aliasNorm.length <= 5 && RegExp(r'^[a-z0-9]+$').hasMatch(aliasNorm);
      if (isShortLatin) {
        if (candWords.contains(aliasNorm)) return true;
      } else if (candNorm.contains(aliasNorm) || aliasNorm.contains(candNorm)) {
        return true;
      }
    }
    return false;
  }

  static Set<String> _tokenizeWords(String input) {
    return RegExp(r'[a-z0-9]+|[\u3040-\u30FF\u3400-\u9FFF]+')
        .allMatches(foldLatin(input.toLowerCase()))
        .map((m) => m.group(0)!)
        .toSet();
  }

  static String normalizeToken(String input) {
    return foldLatin(
      input.toLowerCase(),
    ).replaceAll(RegExp(r'[\s\p{P}\p{S}]+', unicode: true), '');
  }

  static String foldLatin(String input) {
    const map = <String, String>{
      'á': 'a',
      'à': 'a',
      'â': 'a',
      'ä': 'a',
      'ã': 'a',
      'ā': 'a',
      'é': 'e',
      'è': 'e',
      'ê': 'e',
      'ë': 'e',
      'ē': 'e',
      'í': 'i',
      'ì': 'i',
      'î': 'i',
      'ï': 'i',
      'ó': 'o',
      'ò': 'o',
      'ô': 'o',
      'ö': 'o',
      'õ': 'o',
      'ú': 'u',
      'ù': 'u',
      'û': 'u',
      'ü': 'u',
      'ñ': 'n',
      'ç': 'c',
    };
    final buf = StringBuffer();
    for (final rune in input.runes) {
      final ch = String.fromCharCode(rune);
      buf.write(map[ch] ?? ch);
    }
    return buf.toString();
  }
}
