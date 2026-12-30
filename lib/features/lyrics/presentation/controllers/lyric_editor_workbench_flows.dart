import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../core/navigation/routes.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../domain/proofreading/project_proofread_evidence.dart';
import '../../domain/workbench/audio_waveform_loader.dart';
import '../../domain/workbench/dual_asr_diff_workbench.dart';
import '../../domain/workbench/waveform_timeline_model.dart';
import '../widgets/dual_asr_diff_workbench_panel.dart';
import '../widgets/waveform_timeline_canvas.dart';

/// Resolves the preferred PCM-capable audio path for waveform extraction.
String? resolveWaveformAudioPath(ProjectManifest project) {
  final vocal = project.audioAsset?.vocalPath;
  if (vocal != null && vocal.trim().isNotEmpty) return vocal;
  final tx = project.metadata['transcription'];
  if (tx is Map) {
    final normalized = tx['normalizedAudioPath'];
    if (normalized is String && normalized.trim().isNotEmpty) {
      return normalized;
    }
  }
  return project.audioAsset?.originalPath;
}

/// Whether the waveform timeline should open automatically on first load (#609).
///
/// Desktop workspaces default to showing the waveform timeline whenever a
/// waveform loader and audio file are available so users can immediately verify
/// vocal boundaries against lyric timings.
bool shouldDefaultWaveformTimelineOpen({
  required ProjectManifest project,
  required bool hasWaveformLoader,
}) {
  final isDesktop =
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux);
  return isDesktop &&
      hasWaveformLoader &&
      resolveWaveformAudioPath(project) != null;
}

/// Manages the waveform timeline visibility and lazy PCM envelope loading
/// for [LyricEditorScreen] (#609).
class LyricWaveformController {
  bool visible = false;
  bool loading = false;
  bool _toggledByUser = false;
  WaveformEnvelope? envelope;
  String? _loadedPath;

  /// Automatically opens the waveform panel on desktop the first time a
  /// project with audio loads, unless the user already toggled it manually.
  void maybeAutoOpen(
    ProjectManifest project,
    AudioWaveformLoader? loader, {
    required VoidCallback onChanged,
  }) {
    if (_toggledByUser || visible) return;
    if (!shouldDefaultWaveformTimelineOpen(
      project: project,
      hasWaveformLoader: loader != null,
    )) {
      return;
    }
    visible = true;
    onChanged();
    unawaited(_loadIfNeeded(project, loader, onChanged: onChanged));
  }

  /// Toggles visibility in response to a user click and loads the envelope
  /// when opening.
  Future<void> toggle(
    ProjectManifest project,
    AudioWaveformLoader? loader, {
    required VoidCallback onChanged,
  }) async {
    _toggledByUser = true;
    visible = !visible;
    onChanged();
    if (!visible) return;
    await _loadIfNeeded(project, loader, onChanged: onChanged);
  }

  Future<void> _loadIfNeeded(
    ProjectManifest project,
    AudioWaveformLoader? loader, {
    required VoidCallback onChanged,
  }) async {
    final path = resolveWaveformAudioPath(project);
    if (loader == null || path == null || path == _loadedPath) return;
    loading = true;
    onChanged();
    try {
      final loaded = await loader(path);
      envelope = loaded;
      _loadedPath = path;
      loading = false;
      onChanged();
    } catch (_) {
      envelope = WaveformEnvelope.empty;
      _loadedPath = path;
      loading = false;
      onChanged();
    }
  }
}

/// Saves dirty edits (if any), links [project]'s lyrics to its backing audio
/// track, and shows confirmation feedback with a quick link to the scrolling
/// player (#606).
Future<bool> applyLyricEditorProjectToSong({
  required BuildContext context,
  required ProjectManifest project,
  required bool hasChanges,
  required Future<bool> Function() onSave,
  required Future<void> Function(ProjectManifest project) applyLyricsToSong,
  Future<bool> Function(ProjectManifest project)? deleteProject,
  Future<String?> Function(ProjectManifest project)? exportSidecarLrcForSong,
}) async {
  if (hasChanges) {
    final saved = await onSave();
    if (!saved || !context.mounted) return false;
  }
  try {
    await applyLyricsToSong(project);
    if (!context.mounted) return true;

    if (deleteProject != null) {
      final shouldCleanup = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('歌词已应用到歌曲'),
          content: const Text(
            '这首歌播放时将自动滚动显示该版本歌词。是否顺手将临时校对工程移入回收站，保持校对列表整洁？\n\n'
            '若选择清理，将先在音频同目录保存独立 .lrc 歌词文件，不会删除原音乐文件。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('保留工程'),
            ),
            FilledButton(
              key: const ValueKey('lyric-editor-cleanup-after-apply'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('保存 LRC 并清理工程'),
            ),
          ],
        ),
      );
      if (!context.mounted) return true;
      if (shouldCleanup == true) {
        if (exportSidecarLrcForSong != null) {
          await exportSidecarLrcForSong(project);
        }
        final deleted = await deleteProject(project);
        if (!context.mounted) return true;
        final messenger = ScaffoldMessenger.of(context);
        messenger.hideCurrentSnackBar();
        if (deleted) {
          messenger.showSnackBar(
            const SnackBar(content: Text('已保存 .lrc 歌词并将临时校对工程移入回收站')),
          );
          Navigator.of(context).maybePop();
          return true;
        }
      }
    }

    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: const Text('已将该版本歌词应用到歌曲，播放时将自动滚动显示'),
        action: project.canPlay
            ? SnackBarAction(
                label: '去播放',
                onPressed: () {
                  if (!context.mounted) return;
                  Navigator.pushNamed(context, Routes.playerPath(project.id));
                },
              )
            : null,
      ),
    );
    return true;
  } on Object catch (error) {
    if (!context.mounted) return false;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('应用到歌曲失败：$error')));
    return false;
  }
}

/// Confirms and deletes an inaccurate or unwanted proofreading project from
/// inside the lyric editor without deleting the original music file.
Future<bool> confirmDeleteLyricEditorProject({
  required BuildContext context,
  required ProjectManifest project,
  required Future<bool> Function(ProjectManifest project) deleteProject,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('删除此校对工程？'),
      content: Text(
        '将把「${project.name}」的校对工程移入回收站（不会删除原始音乐文件）。'
        '如果校对结果不准确，可直接删除后重新获取或识别。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('lyric-editor-confirm-delete-project'),
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.error,
            foregroundColor: AppColors.bgBase,
          ),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('删除校对工程'),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return false;
  try {
    final deleted = await deleteProject(project);
    if (!context.mounted) return deleted;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    if (deleted) {
      messenger.showSnackBar(
        SnackBar(content: Text('已删除校对工程「${project.name}」（原音频文件不受影响）')),
      );
      Navigator.of(context).maybePop();
      return true;
    }
    messenger.showSnackBar(const SnackBar(content: Text('删除校对工程失败，请稍后再试')));
    return false;
  } on Object catch (error) {
    if (!context.mounted) return false;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('删除校对工程失败：$error')));
    return false;
  }
}

/// Builds the collapsible waveform timeline panel for the lyric editor.
Widget? buildLyricEditorWaveformPanel({
  required BuildContext context,
  required bool visible,
  required bool loading,
  required WaveformEnvelope? envelope,
  required LyricDocument document,
  required Duration playhead,
  required int? selectedLineIndex,
  required Future<void> Function(Duration position) onSeek,
  required void Function(int index) onSelectLine,
  required Future<void> Function(int index) onAuditionLine,
  required void Function(SnappedSegmentEdit edit) onSegmentChanged,
}) {
  if (!visible) return null;
  if (loading) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ),
    );
  }
  if (envelope == null || envelope.isEmpty) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Text(
        '当前工程音频暂不支持 PCM 波形提取（需要 WAV 人声轨或归一化 WAV）。',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }
  return WaveformTimelineCanvas(
    envelope: envelope,
    lines: document.lines,
    playhead: playhead,
    selectedLineIndex: selectedLineIndex,
    onSeek: onSeek,
    onSelectLine: onSelectLine,
    onAuditionLine: onAuditionLine,
    onSegmentChanged: onSegmentChanged,
  );
}

/// Loads dual-ASR proofread evidence and opens the adjudication dialog.
///
/// Returns the reconciled [LyricDocument] when the user applies changes, or
/// `null` when evidence is unavailable or the dialog is dismissed.
Future<LyricDocument?> openDualAsrDiffWorkbenchDialog({
  required BuildContext context,
  required ProjectProofreadEvidenceLoader loader,
  required ProjectManifest project,
  required int expectedProjectRevision,
  required LyricDocument document,
  required Future<void> Function(Duration position) onSeek,
}) async {
  final evidence = await loader(
    projectId: project.id,
    expectedProjectRevision: expectedProjectRevision,
    draft: document,
  );
  if (!context.mounted) return null;
  final secondary = evidence.secondary;
  if (secondary == null || secondary.lines.isEmpty) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('当前工程暂无双引擎 ASR 对比证据可供裁决')));
    return null;
  }
  final report = const DualAsrDiffWorkbench().compare(
    primary: evidence.primary ?? document,
    secondary: secondary,
    primaryLabel: evidence.primaryEngine ?? '主引擎',
    secondaryLabel: evidence.secondaryEngine ?? '辅引擎',
  );
  return showDialog<LyricDocument>(
    context: context,
    builder: (dialogContext) => Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: SizedBox(
        width: 920,
        height: 620,
        child: DualAsrDiffWorkbenchPanel(
          initialReport: report,
          language: document.language,
          onApplyAdjudication: (doc) => Navigator.of(dialogContext).pop(doc),
          onAuditionRow: (row) {
            final target = row.primaryLine ?? row.secondaryLine;
            if (target != null) {
              unawaited(onSeek(target.startTime));
            }
          },
        ),
      ),
    ),
  );
}

/// Shows a floating undoable SnackBar for non-persisted lyric editor mutations.
void showLyricEditorUndoSnackBar(
  BuildContext context, {
  required String message,
  required VoidCallback onUndo,
}) {
  ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 3),
        persist: false,
        behavior: SnackBarBehavior.floating,
        showCloseIcon: true,
        action: SnackBarAction(label: '撤销', onPressed: onUndo),
      ),
    );
}

/// Prompts the user to reload agent-updated lyrics when local edits are dirty.
void showAgentProjectUpdatedSnackBar(
  BuildContext context, {
  required VoidCallback onReload,
}) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: const Text('AI 代理已更新工程歌词，当前有未保存修改。'),
      duration: const Duration(seconds: 6),
      action: SnackBarAction(label: '载入代理版本', onPressed: onReload),
    ),
  );
}
