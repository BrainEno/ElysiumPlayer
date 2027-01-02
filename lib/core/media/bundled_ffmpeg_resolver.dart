import 'dart:io';

/// Resolves sandbox-safe FFmpeg / FFprobe executables bundled inside a macOS
/// `.app` bundle (`Contents/Helpers/ffmpeg`, `Contents/Frameworks/ffmpeg`, or
/// `Contents/MacOS/ffmpeg`), falling back to configured or system binaries.
///
/// Under macOS App Sandbox (`com.apple.security.app-sandbox = true`), spawning
/// external Homebrew/system binaries such as `/opt/homebrew/bin/ffmpeg` fails
/// with `ProcessException: Operation not permitted`. A helper signed with
/// `com.apple.security.app-sandbox` + `com.apple.security.inherit` inside the
/// App Bundle executes cleanly inside the inherited sandbox (#623).
class BundledFfmpegResolver {
  const BundledFfmpegResolver._();

  static const List<String> _externalMacosPrefixes = <String>[
    '/opt/homebrew/',
    '/usr/local/',
    '/opt/local/',
    '/usr/bin/',
  ];

  /// Returns candidate helper paths inside a macOS `.app` bundle derived from
  /// [resolvedExecutable] (defaults to [Platform.resolvedExecutable]).
  static List<String> macosBundledCandidates(
    String toolName, {
    String? resolvedExecutable,
  }) {
    final normalizedName = toolName.trim();
    if (normalizedName.isEmpty) return const <String>[];

    final executable = (resolvedExecutable ?? Platform.resolvedExecutable)
        .replaceAll('\\', '/');
    final marker = '.app/Contents/MacOS/';
    final markerIndex = executable.indexOf(marker);
    if (markerIndex < 0) return const <String>[];

    final contentsDir = executable.substring(
      0,
      markerIndex + '.app/Contents'.length,
    );
    return <String>[
      '$contentsDir/Helpers/$normalizedName',
      '$contentsDir/Frameworks/$normalizedName',
      '$contentsDir/MacOS/$normalizedName',
    ];
  }

  /// Finds the first existing bundled helper inside the macOS `.app` bundle.
  /// Returns `null` on non-macOS platforms or when no helper is bundled.
  static String? resolveBundledExecutable(
    String toolName, {
    String? resolvedExecutable,
    bool? isMacOS,
    bool Function(String path)? fileExists,
  }) {
    final macOS = isMacOS ?? Platform.isMacOS;
    if (!macOS) return null;
    final exists = fileExists ?? _defaultFileExists;
    for (final candidate in macosBundledCandidates(
      toolName,
      resolvedExecutable: resolvedExecutable,
    )) {
      if (exists(candidate)) {
        return candidate;
      }
    }
    return null;
  }

  /// Resolves the best `ffmpeg` executable path, preferring the macOS App
  /// Bundle helper over bare commands or external Homebrew paths that are
  /// blocked by App Sandbox.
  static String resolveFfmpeg({
    String? configured,
    String? bundledOverride,
    String? resolvedExecutable,
    bool? isMacOS,
    bool? isWindows,
    bool Function(String path)? fileExists,
  }) {
    final macOS = isMacOS ?? Platform.isMacOS;
    final windows = isWindows ?? Platform.isWindows;
    final exists = fileExists ?? _defaultFileExists;
    final trimmed = configured?.trim() ?? '';
    final normalizedOverride = bundledOverride?.trim();
    final bundled =
        (normalizedOverride != null && normalizedOverride.isNotEmpty)
        ? normalizedOverride
        : resolveBundledExecutable(
            'ffmpeg',
            resolvedExecutable: resolvedExecutable,
            isMacOS: macOS,
            fileExists: exists,
          );

    final isBareCommand =
        trimmed.isEmpty ||
        trimmed.toLowerCase() == 'ffmpeg' ||
        trimmed.toLowerCase() == 'ffmpeg.exe';

    if (!isBareCommand) {
      if (macOS && bundled != null && isExternalMacosSystemPath(trimmed)) {
        return bundled;
      }
      return trimmed;
    }

    if (bundled != null) {
      return bundled;
    }

    if (macOS) {
      for (final candidate in const <String>[
        '/opt/homebrew/bin/ffmpeg',
        '/usr/local/bin/ffmpeg',
      ]) {
        if (exists(candidate)) return candidate;
      }
    }

    return trimmed.isEmpty ? (windows ? 'ffmpeg.exe' : 'ffmpeg') : trimmed;
  }

  /// Resolves the best `ffprobe` executable path, preferring the macOS App
  /// Bundle helper, then a sibling next to [configuredFfmpeg], then Homebrew.
  static String resolveFfprobe({
    String? configuredFfmpeg,
    String? resolvedExecutable,
    bool? isMacOS,
    bool? isWindows,
    bool Function(String path)? fileExists,
  }) {
    final macOS = isMacOS ?? Platform.isMacOS;
    final windows = isWindows ?? Platform.isWindows;
    final exists = fileExists ?? _defaultFileExists;
    final bundled = resolveBundledExecutable(
      'ffprobe',
      resolvedExecutable: resolvedExecutable,
      isMacOS: macOS,
      fileExists: exists,
    );
    if (bundled != null) {
      return bundled;
    }

    final trimmed = configuredFfmpeg?.trim() ?? '';
    final isBare =
        trimmed.isEmpty ||
        trimmed.toLowerCase() == 'ffmpeg' ||
        trimmed.toLowerCase() == 'ffmpeg.exe';
    if (!isBare) {
      final normalized = trimmed.replaceAll('\\', '/');
      final lastSlash = normalized.lastIndexOf('/');
      if (lastSlash >= 0) {
        final dir = trimmed.substring(0, lastSlash);
        final sep = trimmed.contains('\\') ? '\\' : '/';
        final isExe = trimmed.toLowerCase().endsWith('.exe');
        final sibling = '$dir$sep${isExe ? 'ffprobe.exe' : 'ffprobe'}';
        if (exists(sibling)) {
          return sibling;
        }
      }
    }

    if (macOS) {
      for (final candidate in const <String>[
        '/opt/homebrew/bin/ffprobe',
        '/usr/local/bin/ffprobe',
      ]) {
        if (exists(candidate)) return candidate;
      }
    }

    return windows ? 'ffprobe.exe' : 'ffprobe';
  }

  /// Returns true when [path] points into a standard external macOS system or
  /// Homebrew location outside the App Bundle and Sandbox Container.
  static bool isExternalMacosSystemPath(String path) {
    final normalized = path.trim().replaceAll('\\', '/');
    for (final prefix in _externalMacosPrefixes) {
      if (normalized.startsWith(prefix)) return true;
    }
    return false;
  }

  /// Returns true when [error] looks like macOS App Sandbox refusing to spawn
  /// an external executable (`EPERM` / `Operation not permitted`).
  static bool isSandboxPermissionError(Object error) {
    if (error is! ProcessException) return false;
    final message = error.message.toLowerCase();
    return message.contains('operation not permitted') || error.errorCode == 1;
  }

  static bool _defaultFileExists(String path) => File(path).existsSync();
}
