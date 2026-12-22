/// Progress update emitted while re-recognising a project from the lyric editor.
class LyricRetranscriptionProgress {
  final double? fraction;
  final String stageLabel;
  final String message;

  const LyricRetranscriptionProgress({
    this.fraction,
    required this.stageLabel,
    required this.message,
  });
}

/// Raised when the user cancels an in-editor full-song re-recognition.
class LyricRetranscriptionCancelledException implements Exception {
  final String message;

  const LyricRetranscriptionCancelledException([this.message = '已取消重新识别']);

  @override
  String toString() => message;
}

/// Raised when the local ASR runtime or settings are not ready.
class LyricRetranscriptionUnavailableException implements Exception {
  final String message;

  const LyricRetranscriptionUnavailableException(this.message);

  @override
  String toString() => message;
}

/// Narrow contract letting the lyric editor trigger full-song re-recognition
/// without importing the transcription feature directly.
abstract interface class ProjectLyricRetranscriber {
  Stream<LyricRetranscriptionProgress> get progressStream;

  Future<void> retranscribeProject(String projectId);

  Future<void> cancel();
}
