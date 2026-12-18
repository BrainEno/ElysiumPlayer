import 'dart:io';

import '../../domain/online/source_health.dart';
import '../../domain/proofreading/proofread_outcome_journal.dart';
import 'file_proofread_outcome_journal.dart';
import 'file_source_health_store.dart';

/// Data implementation of the [OnlineLyricDiagnostics] facade (round 69):
/// runs the source probe, keeps its history, and holds the proofread
/// outcome journal shared with the editor's 一键校对 flow.
///
/// Both stores live in one folder passed by the assembly (the app's support
/// data, own directory), so 「清除诊断」 never erases the collected evidence.
class OnlineLyricDiagnosticsService implements OnlineLyricDiagnostics {
  OnlineLyricDiagnosticsService({
    required Future<Directory> Function() directory,
    required this.probe,
  }) : _snapshots = FileSourceHealthStore(directory: directory),
       outcomeJournal = FileProofreadOutcomeJournal(directory: directory);

  final OnlineLyricSourceHealthProbe probe;
  final FileSourceHealthStore _snapshots;

  /// The journal shared with the editor, so what the dialog shows is
  /// exactly what the runs wrote.
  final FileProofreadOutcomeJournal outcomeJournal;

  @override
  Future<SourceHealthSnapshot> runProbe() async {
    final snapshot = await probe.probeAll();
    await _snapshots.add(snapshot);
    return snapshot;
  }

  @override
  Future<List<SourceHealthSnapshot>> loadSnapshots() {
    return _snapshots.loadSnapshots();
  }

  @override
  Future<List<ProofreadRunRecord>> loadOutcomes() {
    return outcomeJournal.loadRecent();
  }

  @override
  Future<void> clearHistory() async {
    await _snapshots.clear();
    await outcomeJournal.clear();
  }
}
