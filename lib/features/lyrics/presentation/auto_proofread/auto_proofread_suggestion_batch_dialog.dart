/// The batch decision screen of 一键校对 (P1 of
/// `docs/lyric_proofread_judgment_plan.md`): every grey-zone suggestion on
/// one screen, so one decision replaces N per-row confirmations.
///
/// The copy lives here instead of `auto_proofread_dialogs.dart` because
/// that file is pinned by copy tests.
library;

import 'package:flutter/material.dart';

import '../../domain/proofreading/one_click_proofread_suggestions.dart';
import '../../domain/services/character_diff_service.dart';

/// Copy of the batch decision screen; new strings only, nothing pinned.
abstract final class SuggestionBatchStrings {
  static const String title = '灰区建议';
  static const String acceptAll = '全部接受';
  static const String applySelected = '接受并保存';
  static const String dismiss = '暂不处理';
  static const String correctionTag = '改词';
  static const String insertionTag = '补词';
  static const String appendLabel = '补在末尾';
  static const String conflictRiskTag = '时间轴可能冲突（建议改为手动替换）';

  static String subtitle(int count) =>
      '以下 $count 条差异默认全部应用。可逐条取消勾选否决；'
      '未接受的行仍留在建议复核中逐行查看。';

  static String leftoverNote(int count) => '另有 $count 行未列入本屏，仍留在建议复核。';

  static String similarity(double value) => '相似度 ${(value * 100).round()}%';

  static String row(int rowNumber) => '第 $rowNumber 行';

  static String insertionAt(int rowNumber) => '补在第 $rowNumber 行前';
}

/// Opens the batch decision screen; returns the accepted suggestion keys,
/// or null when the user chose 暂不处理 / dismissed the dialog.
Future<Set<String>?> showAutoProofreadSuggestionBatchDialog(
  BuildContext context, {
  required ProofreadSuggestionBatch suggestions,
  required int leftoverReviewCount,
}) {
  return showDialog<Set<String>>(
    context: context,
    builder: (context) => _SuggestionBatchDialog(
      suggestions: suggestions,
      leftoverReviewCount: leftoverReviewCount,
    ),
  );
}

class _SuggestionBatchDialog extends StatefulWidget {
  const _SuggestionBatchDialog({
    required this.suggestions,
    required this.leftoverReviewCount,
  });

  final ProofreadSuggestionBatch suggestions;
  final int leftoverReviewCount;

  @override
  State<_SuggestionBatchDialog> createState() => _SuggestionBatchDialogState();
}

class _SuggestionBatchDialogState extends State<_SuggestionBatchDialog> {
  late final Set<String> _checked;

  @override
  void initState() {
    super.initState();
    // 默认勾选改词和无时间轴冲突风险的补行；可能冲突的补行不预选。
    _checked = {
      for (final suggestion in widget.suggestions.suggestions)
        if (!suggestion.hasTimelineConflictRisk) suggestion.key,
    };
  }

  void _toggle(String key, bool? checked) {
    setState(() {
      if (checked ?? false) {
        _checked.add(key);
      } else {
        _checked.remove(key);
      }
    });
  }

  void _acceptAll() {
    Navigator.of(context).pop({
      for (final suggestion in widget.suggestions.suggestions) suggestion.key,
    });
  }

  void _applySelected() {
    Navigator.of(context).pop(Set.of(_checked));
  }

  @override
  Widget build(BuildContext context) {
    final rows = widget.suggestions.suggestions;
    final leftover = widget.leftoverReviewCount;
    return AlertDialog(
      title: Text(SuggestionBatchStrings.title),
      content: SizedBox(
        width: 560,
        height: 420,
        child: ListView(
          children: [
            Text(SuggestionBatchStrings.subtitle(rows.length)),
            if (leftover > 0)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(SuggestionBatchStrings.leftoverNote(leftover)),
              ),
            const SizedBox(height: 8),
            for (var index = 0; index < rows.length; index++)
              _SuggestionRow(
                suggestion: rows[index],
                index: index,
                checked: _checked.contains(rows[index].key),
                onChanged: (checked) => _toggle(rows[index].key, checked),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('auto_proofread_suggestion_batch_dismiss'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(SuggestionBatchStrings.dismiss),
        ),
        TextButton(
          key: const Key('auto_proofread_suggestion_batch_accept_all'),
          onPressed: _acceptAll,
          child: Text(SuggestionBatchStrings.acceptAll),
        ),
        FilledButton(
          key: const Key('auto_proofread_suggestion_batch_apply'),
          onPressed: _applySelected,
          child: Text(SuggestionBatchStrings.applySelected),
        ),
      ],
    );
  }
}

class _SuggestionRow extends StatelessWidget {
  const _SuggestionRow({
    required this.suggestion,
    required this.index,
    required this.checked,
    required this.onChanged,
  });

  final ProofreadSuggestion suggestion;
  final int index;
  final bool checked;
  final ValueChanged<bool?> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isCorrection = suggestion.kind == ProofreadSuggestionKind.correction;
    final similarity = suggestion.similarity;
    final parts = <String>[
      _locationLabel(suggestion),
      if (isCorrection) SuggestionBatchStrings.similarity(similarity),
      isCorrection
          ? SuggestionBatchStrings.correctionTag
          : SuggestionBatchStrings.insertionTag,
      if (suggestion.hasTimelineConflictRisk)
        SuggestionBatchStrings.conflictRiskTag,
      if (suggestion.startTime != null) _mmss(suggestion.startTime!),
    ];
    return CheckboxListTile(
      key: Key('auto_proofread_suggestion_batch_row_$index'),
      value: checked,
      onChanged: onChanged,
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(parts.join(' · '), style: theme.textTheme.labelMedium),
      subtitle: _DiffText(
        before: suggestion.draftText ?? '',
        after: suggestion.proposedText,
      ),
    );
  }
}

class _DiffText extends StatelessWidget {
  const _DiffText({required this.before, required this.after});

  final String before;
  final String after;

  TextStyle? _styleFor(ThemeData theme, CharacterDiffSegment segment) {
    if (segment.isEqual) return null;
    final removed = segment.type == CharacterDiffType.delete;
    return TextStyle(
      backgroundColor: removed
          ? theme.colorScheme.errorContainer
          : theme.colorScheme.secondaryContainer,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final segments = const CharacterDiffService().diff(before, after);
    return Text.rich(
      TextSpan(
        children: [
          for (final segment in segments)
            TextSpan(text: segment.text, style: _styleFor(theme, segment)),
        ],
      ),
    );
  }
}

String _locationLabel(ProofreadSuggestion suggestion) {
  if (suggestion.kind == ProofreadSuggestionKind.correction) {
    return SuggestionBatchStrings.row(suggestion.rowNumber ?? 0);
  }
  final rowNumber = suggestion.rowNumber;
  return rowNumber == null
      ? SuggestionBatchStrings.appendLabel
      : SuggestionBatchStrings.insertionAt(rowNumber);
}

String _mmss(Duration time) {
  final minutes = time.inMinutes;
  final seconds = time.inSeconds % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}
