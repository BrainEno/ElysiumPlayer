import 'dart:io';

import '../../domain/models/open_audio_models.dart';
import '../../domain/services/user_resource_import_service.dart';
import '../../domain/torrent/magnet_uri_parser.dart';
import '../../domain/torrent/torrent_file_parser.dart';
import '../../domain/torrent/torrent_metadata.dart';

class DropboxPublicShareAdapter implements CloudShareLinkAdapter {
  const DropboxPublicShareAdapter();

  @override
  String get adapterId => 'dropbox_public';

  @override
  String get displayName => 'Dropbox 公开分享';

  @override
  CloudAdapterAuthStatus get authStatus => CloudAdapterAuthStatus.publicNoAuth;

  @override
  bool canHandle(Uri uri) {
    final host = uri.host.toLowerCase();
    return host == 'dropbox.com' ||
        host.endsWith('.dropbox.com') ||
        host == 'dl.dropboxusercontent.com';
  }

  @override
  CloudShareResolution resolve(Uri uri) {
    final params = Map<String, String>.from(uri.queryParameters);
    params['dl'] = '1';
    final direct = uri.replace(queryParameters: params);
    final fileName = uri.pathSegments.isNotEmpty
        ? Uri.decodeComponent(uri.pathSegments.last)
        : null;
    return CloudShareResolution(
      adapterId: adapterId,
      adapterName: displayName,
      originalUri: uri,
      directDownloadUri: direct,
      suggestedFileName: fileName,
      authStatus: authStatus,
      note: '已转换为 Dropbox 公开直链参数 (dl=1)',
    );
  }
}

class GoogleDrivePublicShareAdapter implements CloudShareLinkAdapter {
  const GoogleDrivePublicShareAdapter();

  @override
  String get adapterId => 'google_drive_public';

  @override
  String get displayName => 'Google Drive 公开分享';

  @override
  CloudAdapterAuthStatus get authStatus => CloudAdapterAuthStatus.publicNoAuth;

  @override
  bool canHandle(Uri uri) {
    final host = uri.host.toLowerCase();
    return host == 'drive.google.com' || host == 'docs.google.com';
  }

  @override
  CloudShareResolution resolve(Uri uri) {
    String? fileId;
    final segments = uri.pathSegments;
    final dIndex = segments.indexOf('d');
    if (dIndex >= 0 && dIndex + 1 < segments.length) {
      fileId = segments[dIndex + 1].trim();
    }
    fileId ??= uri.queryParameters['id']?.trim();
    if (fileId == null || fileId.isEmpty) {
      return CloudShareResolution(
        adapterId: adapterId,
        adapterName: displayName,
        originalUri: uri,
        authStatus: CloudAdapterAuthStatus.requiresAuth,
        note: '未能从该 Google Drive 链接提取公开文件 ID，已保留原始链接供手动补充',
      );
    }
    final direct = Uri.https('drive.google.com', '/uc', <String, String>{
      'export': 'download',
      'id': fileId,
    });
    return CloudShareResolution(
      adapterId: adapterId,
      adapterName: displayName,
      originalUri: uri,
      directDownloadUri: direct,
      suggestedFileName: '$fileId.audio',
      authStatus: authStatus,
      note: '已转换为 Google Drive 公开下载入口（仅适用于已公开分享的文件）',
    );
  }
}

/// Default generic user resource importer supporting direct audio URLs,
/// pluggable cloud share adapters, M3U/M3U8 playlists, `.torrent` files,
/// Magnet URIs, local audio files/directories, and multi-line text manifests.
class DefaultUserResourceImportService implements UserResourceImportService {
  static const Set<String> supportedAudioExtensions =
      TorrentFileEntry.audioExtensions;

  final List<CloudShareLinkAdapter> _cloudAdapters;

  DefaultUserResourceImportService({List<CloudShareLinkAdapter>? cloudAdapters})
    : _cloudAdapters = List<CloudShareLinkAdapter>.unmodifiable(
        cloudAdapters ??
            const <CloudShareLinkAdapter>[
              DropboxPublicShareAdapter(),
              GoogleDrivePublicShareAdapter(),
            ],
      );

  @override
  List<CloudShareLinkAdapter> get cloudAdapters => _cloudAdapters;

  @override
  Future<ResourceImportResult> importFromText(String rawText) async {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) {
      return const ResourceImportResult(
        items: <ImportedResourceItem>[],
        warnings: <String>['输入内容为空'],
      );
    }

    if (trimmed.startsWith('#EXTM3U') || trimmed.contains('#EXTINF:')) {
      return importM3uContent(trimmed);
    }

    final lines = trimmed
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty && !line.startsWith('#'))
        .toList(growable: false);

    final items = <ImportedResourceItem>[];
    final warnings = <String>[];
    final seenIds = <String>{};

    for (final line in lines) {
      final parsed = await _parseSingleLine(line);
      if (parsed.warning != null) {
        warnings.add(parsed.warning!);
      }
      if (parsed.item != null && seenIds.add(parsed.item!.id)) {
        items.add(parsed.item!);
      }
    }

    return ResourceImportResult(
      items: List<ImportedResourceItem>.unmodifiable(items),
      warnings: List<String>.unmodifiable(warnings),
    );
  }

  @override
  Future<ResourceImportResult> importM3uContent(
    String content, {
    String? baseDirectory,
  }) async {
    final lines = content.split(RegExp(r'\r?\n'));
    final items = <ImportedResourceItem>[];
    final warnings = <String>[];
    final seenIds = <String>{};

    String? pendingTitle;
    Duration? pendingDuration;

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXTINF:')) {
        final rest = line.substring('#EXTINF:'.length);
        final comma = rest.indexOf(',');
        if (comma >= 0) {
          final secs = double.tryParse(rest.substring(0, comma).trim());
          if (secs != null && secs > 0) {
            pendingDuration = Duration(milliseconds: (secs * 1000).round());
          }
          final title = rest.substring(comma + 1).trim();
          if (title.isNotEmpty) pendingTitle = title;
        }
        continue;
      }
      if (line.startsWith('#')) continue;

      final uri = Uri.tryParse(line);
      if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
        final item = _buildHttpItem(
          uri,
          overrideTitle: pendingTitle,
          overrideDuration: pendingDuration,
          sourceLabel: 'M3U 播放列表',
        );
        if (seenIds.add(item.id)) items.add(item);
      } else {
        final resolvedPath = _resolveRelativePath(line, baseDirectory);
        final ext = _extensionOf(resolvedPath);
        final title = pendingTitle ?? _baseName(resolvedPath);
        final item = ImportedResourceItem(
          id: 'local:${resolvedPath.toLowerCase()}',
          title: title,
          kind: MusicResourceKind.audioFile,
          sourceLabel: 'M3U 本地曲目',
          localPath: resolvedPath,
          format: ext,
          duration: pendingDuration,
          note: File(resolvedPath).existsSync() ? null : '本地文件当前不存在，可稍后补充',
          needsManualAttachment: !File(resolvedPath).existsSync(),
        );
        if (seenIds.add(item.id)) items.add(item);
      }

      pendingTitle = null;
      pendingDuration = null;
    }

    if (items.isEmpty) {
      warnings.add('M3U 播放列表中未解析到有效曲目条目');
    }

    return ResourceImportResult(
      items: List<ImportedResourceItem>.unmodifiable(items),
      warnings: List<String>.unmodifiable(warnings),
    );
  }

  @override
  Future<ResourceImportResult> importTorrentFile(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw FileSystemException('种子文件不存在', filePath);
    }
    final bytes = await file.readAsBytes();
    final metadata = TorrentFileParser.parseBytes(
      bytes,
      sourceFilePath: filePath,
    );
    final audioCount = metadata.audioFiles.length;
    final webSeed = metadata.webSeeds.isNotEmpty
        ? metadata.webSeeds.first
        : null;
    final item = ImportedResourceItem(
      id: 'bt:${metadata.infoHash}',
      title: metadata.name,
      kind: MusicResourceKind.torrent,
      sourceLabel: 'BitTorrent 种子',
      downloadUri: webSeed,
      localPath: filePath,
      sizeBytes: metadata.totalBytes,
      torrentMetadata: metadata,
      note:
          'Info Hash: ${metadata.infoHash} · 共 ${metadata.files.length} 个文件（其中 $audioCount 个音频）',
      extraMetadata: <String, Object?>{
        'infoHash': metadata.infoHash,
        'trackerCount': metadata.trackers.length,
        'audioFileCount': audioCount,
      },
    );
    return ResourceImportResult(items: <ImportedResourceItem>[item]);
  }

  @override
  Future<ResourceImportResult> importLocalFile(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      return ResourceImportResult(
        items: const <ImportedResourceItem>[],
        warnings: <String>['文件不存在：$filePath'],
      );
    }
    final ext = _extensionOf(filePath) ?? '';
    if (ext == 'torrent') {
      return importTorrentFile(filePath);
    }
    if (ext == 'm3u' || ext == 'm3u8') {
      final content = await file.readAsString();
      return importM3uContent(content, baseDirectory: file.parent.path);
    }
    if (ext == 'txt' || ext == 'lst') {
      final content = await file.readAsString();
      return importFromText(content);
    }
    if (!supportedAudioExtensions.contains(ext)) {
      return ResourceImportResult(
        items: const <ImportedResourceItem>[],
        warnings: <String>['暂不支持的本地文件格式：.$ext'],
      );
    }
    final size = await file.length();
    return ResourceImportResult(
      items: <ImportedResourceItem>[
        ImportedResourceItem(
          id: 'local:${filePath.toLowerCase()}',
          title: _baseName(filePath),
          kind: MusicResourceKind.audioFile,
          sourceLabel: '本地音频文件',
          localPath: filePath,
          format: ext,
          sizeBytes: size,
        ),
      ],
    );
  }

  @override
  Future<ResourceImportResult> importLocalDirectory(
    String directoryPath,
  ) async {
    final dir = Directory(directoryPath);
    if (!await dir.exists()) {
      return ResourceImportResult(
        items: const <ImportedResourceItem>[],
        warnings: <String>['目录不存在：$directoryPath'],
      );
    }
    final items = <ImportedResourceItem>[];
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final ext = _extensionOf(entity.path);
      if (ext == null || !supportedAudioExtensions.contains(ext)) continue;
      final stat = await entity.stat();
      items.add(
        ImportedResourceItem(
          id: 'local:${entity.path.toLowerCase()}',
          title: _baseName(entity.path),
          kind: MusicResourceKind.audioFile,
          sourceLabel: '本地目录导入',
          localPath: entity.path,
          format: ext,
          sizeBytes: stat.size,
        ),
      );
    }
    items.sort((a, b) => (a.localPath ?? '').compareTo(b.localPath ?? ''));
    return ResourceImportResult(
      items: List<ImportedResourceItem>.unmodifiable(items),
      warnings: items.isEmpty
          ? const <String>['所选目录中未发现受支持的音频文件']
          : const <String>[],
    );
  }

  Future<({ImportedResourceItem? item, String? warning})> _parseSingleLine(
    String line,
  ) async {
    if (MagnetUriParser.looksLikeMagnet(line)) {
      try {
        final magnet = MagnetUriParser.parse(line);
        final webSeed = magnet.webSeeds.isNotEmpty
            ? magnet.webSeeds.first
            : null;
        return (
          item: ImportedResourceItem(
            id: 'bt:${magnet.infoHash}',
            title: magnet.title,
            kind: MusicResourceKind.magnet,
            sourceLabel: 'Magnet URI',
            originalUri: Uri.tryParse(magnet.rawUri),
            downloadUri: webSeed,
            sizeBytes: magnet.exactLength,
            magnetMetadata: magnet,
            note:
                'BTIH: ${magnet.infoHash} · ${magnet.trackers.length} 个 Tracker',
            extraMetadata: <String, Object?>{
              'infoHash': magnet.infoHash,
              'trackerCount': magnet.trackers.length,
            },
          ),
          warning: null,
        );
      } on FormatException catch (error) {
        return (item: null, warning: 'Magnet 解析失败：${error.message}');
      }
    }

    final uri = Uri.tryParse(line);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      return (item: _buildHttpItem(uri), warning: null);
    }

    if (File(line).existsSync()) {
      final result = await importLocalFile(line);
      return (
        item: result.items.isNotEmpty ? result.items.first : null,
        warning: result.warnings.isNotEmpty ? result.warnings.first : null,
      );
    }

    return (
      item: ImportedResourceItem(
        id: 'unresolved:${line.toLowerCase()}',
        title: line.length > 64 ? '${line.substring(0, 64)}…' : line,
        kind: MusicResourceKind.userLink,
        sourceLabel: '待补充资源',
        needsManualAttachment: true,
        note: '无法自动识别为直链或本地路径，已保留原始条目供手动补充音频文件',
        extraMetadata: <String, Object?>{'rawInput': line},
      ),
      warning: '无法自动解析：$line（已保留原始信息）',
    );
  }

  ImportedResourceItem _buildHttpItem(
    Uri uri, {
    String? overrideTitle,
    Duration? overrideDuration,
    String? sourceLabel,
  }) {
    for (final adapter in _cloudAdapters) {
      if (adapter.canHandle(uri)) {
        final res = adapter.resolve(uri);
        final title =
            overrideTitle ??
            res.suggestedFileName ??
            (uri.pathSegments.isNotEmpty ? uri.pathSegments.last : uri.host);
        return ImportedResourceItem(
          id: 'cloud:${adapter.adapterId}:${uri.toString().toLowerCase()}',
          title: title,
          kind: MusicResourceKind.networkShare,
          sourceLabel: sourceLabel ?? res.adapterName,
          originalUri: uri,
          downloadUri: res.directDownloadUri,
          format: _extensionOf(title) ?? 'mp3',
          duration: overrideDuration,
          needsManualAttachment: !res.isResolvable,
          note: res.note,
          extraMetadata: <String, Object?>{
            'adapterId': res.adapterId,
            'authStatus': res.authStatus.name,
          },
        );
      }
    }

    final leaf = uri.pathSegments.isNotEmpty
        ? Uri.decodeComponent(uri.pathSegments.last)
        : uri.host;
    final ext = _extensionOf(leaf);
    final isDirectAudio = ext != null && supportedAudioExtensions.contains(ext);
    final title = overrideTitle ?? (leaf.isNotEmpty ? leaf : uri.host);

    return ImportedResourceItem(
      id: 'url:${uri.toString().toLowerCase()}',
      title: title,
      kind: isDirectAudio
          ? MusicResourceKind.audioFile
          : MusicResourceKind.userLink,
      sourceLabel: sourceLabel ?? (isDirectAudio ? '音频直链' : '用户链接'),
      originalUri: uri,
      downloadUri: isDirectAudio ? uri : null,
      format: ext,
      duration: overrideDuration,
      needsManualAttachment: !isDirectAudio,
      note: isDirectAudio ? null : '该链接未指向已知音频扩展名，已保留来源链接，可手动补充音频文件',
    );
  }

  static String _resolveRelativePath(String path, String? baseDir) {
    if (baseDir == null || baseDir.isEmpty) return path;
    final isAbsolute =
        path.startsWith('/') ||
        path.startsWith(r'\') ||
        RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(path);
    if (isAbsolute) return path;
    final sep = Platform.pathSeparator;
    final normalizedBase = baseDir.endsWith(sep)
        ? baseDir.substring(0, baseDir.length - 1)
        : baseDir;
    return '$normalizedBase$sep$path';
  }

  static String? _extensionOf(String path) {
    final normalized = path.replaceAll('\\', '/');
    final leaf = normalized.split('/').last;
    final dot = leaf.lastIndexOf('.');
    if (dot <= 0 || dot == leaf.length - 1) return null;
    return leaf.substring(dot + 1).toLowerCase();
  }

  static String _baseName(String path) {
    final normalized = path.replaceAll('\\', '/');
    final leaf = normalized.split('/').last;
    final dot = leaf.lastIndexOf('.');
    return dot > 0 ? leaf.substring(0, dot) : leaf;
  }
}
