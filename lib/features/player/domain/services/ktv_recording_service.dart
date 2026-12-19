import '../../../project/domain/models/project_manifest.dart';
import '../models/ktv_recording_session.dart';
import 'mix_headroom_policy.dart';

abstract class KtvRecordingService {
  Stream<KtvRecordingState> get stateStream;
  KtvRecordingState get currentState;

  Future<void> startRecording(ProjectManifest project);
  Future<KtvRecordingSession?> stopRecording();

  Future<KtvRecordingSession> exportMix(
    KtvRecordingSession session, {
    double voiceVolume = 1.0,
    double? backingVolume,
    MixHeadroomPolicy policy = MixHeadroomPolicy.defaultPolicy,
  });

  /// Re-measures an already-exported mix in place (round 70): takes
  /// exported before peak measurement existed get their honest verdict
  /// without re-rendering or touching the audio.
  Future<KtvRecordingSession> remeasureMix(KtvRecordingSession session);

  /// The guard choice the export sheet should open with, and where it is
  /// remembered. Lives on this service because the headroom policy IS
  /// part of the export contract (round 70) — not a UI-only toggle.
  Future<MixHeadroomPolicy> preferredExportPolicy();
  Future<void> setPreferredExportPolicy(MixHeadroomPolicy policy);

  Future<void> dispose();
}
