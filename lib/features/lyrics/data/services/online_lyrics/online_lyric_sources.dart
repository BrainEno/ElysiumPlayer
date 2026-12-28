import 'dart:convert';

import '../../../domain/online/online_lyric_candidate.dart';
import '../../../domain/online/online_lyric_query.dart';
import 'online_lyric_endpoints.dart';
import 'online_lyric_http.dart';

/// LRCLIB: an open, crowd-sourced database of synced lyrics.
class LrclibLyricSource implements OnlineLyricSource {
  final OnlineLyricHttpGet get;
  final int maxCandidates;

  const LrclibLyricSource({required this.get, this.maxCandidates = 5});

  @override
  OnlineLyricSourceKind get kind => OnlineLyricSourceKind.lrclib;

  @override
  Future<List<OnlineLyricCandidate>> search(OnlineLyricQuery query) async {
    final exactCandidates = <OnlineLyricCandidate>[];
    if (query.artist.isNotEmpty &&
        query.duration != null &&
        query.duration!.inSeconds > 0) {
      try {
        final exactBody = await get(OnlineLyricEndpoints.lrclibGet(query));
        final exact = _parseSingle(exactBody);
        if (exact != null) {
          exactCandidates.add(exact);
        }
      } on Object {
        // `/api/get` returns 404 when outside the ±2 s duration window; fall
        // through cleanly to `/api/search`.
      }
    }

    var found = _parse(await get(OnlineLyricEndpoints.lrclibSearch(query)));
    if (found.isEmpty && query.artist.isNotEmpty) {
      // The artist on the project may be spelt differently; try free text.
      found = _parse(
        await get(OnlineLyricEndpoints.lrclibSearch(query, freeText: true)),
      );
    }

    if (exactCandidates.isEmpty) {
      return found.take(maxCandidates).toList(growable: false);
    }
    final seen = <String>{for (final item in exactCandidates) item.sourceId};
    final merged = <OnlineLyricCandidate>[
      ...exactCandidates,
      for (final item in found)
        if (seen.add(item.sourceId)) item,
    ];
    return merged.take(maxCandidates).toList(growable: false);
  }

  OnlineLyricCandidate? _parseSingle(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    return _parseItem(decoded, fallbackId: 'exact');
  }

  List<OnlineLyricCandidate> _parse(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! List) return const [];
    final candidates = <OnlineLyricCandidate>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      final candidate = _parseItem(item, fallbackId: '${candidates.length}');
      if (candidate != null) candidates.add(candidate);
    }
    return candidates;
  }

  OnlineLyricCandidate? _parseItem(Map item, {required String fallbackId}) {
    if (item['instrumental'] == true) return null;
    final synced = _string(item['syncedLyrics']);
    final plain = _string(item['plainLyrics']);
    final text = synced.trim().isNotEmpty ? synced : plain;
    if (text.trim().isEmpty) return null;
    final seconds = item['duration'];
    return OnlineLyricCandidate(
      source: kind,
      sourceId: '${item['id'] ?? fallbackId}',
      title: _string(item['trackName'] ?? item['name']),
      artist: _string(item['artistName']),
      duration: seconds is num
          ? Duration(milliseconds: (seconds * 1000).round())
          : null,
      lyricText: text,
    );
  }
}

/// NetEase Cloud Music: the widest coverage of Chinese-language songs.
class NeteaseLyricSource implements OnlineLyricSource {
  final OnlineLyricHttpGet get;
  final int maxCandidates;

  /// When true, also attempts a direct ID lookup against `amll-ttml-db` for
  /// curated word-level TTML (silently ignored on 404/network error).
  final bool fetchAmllTtml;

  const NeteaseLyricSource({
    required this.get,
    this.maxCandidates = 3,
    this.fetchAmllTtml = false,
  });

  @override
  OnlineLyricSourceKind get kind => OnlineLyricSourceKind.netease;

  static const Map<String, String> _headers = {
    'Referer': OnlineLyricEndpoints.neteaseReferer,
    'User-Agent': OnlineLyricEndpoints.browserUserAgent,
  };

  @override
  Future<List<OnlineLyricCandidate>> search(OnlineLyricQuery query) async {
    final body = await get(
      OnlineLyricEndpoints.neteaseSearch(query.keywords),
      headers: _headers,
    );
    final songs = parseSongs(body).take(maxCandidates).toList();
    final bundles = await Future.wait([
      for (final song in songs)
        get(OnlineLyricEndpoints.neteaseLyric(song.id), headers: _headers).then(
          parseLyricBundle,
          onError: (Object _) =>
              (lyric: '', translation: null, romanization: null),
        ),
    ]);
    final ttmls = fetchAmllTtml
        ? await Future.wait<String?>([
            for (final song in songs)
              get(OnlineLyricEndpoints.amllTtmlByNeteaseId(song.id)).then(
                (text) => text.contains('<tt') ? text : null,
                onError: (Object _) => null,
              ),
          ])
        : List<String?>.filled(songs.length, null);
    return [
      for (var index = 0; index < songs.length; index++)
        if (bundles[index].lyric.trim().isNotEmpty)
          OnlineLyricCandidate(
            source: kind,
            sourceId: songs[index].id,
            title: songs[index].title,
            artist: songs[index].artist,
            duration: songs[index].duration,
            lyricText: bundles[index].lyric,
            translationLyricText: bundles[index].translation,
            romanizationLyricText: bundles[index].romanization,
            ttmlLyricText: ttmls[index],
          ),
    ];
  }

  /// Songs from a `cloudsearch` response. Covers and re-uploads point to
  /// the original recording, whose lyric is usually the maintained one.
  static List<({String id, String title, String artist, Duration? duration})>
  parseSongs(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return const [];
    final result = decoded['result'];
    if (result is! Map) return const [];
    final songs = result['songs'];
    if (songs is! List) return const [];
    final seen = <String>{};
    final parsed =
        <({String id, String title, String artist, Duration? duration})>[];
    for (final song in songs) {
      if (song is! Map) continue;
      final origin = song['originSongSimpleData'];
      final originId = origin is Map ? origin['songId'] : null;
      final id = '${originId ?? song['id'] ?? ''}';
      if (id.isEmpty || !seen.add(id)) continue;
      final artists = origin is Map ? origin['artists'] : song['ar'];
      final milliseconds = song['dt'];
      parsed.add((
        id: id,
        title: _string(origin is Map ? origin['name'] : song['name']),
        artist: _artistNames(artists),
        duration: milliseconds is num
            ? Duration(milliseconds: milliseconds.round())
            : null,
      ));
    }
    return parsed;
  }

  /// The LRC of a `song/lyric` response; empty when the song has none.
  static String parseLyric(String body) => parseLyricBundle(body).lyric;

  /// Extracts original (`lrc`), translated (`tlyric`) and romanized (`romalrc`)
  /// tracks from a NetEase `song/lyric` response.
  static ({String lyric, String? translation, String? romanization})
  parseLyricBundle(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map) {
      return (lyric: '', translation: null, romanization: null);
    }
    if (decoded['nolyric'] == true || decoded['uncollected'] == true) {
      return (lyric: '', translation: null, romanization: null);
    }
    final lrc = decoded['lrc'];
    final lyric = lrc is Map ? _string(lrc['lyric']) : '';
    final tlyric = decoded['tlyric'];
    final rawTranslation = tlyric is Map ? _string(tlyric['lyric']).trim() : '';
    final romalrc = decoded['romalrc'];
    final rawRomanization = romalrc is Map
        ? _string(romalrc['lyric']).trim()
        : '';
    return (
      lyric: lyric,
      translation: rawTranslation.isEmpty ? null : rawTranslation,
      romanization: rawRomanization.isEmpty ? null : rawRomanization,
    );
  }

  static String _artistNames(Object? artists) {
    if (artists is! List) return '';
    return [
      for (final artist in artists)
        if (artist is Map && _string(artist['name']).isNotEmpty)
          _string(artist['name']),
    ].join('/');
  }
}

/// Kugou Music: a second large Chinese catalogue, matched by duration.
class KugouLyricSource implements OnlineLyricSource {
  final OnlineLyricHttpGet get;
  final int maxCandidates;

  const KugouLyricSource({required this.get, this.maxCandidates = 3});

  @override
  OnlineLyricSourceKind get kind => OnlineLyricSourceKind.kugou;

  static const Map<String, String> _headers = {
    'User-Agent': OnlineLyricEndpoints.browserUserAgent,
  };

  @override
  Future<List<OnlineLyricCandidate>> search(OnlineLyricQuery query) async {
    final keyword = query.artist.isEmpty
        ? query.title
        : '${query.artist} - ${query.title}';
    final body = await get(
      OnlineLyricEndpoints.kugouSearch(keyword, query.duration),
      headers: _headers,
    );
    final entries = parseCandidates(body).take(maxCandidates).toList();
    final lyrics = await Future.wait([
      for (final entry in entries)
        get(
          OnlineLyricEndpoints.kugouDownload(entry.id, entry.accessKey),
          headers: _headers,
        ).then(parseDownload, onError: (Object _) => ''),
    ]);
    return [
      for (var index = 0; index < entries.length; index++)
        if (lyrics[index].trim().isNotEmpty)
          OnlineLyricCandidate(
            source: kind,
            sourceId: entries[index].id,
            title: entries[index].title,
            artist: entries[index].artist,
            duration: entries[index].duration,
            lyricText: lyrics[index],
          ),
    ];
  }

  static List<
    ({
      String id,
      String accessKey,
      String title,
      String artist,
      Duration? duration,
    })
  >
  parseCandidates(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return const [];
    final candidates = decoded['candidates'];
    if (candidates is! List) return const [];
    final parsed =
        <
          ({
            String id,
            String accessKey,
            String title,
            String artist,
            Duration? duration,
          })
        >[];
    for (final candidate in candidates) {
      if (candidate is! Map) continue;
      final id = _string(candidate['id']);
      final accessKey = _string(candidate['accesskey']);
      if (id.isEmpty || accessKey.isEmpty) continue;
      final milliseconds = candidate['duration'];
      parsed.add((
        id: id,
        accessKey: accessKey,
        title: _string(candidate['song']),
        artist: _string(candidate['singer']),
        duration: milliseconds is num
            ? Duration(milliseconds: milliseconds.round())
            : null,
      ));
    }
    return parsed;
  }

  /// The LRC inside a `download` response, which is Base64 encoded.
  static String parseDownload(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return '';
    final content = _string(decoded['content']);
    if (content.isEmpty) return '';
    try {
      return const Utf8Decoder(
        allowMalformed: true,
      ).convert(base64.decode(base64.normalize(content)));
    } on FormatException {
      return '';
    }
  }
}

String _string(Object? value) => value == null ? '' : '$value';
