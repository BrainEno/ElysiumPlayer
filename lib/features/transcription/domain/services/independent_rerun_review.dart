import '../../../project/domain/models/project_manifest.dart';
import '../models/independent_rerun_models.dart';

/// Domain contract for 重跑识别 (round 68): presentation reviews independent
/// engine reruns only through this interface; the data layer owns the
/// workflow and the bounded candidate store behind it. The ratchet in
/// `architecture_layer_imports_contract_test.dart` forbids presentation
/// from importing those data implementations directly (#232).
abstract interface class IndependentRerunReview {
  /// Where the single active run currently stands.
  IndependentRerunPhase get phase;

  /// Runs exactly one chosen engine over the whole file and returns the
  /// saved candidate pair. Writes nothing to the project or its lyrics.
  Future<SavedRerunCandidate> run({
    required String projectId,
    required IndependentRerunEngine engine,
  });

  /// Requests cancellation of the active run; true when one was running.
  Future<bool> cancel();

  /// The saved review candidates of [project], oldest first. Corrupt
  /// metadata fails closed and reads as empty.
  List<SavedRerunCandidate> readSavedRerunCandidates(ProjectManifest project);

  /// Removes one saved candidate. Fails closed on corrupt metadata; no
  /// item is ever silently replaced or evicted.
  Future<void> discardRerunCandidate({
    required ProjectManifest project,
    required String candidateId,
  });
}
