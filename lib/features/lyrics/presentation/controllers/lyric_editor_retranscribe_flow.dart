import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../domain/services/project_lyric_retranscription.dart';

/// Asks before replacing the current draft, pauses audio, shows live progress
/// with cancellation, runs [retranscriber], and calls [onCompleted] on success.
Future<void> runLyricEditorRetranscribe({
  required BuildContext context,
  required ProjectManifest project,
  required bool hasLines,
  required bool hasChanges,
  required ProjectLyricRetranscriber retranscriber,
  required Future<void> Function() pauseAudio,
  required Future<void> Function() onCompleted,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  if (project.audioAsset == null) {
    messenger.showSnackBar(const SnackBar(content: Text('当前工程缺少音频文件，无法重新识别。')));
    return;
  }

  final message = hasLines
      ? '系统会先自动备份现有歌词，再重新运行本地识别并载入新草稿。'
            '${hasChanges ? '当前未保存的修改会被替换。' : ''}'
      : '将使用当前本地语音识别配置为这首歌生成歌词草稿。';

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(hasLines ? '重新识别整首歌词？' : '开始本地识别歌词？'),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(hasLines ? '备份并重新识别' : '开始识别'),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;

  await pauseAudio();
  if (!context.mounted) return;

  final navigator = Navigator.of(context, rootNavigator: true);
  final dialogRoute = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _RetranscribeProgressDialog(retranscriber: retranscriber),
  );
  unawaited(navigator.push(dialogRoute));

  try {
    await retranscriber.retranscribeProject(project.id);
    if (dialogRoute.isActive) {
      navigator.removeRoute(dialogRoute);
    }
    if (!context.mounted) return;
    await onCompleted();
    messenger.showSnackBar(
      const SnackBar(
        content: Text('已重新识别并载入最新歌词草稿。'),
        duration: Duration(seconds: 4),
      ),
    );
  } on LyricRetranscriptionCancelledException {
    if (dialogRoute.isActive) {
      navigator.removeRoute(dialogRoute);
    }
    if (!context.mounted) return;
    messenger.showSnackBar(
      const SnackBar(content: Text('已取消重新识别。'), duration: Duration(seconds: 3)),
    );
  } on LyricRetranscriptionUnavailableException catch (error) {
    if (dialogRoute.isActive) {
      navigator.removeRoute(dialogRoute);
    }
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(error.message),
        duration: const Duration(seconds: 6),
      ),
    );
  } catch (error) {
    if (dialogRoute.isActive) {
      navigator.removeRoute(dialogRoute);
    }
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text('重新识别失败：$error'),
        duration: const Duration(seconds: 6),
      ),
    );
  }
}

/// Asks for confirmation before clearing every line in the current editor.
Future<bool> confirmClearCurrentLyrics(
  BuildContext context, {
  required int lineCount,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('清空当前歌词？'),
      content: Text(
        '将清空当前全部 $lineCount 行歌词。清空后可以按 Ctrl+Z 撤销，也可以点击右上角「保存修改」写入磁盘，或直接重新识别。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.error,
            foregroundColor: AppColors.onError,
          ),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('清空歌词'),
        ),
      ],
    ),
  );
  return confirmed == true;
}

class _RetranscribeProgressDialog extends StatefulWidget {
  const _RetranscribeProgressDialog({required this.retranscriber});

  final ProjectLyricRetranscriber retranscriber;

  @override
  State<_RetranscribeProgressDialog> createState() =>
      _RetranscribeProgressDialogState();
}

class _RetranscribeProgressDialogState
    extends State<_RetranscribeProgressDialog> {
  bool _cancelling = false;

  void _cancel() {
    if (_cancelling) return;
    setState(() => _cancelling = true);
    unawaited(widget.retranscriber.cancel());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('正在重新识别歌词'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 280, maxWidth: 420),
          child: StreamBuilder<LyricRetranscriptionProgress>(
            stream: widget.retranscriber.progressStream,
            builder: (context, snapshot) {
              final progress = snapshot.data;
              final fraction = progress?.fraction;
              final percent = fraction == null
                  ? null
                  : (fraction.clamp(0.0, 1.0) * 100).round();
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          progress?.stageLabel ?? '准备识别环境',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (percent != null)
                        Text(
                          '$percent%',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: AppColors.textSecondary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(
                      AppSpacing.radiusCircular,
                    ),
                    child: LinearProgressIndicator(
                      value: fraction,
                      minHeight: 6,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    _cancelling
                        ? '正在安全取消当前识别任务…'
                        : (progress?.message ?? '正在准备本地识别环境…'),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: _cancelling ? null : _cancel,
            child: Text(_cancelling ? '正在取消…' : '取消识别'),
          ),
        ],
      ),
    );
  }
}
