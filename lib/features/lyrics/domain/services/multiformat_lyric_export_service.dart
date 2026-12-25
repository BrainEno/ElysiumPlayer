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

/// Domain contract for exporting a [LyricDocument] to any of the six supported
/// bidirectional formats (LRC, ELRC, ASS, SRT, VTT, TTML) with crash-safe
/// atomic file replacement and directory transaction recovery.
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

  /// Reconciles any pending crash-recovery transaction journals in the default
  /// export directory. Returns the number of recovered targets.
  Future<int> recoverPendingTransactions();
}
