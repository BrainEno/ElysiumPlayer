import 'dart:convert';
import 'dart:io';

import '../../../project/domain/models/movie_subtitle_models.dart';
import '../../domain/models/spoken_language.dart';
import '../../domain/services/video_subtitle_media_gateways.dart';

/// Probes a desktop video container (`.mkv`, `.mp4`, `.mov`, `.avi`, `.ts`, ...)
/// via `ffprobe` (with `ffmpeg -i` fallback) to list all audio tracks and
/// duration before extraction.
class VideoAudioProbeService implements VideoAudioProbeGateway {
  const VideoAudioProbeService({this.processRunner});

  final Future<ProcessResult> Function(String executable, List<String> args)?
  processRunner;

  @override
  Future<VideoProbeResult> probe(
    String videoPath, {
    String ffmpegExecutable = 'ffmpeg',
  }) async {
    final trimmed = videoPath.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('视频路径不能为空');
    }
    if (!await File(trimmed).exists()) {
      throw FileSystemException('视频文件不存在', trimmed);
    }

    final runner = processRunner ?? _defaultRunProcess;
    final ffprobeExecutable = resolveFfprobeExecutable(ffmpegExecutable);

    try {
      final result = await runner(ffprobeExecutable, <String>[
        '-v',
        'error',
        '-show_entries',
        'format=duration,format_name',
        '-show_entries',
        'stream=index,codec_type,codec_name,channels,sample_rate'
            ':stream_tags=language,title'
            ':stream_disposition=default',
        '-of',
        'json',
        trimmed,
      ]);
      if (result.exitCode == 0) {
        final stdoutText = result.stdout?.toString() ?? '';
        if (stdoutText.trim().isNotEmpty) {
          return parseFfprobeJson(stdoutText, trimmed);
        }
      }
    } on ProcessException {
      // Fall back to `ffmpeg -i` below when `ffprobe` is absent.
    }

    // Fallback: parse `ffmpeg -i <video>` stderr stream listing.
    final resolvedFfmpeg = resolveFfmpegExecutable(ffmpegExecutable);
    final ffmpegResult = await runner(resolvedFfmpeg, <String>[
      '-hide_banner',
      '-i',
      trimmed,
    ]);
    final stderrText = ffmpegResult.stderr?.toString() ?? '';
    final parsed = parseFfmpegStderr(stderrText, trimmed);
    if (parsed.audioTracks.isEmpty && parsed.duration == null) {
      throw ProcessException(
        resolvedFfmpeg,
        <String>['-i', trimmed],
        '无法解析视频音轨，请确认 FFmpeg / FFprobe 已安装并可访问该文件。',
        ffmpegResult.exitCode,
      );
    }
    return parsed;
  }

  /// Resolves `ffprobe` next to a configured `ffmpeg` binary, falling back to
  /// common macOS Homebrew paths or bare `ffprobe` on PATH.
  static String resolveFfprobeExecutable(String ffmpegExecutable) {
    final trimmed = ffmpegExecutable.trim();
    if (trimmed.isNotEmpty && trimmed != 'ffmpeg' && trimmed != 'ffmpeg.exe') {
      final normalized = trimmed.replaceAll(r'\', '/');
      final lastSlash = normalized.lastIndexOf('/');
      if (lastSlash >= 0) {
        final dir = trimmed.substring(0, lastSlash);
        final sep = trimmed.contains(r'\') ? r'\' : '/';
        final isExe = trimmed.toLowerCase().endsWith('.exe');
        final sibling = '$dir$sep${isExe ? 'ffprobe.exe' : 'ffprobe'}';
        if (File(sibling).existsSync()) {
          return sibling;
        }
      }
    }
    if (Platform.isMacOS) {
      for (final candidate in const <String>[
        '/opt/homebrew/bin/ffprobe',
        '/usr/local/bin/ffprobe',
      ]) {
        if (File(candidate).existsSync()) return candidate;
      }
    }
    return Platform.isWindows ? 'ffprobe.exe' : 'ffprobe';
  }

  /// Resolves `ffmpeg` executable with macOS Homebrew fallback.
  static String resolveFfmpegExecutable(String ffmpegExecutable) {
    final trimmed = ffmpegExecutable.trim();
    if (trimmed.isNotEmpty && trimmed != 'ffmpeg' && trimmed != 'ffmpeg.exe') {
      return trimmed;
    }
    if (Platform.isMacOS) {
      for (final candidate in const <String>[
        '/opt/homebrew/bin/ffmpeg',
        '/usr/local/bin/ffmpeg',
      ]) {
        if (File(candidate).existsSync()) return candidate;
      }
    }
    return trimmed.isEmpty
        ? (Platform.isWindows ? 'ffmpeg.exe' : 'ffmpeg')
        : trimmed;
  }

  /// Pure parser for `ffprobe -of json` output.
  static VideoProbeResult parseFfprobeJson(String jsonText, String videoPath) {
    final decoded = jsonDecode(jsonText);
    if (decoded is! Map<String, dynamic>) {
      return VideoProbeResult(videoPath: videoPath, audioTracks: const []);
    }

    Duration? containerDuration;
    String? formatName;
    final format = decoded['format'];
    if (format is Map) {
      formatName = format['format_name']?.toString();
      final rawDuration = double.tryParse(format['duration']?.toString() ?? '');
      if (rawDuration != null && rawDuration.isFinite && rawDuration > 0) {
        containerDuration = Duration(
          milliseconds: (rawDuration * 1000).round(),
        );
      }
    }

    final rawStreams = decoded['streams'];
    final tracks = <VideoAudioTrack>[];
    if (rawStreams is List) {
      var audioOrder = 0;
      for (final item in rawStreams) {
        if (item is! Map) continue;
        final codecType = item['codec_type']?.toString().toLowerCase();
        if (codecType != 'audio') continue;

        final streamIndex = item['index'] is int
            ? item['index'] as int
            : int.tryParse(item['index']?.toString() ?? '') ?? audioOrder;
        final codecName = item['codec_name']?.toString() ?? 'unknown';
        final channels = item['channels'] is int
            ? item['channels'] as int
            : int.tryParse(item['channels']?.toString() ?? '');
        final sampleRate = item['sample_rate'] is int
            ? item['sample_rate'] as int
            : int.tryParse(item['sample_rate']?.toString() ?? '');

        final tags = item['tags'] is Map
            ? Map<String, dynamic>.from(item['tags'] as Map)
            : const <String, dynamic>{};
        final rawLanguage =
            tags['language']?.toString() ?? tags['LANGUAGE']?.toString();
        final language = SpokenLanguagePolicy.normalizeIsoLanguage(rawLanguage);
        final title = (tags['title'] ?? tags['TITLE'])?.toString().trim();

        final disposition = item['disposition'] is Map
            ? Map<String, dynamic>.from(item['disposition'] as Map)
            : const <String, dynamic>{};
        final isDefault =
            disposition['default'] == 1 || disposition['default'] == true;

        Duration? streamDuration;
        final rawStreamDur = double.tryParse(
          item['duration']?.toString() ?? '',
        );
        if (rawStreamDur != null && rawStreamDur.isFinite && rawStreamDur > 0) {
          streamDuration = Duration(
            milliseconds: (rawStreamDur * 1000).round(),
          );
        }

        tracks.add(
          VideoAudioTrack(
            streamIndex: streamIndex,
            audioTrackOrder: audioOrder,
            codecName: codecName,
            language: language,
            title: title != null && title.isNotEmpty ? title : null,
            channels: channels,
            sampleRate: sampleRate,
            duration: streamDuration ?? containerDuration,
            isDefault: isDefault,
          ),
        );
        audioOrder++;
      }
    }

    return VideoProbeResult(
      videoPath: videoPath,
      audioTracks: List<VideoAudioTrack>.unmodifiable(tracks),
      duration: containerDuration,
      formatName: formatName,
    );
  }

  /// Pure fallback parser for `ffmpeg -i <video>` stderr output.
  static VideoProbeResult parseFfmpegStderr(
    String stderrText,
    String videoPath,
  ) {
    Duration? duration;
    final durMatch = RegExp(
      r'Duration:\s*(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,3}))?',
    ).firstMatch(stderrText);
    if (durMatch != null) {
      final h = int.parse(durMatch.group(1)!);
      final m = int.parse(durMatch.group(2)!);
      final s = int.parse(durMatch.group(3)!);
      final frac = (durMatch.group(4) ?? '0').padRight(3, '0');
      duration = Duration(
        hours: h,
        minutes: m,
        seconds: s,
        milliseconds: int.parse(frac.substring(0, 3)),
      );
    }

    final tracks = <VideoAudioTrack>[];
    final streamRegex = RegExp(
      r'Stream #0:(\d+)(?:\(([^)]+)\))?:\s*Audio:\s*([a-zA-Z0-9_]+)(.*)',
    );
    var audioOrder = 0;
    for (final line in stderrText.split(RegExp(r'\r?\n'))) {
      final match = streamRegex.firstMatch(line);
      if (match == null) continue;
      final streamIndex = int.parse(match.group(1)!);
      final rawLang = match.group(2);
      final codec = match.group(3) ?? 'unknown';
      final rest = match.group(4) ?? '';
      final srMatch = RegExp(r'(\d+)\s*Hz').firstMatch(rest);
      final sampleRate = srMatch != null
          ? int.tryParse(srMatch.group(1)!)
          : null;
      final isDefault = rest.toLowerCase().contains('(default)');

      int? channels;
      if (rest.contains('mono')) {
        channels = 1;
      } else if (rest.contains('stereo')) {
        channels = 2;
      } else if (rest.contains('5.1')) {
        channels = 6;
      } else if (rest.contains('7.1')) {
        channels = 8;
      }

      tracks.add(
        VideoAudioTrack(
          streamIndex: streamIndex,
          audioTrackOrder: audioOrder,
          codecName: codec,
          language: SpokenLanguagePolicy.normalizeIsoLanguage(rawLang),
          channels: channels,
          sampleRate: sampleRate,
          duration: duration,
          isDefault: isDefault,
        ),
      );
      audioOrder++;
    }

    return VideoProbeResult(
      videoPath: videoPath,
      audioTracks: List<VideoAudioTrack>.unmodifiable(tracks),
      duration: duration,
    );
  }

  static Future<ProcessResult> _defaultRunProcess(
    String executable,
    List<String> args,
  ) {
    return Process.run(executable, args);
  }
}
