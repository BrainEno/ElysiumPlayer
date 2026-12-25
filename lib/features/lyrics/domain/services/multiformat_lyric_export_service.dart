import '../../../project/domain/models/lyric_document.dart';
import '../formats/lyric_format_codec.dart';

/// Outcome returned after writing a multi-format lyric/karaoke file.
class MultiformatExportResult {
  final String outputPath;
  final LyricFileFormat format;
  final int lineCount;
  final bool polishedWordTimings;

  const MultiformatExportResult({
    required this.outputPath,
    required this.format,
    required this.lineCount,
    required this.polishedWordTimings,
  });
}

/// One diagnostic failure recorded while scanning or recovering a directory
/// during startup transaction recovery.
class MultiformatRecoveryFailure {
  final String path;
  final String reason;

  const MultiformatRecoveryFailure({required this.path, required this.reason});
}

/// Structured summary of a startup/manual multi-format transaction recovery run.
class MultiformatRecoveryReport {
  /// Number of target files whose pending transaction was actively reconciled.
  final int recoveredCount;

  /// Trusted directories that were scanned during this recovery pass.
  final List<String> scannedDirectories;

  /// Candidate directories skipped because they were missing, untrusted
  /// (e.g., relative, root, symlink, traversal), or unverifiable.
  final List<String> skippedDirectories;

  /// Target paths whose journals could not be auto-recovered and require
  /// manual user inspection (their backup files remain untouched).
  final List<String> manualInterventionTargets;

  /// Per-directory or per-target I/O / permission failures captured without
  /// aborting recovery of the remaining directories.
  final List<MultiformatRecoveryFailure> failures;

  const MultiformatRecoveryReport({
    required this.recoveredCount,
    this.scannedDirectories = const [],
    this.skippedDirectories = const [],
    this.manualInterventionTargets = const [],
    this.failures = const [],
  });

  static const MultiformatRecoveryReport empty = MultiformatRecoveryReport(
    recoveredCount: 0,
  );

  bool get hasDiagnostics =>
      failures.isNotEmpty || manualInterventionTargets.isNotEmpty;
}

/// Domain contract for exporting a [LyricDocument] to any of the six supported
/// bidirectional formats (LRC, ELRC, ASS, SRT, VTT, TTML) with crash-safe
/// atomic file replacement and startup transaction recovery.
///
/// **Recovery scope**:
/// Startup recovery reconciles pending `*.elysium_tx.json` journals in:
/// 1. The configured default export/library directory (and bounded immediate
///    subdirectories without following symbolic links), and
/// 2. Every custom desktop export directory recorded in the app-managed
///    recovery registry before each atomic write.
///
/// The service never recursively crawls arbitrary filesystem roots or untrusted
/// directories.
abstract class MultiformatLyricExportService {
  /// Prompts the user for a destination path and writes [document] atomically.
  ///
  /// Returns null if the user cancelled the save dialog.
  Future<MultiformatExportResult?> exportDocument(
    LyricDocument document, {
    required LyricFileFormat format,
    required String suggestedFileName,
    bool includeWordTimings = true,
    bool polishWordTimings = false,
    bool applyGlobalOffset = false,
    String? title,
    String? artist,
    String? album,
  });

  /// Reconciles pending crash-recovery transaction journals across all
  /// supported export directories and returns a structured diagnostic report.
  Future<MultiformatRecoveryReport> recoverPendingTransactionsWithReport();

  /// Reconciles pending crash-recovery transaction journals across all
  /// supported export directories. Returns the number of recovered targets.
  Future<int> recoverPendingTransactions();
}
