import 'dart:async';

import 'package:flutter/material.dart';

import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../domain/proofreading/project_proofread_evidence.dart';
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
