import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../domain/online/online_lyric_query.dart';
import '../../domain/proofreading/auto_proofread_service.dart';
import '../../domain/proofreading/one_click_proofread_preview.dart';
import '../../domain/proofreading/one_click_proofread_use_case.dart';
import '../../domain/services/character_diff_service.dart';

/// Texts of 一键校对, kept together so the menu, the toolbar and the
/// summaries describe it the same way.
class AutoProofreadStrings {
  const AutoProofreadStrings._();

  static const String actionTitle = '一键校对';
  static const String actionDetail = '自动联网查找这首歌的歌词，改错字、补漏句、统一简繁、整理文本和时间轴；可撤销';
  static const String runningLabel = '校对中…';
  static const String tooltip =
      '按歌名和歌手联网查找歌词（网易云音乐、酷狗音乐、LRCLIB），'
      '只改有把握的行，手动改过的行不动；离线时只做本地整理。';
  static const String previewTitle = '应用前预览';
  static const String previewApply = '应用更改';
  static const String previewCancel = '取消';
  static const String previewNote = '只改文本与行结构；每一行的时间轴保持本地识别结果。';
  static const String previewEmptyRows = '（没有逐行文本改动；仅置信度或时间轴整理）';
  static const String cancelled = '已取消，未做任何更改。';
  static const String failed = '校对时出错，已停止；可重试，详情见诊断日志。';
  static const String highConfidenceLabel = '仅应用高置信改动';
  static const String highConfidenceHint =
      '也可以只应用这份歌词里与识别结果高度一致的改动，其余行保持不动，'
      '时间轴仍用本地识别结果。';
  static const String adoptOnlineLabel = '直接采用在线歌词';
  static const String adoptOnlineHint =
      '如果当前识别草稿已严重失真（例如全是噪音或重复幻觉），可直接采用这份带时间轴的在线歌词覆盖草稿，并自动保留撤销备份。';

  static String searching(OnlineLyricQuery query) =>
      '正在联网查找「${_song(query)}」的歌词并校对…';

  static String _song(OnlineLyricQuery query) =>
      query.artist.isEmpty ? query.title : '${query.title} - ${query.artist}';

  /// Why no online lyric was used, as the lead of the summary.
  static String? lyricNote(AutoProofreadOutcome outcome) =>
      switch (outcome.lyricStatus) {
        AutoProofreadLyricStatus.applied => null,
        AutoProofreadLyricStatus.searchUnavailable => '未启用联网歌词',
        AutoProofreadLyricStatus.noTitle => '项目没有歌名，无法联网查找',
        AutoProofreadLyricStatus.offline => '无法连接歌词网站',
        AutoProofreadLyricStatus.notFound => '没有找到「${_song(outcome.query)}」的歌词',
        AutoProofreadLyricStatus.noMatch => '找到的歌词与识别结果对不上',
        AutoProofreadLyricStatus.rejected => '在线歌词会打乱时间轴，已放弃使用',
      };

  /// The one-line summary shown after the pass was applied.
  static String summary(AutoProofreadOutcome outcome) {
    final result = outcome.result;
    final reference = result.reference;
    final note = result.highConfidenceOnly ? '（仅应用高置信改动）' : '';
    final lead = reference != null && result.usedReference
        ? '已参照${reference.candidate.source.label}「${reference.candidate.title}」$note'
        : '${lyricNote(outcome)}，已做本地整理';
    final parts = _changeParts(result);
    final skipped = result.skippedProtectedLines > 0
        ? '；跳过 ${result.skippedProtectedLines} 行手动编辑'
        : '';
    return '$lead：${parts.join('，')}$skipped。请检查后保存。';
  }

  /// The counts of the pass in the future tense of the apply preview.
  static String previewCounts(AutoProofreadOutcome outcome) {
    final parts = _changeParts(outcome.result);
    if (parts.isEmpty) return '没有需要修改的地方。';
    return '将${parts.join('，')}。';
  }

  static List<String> _changeParts(OneClickProofreadResult result) => [
    if (result.correctedLines > 0) '改正 ${result.correctedLines} 行',
    if (result.insertedLines > 0) '补全 ${result.insertedLines} 行',
    if (result.verifiedLines > 0) '确认 ${result.verifiedLines} 行无误',
    if (result.cleanedLines > 0) '清理 ${result.cleanedLines} 行',
    if (result.scriptFixes > 0) '统一 ${result.scriptFixes} 行简繁字形',
    if (result.removedLines > 0) '删除 ${result.removedLines} 行非歌词',
    if (result.loopFixes > 0) '精简 ${result.loopFixes} 行循环',
    if (result.repetitionFixes > 0) '统一 ${result.repetitionFixes} 行重复段落',
    if (result.timelineFixes > 0) '修复 ${result.timelineFixes} 处时间轴',
  ];

  /// Shown when nothing at all needed changing.
  static String nothingToDo(AutoProofreadOutcome outcome) {
    final note = lyricNote(outcome);
    if (note == null) {
      return '歌词与「${outcome.result.reference?.candidate.title ?? outcome.query.title}」'
          '的在线歌词一致，没有需要修改的地方。';
    }
    return '$note，也没有发现可自动修正的问题。可在「校对」菜单中粘贴参考歌词。';
  }
}

/// What the user chose when no online lyric matched.
sealed class AutoProofreadFallback {
  const AutoProofreadFallback();
}

/// Search again with a corrected title and artist.
class AutoProofreadRetry extends AutoProofreadFallback {
  final OnlineLyricQuery query;

  const AutoProofreadRetry(this.query);
}

/// Open the paste-a-lyric review instead.
class AutoProofreadPaste extends AutoProofreadFallback {
  const AutoProofreadPaste();
}

/// Apply only the offline clean-up that was already computed.
class AutoProofreadOfflineOnly extends AutoProofreadFallback {
  const AutoProofreadOfflineOnly();
}

/// Keep only the corrections the closest candidate proves confidently;
/// nothing is inserted from a lyric that failed the coverage gate.
class AutoProofreadHighConfidenceOnly extends AutoProofreadFallback {
  const AutoProofreadHighConfidenceOnly();
}

/// Replace the entire (likely corrupted) draft with the timed online LRC,
/// keeping an undo backup of the previous draft.
class AutoProofreadAdoptOnline extends AutoProofreadFallback {
  const AutoProofreadAdoptOnline();
}

const AutoProofreadFallback _salvageChoice = AutoProofreadHighConfidenceOnly();

/// Asks what to do when the search found no lyric that matches; null when
/// the user cancelled.
Future<AutoProofreadFallback?> showAutoProofreadFallbackDialog(
  BuildContext context, {
  required AutoProofreadOutcome outcome,
}) {
  return showDialog<AutoProofreadFallback>(
    context: context,
    builder: (_) => _AutoProofreadFallbackDialog(outcome: outcome),
  );
}

class _AutoProofreadFallbackDialog extends StatefulWidget {
  const _AutoProofreadFallbackDialog({required this.outcome});

  final AutoProofreadOutcome outcome;

  @override
  State<_AutoProofreadFallbackDialog> createState() =>
      _AutoProofreadFallbackDialogState();
}

class _AutoProofreadFallbackDialogState
    extends State<_AutoProofreadFallbackDialog> {
  late final TextEditingController _title = TextEditingController(
    text: widget.outcome.query.title,
  );
  late final TextEditingController _artist = TextEditingController(
    text: widget.outcome.query.artist,
  );

  @override
  void dispose() {
    _title.dispose();
    _artist.dispose();
    super.dispose();
  }

  void _retry() {
    final title = _title.text.trim();
    if (title.isEmpty) return;
    Navigator.of(context).pop(
      AutoProofreadRetry(
        widget.outcome.query.copyWith(
          title: title,
          artist: _artist.text.trim(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final outcome = widget.outcome;
    final best = outcome.bestCandidate;
    final bestIsTimed =
        best != null && RegExp(r'\[\d+:\d+').hasMatch(best.candidate.lyricText);
    final offlineChanges = outcome.result.hasChanges;
    return AlertDialog(
      title: Text(AutoProofreadStrings.lyricNote(outcome) ?? '没有找到歌词'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              best == null
                  ? '歌名或歌手可能写得不准确。改正后可以重新查找，也可以粘贴你手头的歌词。'
                  : outcome.lyricStatus == AutoProofreadLyricStatus.rejected
                  ? '找到的在线歌词「${best.candidate.displayName}」与当前识别草稿差异过大'
                        '（对齐后可能打乱时间轴），因此未自动改写。若本地草稿已损坏，'
                        '可直接采用在线带时间轴歌词并保留撤销备份。'
                  : '最接近的是「${best.candidate.displayName}」，只有'
                        '${(best.draftCoverage * 100).round()}% 的识别内容能对上，'
                        '可能是同名的另一首歌。改正歌名或歌手后再找一次？',
              style: theme.textTheme.bodyMedium,
            ),
            if (best != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                AutoProofreadStrings.highConfidenceHint,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: AppColors.textTertiary,
                ),
              ),
              if (bestIsTimed) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  AutoProofreadStrings.adoptOnlineHint,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: AppColors.textTertiary,
                  ),
                ),
              ],
            ],
            const SizedBox(height: AppSpacing.md),
            TextField(
              controller: _title,
              autofocus: true,
              decoration: const InputDecoration(labelText: '歌名'),
              onSubmitted: (_) => _retry(),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: _artist,
              decoration: const InputDecoration(labelText: '歌手（可选）'),
              onSubmitted: (_) => _retry(),
            ),
            if (offlineChanges) ...[
              const SizedBox(height: AppSpacing.md),
              Text(
                '不用在线歌词也能先做本地整理（清理字幕残留、识别循环和时间轴问题）。',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: AppColors.textTertiary,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () =>
              Navigator.of(context).pop(const AutoProofreadPaste()),
          child: const Text('粘贴歌词'),
        ),
        if (offlineChanges)
          TextButton(
            onPressed: () =>
                Navigator.of(context).pop(const AutoProofreadOfflineOnly()),
            child: const Text('只做本地整理'),
          ),
        if (best != null)
          TextButton(
            onPressed: () => Navigator.of(context).pop(_salvageChoice),
            child: const Text(AutoProofreadStrings.highConfidenceLabel),
          ),
        if (bestIsTimed)
          OutlinedButton(
            key: const ValueKey('auto_proofread_adopt_online_button'),
            onPressed: () =>
                Navigator.of(context).pop(const AutoProofreadAdoptOnline()),
            child: const Text(AutoProofreadStrings.adoptOnlineLabel),
          ),
        FilledButton(onPressed: _retry, child: const Text('重新查找')),
      ],
    );
  }
}

/// Offers the line-by-line review of the rows the online lyric could not
/// settle; true when the user wants to review them now.
Future<bool> showAutoProofreadUncertainDialog(
  BuildContext context, {
  required AutoProofreadOutcome outcome,
}) async {
  final count = outcome.result.uncertainLines;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('还有 $count 行需要你确认'),
      content: SizedBox(
        width: 420,
        child: Text(
          '${AutoProofreadStrings.summary(outcome)}\n\n'
          '在线歌词里有 $count 行与识别结果差别较大或位置不确定，没有自动修改。'
          '逐行确认时会直接使用这份在线歌词，不需要再粘贴。',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('稍后'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('逐行确认'),
        ),
      ],
    ),
  );
  return confirmed == true;
}

/// Asks once before a pass is applied, showing every change; true when the
/// user applies it. One confirmation replaces a per-row review.
Future<bool> showAutoProofreadPreviewDialog(
  BuildContext context, {
  required AutoProofreadOutcome outcome,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (_) => _AutoProofreadPreviewDialog(outcome: outcome),
  );
  return confirmed == true;
}

class _AutoProofreadPreviewDialog extends StatelessWidget {
  const _AutoProofreadPreviewDialog({required this.outcome});

  final AutoProofreadOutcome outcome;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final changes = outcome.result.changes;
    final rows = <Widget>[
      for (var index = 0; index < changes.rows.length; index++)
        _previewChangeRow(context, changes.rows[index], index),
    ];
    return AlertDialog(
      title: const Text(AutoProofreadStrings.previewTitle),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                AutoProofreadStrings.previewCounts(outcome),
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                AutoProofreadStrings.previewNote,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: AppColors.textTertiary,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              if (changes.isEmpty)
                Text(
                  AutoProofreadStrings.previewEmptyRows,
                  style: theme.textTheme.bodySmall,
                )
              else
                ...rows,
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('auto_proofread_preview_cancel'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text(AutoProofreadStrings.previewCancel),
        ),
        FilledButton(
          key: const ValueKey('auto_proofread_preview_apply'),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text(AutoProofreadStrings.previewApply),
        ),
      ],
    );
  }
}

String _changeLabel(OneClickProofreadChange change) {
  switch (change.kind) {
    case OneClickProofreadChangeKind.corrected:
      return '原文第 ${change.beforeNumber} 行 → 第 ${change.afterNumber} 行';
    case OneClickProofreadChangeKind.inserted:
      return '新增（第 ${change.afterNumber} 行）';
    case OneClickProofreadChangeKind.removed:
      return '删除（原文第 ${change.beforeNumber} 行）';
  }
}

/// One change row of the apply preview: where the row is and its word-level
/// difference, in the #259 review presentation (the side carrying the
/// change is bold and underlined).
Widget _previewChangeRow(
  BuildContext context,
  OneClickProofreadChange change,
  int index,
) {
  final theme = Theme.of(context);
  final label = _changeLabel(change);
  final body = switch (change.kind) {
    OneClickProofreadChangeKind.corrected => _correctedBody(change),
    OneClickProofreadChangeKind.inserted => _insertedBody(change),
    OneClickProofreadChangeKind.removed => _removedBody(change),
  };
  return Padding(
    key: ValueKey('auto_proofread_preview_row_$index'),
    padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: theme.textTheme.labelSmall),
        body,
      ],
    ),
  );
}

Widget _correctedBody(OneClickProofreadChange change) {
  final segments = const CharacterDiffService().diff(
    change.before?.text ?? '',
    change.after?.text ?? '',
  );
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _diffText('原文：', segments, proposed: false),
      _diffText('建议：', segments, proposed: true),
    ],
  );
}

Widget _insertedBody(OneClickProofreadChange change) {
  final segments = [
    CharacterDiffSegment(
      type: CharacterDiffType.insert,
      text: change.after?.text ?? '',
    ),
  ];
  return _diffText('新增：', segments, proposed: true);
}

Widget _removedBody(OneClickProofreadChange change) {
  final segments = [
    CharacterDiffSegment(
      type: CharacterDiffType.delete,
      text: change.before?.text ?? '',
    ),
  ];
  return _diffText('删除：', segments, proposed: false);
}

Widget _diffText(
  String label,
  List<CharacterDiffSegment> segments, {
  required bool proposed,
}) {
  return Text.rich(
    TextSpan(
      children: [
        TextSpan(text: label),
        for (final segment in segments)
          if (segment.type !=
              (proposed ? CharacterDiffType.delete : CharacterDiffType.insert))
            TextSpan(
              text: segment.text,
              style: segment.isEqual
                  ? null
                  : TextStyle(
                      fontWeight: FontWeight.bold,
                      decoration: TextDecoration.underline,
                      backgroundColor: AppColors.info.withAlpha(70),
                    ),
            ),
      ],
    ),
    style: proposed ? const TextStyle(fontWeight: FontWeight.w600) : null,
  );
}
