import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../../../project/domain/models/lyric_document.dart';
import '../../domain/formats/lyric_format_codec.dart';
import '../../domain/services/lyric_file_export_service.dart';
import '../../domain/services/multiformat_lyric_export_service.dart';
import 'local_lyric_file_export_service.dart';
import 'multiformat_lyric_file_io.dart';

/// Prompts the user for a target save path (injectable for tests).
typedef SaveFilePathPicker =
    Future<String?> Function({
      required String dialogTitle,
      required String fileName,
      required String? initialDirectory,
      required List<String> allowedExtensions,
      Uint8List? bytes,
    });

/// Desktop & mobile implementation of [MultiformatLyricExportService] backed
/// by [MultiformatLyricFileIo] (per-path keyed lock, SHA-256 verification,
/// transaction journal, and Win32 `ReplaceFileW` on Windows).
class LocalMultiformatLyricExportService
    implements MultiformatLyricExportService {
  final MultiformatLyricFileIo fileIo;
  final Future<String?> Function()? initialDirectory;
  final SaveFilePathPicker? pickSavePath;

  const LocalMultiformatLyricExportService({
    this.fileIo = const MultiformatLyricFileIo(),
    this.initialDirectory,
    this.pickSavePath,
  });

  Future<String?> _resolveInitialDirectory() async {
    final resolve = initialDirectory;
    if (resolve == null) return null;
    try {
      final path = await resolve();
      if (path == null || !await Directory(path).exists()) return null;
      return path;
    } on Exception {
      return null;
    }
  }

  @override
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
  }) async {
    try {
      final folder = await _resolveInitialDirectory();
      final extension = format.defaultExtension.replaceFirst(
        RegExp(r'^\.'),
        '',
      );
      final fileName = LocalLyricFileExportService.normalizedFileName(
        suggestedFileName,
        extension,
      );
      final baseMeta = LyricFormatMetadata.fromDocument(document);
      final options = LyricSerializeOptions(
        includeWordTimings: includeWordTimings && format.supportsWordTiming,
        applyGlobalOffset: applyGlobalOffset,
        metadata: LyricFormatMetadata(
          title: title ?? baseMeta.title,
          artist: artist ?? baseMeta.artist,
          album: album ?? baseMeta.album,
          author: baseMeta.author,
          language: baseMeta.language,
          offset: baseMeta.offset,
          extraTags: baseMeta.extraTags,
        ),
      );

      final isDesktop =
          Platform.isWindows || Platform.isMacOS || Platform.isLinux;
      final picker = pickSavePath ?? _defaultPickSavePath;

      // On desktop, omit `bytes` from the save picker so the file is written
      // exclusively through MultiformatLyricFileIo's crash-safe atomic path.
      Uint8List? mobileBytes;
      if (!isDesktop) {
        final effectiveDoc = polishWordTimings
            ? fileIo.polisher.polish(document).document
            : document;
        final content = fileIo.registry
            .codecFor(format)
            .serialize(effectiveDoc, options: options);
        mobileBytes = Uint8List.fromList(utf8.encode(content));
      }

      final chosenPath = await picker(
        dialogTitle: '导出 ${format.displayName}',
        fileName: fileName,
        initialDirectory: folder,
        allowedExtensions: [extension],
        bytes: mobileBytes,
      );
      if (chosenPath == null || chosenPath.trim().isEmpty) return null;

      if (isDesktop) {
        await fileIo.writeFile(
          path: chosenPath,
          document: document,
          format: format,
          options: options,
          polishKaraokeWords: polishWordTimings,
        );
      }

      return MultiformatExportResult(
        outputPath: chosenPath,
        format: format,
        lineCount: document.lines.length,
        polishedWordTimings: polishWordTimings,
      );
    } on LyricExportException {
      rethrow;
    } catch (error) {
      throw LyricExportException('导出 ${format.displayName} 失败', cause: error);
    }
  }

  @override
  Future<int> recoverPendingTransactions() async {
    final folder = await _resolveInitialDirectory();
    if (folder == null) return 0;
    try {
      final results = await fileIo.recoverDirectory(folder);
      return results.where((r) => r.recoveryPerformed).length;
    } catch (_) {
      return 0;
    }
  }

  static Future<String?> _defaultPickSavePath({
    required String dialogTitle,
    required String fileName,
    required String? initialDirectory,
    required List<String> allowedExtensions,
    Uint8List? bytes,
  }) {
    return FilePicker.platform.saveFile(
      dialogTitle: dialogTitle,
      fileName: fileName,
      initialDirectory: initialDirectory,
      type: FileType.custom,
      allowedExtensions: allowedExtensions,
      bytes: bytes,
    );
  }
}
