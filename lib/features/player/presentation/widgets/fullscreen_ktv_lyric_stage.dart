import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/lyric_timing.dart';
import 'bilingual_lyric_display.dart';
import 'ktv_karaoke_line.dart';

int? fullscreenKtvCurrentLyricIndex(
  LyricDocument? document,
  Duration position,
) {
  final lines = document?.lines;
  if (lines == null || lines.isEmpty || document!.isUntimed) return null;
  final offset = document.globalOffset ?? Duration.zero;
  for (var index = lines.length - 1; index >= 0; index--) {
    final shifted = lines[index].startTime + offset;
    final effective = shifted.isNegative ? Duration.zero : shifted;
    if (position >= effective) return index;
  }
  return 0;
}

/// Returns the number of lit lead-in countdown dots (3, 2, or 1) during the
/// final 3 seconds before vocal entry (song intro or after a >= 4 s
/// instrumental interlude), or 0 when no countdown is active.
int ktvLeadInCountdownDots(LyricDocument? document, Duration position) {
  final lines = document?.lines;
  if (lines == null || lines.isEmpty || document!.isUntimed) return 0;
  final offset = document.globalOffset ?? Duration.zero;
  Duration effectiveStart(LyricLine line) {
    final shifted = line.startTime + offset;
    return shifted.isNegative ? Duration.zero : shifted;
  }

  final firstStart = effectiveStart(lines.first);
  if (position < firstStart) {
    final remainingMs = (firstStart - position).inMilliseconds;
    if (remainingMs > 0 && remainingMs <= 3000) {
      return ((remainingMs - 1) ~/ 1000) + 1;
    }
    return 0;
  }

  for (var i = 1; i < lines.length; i++) {
    final nextStart = effectiveStart(lines[i]);
    if (nextStart <= position) continue;
    final prevLine = lines[i - 1];
    final prevEndRaw = prevLine.endTime + offset;
    final prevEnd = prevEndRaw.isNegative ? Duration.zero : prevEndRaw;
    final gapMs = (nextStart - prevEnd).inMilliseconds;
    final remainingMs = (nextStart - position).inMilliseconds;
    if (gapMs >= 4000 && remainingMs > 0 && remainingMs <= 3000) {
      return ((remainingMs - 1) ~/ 1000) + 1;
    }
    break;
  }
  return 0;
}

class FullscreenKtvLyricStage extends StatelessWidget {
  final LyricDocument? document;
  final Duration position;
  final String emptyMessage;

  /// Shown when the song only has reference lyrics without timing.
  static const String untimedMessage = '这首歌只有参考歌词（无时间轴），打轴后才能跟唱';

  /// Whether playback is running; the current line then keeps its karaoke
  /// colour moving between position updates.
  final bool isPlaying;

  /// Whether to show newline-separated secondary translation/romanization
  /// tracks beneath primary lines.
  final bool showSecondary;

  const FullscreenKtvLyricStage({
    super.key,
    required this.document,
    required this.position,
    this.emptyMessage = '当前歌曲没有可用歌词',
    this.isPlaying = false,
    this.showSecondary = true,
  });

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final lyrics = document?.lines ?? const <LyricLine>[];
    // Reference lyrics have no timing to sing to (D-054); every line would
    // sit on 0:00, so the stage says so instead of freezing on line one.
    final untimed = document?.isUntimed ?? false;
    if (lyrics.isEmpty || untimed) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(spec.pageGutter),
          child: Text(
            untimed ? untimedMessage : emptyMessage,
            key: ValueKey(
              untimed
                  ? 'fullscreen-ktv-untimed-lyrics'
                  : 'fullscreen-ktv-empty-lyrics',
            ),
            textAlign: TextAlign.center,
            style: Theme.of(
              context,
            ).textTheme.headlineSmall?.copyWith(color: AppColors.textTertiary),
          ),
        ),
      );
    }

    final index = fullscreenKtvCurrentLyricIndex(document, position) ?? 0;
    final safeIndex = index.clamp(0, lyrics.length - 1).toInt();
    final previous = safeIndex > 0 ? lyrics[safeIndex - 1] : null;
    final current = lyrics[safeIndex];
    final next = safeIndex + 1 < lyrics.length ? lyrics[safeIndex + 1] : null;
    final gap = spec.isShort
        ? AppSpacing.sm
        : spec.isCompact
        ? AppSpacing.lg
        : AppSpacing.xxl;
    final maxWidth = spec.isExtraLarge
        ? 1480.0
        : spec.isLarge
        ? 1180.0
        : 900.0;

    final text = Theme.of(context).textTheme;
    final previousBase = spec.isShort || spec.isCompact
        ? text.titleMedium
        : text.headlineSmall;
    final previousStyle = previousBase?.copyWith(
      color: AppColors.textTertiary,
      fontWeight: FontWeight.w500,
      height: 1.35,
    );
    final currentBase = spec.isShort
        ? text.headlineMedium
        : spec.isCompact
        ? text.headlineLarge
        : spec.isExtraLarge
        ? text.displayMedium
        : text.displaySmall;
    final currentStyle = currentBase?.copyWith(
      color: AppColors.textPrimary,
      fontWeight: FontWeight.w900,
      height: 1.18,
    );
    final nextBase = spec.isShort || spec.isCompact
        ? text.titleLarge
        : text.headlineMedium;
    final nextStyle = nextBase?.copyWith(
      color: AppColors.textSecondary,
      fontWeight: FontWeight.w600,
      height: 1.3,
    );
    final currentStart = current.startTime.inMilliseconds;
    final leadInDots = ktvLeadInCountdownDots(document, position);

    return Center(
      child: ConstrainedBox(
        key: const ValueKey('fullscreen-ktv-lyric-stage-frame'),
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: spec.pageGutter.clamp(16, 48).toDouble(),
            vertical: spec.isShort ? AppSpacing.sm : AppSpacing.lg,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _AnimatedLyricLine(
                slot: 'previous',
                line: previous,
                style: previousStyle,
                maxLines: spec.isShort ? 1 : 2,
                showSecondary: showSecondary,
              ),
              SizedBox(height: gap),
              SizedBox(
                height: 22,
                child: Center(child: _KtvLeadInDots(activeDots: leadInDots)),
              ),
              const SizedBox(height: AppSpacing.sm),
              _AnimatedLyricLine(
                slot: 'current',
                line: current,
                style: currentStyle,
                maxLines: spec.isShort ? 2 : 3,
                showSecondary: showSecondary,
                content: KtvKaraokeLine(
                  key: ValueKey('karaoke:$currentStart'),
                  textKey: ValueKey('current:$currentStart'),
                  line: current,
                  position: position,
                  offset: document?.globalOffset ?? Duration.zero,
                  fallbackEnd: next?.startTime,
                  isPlaying: isPlaying,
                  style: currentStyle,
                  maxLines: spec.isShort ? 2 : 3,
                  showSecondary: showSecondary,
                ),
              ),
              SizedBox(height: gap),
              _AnimatedLyricLine(
                slot: 'next',
                line: next,
                style: nextStyle,
                maxLines: spec.isShort ? 1 : 2,
                showSecondary: showSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AnimatedLyricLine extends StatelessWidget {
  final String slot;
  final LyricLine? line;
  final TextStyle? style;
  final int maxLines;
  final bool showSecondary;

  /// Replaces the plain text, e.g. with the karaoke-coloured current line.
  /// Must carry its own key so the switcher animates line changes.
  final Widget? content;

  const _AnimatedLyricLine({
    required this.slot,
    required this.line,
    required this.style,
    required this.maxLines,
    required this.showSecondary,
    this.content,
  });

  @override
  Widget build(BuildContext context) {
    final Widget child;
    if (content != null) {
      child = content!;
    } else {
      final parts = splitBilingualLyricText(line?.text ?? '');
      final itemKey = ValueKey('$slot:${line?.startTime.inMilliseconds ?? -1}');
      if (!showSecondary || !parts.hasSecondary) {
        child = Text(
          parts.primary,
          key: itemKey,
          textAlign: TextAlign.center,
          maxLines: maxLines,
          overflow: TextOverflow.ellipsis,
          style: style,
        );
      } else {
        final baseSize = style?.fontSize ?? 20.0;
        final secondaryStyle = style?.copyWith(
          fontSize: (baseSize * 0.68).clamp(12.0, 18.0).toDouble(),
          fontWeight: FontWeight.w400,
          color: AppColors.textTertiary,
          height: 1.3,
        );
        child = Column(
          key: itemKey,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              parts.primary,
              textAlign: TextAlign.center,
              maxLines: maxLines,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
            const SizedBox(height: 4),
            Text(
              parts.secondary!,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: secondaryStyle,
            ),
          ],
        );
      }
    }

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 180),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.985, end: 1).animate(animation),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// Classic 3-beat KTV lead-in countdown dots (`● ● ●` -> `● ● ○` -> `● ○ ○`).
class _KtvLeadInDots extends StatelessWidget {
  final int activeDots;

  const _KtvLeadInDots({required this.activeDots});

  @override
  Widget build(BuildContext context) {
    if (activeDots <= 0) {
      return const SizedBox.shrink();
    }
    final lit = activeDots.clamp(1, 3);
    return Row(
      key: const ValueKey('ktv-lead-in-dots'),
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var index = 0; index < 3; index++) ...[
          if (index > 0) const SizedBox(width: AppSpacing.sm),
          AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: index < lit ? 10 : 8,
            height: index < lit ? 10 : 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: index < lit
                  ? AppColors.accent
                  : AppColors.borderMuted.withValues(alpha: 0.55),
              boxShadow: index < lit
                  ? [
                      BoxShadow(
                        color: AppColors.accent.withValues(alpha: 0.55),
                        blurRadius: 8,
                        spreadRadius: 1,
                      ),
                    ]
                  : null,
            ),
          ),
        ],
      ],
    );
  }
}
