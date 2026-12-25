import 'package:flutter/material.dart';

import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../../project/domain/repositories/project_repository.dart';
import '../../../project/domain/services/project_export_marker.dart';
import '../../domain/formats/lyric_format_codec.dart';
import '../../domain/services/lyric_export_encoder.dart';
import '../../domain/services/lyric_file_export_service.dart';
import '../../domain/services/multiformat_lyric_export_service.dart';
import '../widgets/lyric_export_dialog.dart';
import '../widgets/multiformat_export_dialog.dart';

/// Shows the export options dialog. Mirrors [showLyricExportDialog] so
/// tests can answer without a modal route.
typedef LyricExportRequestPrompt =
    Future<LyricExportRequest?> Function(
      BuildContext context, {
      required LyricDocument document,
      LyricExportFormat initialFormat,
      LyricExportOptions initialOptions,
      Duration? audioDuration,
      LyricExportMetadata metadata,
    });

/// Shows the 6-format bidirectional karaoke export dialog (PR #578).
typedef MultiformatExportRequestPrompt =
    Future<MultiformatExportRequest?> Function(
      BuildContext context, {
      required LyricDocument document,
      required LyricFileFormat initialFormat,
    });

Future<MultiformatExportRequest?> _defaultShowMultiformatExportDialog(
  BuildContext context, {
  required LyricDocument document,
  required LyricFileFormat initialFormat,
}) {
  return showDialog<MultiformatExportRequest>(
    context: context,
    builder: (_) => MultiformatExportDialog(
      document: document,
      initialFormat: initialFormat,
    ),
  );
}

/// Runs the export flow: format dialog, save dialog, result message.
///
/// Kept out of the editor screen so the screen stays a thin host. The last
/// chosen format and options are remembered for the coordinator's
/// lifetime, so exporting the same song again after another correction is
/// two clicks.
///
/// A successful export also records [ProcessingStage.exported] on the
/// project (D-089) so the 制作进度 card's 导出 step can finish; the
/// returned manifest carries the new revision for the caller to track.
class LyricExportCoordinator {
  LyricExportCoordinator({
    this.showRequest = showLyricExportDialog,
    this.showMultiformatRequest = _defaultShowMultiformatExportDialog,
  });

  /// The dialog the flow runs; tests substitute a plain function.
  final LyricExportRequestPrompt showRequest;

  /// The 6-format bidirectional export dialog; tests substitute a plain fn.
  final MultiformatExportRequestPrompt showMultiformatRequest;

  LyricExportFormat _format = LyricExportFormat.lrc;
  LyricExportOptions _options = const LyricExportOptions(lrcEndMarkers: true);
  LyricFileFormat _multiformat = LyricFileFormat.enhancedLrc;

  LyricExportFormat get lastFormat => _format;
  LyricExportOptions get lastOptions => _options;
  LyricFileFormat get lastMultiformat => _multiformat;

  /// Runs the export flow for [project]'s [document].
  ///
  /// Returns the manifest saved with [ProcessingStage.exported], or null
  /// when the dialog or the save was cancelled, the write failed, or the
  /// project is still a draft below [ProcessingStage.lyricsEdited] (its
  /// export leaves the production stage untouched).
  Future<ProjectManifest?> export(
    BuildContext context, {
    required LyricFileExportService service,
    required ProjectRepository projects,
    required ProjectManifest project,
    required LyricDocument? document,
  }) async {
    if (document == null || document.lines.isEmpty) return null;
    final metadata = LyricExportMetadata(
      title: project.name,
      artist: project.artist,
      album: project.album,
    );
    final request = await showRequest(
      context,
      document: document,
      initialFormat: _format,
      initialOptions: _options,
      audioDuration: project.audioAsset?.duration,
      metadata: metadata,
    );
    if (request == null || !context.mounted) return null;
    _format = request.format;
    _options = request.options;

    final messenger = ScaffoldMessenger.of(context);
    try {
      final path = await service.exportFile(
        document,
        format: request.format,
        suggestedFileName: project.name,
        options: request.options,
        metadata: metadata,
      );
      if (path == null) return null;
      var note = '';
      ProjectManifest? updated;
      try {
        updated = await ProjectExportMarker(projects).markExported(project);
      } on ProjectUpdateConflictException {
        note = '（制作进度未记录：工程同时有新改动，请再导出一次）';
      } catch (error) {
        note = '（制作进度记录失败：$error）';
      }
      messenger.showSnackBar(
        SnackBar(content: Text('${request.format.label}已导出：$path$note')),
      );
      return updated;
    } on LyricExportException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.toString())));
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('导出歌词失败：$error')));
    }
    return null;
  }

  /// Runs the crash-safe 6-format bidirectional export flow (LRC / ELRC /
  /// ASS / SRT / VTT / TTML) backed by [MultiformatLyricExportService].
  Future<ProjectManifest?> exportMultiformat(
    BuildContext context, {
    required MultiformatLyricExportService service,
    required ProjectRepository projects,
    required ProjectManifest project,
    required LyricDocument? document,
  }) async {
    if (document == null || document.lines.isEmpty) return null;
    final request = await showMultiformatRequest(
      context,
      document: document,
      initialFormat: _multiformat,
    );
    if (request == null || !context.mounted) return null;
    _multiformat = request.format;

    final messenger = ScaffoldMessenger.of(context);
    try {
      final result = await service.exportDocument(
        document,
        format: request.format,
        suggestedFileName: project.name,
        includeWordTimings: request.includeWordTimings,
        polishWordTimings: request.polishWordTimings,
        applyGlobalOffset: request.applyGlobalOffset,
        title: project.name,
        artist: project.artist,
        album: project.album,
      );
      if (result == null) return null;
      var note = '';
      ProjectManifest? updated;
      try {
        updated = await ProjectExportMarker(projects).markExported(project);
      } on ProjectUpdateConflictException {
        note = '（制作进度未记录：工程同时有新改动，请再导出一次）';
      } catch (error) {
        note = '（制作进度记录失败：$error）';
      }
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '${result.format.displayName} 已原子导出：${result.outputPath}$note',
          ),
        ),
      );
      return updated;
    } on LyricExportException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.toString())));
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('多格式导出歌词失败：$error')));
    }
    return null;
  }
}
