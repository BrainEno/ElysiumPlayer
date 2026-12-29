import 'dart:convert';
import 'dart:io';

import '../../../../core/network/http_range_downloader.dart';
import '../../domain/services/album_archive_import_service.dart';
import '../../domain/services/open_audio_discovery_service.dart';
import '../../domain/services/unified_music_provider.dart';

/// Compliant QQ Music catalog & official handoff provider.
///
/// Architectural & legal boundary:
/// - QQ Music does not offer a public unauthenticated API for full-track
///   streaming or offline downloading; VIP / copyrighted tracks enforce
///   dynamic vkey encryption, account authentication, and DRM.
/// - This provider NEVER bypasses DRM, VIP paywalls, login gates, or regional
///   locks, and NEVER masquerades 30-second previews as full tracks.
/// - Instead it provides honest capability declarations, official web/app
///   search handoff links, and clean integration with user-owned local files.
class QqMusicCatalogProvider extends UnifiedMusicProvider {
  static const String kProviderId = 'qq_music';

  @override
  String get providerId => kProviderId;

  @override
  String get displayName => 'QQ 音乐（官方合规入口）';

  @override
  MusicProviderCapabilities getCapabilities() => MusicProviderCapabilities(
    providerId: providerId,
    displayName: displayName,
    capabilities: const <MusicProviderCapability>{
      MusicProviderCapability.getCapabilities,
      MusicProviderCapability.searchTracks,
      MusicProviderCapability.authenticate,
    },
    supportsOfflineDownload: false,
    supportsLossless: false,
    requiresAuthentication: true,
    complianceNote:
        'QQ 音乐未向第三方独立播放器开放免授权全量播放或离线下载接口；'
        '支持官方搜索跳转与授权状态说明，不绕过会员/DRM 限制，不将试听片段冒充完整曲目。',
    officialAppUri: Uri.https('y.qq.com'),
  );

  Uri buildOfficialSearchUri(String query) => Uri.https(
    'y.qq.com',
    '/n/ryqq/search',
    <String, String>{'w': query.trim(), 't': 'song'},
  );

  @override
  Future<List<NormalizedTrackCandidate>> searchTracks(
    String query, {
    int page = 1,
    int pageSize = 20,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const <NormalizedTrackCandidate>[];
    final handoff = buildOfficialSearchUri(trimmed);
    return <NormalizedTrackCandidate>[
      NormalizedTrackCandidate(
        providerId: providerId,
        nativeTrackId: 'handoff_${trimmed.hashCode}',
        title: trimmed,
        artist: 'QQ 音乐官方目录',
        format: 'restricted',
        quality: TrackAudioQuality.unknown,
        playbackAvailability: TrackAvailability.requiresAuth,
        downloadAvailability: TrackAvailability.unavailable,
        licenseOrSourceInfo: 'QQ 音乐受版权与官方授权限制，请通过官方客户端或网页收听/购置后导入本地文件',
        errorReason: '无官方免授权播放/离线下载接口（不绕过 DRM 或会员限制）',
        officialHandoffUri: handoff,
      ),
    ];
  }

  @override
  Future<NormalizedTrackCandidate?> getTrackDetails(
    String nativeTrackId,
  ) async => null;

  @override
  Future<ResolvedPlaybackSource> resolvePlaybackSource(
    NormalizedTrackCandidate track, {
    TrackAudioQuality preferredQuality = TrackAudioQuality.losslessFlac,
  }) async {
    throw ProviderOperationException(
      providerId: providerId,
      availability: TrackAvailability.requiresAuth,
      message: 'QQ 音乐未提供合法第三方全曲直链播放授权；已拒绝试听冒充与 DRM 绕过，请使用官方入口或本地曲库文件',
      officialHandoffUri:
          track.officialHandoffUri ?? buildOfficialSearchUri(track.title),
    );
  }

  @override
  Future<String> downloadTrack({
    required NormalizedTrackCandidate track,
    HttpRangeCancellationToken? cancelToken,
    OpenAudioDownloadProgress? onProgress,
  }) async {
    throw ProviderOperationException(
      providerId: providerId,
      availability: TrackAvailability.unavailable,
      message: 'QQ 音乐不支持第三方合法离线下载',
      officialHandoffUri:
          track.officialHandoffUri ?? buildOfficialSearchUri(track.title),
    );
  }

  @override
  Future<ProviderAuthState> authenticate({
    Map<String, String> credentials = const <String, String>{},
  }) async => const ProviderAuthState(
    providerId: kProviderId,
    isAuthenticated: false,
    message: 'QQ 音乐开放平台仅面向企业合作方开放正式授权，个人独立播放器无法申请官方播放 Token',
  );
}

/// Compliant Netease Cloud Music catalog & official handoff provider.
///
/// Architectural & legal boundary:
/// - The historical open-source reverse-engineered project
///   `Binaryify/NeteaseCloudMusicApi` was deleted and discontinued in January
///   2024 for copyright protection; unofficial forks face frequent breakage,
///   IP blocking, and compliance risk.
/// - This provider refuses to rely on unstable reverse-engineered playback or
///   download scraping, exposing honest capability boundaries and official
///   handoff links.
class NeteaseMusicCatalogProvider extends UnifiedMusicProvider {
  static const String kProviderId = 'netease_music';

  @override
  String get providerId => kProviderId;

  @override
  String get displayName => '网易云音乐（官方合规入口）';

  @override
  MusicProviderCapabilities getCapabilities() => MusicProviderCapabilities(
    providerId: providerId,
    displayName: displayName,
    capabilities: const <MusicProviderCapability>{
      MusicProviderCapability.getCapabilities,
      MusicProviderCapability.searchTracks,
      MusicProviderCapability.authenticate,
    },
    supportsOfflineDownload: false,
    supportsLossless: false,
    requiresAuthentication: true,
    complianceNote:
        '历史逆向项目 NeteaseCloudMusicApi 已于 2024 年 1 月因版权保护删库停更；'
        '本播放器不依赖非授权逆向取链，仅提供官方跳转入口与用户自有文件导入。',
    officialAppUri: Uri.https('music.163.com'),
  );

  Uri buildOfficialSearchUri(String query) => Uri.https(
    'music.163.com',
    '/search/',
    <String, String>{'s': query.trim(), 'type': '1'},
  );

  @override
  Future<List<NormalizedTrackCandidate>> searchTracks(
    String query, {
    int page = 1,
    int pageSize = 20,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const <NormalizedTrackCandidate>[];
    final handoff = buildOfficialSearchUri(trimmed);
    return <NormalizedTrackCandidate>[
      NormalizedTrackCandidate(
        providerId: providerId,
        nativeTrackId: 'handoff_${trimmed.hashCode}',
        title: trimmed,
        artist: '网易云音乐官方目录',
        format: 'restricted',
        quality: TrackAudioQuality.unknown,
        playbackAvailability: TrackAvailability.requiresAuth,
        downloadAvailability: TrackAvailability.unavailable,
        licenseOrSourceInfo: '网易云音乐无公开官方播放/离线下载 API，请使用官方入口或本地导入',
        errorReason: '已禁用不合规逆向 API，需通过官方客户端收听',
        officialHandoffUri: handoff,
      ),
    ];
  }

  @override
  Future<NormalizedTrackCandidate?> getTrackDetails(
    String nativeTrackId,
  ) async => null;

  @override
  Future<ResolvedPlaybackSource> resolvePlaybackSource(
    NormalizedTrackCandidate track, {
    TrackAudioQuality preferredQuality = TrackAudioQuality.losslessFlac,
  }) async {
    throw ProviderOperationException(
      providerId: providerId,
      availability: TrackAvailability.requiresAuth,
      message: '网易云音乐未提供公开合法直链播放 API，请跳转官方页面或从本地曲库播放',
      officialHandoffUri:
          track.officialHandoffUri ?? buildOfficialSearchUri(track.title),
    );
  }

  @override
  Future<String> downloadTrack({
    required NormalizedTrackCandidate track,
    HttpRangeCancellationToken? cancelToken,
    OpenAudioDownloadProgress? onProgress,
  }) async {
    throw ProviderOperationException(
      providerId: providerId,
      availability: TrackAvailability.unavailable,
      message: '网易云音乐不支持第三方合法离线下载',
      officialHandoffUri:
          track.officialHandoffUri ?? buildOfficialSearchUri(track.title),
    );
  }
}

/// Bandcamp discovery & purchased lossless archive import provider.
///
/// Supports:
/// - Independent/underground artist, album, and tag discovery handoff links.
/// - First-class import of user-purchased Bandcamp `.zip` downloads (FLAC,
///   WAV, ALAC, MP3 V0/320) directly into the local music library via
///   [AlbumArchiveImportService].
/// - Strictly NEVER bypasses Bandcamp purchase gates.
class BandcampCatalogProvider extends UnifiedMusicProvider {
  static const String kProviderId = 'bandcamp';

  final AlbumArchiveImportService? archiveImporter;

  BandcampCatalogProvider({this.archiveImporter});

  @override
  String get providerId => kProviderId;

  @override
  String get displayName => 'Bandcamp（独立音乐发现与已购无损导入）';

  @override
  MusicProviderCapabilities getCapabilities() => MusicProviderCapabilities(
    providerId: providerId,
    displayName: displayName,
    capabilities: const <MusicProviderCapability>{
      MusicProviderCapability.getCapabilities,
      MusicProviderCapability.searchTracks,
      MusicProviderCapability.searchAlbums,
      MusicProviderCapability.searchArtists,
      MusicProviderCapability.importPlaylist,
    },
    supportsOfflineDownload: false,
    supportsLossless: true,
    requiresAuthentication: false,
    complianceNote:
        '支持 Bandcamp 独立厂牌/标签发现与用户已购 ZIP 专辑（FLAC/WAV/ALAC/MP3）'
        '本地无损导入；严禁绕过付费购买权限。',
    officialAppUri: Uri.https('bandcamp.com'),
  );

  Uri buildSearchUri(String query) =>
      Uri.https('bandcamp.com', '/search', <String, String>{'q': query.trim()});

  Uri buildTagUri(String tag) {
    final slug = tag
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
    return Uri.https('bandcamp.com', '/discover/$slug');
  }

  /// Imports a user-purchased Bandcamp `.zip` archive (FLAC/WAV/MP3/ALAC) into
  /// the local library using the transactional streaming ZIP importer.
  Future<AlbumArchiveImportReport> importPurchasedZip(
    String zipFilePath, {
    AlbumArchiveImportCancellationToken? cancelToken,
    AlbumArchiveImportProgress? onProgress,
  }) async {
    final importer = archiveImporter;
    if (importer == null) {
      throw ProviderOperationException(
        providerId: providerId,
        availability: TrackAvailability.unavailable,
        message: '未配置本地专辑压缩包导入服务',
      );
    }
    return importer.importZipArchive(
      zipFilePath,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
  }

  @override
  Future<List<NormalizedTrackCandidate>> searchTracks(
    String query, {
    int page = 1,
    int pageSize = 20,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const <NormalizedTrackCandidate>[];
    final searchUri = buildSearchUri(trimmed);
    return <NormalizedTrackCandidate>[
      NormalizedTrackCandidate(
        providerId: providerId,
        nativeTrackId: 'discover_${trimmed.hashCode}',
        title: trimmed,
        artist: 'Bandcamp 独立音乐目录',
        format: 'flac/wav/mp3',
        quality: TrackAudioQuality.losslessFlac,
        playbackAvailability: TrackAvailability.requiresPurchase,
        downloadAvailability: TrackAvailability.requiresPurchase,
        licenseOrSourceInfo:
            '在 Bandcamp 购买并下载 ZIP（FLAC/WAV/MP3）后，可一键导入 ElysiumPlayer 本地曲库',
        errorReason: '需在 Bandcamp 官方页面试听或购买后导入（不绕过购买权限）',
        officialHandoffUri: searchUri,
      ),
    ];
  }

  @override
  Future<NormalizedTrackCandidate?> getTrackDetails(
    String nativeTrackId,
  ) async => null;

  @override
  Future<ResolvedPlaybackSource> resolvePlaybackSource(
    NormalizedTrackCandidate track, {
    TrackAudioQuality preferredQuality = TrackAudioQuality.losslessFlac,
  }) async {
    throw ProviderOperationException(
      providerId: providerId,
      availability: TrackAvailability.requiresPurchase,
      message: 'Bandcamp 完整音轨需通过官方页面购买并下载 ZIP 后导入本地曲库播放',
      officialHandoffUri:
          track.officialHandoffUri ?? buildSearchUri(track.title),
    );
  }

  @override
  Future<String> downloadTrack({
    required NormalizedTrackCandidate track,
    HttpRangeCancellationToken? cancelToken,
    OpenAudioDownloadProgress? onProgress,
  }) async {
    throw ProviderOperationException(
      providerId: providerId,
      availability: TrackAvailability.requiresPurchase,
      message: 'Bandcamp 不支持未购买直接抓取；请从个人 Collection 下载 ZIP 后使用“导入已购专辑”',
      officialHandoffUri:
          track.officialHandoffUri ?? buildSearchUri(track.title),
    );
  }
}

/// Freesound open-licensed audio provider (requires user-configured Freesound
/// API token for live API queries; strictly validates Creative Commons license
/// before marking a sound downloadable).
class FreesoundOpenAudioProvider extends UnifiedMusicProvider {
  static const String kProviderId = 'freesound';

  final String? apiToken;
  final HttpClient _httpClient;
  final Uri _baseUri;

  FreesoundOpenAudioProvider({
    this.apiToken,
    HttpClient? httpClient,
    Uri? baseUri,
  }) : _httpClient = httpClient ?? HttpClient(),
       _baseUri = baseUri ?? Uri.https('freesound.org');

  @override
  String get providerId => kProviderId;

  @override
  String get displayName => 'Freesound（开放许可音效与实验采样）';

  @override
  MusicProviderCapabilities getCapabilities() {
    final hasToken = apiToken != null && apiToken!.trim().isNotEmpty;
    return MusicProviderCapabilities(
      providerId: providerId,
      displayName: displayName,
      capabilities: <MusicProviderCapability>{
        MusicProviderCapability.getCapabilities,
        if (hasToken) MusicProviderCapability.searchTracks,
        if (hasToken) MusicProviderCapability.resolvePlaybackSource,
        MusicProviderCapability.authenticate,
      },
      supportsOfflineDownload: false,
      supportsLossless: false,
      requiresAuthentication: !hasToken,
      complianceNote:
          'Freesound API 需配置个人官方 API Token；仅在确认 CC0 / CC-BY 许可后才允许使用，'
          '且免费 API 仅返回公开预览流（原始无损文件需 OAuth2）。',
      officialAppUri: Uri.https('freesound.org'),
    );
  }

  /// Verifies whether a Freesound license URL represents an open Creative
  /// Commons license permitting non-commercial or attribution reuse.
  static bool isOpenLicense(String? licenseUrl) {
    if (licenseUrl == null) return false;
    final lower = licenseUrl.toLowerCase();
    return lower.contains('creativecommons.org/publicdomain/zero') ||
        lower.contains('creativecommons.org/licenses/by');
  }

  @override
  Future<List<NormalizedTrackCandidate>> searchTracks(
    String query, {
    int page = 1,
    int pageSize = 20,
  }) async {
    final token = apiToken?.trim() ?? '';
    if (token.isEmpty || query.trim().isEmpty) {
      return const <NormalizedTrackCandidate>[];
    }
    final uri = _baseUri.replace(
      path: '/apiv2/search/text/',
      queryParameters: <String, String>{
        'query': query.trim(),
        'page': '$page',
        'page_size': '$pageSize',
        'fields': 'id,name,username,duration,license,previews,url',
        'token': token,
      },
    );
    final req = await _httpClient.getUrl(uri);
    final resp = await req.close();
    if (resp.statusCode != HttpStatus.ok) {
      await resp.drain<void>();
      return const <NormalizedTrackCandidate>[];
    }
    final body = await utf8.decoder.bind(resp).join();
    final decoded = jsonDecode(body);
    if (decoded is! Map || decoded['results'] is! List) {
      return const <NormalizedTrackCandidate>[];
    }

    final results = <NormalizedTrackCandidate>[];
    for (final raw in decoded['results'] as List) {
      if (raw is! Map) continue;
      final id = '${raw['id'] ?? ''}';
      final name = '${raw['name'] ?? ''}'.trim();
      if (id.isEmpty || name.isEmpty) continue;
      final license = raw['license'] is String ? raw['license'] as String : '';
      final open = isOpenLicense(license);
      final previews = raw['previews'];
      final hqPreview = previews is Map
          ? (previews['preview-hq-mp3'] as String?)
          : null;
      final durSec = raw['duration'] is num
          ? (raw['duration'] as num).toDouble()
          : null;
      results.add(
        NormalizedTrackCandidate(
          providerId: providerId,
          nativeTrackId: id,
          title: name,
          artist: '${raw['username'] ?? 'Freesound'}',
          duration: durSec == null
              ? null
              : Duration(milliseconds: (durSec * 1000).round()),
          format: 'mp3',
          quality: TrackAudioQuality.preview,
          playbackAvailability: (open && hqPreview != null)
              ? TrackAvailability.previewOnly
              : TrackAvailability.unavailable,
          downloadAvailability: TrackAvailability.requiresAuth,
          licenseOrSourceInfo: open ? 'CC 开放许可：$license' : '未验证开放许可：$license',
          errorReason: open ? null : '许可类型未通过开放许可核验',
          officialHandoffUri: raw['url'] is String
              ? Uri.tryParse(raw['url'] as String)
              : null,
        ),
      );
    }
    return results;
  }

  @override
  Future<NormalizedTrackCandidate?> getTrackDetails(
    String nativeTrackId,
  ) async => null;

  @override
  Future<ResolvedPlaybackSource> resolvePlaybackSource(
    NormalizedTrackCandidate track, {
    TrackAudioQuality preferredQuality = TrackAudioQuality.losslessFlac,
  }) async {
    throw ProviderOperationException(
      providerId: providerId,
      availability: TrackAvailability.requiresAuth,
      message: 'Freesound 完整原始音频下载需官方 OAuth2 授权，当前仅返回许可校验后的目录信息',
      officialHandoffUri: track.officialHandoffUri,
    );
  }

  @override
  Future<String> downloadTrack({
    required NormalizedTrackCandidate track,
    HttpRangeCancellationToken? cancelToken,
    OpenAudioDownloadProgress? onProgress,
  }) async {
    throw ProviderOperationException(
      providerId: providerId,
      availability: TrackAvailability.requiresAuth,
      message: 'Freesound 原始音频下载需要 OAuth2 授权',
      officialHandoffUri: track.officialHandoffUri,
    );
  }

  @override
  Future<void> dispose() async {
    _httpClient.close(force: true);
  }
}
