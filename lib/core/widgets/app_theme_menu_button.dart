import 'package:flutter/material.dart';

import '../theme/app_appearance.dart';
import '../theme/app_palette.dart';
import '../theme/color_tokens.dart';
import '../theme/spacing_tokens.dart';

/// The theme button at the foot of the desktop rail (decision D-042): it
/// shows the icon of the theme in use and opens the list of themes.
///
/// A [MenuAnchor] rather than a popup menu route: the rail is chrome beside
/// the navigator, not under it, so a menu that pushes a route would find no
/// navigator. The anchor opens in the chrome's own overlay.
class AppThemeMenuButton extends StatelessWidget {
  const AppThemeMenuButton({
    super.key,
    required this.controller,
    this.extended = false,
  });

  final AppAppearanceController controller;

  /// Show the theme's name beside the icon, for the wide rail.
  final bool extended;

  static const Key buttonKey = ValueKey('app-theme-menu-button');

  /// Key of the menu entry for [variant].
  static Key itemKey(AppThemeVariant variant) =>
      ValueKey('app-theme-menu-item:${variant.id}');

  /// What the button's tooltip and screen readers say.
  static String tooltipFor(AppThemeVariant variant) {
    final next = variant == AppThemeVariant.dark
        ? AppThemeVariant.light
        : AppThemeVariant.dark;
    return '外观：${variant.label}（点击切换为${next.label}）';
  }

  /// Directly toggles between dark and light themes without opening a menu.
  void _toggle() {
    final next = controller.variant == AppThemeVariant.dark
        ? AppThemeVariant.light
        : AppThemeVariant.dark;
    controller.select(next);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final current = controller.variant;
        final next = current == AppThemeVariant.dark
            ? AppThemeVariant.light
            : AppThemeVariant.dark;
        final icon = Icon(next.icon);
        if (extended) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            child: Tooltip(
              message: tooltipFor(current),
              child: TextButton.icon(
                key: buttonKey,
                onPressed: _toggle,
                icon: icon,
                label: Text('外观 · ${current.label}'),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.textSecondary,
                  minimumSize: const Size.fromHeight(48),
                  alignment: AlignmentDirectional.centerStart,
                ),
              ),
            ),
          );
        }
        return IconButton(
          key: buttonKey,
          tooltip: tooltipFor(current),
          onPressed: _toggle,
          icon: icon,
        );
      },
    );
  }
}
