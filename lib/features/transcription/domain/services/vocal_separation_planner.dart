import '../../../project/domain/models/audio_asset.dart';
import '../models/vocal_separation_models.dart';

enum VocalSeparationAction { run, reuse, skip }

/// Honest snapshot of which vocal separation model families are actually
/// installed and runnable in the current local environment.
class VocalSeparationBackendAvailability {
  final Set<VocalSeparationModelFamily> installedFamilies;
  final String backendLabel;

  const VocalSeparationBackendAvailability({
    required this.installedFamilies,
    this.backendLabel = 'bundled-htdemucs',
  });

  /// Default honest probe when no external RoFormer (`audio-separator` / ONNX)
  /// weights have been verified on disk.
  static const VocalSeparationBackendAvailability bundledHtdemucsOnly =
      VocalSeparationBackendAvailability(
        installedFamilies: {
          VocalSeparationModelFamily.htdemucs,
          VocalSeparationModelFamily.defaultBundled,
        },
        backendLabel: 'bundled-htdemucs',
      );
}

/// Resolution outcome mapping a requested [VocalSeparationModelFamily] onto an
/// actually runnable family without falsely claiming an uninstalled model ran.
class VocalSeparationModelResolution {
  final VocalSeparationModelFamily requestedFamily;
  final VocalSeparationModelFamily effectiveFamily;
  final bool didFallback;
  final String? fallbackReason;

  const VocalSeparationModelResolution({
    required this.requestedFamily,
    required this.effectiveFamily,
    required this.didFallback,
    this.fallbackReason,
  });
}

class VocalSeparationPlan {
  final VocalSeparationAction action;
  final VocalSeparationSkipReason? skipReason;

  /// The automatic stem to reuse when [action] is [VocalSeparationAction.reuse].
  final VocalStemMarker? reusable;

  /// Honest resolution of requested vs. actually runnable model family.
  final VocalSeparationModelResolution? modelResolution;

  const VocalSeparationPlan.run({this.modelResolution})
    : action = VocalSeparationAction.run,
      skipReason = null,
      reusable = null;

  const VocalSeparationPlan.reuse(
    VocalStemMarker marker, {
    this.modelResolution,
  }) : action = VocalSeparationAction.reuse,
       skipReason = null,
       reusable = marker;

  const VocalSeparationPlan.skip(
    VocalSeparationSkipReason reason, {
    this.modelResolution,
  }) : action = VocalSeparationAction.skip,
       skipReason = reason,
       reusable = null;
}

/// Facts about the song file the planner needs; gathered by the caller so the
/// decision itself stays free of I/O.
class VocalSeparationFacts {
  final bool sourceExists;
  final int sourceBytes;
  final DateTime? sourceModified;

  /// Whether `AudioAsset.vocalPath` points at an existing file.
  final bool vocalFileExists;

  /// Whether the automatic stem's accompaniment, if any, still exists.
  final bool accompanimentFileExists;

  const VocalSeparationFacts({
    required this.sourceExists,
    required this.sourceBytes,
    required this.sourceModified,
    required this.vocalFileExists,
    this.accompanimentFileExists = false,
  });
}

/// Decides whether a recognition run separates, reuses a stem or skips.
///
/// Order matters and is pinned by tests:
/// 1. the user's choice ([VocalSeparationPreference.off]);
/// 2. a vocal stem the user imported is never second-guessed;
/// 3. platform support, source availability and length;
/// 4. an automatic stem is reused only while both the song file (size and
///    modification time) and the separator revision are unchanged, and,
///    when the caller needs the accompaniment (D-060), while that file is
///    still there.
class VocalSeparationPlanner {
  /// Separation memory grows with length (four stems of float stereo); songs
  /// longer than this are recognised from the mix.
  static const Duration maxDuration = Duration(minutes: 15);

  const VocalSeparationPlanner();

  /// Resolves [requestedFamily] honestly against [availability]. When RoFormer
  /// weights are not installed, falls back cleanly to `htdemucs` or
  /// `defaultBundled` with an explicit reason.
  VocalSeparationModelResolution resolveModelFamily({
    required VocalSeparationModelFamily requestedFamily,
    VocalSeparationBackendAvailability availability =
        VocalSeparationBackendAvailability.bundledHtdemucsOnly,
  }) {
    final effective = requestedFamily.resolveAvailable(
      availability.installedFamilies,
    );
    final didFallback = effective != requestedFamily;
    return VocalSeparationModelResolution(
      requestedFamily: requestedFamily,
      effectiveFamily: effective,
      didFallback: didFallback,
      fallbackReason: didFallback
          ? 'Requested ${requestedFamily.name} is not installed in '
                '${availability.backendLabel}; falling back to ${effective.name}.'
          : null,
    );
  }

  VocalSeparationPlan plan({
    required AudioAsset audio,
    required VocalSeparationPreference preference,
    required bool platformSupported,
    required String separatorRevision,
    required VocalSeparationFacts facts,
    bool requireAccompaniment = false,
    VocalSeparationProvider provider = VocalSeparationProvider.auto,
    VocalSeparationModelFamily modelFamily =
        VocalSeparationModelFamily.defaultBundled,
    VocalSeparationBackendAvailability? backendAvailability,
  }) {
    final modelResolution = backendAvailability == null
        ? VocalSeparationModelResolution(
            requestedFamily: modelFamily,
            effectiveFamily: modelFamily,
            didFallback: false,
          )
        : resolveModelFamily(
            requestedFamily: modelFamily,
            availability: backendAvailability,
          );
    final effectiveFamily = modelResolution.effectiveFamily;

    if (preference == VocalSeparationPreference.off) {
      return VocalSeparationPlan.skip(
        VocalSeparationSkipReason.disabled,
        modelResolution: modelResolution,
      );
    }
    final marker = VocalStemMarker.fromAudioMetadata(audio.metadata);
    final vocalPath = audio.vocalPath?.trim() ?? '';
    final automaticStem = marker != null && marker.vocalPath == vocalPath;
    if (vocalPath.isNotEmpty && facts.vocalFileExists && !automaticStem) {
      return VocalSeparationPlan.skip(
        VocalSeparationSkipReason.userProvidedVocal,
        modelResolution: modelResolution,
      );
    }
    if (!platformSupported) {
      return VocalSeparationPlan.skip(
        VocalSeparationSkipReason.unsupportedPlatform,
        modelResolution: modelResolution,
      );
    }
    if (!facts.sourceExists) {
      return VocalSeparationPlan.skip(
        VocalSeparationSkipReason.sourceMissing,
        modelResolution: modelResolution,
      );
    }
    final duration = audio.duration;
    if (duration != null && duration > maxDuration) {
      return VocalSeparationPlan.skip(
        VocalSeparationSkipReason.tooLong,
        modelResolution: modelResolution,
      );
    }
    final providerCompatible =
        provider == VocalSeparationProvider.auto ||
        (marker != null && marker.provider == provider.name);
    final modelFamilyCompatible =
        marker != null && marker.modelFamily == effectiveFamily;
    if (marker != null &&
        automaticStem &&
        facts.vocalFileExists &&
        (!requireAccompaniment || facts.accompanimentFileExists) &&
        providerCompatible &&
        modelFamilyCompatible &&
        marker.separatorRevision == separatorRevision &&
        marker.sourceFingerprint == fingerprintOf(audio.originalPath, facts)) {
      return VocalSeparationPlan.reuse(
        marker,
        modelResolution: modelResolution,
      );
    }
    return VocalSeparationPlan.run(modelResolution: modelResolution);
  }

  /// Identity of the song file a stem was made from. Size plus modification
  /// time catches a replaced or re-encoded file without hashing the song.
  static String fingerprintOf(String path, VocalSeparationFacts facts) {
    final modified = facts.sourceModified?.toUtc().millisecondsSinceEpoch ?? 0;
    return '${facts.sourceBytes}:$modified:$path';
  }
}
