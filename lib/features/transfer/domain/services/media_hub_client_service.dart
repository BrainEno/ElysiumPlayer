import '../../../project/domain/models/lyric_document.dart';
import '../models/media_hub_connection.dart';
import '../models/remote_audio_track.dart';
import '../models/remote_project.dart';

typedef TransferProgressCallback =
    void Function(int bytesTransferred, int? totalBytes);

abstract class MediaHubClientService {
  MediaHubConnection? get currentConnection;

  bool get isConnected;

  Future<MediaHubConnection> connect(Uri pairingUri);

  Future<void> connectTo(MediaHubConnection connection);

  Future<void> disconnect();

  Future<List<RemoteAudioTrack>> fetchTracks();

  Uri playbackUriFor(RemoteAudioTrack track);

  Future<LyricDocument?> fetchLyrics(RemoteAudioTrack track);

  /// Downloads artwork through the authenticated, certificate-pinned channel.
  Future<List<int>> fetchArtwork(RemoteAudioTrack track);

  Future<void> downloadTrack({
    required RemoteAudioTrack track,
    required String destinationPath,
    TransferProgressCallback? onProgress,
  });

  /// Sends one local audio file to the connected desktop Media Hub.
  /// The desktop decides its final Incoming path and imports it into Library.
  Future<void> uploadFile({
    required String sourcePath,
    String? remoteFileName,
    TransferProgressCallback? onProgress,
  });

  /// Lists the KTV projects the connected desktop offers for transfer
  /// (Slice F of the Media Hub plan).
  Future<List<RemoteProject>> fetchProjects();

  /// Downloads one project's sanitized manifest and lyrics document.
  Future<RemoteProjectDetail> fetchProject(String projectId);

  /// Downloads one named component (see [RemoteProject.components]) of a
  /// project into [destinationPath].
  Future<void> downloadProjectComponent({
    required String projectId,
    required String kind,
    required String destinationPath,
    TransferProgressCallback? onProgress,
  });

  /// Lists the KTV recording takes of one remote project (Slice F
  /// follow-up: recordings travel with their project).
  Future<List<RemoteProjectTake>> fetchProjectTakes(String projectId);

  /// Downloads one file of one recording take into [destinationPath].
  /// `session.json` arrives already sanitized and path-free.
  Future<void> downloadProjectTakeFile({
    required String projectId,
    required String takeName,
    required String fileName,
    required String destinationPath,
    TransferProgressCallback? onProgress,
  });

  Future<void> dispose();
}

abstract interface class PairingCodeMediaHubClient {
  Future<MediaHubConnection> connectWithPairingCode({required String code});
}
