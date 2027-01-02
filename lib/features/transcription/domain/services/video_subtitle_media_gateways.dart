import '../../../project/domain/models/movie_subtitle_models.dart';

/// Progress update emitted while extracting audio from a desktop video file.
class VideoAudioExtractionProgress {
  const VideoAudioExtractionProgress({
    required this.progress,
    required this.processedDuration,
    this.totalDuration,
    required this.message,
  });

  /// Fraction in `0.0..1.0`.
  final double progress;
  final Duration processedDuration;
  final Duration? totalDuration;
  final String message;
}

/// Cancellation handle for an in-flight audio extraction call.
class VideoAudioExtractionCancelToken {
  bool _isCancelled = false;
  void Function()? _onCancel;

  bool get isCancelled => _isCancelled;

  void attach(void Function() onCancel) {
    _onCancel = onCancel;
    if (_isCancelled) {
      _onCancel?.call();
    }
  }

  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    _onCancel?.call();
  }
}

/// Domain gateway for probing audio tracks and duration from a video container.
abstract interface class VideoAudioProbeGateway {
  Future<VideoProbeResult> probe(
    String videoPath, {
    String ffmpegExecutable = 'ffmpeg',
  });
}

/// Domain gateway for stream-extracting a 16kHz mono PCM WAV from a video file.
abstract interface class VideoAudioExtractorGateway {
  Future<String> extractToPath({
    required String videoPath,
    required String outputWavPath,
    VideoAudioTrack? track,
    Duration? totalDuration,
    String ffmpegExecutable = 'ffmpeg',
    void Function(VideoAudioExtractionProgress progress)? onProgress,
    VideoAudioExtractionCancelToken? cancelToken,
  });
}
