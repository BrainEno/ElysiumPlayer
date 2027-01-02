import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../project/domain/models/movie_subtitle_models.dart';
import 'video_audio_probe_service.dart';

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

/// Cancellation handle for an in-flight [DesktopVideoAudioExtractor.extract] call.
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

/// Extracts a single audio track from a movie/video container into a lightweight
/// 16kHz mono PCM WAV directly inside the target directory without copying the
/// original multi-gigabyte video file (#626).
class DesktopVideoAudioExtractor {
  const DesktopVideoAudioExtractor({this.processStarter});

  final Future<Process> Function(String executable, List<String> args)?
  processStarter;

  /// Builds the exact ffmpeg arguments for streaming extraction.
  static List<String> buildExtractArguments({
    required String videoPath,
    required String outputWavPath,
    VideoAudioTrack? track,
  }) {
    final mapArg = track != null ? '0:${track.streamIndex}' : '0:a:0';
    return <String>[
      '-y',
      '-hide_banner',
      '-loglevel',
      'error',
      '-i',
      videoPath,
      '-map',
      mapArg,
      '-vn',
      '-sn',
      '-dn',
      '-ac',
      '1',
      '-ar',
      '16000',
      '-c:a',
      'pcm_s16le',
      '-progress',
      'pipe:1',
      '-nostats',
      outputWavPath,
    ];
  }

  /// Parses `out_time_us=<microseconds>` or `out_time_ms=<microseconds>` lines
  /// from ffmpeg `-progress pipe:1`.
  static Duration? parseProgressLine(String line) {
    final trimmed = line.trim();
    if (trimmed.startsWith('out_time_us=')) {
      final raw = int.tryParse(trimmed.substring('out_time_us='.length));
      if (raw != null && raw >= 0) return Duration(microseconds: raw);
    }
    if (trimmed.startsWith('out_time_ms=')) {
      // Note: ffmpeg's `out_time_ms` is actually in microseconds.
      final raw = int.tryParse(trimmed.substring('out_time_ms='.length));
      if (raw != null && raw >= 0) return Duration(microseconds: raw);
    }
    return null;
  }

  Future<File> extract({
    required String videoPath,
    required String outputWavPath,
    VideoAudioTrack? track,
    Duration? totalDuration,
    String ffmpegExecutable = 'ffmpeg',
    void Function(VideoAudioExtractionProgress progress)? onProgress,
    VideoAudioExtractionCancelToken? cancelToken,
  }) async {
    if (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux) {
      throw UnsupportedError('电影视频抽音仅支持桌面端（Windows / macOS / Linux）');
    }
    if (!await File(videoPath).exists()) {
      throw FileSystemException('视频文件不存在', videoPath);
    }

    final outputFile = File(outputWavPath);
    await outputFile.parent.create(recursive: true);
    final tempPath = '$outputWavPath.part.wav';
    final tempFile = File(tempPath);
    if (await tempFile.exists()) {
      await tempFile.delete();
    }

    final resolvedFfmpeg = VideoAudioProbeService.resolveFfmpegExecutable(
      ffmpegExecutable,
    );
    final args = buildExtractArguments(
      videoPath: videoPath,
      outputWavPath: tempPath,
      track: track,
    );

    final starter = processStarter ?? _defaultStartProcess;
    final process = await starter(resolvedFfmpeg, args);
    final stderrBuffer = StringBuffer();

    cancelToken?.attach(() {
      try {
        process.kill();
      } catch (_) {
        // Process may have already terminated before kill() ran.
      }
    });

    final stdoutSub = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          final processed = parseProgressLine(line);
          if (processed != null && onProgress != null) {
            final totalUs = totalDuration?.inMicroseconds ?? 0;
            final ratio = totalUs > 0
                ? (processed.inMicroseconds / totalUs).clamp(0.0, 0.99)
                : 0.0;
            onProgress(
              VideoAudioExtractionProgress(
                progress: ratio,
                processedDuration: processed,
                totalDuration: totalDuration,
                message: totalUs > 0
                    ? '正在抽取音频 ${(ratio * 100).round()}%'
                    : '正在抽取音频 ${_formatClock(processed)}',
              ),
            );
          }
        });

    final stderrSub = process.stderr
        .transform(utf8.decoder)
        .listen(stderrBuffer.write);

    final exitCode = await process.exitCode;
    await stdoutSub.cancel();
    await stderrSub.cancel();

    if (cancelToken?.isCancelled ?? false) {
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
      throw StateError('已取消视频音频抽取');
    }

    if (exitCode != 0 || !await tempFile.exists()) {
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
      final detail = stderrBuffer.toString().trim();
      throw ProcessException(
        resolvedFfmpeg,
        args,
        detail.isEmpty ? 'FFmpeg 抽音失败（退出码 $exitCode）' : detail,
        exitCode,
      );
    }

    if (await outputFile.exists()) {
      await outputFile.delete();
    }
    final finalized = await tempFile.rename(outputWavPath);
    onProgress?.call(
      VideoAudioExtractionProgress(
        progress: 1.0,
        processedDuration: totalDuration ?? Duration.zero,
        totalDuration: totalDuration,
        message: '音频抽取完成',
      ),
    );
    return finalized;
  }

  static Future<Process> _defaultStartProcess(
    String executable,
    List<String> args,
  ) {
    return Process.start(executable, args);
  }

  static String _formatClock(Duration d) {
    final totalSeconds = d.inSeconds;
    final h = (totalSeconds ~/ 3600).toString().padLeft(2, '0');
    final m = ((totalSeconds % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }
}
