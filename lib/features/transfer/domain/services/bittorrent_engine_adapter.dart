/// Honest capability report for the active BitTorrent engine adapter on the
/// current platform.
class BitTorrentEngineCapability {
  final bool supportsMetadataParsing;
  final bool supportsFileSelection;
  final bool supportsSwarmDownload;
  final bool supportsDht;
  final String platform;
  final String engineName;
  final String statusMessage;

  const BitTorrentEngineCapability({
    required this.supportsMetadataParsing,
    required this.supportsFileSelection,
    required this.supportsSwarmDownload,
    required this.supportsDht,
    required this.platform,
    required this.engineName,
    required this.statusMessage,
  });
}

/// Pluggable BitTorrent swarm download engine contract.
///
/// Metadata parsing (`TorrentFileParser` / `MagnetUriParser`), file selection,
/// duplicate Info Hash detection, and unified task persistence are implemented
/// in pure Dart across all platforms. Peer-to-peer swarm transfer / DHT
/// resolution is isolated behind this interface so a native engine (e.g.
/// libtorrent FFI or a platform service) can be plugged in without blocking the
/// player main isolate or inflating app dependencies prematurely.
abstract class BitTorrentEngineAdapter {
  BitTorrentEngineCapability checkCapability();

  Future<void> startTorrentDownload({
    required String infoHash,
    required String destinationDir,
    String? displayName,
    List<String> trackers = const <String>[],
    Set<int> selectedFileIndices = const <int>{},
  });

  Future<void> pauseTorrent(String infoHash);
  Future<void> resumeTorrent(String infoHash);
  Future<void> cancelTorrent(String infoHash, {bool deleteFiles = false});
}

/// Default honest adapter shipped when no native BitTorrent swarm library is
/// linked on the current build target.
class UnavailableBitTorrentEngineAdapter implements BitTorrentEngineAdapter {
  final String platform;

  const UnavailableBitTorrentEngineAdapter({this.platform = 'multi-platform'});

  @override
  BitTorrentEngineCapability checkCapability() {
    return BitTorrentEngineCapability(
      supportsMetadataParsing: true,
      supportsFileSelection: true,
      supportsSwarmDownload: false,
      supportsDht: false,
      platform: platform,
      engineName: 'Metadata-Only (No Native Swarm Engine)',
      statusMessage:
          '当前版本已支持 .torrent / Magnet 元数据解析、多文件音轨筛选、Info Hash 去重与统一下载任务记录；'
          '若种子包含 HTTP WebSeed（BEP-19）将自动通过统一 HTTP 断点续传引擎下载，'
          '纯 P2P / DHT 节点传输需后续接入原生 libtorrent 引擎。',
    );
  }

  @override
  Future<void> startTorrentDownload({
    required String infoHash,
    required String destinationDir,
    String? displayName,
    List<String> trackers = const <String>[],
    Set<int> selectedFileIndices = const <int>{},
  }) async {
    throw UnsupportedError(checkCapability().statusMessage);
  }

  @override
  Future<void> pauseTorrent(String infoHash) async {
    throw UnsupportedError(checkCapability().statusMessage);
  }

  @override
  Future<void> resumeTorrent(String infoHash) async {
    throw UnsupportedError(checkCapability().statusMessage);
  }

  @override
  Future<void> cancelTorrent(
    String infoHash, {
    bool deleteFiles = false,
  }) async {
    // No active swarm session to cancel.
  }
}
