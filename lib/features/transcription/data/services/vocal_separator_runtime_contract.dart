import 'dart:io';

import '../../domain/models/transcription_models.dart';
import 'separator_manifest.dart';

/// A verified separator bundle on disk.
class VocalSeparatorInstallation {
  final String root;
  final SeparatorManifest manifest;

  const VocalSeparatorInstallation({
    required this.root,
    required this.manifest,
  });

  String get executablePath => _resolve(manifest.executable);
  String get modelPath => _resolve(manifest.modelFile);

  String _resolve(String relative) =>
      [root, ...relative.split('/')].join(Platform.pathSeparator);
}

class VocalSeparatorInstallException implements Exception {
  final String message;
  final String? details;

  const VocalSeparatorInstallException(this.message, {this.details});

  @override
  String toString() => details == null ? message : '$message ($details)';
}

/// Installs and locates the vocal separator (D-043).
abstract interface class VocalSeparatorRuntime {
  /// The separator revision whose stems this runtime produces.
  String get separatorRevision;

  /// Whether a separator bundle exists for this platform.
  bool get supportsCurrentPlatform;

  /// The installed bundle, or null when missing, stale or damaged.
  Future<VocalSeparatorInstallation?> inspect();

  /// Returns the installed bundle, downloading and verifying it first when
  /// needed. Throws [VocalSeparatorInstallException], or the cancellation
  /// [TranscriptionException] after [cancel].
  Future<VocalSeparatorInstallation> ensureInstalled({
    String proxy = '',
    void Function(double fraction, String message)? onProgress,
  });

  /// Aborts a download in progress.
  void cancel();
}
