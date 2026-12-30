/// Contract for persisting user-picked playlist cover images inside managed
/// app storage so moving or deleting the original file never breaks artwork.
abstract class PlaylistCoverStorage {
  const PlaylistCoverStorage();

  /// Copies [sourcePath] into managed cover storage and returns the saved path.
  Future<String> importCover({
    required String playlistId,
    required String sourcePath,
  });

  /// Deletes a previously imported cover if it lives inside managed storage.
  Future<void> deleteManagedCoverIfOwned(String? coverPath);
}
