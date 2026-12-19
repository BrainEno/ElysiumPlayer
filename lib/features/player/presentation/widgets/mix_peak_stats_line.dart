import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../domain/services/audio_peak_analysis.dart';

/// The one-line peak verdict under 生成混音 (round 70): what the meter
/// found in the rendered file, and which chain produced it.
class MixPeakStatsLine extends StatelessWidget {
  const MixPeakStatsLine({
    super.key,
    required this.stats,
    this.policyLabel,
    this.dense = false,
  });

  final MixPeakStats stats;
  final String? policyLabel;

  /// Take-history rows use the smaller style.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final base = dense
        ? theme.textTheme.labelSmall
        : theme.textTheme.bodySmall;
    final color = switch (stats.verdict) {
      MixPeakVerdict.withinBudget => AppColors.textSecondary,
      MixPeakVerdict.overBudget => AppColors.warning,
      MixPeakVerdict.unmeasured => AppColors.textTertiary,
    };
    final icon = switch (stats.verdict) {
      MixPeakVerdict.withinBudget => Icons.check_circle_outline_rounded,
      MixPeakVerdict.overBudget => Icons.warning_amber_rounded,
      MixPeakVerdict.unmeasured => Icons.help_outline_rounded,
    };
    final policy = policyLabel;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            policy == null
                ? stats.describe()
                : '${stats.describe()} · $policy',
            style: base?.copyWith(color: color),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}
