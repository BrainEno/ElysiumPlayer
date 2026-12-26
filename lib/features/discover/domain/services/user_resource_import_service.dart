import '../models/open_audio_models.dart';
import '../torrent/torrent_metadata.dart';

enum CloudAdapterAuthStatus {
  publicNoAuth('公开直链（无需登录）'),
  connected('已授权连接'),
  requiresAuth('需要账号授权');

  final String label;
  const CloudAdapterAuthStatus(this.label);
}

class CloudShareResolution {
  final String adapterId;
  final String adapterName;
  final Uri originalUri;
  final Uri? directDownloadUri;
  final String? suggestedFileName;
  final CloudAdapterAuthStatus authStatus;
  final String? note;

  const CloudShareResolution({
    required this.adapterId,
    required this.adapterName,
    required this.originalUri,
    this.directDownloadUri,
    this.suggestedFileName,
    required this.authStatus,
    this.note,
  });

  bool get isResolvable => directDownloadUri != null;
}

/// Independent per-provider cloud share link adapter.
///
/// Credentials or tokens must never be written into plain config files or logs;
/// adapters that require OAuth/session auth report [CloudAdapterAuthStatus.requiresAuth]
/// cleanly instead of attempting to bypass access controls.
abstract class CloudShareLinkAdapter {
  String get adapterId;
  String get displayName;
  CloudAdapterAuthStatus get authStatus;

  bool canHandle(Uri uri);
  CloudShareResolution resolve(Uri uri);
}

class ImportedResourceItem {
  final String id;
  final String title;
  final MusicResourceKind kind;
  final String sourceLabel;
  final Uri? originalUri;
  final Uri? downloadUri;
  final String? localPath;
  final String? format;
  final int? sizeBytes;
  final Duration? duration;
  final bool needsManualAttachment;
  final String? note;
  final TorrentMetadata? torrentMetadata;
  final MagnetMetadata? magnetMetadata;
  final Map<String, Object?> extraMetadata;

  const ImportedResourceItem({
    required this.id,
    required this.title,
    required this.kind,
    required this.sourceLabel,
    this.originalUri,
    this.downloadUri,
    this.localPath,
    this.format,
    this.sizeBytes,
    this.duration,
    this.needsManualAttachment = false,
    this.note,
    this.torrentMetadata,
    this.magnetMetadata,
    this.extraMetadata = const <String, Object?>{},
  });

  bool get isDownloadableHttp =>
      downloadUri != null &&
      (downloadUri!.scheme == 'http' || downloadUri!.scheme == 'https');

  bool get isLocalFile => localPath != null && localPath!.isNotEmpty;
}

class ResourceImportResult {
  final List<ImportedResourceItem> items;
  final List<String> warnings;

  const ResourceImportResult({
    required this.items,
    this.warnings = const <String>[],
  });
}

abstract class UserResourceImportService {
  List<CloudShareLinkAdapter> get cloudAdapters;

  /// Parses a single pasted link, Magnet URI, or multi-line text manifest.
  Future<ResourceImportResult> importFromText(String rawText);

  /// Parses an M3U / M3U8 playlist file or text content.
  Future<ResourceImportResult> importM3uContent(
    String content, {
    String? baseDirectory,
  });

  /// Parses a local `.torrent` file.
  Future<ResourceImportResult> importTorrentFile(String filePath);

  /// Imports a local audio file, `.m3u`/`.m3u8`, `.torrent`, or `.txt` manifest.
  Future<ResourceImportResult> importLocalFile(String filePath);

  /// Recursively scans a local directory for supported audio files.
  Future<ResourceImportResult> importLocalDirectory(String directoryPath);
}
