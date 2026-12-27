import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';

/// Keyboard bindings for the lyric editor.
///
/// They live in their own widget so the bindings can be exercised without
/// standing up the whole editor (project repository, playback service, audio
/// player). A shortcut that only works in a shipped build is a shortcut nobody
/// has verified.
class LyricEditShortcuts extends StatelessWidget {
  final VoidCallback onUndo;
  final VoidCallback onRedo;
  final VoidCallback? onSave;

  /// Opens document-wide find-and-replace: Ctrl+H, or Cmd+Shift+H on macOS
  /// where Cmd+H hides the app.
  final VoidCallback? onFindReplace;

  /// Leaves batch mode (Esc, D-066); null while it is off, so Esc keeps
  /// its other meanings.
  final VoidCallback? onEndBatch;

  /// Opens 跳到行 (Ctrl/Cmd+G, D-067); null when there are no rows.
  final VoidCallback? onJumpToLine;

  /// Plays or pauses bounded audition of the selected line (`Alt+Space` / `F5`).
  final VoidCallback? onAuditionCurrentLine;

  /// Toggles looping of the current auditioned line (`Alt+L`).
  final VoidCallback? onToggleLoopAudition;

  /// Jumps to the next line in the review queue (`F8` / `Alt+N`).
  final VoidCallback? onNextReviewLine;

  /// Jumps to the previous line in the review queue (`Shift+F8` / `Alt+P`).
  final VoidCallback? onPreviousReviewLine;

  /// Nudges the selected line's start timestamp earlier by 100 ms (`Alt+Left`).
  final VoidCallback? onNudgeStartEarlier;

  /// Nudges the selected line's start timestamp later by 100 ms (`Alt+Right`).
  final VoidCallback? onNudgeStartLater;

  /// Nudges the selected line's end timestamp earlier by 100 ms
  /// (`Alt+Shift+Left`).
  final VoidCallback? onNudgeEndEarlier;

  /// Nudges the selected line's end timestamp later by 100 ms
  /// (`Alt+Shift+Right`).
  final VoidCallback? onNudgeEndLater;

  /// Marks the selected review line confirmed, jumps to the next queued review
  /// line, and immediately auditions it (`Alt+Enter` / `F9`).
  final VoidCallback? onConfirmAndNextReview;

  /// Toggles audition audio source between original and vocal stem (`Alt+V`).
  final VoidCallback? onToggleVocalAudition;

  /// Toggles instant audition immediately after editing a line (`Alt+A`).
  final VoidCallback? onToggleAutoAuditionOnEdit;

  /// Opens the keyboard proofreading shortcut guide (`Ctrl+/` / `Cmd+/`).
  final VoidCallback? onShowShortcutHelp;

  final Widget child;

  const LyricEditShortcuts({
    super.key,
    required this.onUndo,
    required this.onRedo,
    this.onSave,
    this.onFindReplace,
    this.onEndBatch,
    this.onJumpToLine,
    this.onAuditionCurrentLine,
    this.onToggleLoopAudition,
    this.onNextReviewLine,
    this.onPreviousReviewLine,
    this.onNudgeStartEarlier,
    this.onNudgeStartLater,
    this.onNudgeEndEarlier,
    this.onNudgeEndLater,
    this.onConfirmAndNextReview,
    this.onToggleVocalAudition,
    this.onToggleAutoAuditionOnEdit,
    this.onShowShortcutHelp,
    required this.child,
  });

  static bool get _isApple =>
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.iOS;

  @override
  Widget build(BuildContext context) {
    final save = onSave;
    final findReplace = onFindReplace;
    final endBatch = onEndBatch;
    final jumpToLine = onJumpToLine;
    final auditionCurrentLine = onAuditionCurrentLine;
    final toggleLoopAudition = onToggleLoopAudition;
    final nextReviewLine = onNextReviewLine;
    final previousReviewLine = onPreviousReviewLine;
    final nudgeStartEarlier = onNudgeStartEarlier;
    final nudgeStartLater = onNudgeStartLater;
    final nudgeEndEarlier = onNudgeEndEarlier;
    final nudgeEndLater = onNudgeEndLater;
    final confirmAndNextReview = onConfirmAndNextReview;
    final toggleVocalAudition = onToggleVocalAudition;
    final toggleAutoAudition = onToggleAutoAuditionOnEdit;
    final showShortcutHelp = onShowShortcutHelp;
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): ?endBatch,
        if (jumpToLine != null) ...{
          const SingleActivator(LogicalKeyboardKey.keyG, control: true):
              jumpToLine,
          const SingleActivator(LogicalKeyboardKey.keyG, meta: true):
              jumpToLine,
        },
        if (auditionCurrentLine != null) ...{
          const SingleActivator(LogicalKeyboardKey.space, alt: true):
              auditionCurrentLine,
          const SingleActivator(LogicalKeyboardKey.f5): auditionCurrentLine,
        },
        const SingleActivator(LogicalKeyboardKey.keyL, alt: true):
            ?toggleLoopAudition,
        if (nextReviewLine != null) ...{
          const SingleActivator(LogicalKeyboardKey.f8): nextReviewLine,
          const SingleActivator(LogicalKeyboardKey.keyN, alt: true):
              nextReviewLine,
        },
        if (previousReviewLine != null) ...{
          const SingleActivator(LogicalKeyboardKey.f8, shift: true):
              previousReviewLine,
          const SingleActivator(LogicalKeyboardKey.keyP, alt: true):
              previousReviewLine,
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true):
            ?nudgeStartEarlier,
        const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true):
            ?nudgeStartLater,
        const SingleActivator(
          LogicalKeyboardKey.arrowLeft,
          alt: true,
          shift: true,
        ): ?nudgeEndEarlier,
        const SingleActivator(
          LogicalKeyboardKey.arrowRight,
          alt: true,
          shift: true,
        ): ?nudgeEndLater,
        if (confirmAndNextReview != null) ...{
          const SingleActivator(LogicalKeyboardKey.enter, alt: true):
              confirmAndNextReview,
          const SingleActivator(LogicalKeyboardKey.f9): confirmAndNextReview,
        },
        const SingleActivator(LogicalKeyboardKey.keyV, alt: true):
            ?toggleVocalAudition,
        const SingleActivator(LogicalKeyboardKey.keyA, alt: true):
            ?toggleAutoAudition,
        if (showShortcutHelp != null) ...{
          const SingleActivator(LogicalKeyboardKey.slash, control: true):
              showShortcutHelp,
          const SingleActivator(LogicalKeyboardKey.slash, meta: true):
              showShortcutHelp,
        },
        if (save != null) ...{
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): save,
          const SingleActivator(LogicalKeyboardKey.keyS, meta: true): save,
        },
        if (findReplace != null) ...{
          // On Apple platforms Ctrl+H deletes backwards in text fields.
          if (!_isApple)
            const SingleActivator(LogicalKeyboardKey.keyH, control: true):
                findReplace,
          const SingleActivator(
            LogicalKeyboardKey.keyH,
            meta: true,
            shift: true,
          ): findReplace,
        },
        // Undo: Ctrl+Z on Windows/Linux, Cmd+Z on macOS.
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): onUndo,
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): onUndo,
        // Redo: both conventions are in use, so both are bound. Cmd+Shift+Z is
        // the macOS habit; Ctrl+Y is what Windows users reach for.
        const SingleActivator(
          LogicalKeyboardKey.keyZ,
          control: true,
          shift: true,
        ): onRedo,
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true, shift: true):
            onRedo,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): onRedo,
      },
      child: child,
    );
  }
}

/// Shows a concise reference dialog listing all keyboard-first lyric
/// proofreading and instant-audition shortcuts.
Future<void> showLyricShortcutHelpDialog(BuildContext context) {
  const entries = <(String, String)>[
    ('Alt + Space / F5', '试听 / 暂停当前选中行'),
    ('Alt + L', '切换当前行循环试听'),
    ('Alt + A', '切换「修改后立即试听」'),
    ('Alt+V', '切换原声 / 人声轨试听'),
    ('Alt+Enter / F9', '确认当前行并试听下一条待复核行'),
    ('F8 / Alt + N', '跳转到下一个待复核行'),
    ('Shift + F8 / Alt + P', '跳转到上一个待复核行'),
    ('Alt + ← / Alt + →', '当前行起始时间微调 -100ms / +100ms 并试听'),
    ('Alt+Shift+←/→', '当前行结束时间微调 -100ms / +100ms 并试听'),
    ('Ctrl/Cmd + G', '跳转到指定行号'),
    ('Ctrl/Cmd + S', '保存当前修改'),
    ('Ctrl+H / ⌘⇧H', '全文查找与替换'),
    ('Ctrl/⌘+Z / ⇧Z', '撤销 / 重做'),
  ];
  return showDialog<void>(
    context: context,
    builder: (dialogContext) {
      final theme = Theme.of(dialogContext);
      return AlertDialog(
        backgroundColor: AppColors.bgElevated,
        title: const Text('歌词校对快捷键'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (keys, desc) in entries)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.xs,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            desc,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                            vertical: AppSpacing.xs,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.bgSurface,
                            borderRadius: BorderRadius.circular(AppSpacing.xs),
                            border: Border.all(color: AppColors.borderSubtle),
                          ),
                          child: Text(
                            keys,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('知道了'),
          ),
        ],
      );
    },
  );
}
