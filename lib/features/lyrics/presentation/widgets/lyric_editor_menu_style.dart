import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';

/// Shared rounded surface, elevation, border, and breathing room for lyric
/// editor dropdown menus (`⋮`, `校对`, `偏移`) so they read as one polished
/// system instead of cramped, unbordered Material defaults.
MenuStyle lyricEditorMenuStyle({
  required double width,
  double maxHeight = 560,
}) {
  return MenuStyle(
    backgroundColor: WidgetStatePropertyAll(AppColors.bgElevated),
    surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
    elevation: const WidgetStatePropertyAll(12),
    shadowColor: WidgetStatePropertyAll(AppColors.shadowFar),
    padding: const WidgetStatePropertyAll(
      EdgeInsets.symmetric(vertical: AppSpacing.sm),
    ),
    minimumSize: WidgetStatePropertyAll(Size(width, 0)),
    maximumSize: WidgetStatePropertyAll(Size(width, maxHeight)),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppSpacing.radiusLarge),
        side: BorderSide(color: AppColors.borderMuted),
      ),
    ),
  );
}

/// Comfortable hit-area and vertical padding for menu rows and submenu items.
ButtonStyle lyricEditorMenuItemStyle({double minWidth = 0}) {
  return ButtonStyle(
    padding: const WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: 10),
    ),
    minimumSize: WidgetStatePropertyAll(Size(minWidth, 48)),
    overlayColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.pressed)) return AppColors.pressedOverlay;
      if (states.contains(WidgetState.hovered) ||
          states.contains(WidgetState.focused)) {
        return AppColors.hoverOverlay;
      }
      return null;
    }),
  );
}

/// A subtle section divider with generous vertical and horizontal inset.
class LyricMenuDivider extends StatelessWidget {
  const LyricMenuDivider({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
      child: Divider(height: 1, thickness: 1, color: AppColors.borderSubtle),
    );
  }
}

/// Non-interactive section label inside a lyric editor menu.
class LyricMenuSectionHeader extends StatelessWidget {
  const LyricMenuSectionHeader(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.sm,
          AppSpacing.md,
          AppSpacing.xs,
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(
            color: AppColors.textTertiary,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.6,
          ),
        ),
      ),
    );
  }
}

/// Icon + title + optional soft-wrapping two-line detail for a menu entry.
///
/// Bounding the row with an explicit [width] guarantees `Expanded` always
/// receives finite constraints inside `MenuAnchor` and subtitles wrap cleanly
/// instead of clipping hard at the right border.
class LyricMenuRowContent extends StatelessWidget {
  const LyricMenuRowContent({
    super.key,
    required this.icon,
    required this.title,
    required this.width,
    this.detail,
    this.enabled = true,
    this.destructive = false,
  });

  final IconData icon;
  final String title;
  final String? detail;
  final double width;
  final bool enabled;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final iconColor = !enabled
        ? AppColors.textDisabled
        : destructive
        ? AppColors.errorText
        : AppColors.textSecondary;
    final titleColor = !enabled
        ? AppColors.textDisabled
        : destructive
        ? AppColors.errorText
        : AppColors.textPrimary;
    final detailColor = !enabled
        ? AppColors.textDisabled
        : AppColors.textTertiary;

    return SizedBox(
      width: width,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: SizedBox(
              width: 22,
              child: Icon(icon, size: 18, color: iconColor),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: titleColor,
                  ),
                ),
                if (detail != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      detail!,
                      maxLines: 2,
                      softWrap: true,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: detailColor,
                        height: 1.35,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
