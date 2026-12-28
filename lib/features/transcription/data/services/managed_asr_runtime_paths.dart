import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../domain/models/transcription_models.dart';

/// Resolves managed ASR runtime directories, executables, files, and readiness
/// markers on disk.
class ManagedAsrRuntimePaths {
  final Future<Directory> Function()? managedRootResolver;
  final String managedRuntimeBuildRevision;

  const ManagedAsrRuntimePaths({
    this.managedRootResolver,
    required this.managedRuntimeBuildRevision,
  });

  String get qwenName => Platform.isWindows ? 'qwen3-asr.exe' : 'qwen3-asr';
  String get whisperName =>
      Platform.isWindows ? 'whisper-cli.exe' : 'whisper-cli';
  String get ffmpegName => Platform.isWindows ? 'ffmpeg.exe' : 'ffmpeg';

  Future<Directory> managedRoot() async {
    final injected = managedRootResolver;
    if (injected != null) {
      final root = await injected();
      await root.create(recursive: true);
      return root;
    }
    final support = await getApplicationSupportDirectory();
    final root = Directory(join(support.path, ['LyricForge', 'ASRRuntime']));
    await root.create(recursive: true);
    return root;
  }

  Future<void> ensureDirectories(Directory root) async {
    for (final relative in [
      ['downloads'],
      ['bundle'],
      ['ffmpeg'],
      ['models', 'whisper'],
      ['state'],
    ]) {
      await Directory(join(root.path, relative)).create(recursive: true);
    }
  }

  Future<String?> resolveExecutable(
    String configured, {
    required List<String> managedCandidates,
    required String commandName,
  }) async {
    final configuredValue = configured.trim();
    if (configuredValue.isNotEmpty) {
      if (looksLikePath(configuredValue)) {
        if (await File(configuredValue).exists()) return configuredValue;
      } else {
        final fromPath = await which(configuredValue);
        if (fromPath != null) return fromPath;
      }
    }

    for (final path in managedCandidates) {
      if (await File(path).exists()) return path;
    }

    return which(commandName);
  }

  Future<String?> resolveFile(
    String configured,
    String managedCandidate,
  ) async {
    final value = configured.trim();
    if (value.isNotEmpty && looksLikePath(value)) {
      final file = File(value);
      if (await file.exists()) return file.path;
    }
    if (await File(managedCandidate).exists()) return managedCandidate;
    return null;
  }

  Future<String?> which(String command) async {
    try {
      final result = Platform.isWindows
          ? await Process.run('where.exe', [command])
          : await Process.run('/usr/bin/which', [command]);
      if (result.exitCode != 0) return null;
      final line = result.stdout
          .toString()
          .split(RegExp(r'[\r\n]+'))
          .map((value) => value.trim())
          .firstWhere((value) => value.isNotEmpty, orElse: () => '');
      return line.isEmpty ? null : line;
    } catch (_) {
      return null;
    }
  }

  Future<File?> findFile(Directory root, String fileName) async {
    if (!await root.exists()) return null;
    await for (final entity in root.list(recursive: true)) {
      if (entity is! File) continue;
      final path = entity.path.replaceAll('\\', '/');
      final name = path.substring(path.lastIndexOf('/') + 1);
      if (name.toLowerCase() == fileName.toLowerCase()) {
        return entity;
      }
    }
    return null;
  }

  Future<bool> modelReferenceExists(String reference) async {
    final value = reference.trim();
    if (value.isEmpty || !looksLikePath(value)) return false;
    final type = await FileSystemEntity.type(value, followLinks: true);
    return type != FileSystemEntityType.notFound;
  }

  Future<bool> qwenMarkerMatches(
    File marker,
    TranscriptionConfig config,
  ) async {
    if (!await marker.exists()) return false;
    try {
      final decoded = jsonDecode(await marker.readAsString());
      if (decoded is! Map) return false;
      return decoded['qwenModel'] == config.qwenModelPath &&
          decoded['alignerModel'] == config.qwenAlignerModelPath &&
          decoded['device'] == config.qwenDevice &&
          decoded['dtype'] == config.qwenDtype &&
          decoded['runtimePatchRevision'] == managedRuntimeBuildRevision;
    } catch (_) {
      return false;
    }
  }

  File managedRuntimeBuildMarker(Directory root) {
    return File(join(root.path, ['state', 'runtime-build-revision.txt']));
  }

  Future<bool> managedRuntimeBuildIsCurrent(Directory root) async {
    final marker = managedRuntimeBuildMarker(root);
    if (!await marker.exists()) return false;
    try {
      return (await marker.readAsString()).trim() ==
          managedRuntimeBuildRevision;
    } catch (_) {
      return false;
    }
  }

  bool isManagedRuntimeExecutable(
    String? executable,
    Directory root,
    String name,
  ) {
    if (executable == null || executable.trim().isEmpty) return false;
    String normalize(String path) {
      final absolute = File(path).absolute.path;
      return Platform.isWindows ? absolute.toLowerCase() : absolute;
    }

    return normalize(executable) ==
        normalize(join(root.path, ['bundle', 'bin', name]));
  }

  File qwenReadyMarker(Directory root, TranscriptionProfilePreference profile) {
    return File(join(root.path, ['state', 'qwen_${profile.name}.ready.json']));
  }

  String qwenModelLabel(String modelReference) {
    return modelReference.toLowerCase().contains('0.6b')
        ? 'Qwen3-ASR 0.6B 模型'
        : 'Qwen3-ASR 1.7B 模型';
  }

  bool looksLikePath(String value) {
    return value.contains('/') ||
        value.contains('\\') ||
        (value.length > 2 && value[1] == ':');
  }

  Future<void> makeExecutable(String path) async {
    final result = await Process.run('/bin/chmod', ['+x', path]);
    if (result.exitCode != 0) {
      throw TranscriptionException(
        '无法设置运行权限',
        details: result.stderr.toString(),
      );
    }
  }

  String join(String base, List<String> parts) {
    var current = base;
    for (final part in parts) {
      if (current.endsWith(Platform.pathSeparator)) {
        current += part;
      } else {
        current += Platform.pathSeparator + part;
      }
    }
    return current;
  }
}
