import 'dart:ui' show FontFeature, PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

import '../../../../core/layout/app_capabilities.dart';
import '../../../../core/layout/app_responsive.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_tap_target.dart';
import '../../../project/domain/models/lyric_document.dart';
import 'bilingual_lyric_display.dart';
import 'lyrics_source_sheet.dart';
import 'player_lyric_semantics.dart';
import 'reference_lyrics_view.dart';

class PlayerLyricsPane extends StatefulWidget {
  final List<LyricLine> lyrics;

  /// Reference lyrics: shown statically, never followed or tapped to seek.
  final bool untimed;
  final String? sourceLabel;
  final bool ktvMode;

  /// Clean listening-mode lyrics presentation (centered, no timestamps,
  /// no redundant header chrome, soft vertical fade).
  final bool immersiveListening;
  final int? currentIndex;
  final ValueChanged<LyricLine> onLyricTap;
  final VoidCallback? onOpenFullScreenKtv;
  final Future<void> Function()? onOpenLyricEditor;
  final Future<void> Function()? onRecognizeLocally;
  final ValueChanged<LyricsSourceChoice?>? onAddLyrics;
  final VoidCallback? onReplaceLyrics;
  final bool onlineLyricsAvailable;

  const PlayerLyricsPane({
    super.key,
    required this.lyrics,
    required this.untimed,
    required this.sourceLabel,
    required this.ktvMode,
    this.immersiveListening = false,
    required this.currentIndex,
    required this.onLyricTap,
    required this.onOpenFullScreenKtv,
    required this.onOpenLyricEditor,
    this.onRecognizeLocally,
    required this.onAddLyrics,
    this.onReplaceLyrics,
    required this.onlineLyricsAvailable,
  });

  @override
  State<PlayerLyricsPane> createState() => _PlayerLyricsPaneState();
}

class _PlayerLyricsPaneState extends State<PlayerLyricsPane> {
  bool _showSecondary = true;

  @override
  Widget build(BuildContext context) {
    final addLyrics = widget.onAddLyrics;
    if (widget.lyrics.isEmpty) {
      return _NoLyricsState(
        onAddLyrics: addLyrics,
        onRecognizeLocally: widget.onRecognizeLocally,
        onlineLyricsAvailable: widget.onlineLyricsAvailable,
      );
    }
    if (widget.untimed) {
      return ReferenceLyricsView(
        lines: widget.lyrics,
        sourceLabel: widget.sourceLabel,
        onOpenEditor: widget.onOpenLyricEditor,
        onFindTimedLyrics: addLyrics != null && widget.onlineLyricsAvailable
            ? () => addLyrics(LyricsSourceChoice.online)
            : null,
      );
    }
    final spec = AppResponsive.of(context);
    final gutter = spec.pageGutter.clamp(12, 28).toDouble();
    final hasBilingual = hasBilingualLyricLines(widget.lyrics);
    final showHeader =
        !widget.immersiveListening ||
        hasBilingual ||
        (widget.ktvMode && widget.onOpenFullScreenKtv != null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showHeader)
          Padding(
            padding: EdgeInsets.fromLTRB(
              gutter,
              spec.isShort ? 6 : AppSpacing.sm,
              gutter,
              spec.isShort ? 4 : AppSpacing.xs,
            ),
            child: Row(
              children: [
                if (!widget.immersiveListening)
                  Expanded(
                    child: Text(
                      widget.ktvMode ? 'KTV 歌词' : '同步歌词',
                      style:
                          (spec.isCompact || spec.isShort
                                  ? Theme.of(context).textTheme.titleMedium
                                  : Theme.of(context).textTheme.titleLarge)
                              ?.copyWith(fontWeight: FontWeight.w800),
                    ),
                  )
                else
                  const Spacer(),
                if (hasBilingual) ...[
                  InkWell(
                    key: const ValueKey('player-lyrics-pane-bilingual-toggle'),
                    onTap: () =>
                        setState(() => _showSecondary = !_showSecondary),
                    borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: _showSecondary
                            ? AppColors.accent.withAlpha(24)
                            : AppColors.bgElevated,
                        borderRadius: BorderRadius.circular(
                          AppSpacing.radiusSmall,
                        ),
                        border: Border.all(
                          color: _showSecondary
                              ? AppColors.accent.withAlpha(110)
                              : AppColors.borderMuted,
                        ),
                      ),
                      child: Text(
                        _showSecondary ? '双语' : '仅原文',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: _showSecondary
                              ? AppColors.accent
                              : AppColors.textSecondary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                ],
                if (!widget.immersiveListening &&
                    widget.onReplaceLyrics != null) ...[
                  IconButton(
                    key: const ValueKey('player-lyrics-pane-replace-lyrics'),
                    tooltip: '更换歌词',
                    onPressed: widget.onReplaceLyrics,
                    icon: const Icon(Icons.travel_explore_rounded, size: 20),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                ],
                if (widget.ktvMode && widget.onOpenFullScreenKtv != null)
                  spec.isCompact
                      ? IconButton(
                          tooltip: '全屏 KTV',
                          onPressed: widget.onOpenFullScreenKtv,
                          icon: const Icon(Icons.fullscreen_rounded),
                        )
                      : TextButton.icon(
                          onPressed: widget.onOpenFullScreenKtv,
                          icon: const Icon(Icons.fullscreen_rounded),
                          label: const Text('全屏'),
                        ),
              ],
            ),
          ),
        Expanded(
          child: widget.ktvMode
              ? _KtvFocusLyrics(
                  lyrics: widget.lyrics,
                  currentIndex: widget.currentIndex,
                  showSecondary: _showSecondary,
                  onLyricTap: widget.onLyricTap,
                )
              : _ScrollableLyrics(
                  lyrics: widget.lyrics,
                  currentIndex: widget.currentIndex,
                  showSecondary: _showSecondary,
                  immersiveListening: widget.immersiveListening,
                  onLyricTap: widget.onLyricTap,
                ),
        ),
      ],
    );
  }
}

class _ScrollableLyrics extends StatefulWidget {
  final List<LyricLine> lyrics;
  final int? currentIndex;
  final bool showSecondary;
  final bool immersiveListening;
  final ValueChanged<LyricLine> onLyricTap;

  const _ScrollableLyrics({
    required this.lyrics,
    required this.currentIndex,
    required this.showSecondary,
    required this.immersiveListening,
    required this.onLyricTap,
  });

  @override
  State<_ScrollableLyrics> createState() => _ScrollableLyricsState();
}

class _ScrollableLyricsState extends State<_ScrollableLyrics> {
  static const double _estimatedRowExtent = 68;

  /// Spotify-style upper anchor so only 1–2 past lines stay visible above
  /// while upcoming lyrics fill the rest of the viewport.
  static const double _anchorFraction = 0.25;

  final ScrollController _scrollController = ScrollController();
  final GlobalKey _viewportKey = GlobalKey();
  final Map<int, GlobalKey> _rowKeys = <int, GlobalKey>{};
  double? _lastViewportHeight;
  bool _isUserDragging = false;
  bool _sawUserDrag = false;
  int? _previewIndex;

  GlobalKey _keyForRow(int index) => _rowKeys.putIfAbsent(index, GlobalKey.new);

  @override
  void initState() {
    super.initState();
    _scheduleFollow();
  }

  @override
  void didUpdateWidget(covariant _ScrollableLyrics oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lyrics.length != widget.lyrics.length) {
      _rowKeys.removeWhere((index, _) => index >= widget.lyrics.length);
      if (_previewIndex != null && _previewIndex! >= widget.lyrics.length) {
        _previewIndex = null;
      }
    }
    if (!_isUserDragging &&
        (oldWidget.currentIndex != widget.currentIndex ||
            oldWidget.lyrics.length != widget.lyrics.length)) {
      _scheduleFollow();
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scheduleFollow({bool allowFallback = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients || _isUserDragging) return;
      final index = widget.currentIndex;
      if (index == null || index < 0 || index >= widget.lyrics.length) return;

      final activeContext = _rowKeys[index]?.currentContext;
      if (activeContext != null) {
        Scrollable.ensureVisible(
          activeContext,
          alignment: _anchorFraction,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
        );
        return;
      }

      if (!allowFallback) return;
      final position = _scrollController.position;
      final rawTarget =
          index * _estimatedRowExtent -
          position.viewportDimension * _anchorFraction;
      final target = rawTarget
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      if ((_scrollController.offset - target).abs() < 4) {
        _scheduleFollow(allowFallback: false);
        return;
      }

      _scrollController
          .animateTo(
            target,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
          )
          .then((_) {
            if (mounted && !_isUserDragging) {
              _scheduleFollow(allowFallback: false);
            }
          });
    });
  }

  int? _findClosestLineToAnchor() {
    final viewportBox =
        _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewportBox == null || !viewportBox.hasSize) return null;
    final anchorY = viewportBox
        .localToGlobal(Offset(0, viewportBox.size.height * _anchorFraction))
        .dy;

    int? closestIndex;
    double closestDistance = double.infinity;
    for (final entry in _rowKeys.entries) {
      if (entry.key < 0 || entry.key >= widget.lyrics.length) continue;
      final renderObject = entry.value.currentContext?.findRenderObject();
      if (renderObject is! RenderBox || !renderObject.hasSize) continue;
      final rowCenterY = renderObject
          .localToGlobal(Offset(0, renderObject.size.height / 2))
          .dy;
      final distance = (rowCenterY - anchorY).abs();
      if (distance < closestDistance) {
        closestDistance = distance;
        closestIndex = entry.key;
      }
    }
    return closestIndex;
  }

  void _commitPreviewSeek(int? targetIndex) {
    setState(() {
      _isUserDragging = false;
      _sawUserDrag = false;
      _previewIndex = null;
    });
    if (targetIndex != null &&
        targetIndex >= 0 &&
        targetIndex < widget.lyrics.length) {
      widget.onLyricTap(widget.lyrics[targetIndex]);
    }
    _scheduleFollow();
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification) {
      if (notification.dragDetails != null) {
        final preview = _findClosestLineToAnchor() ?? widget.currentIndex;
        setState(() {
          _sawUserDrag = true;
          _isUserDragging = true;
          _previewIndex = preview;
        });
      }
    } else if (notification is UserScrollNotification) {
      if (notification.direction != ScrollDirection.idle && !_isUserDragging) {
        final preview = _findClosestLineToAnchor() ?? widget.currentIndex;
        setState(() {
          _sawUserDrag = true;
          _isUserDragging = true;
          _previewIndex = preview;
        });
      }
    } else if (notification is ScrollUpdateNotification) {
      if (_isUserDragging) {
        final closest = _findClosestLineToAnchor();
        if (closest != null && closest != _previewIndex) {
          setState(() => _previewIndex = closest);
        }
      }
    } else if (notification is ScrollEndNotification) {
      if (_isUserDragging && _sawUserDrag) {
        _commitPreviewSeek(_previewIndex ?? _findClosestLineToAnchor());
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final gutter = spec.pageGutter.clamp(12, 32).toDouble();
    final immersive = widget.immersiveListening;
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : 0.0;
        if (viewportHeight > 0 &&
            (_lastViewportHeight == null ||
                (_lastViewportHeight! - viewportHeight).abs() > 16)) {
          _lastViewportHeight = viewportHeight;
          _scheduleFollow();
        }
        final topPad = viewportHeight > 0
            ? (viewportHeight * 0.16).clamp(AppSpacing.sm, 120.0).toDouble()
            : (spec.isShort ? AppSpacing.sm : AppSpacing.lg);
        final bottomPad = viewportHeight > 0
            ? (viewportHeight * 0.68)
                  .clamp(AppSpacing.xl, viewportHeight * 0.72)
                  .toDouble()
            : (spec.isShort ? AppSpacing.md : AppSpacing.xxl);

        final rawList = ListView.builder(
          controller: _scrollController,
          padding: EdgeInsets.fromLTRB(gutter, topPad, gutter, bottomPad),
          itemCount: widget.lyrics.length,
          itemBuilder: (context, index) {
            final line = widget.lyrics[index];
            final current = widget.currentIndex == index;
            final preview = _isUserDragging && _previewIndex == index;
            final parts = splitBilingualLyricText(line.text);
            final showTranslation = widget.showSecondary && parts.hasSecondary;
            final row = immersive
                ? _buildImmersiveRow(
                    context,
                    spec: spec,
                    line: line,
                    parts: parts,
                    current: current || preview,
                    showTranslation: showTranslation,
                  )
                : _buildStandardRow(
                    context,
                    spec: spec,
                    line: line,
                    parts: parts,
                    current: current || preview,
                    showTranslation: showTranslation,
                  );
            return KeyedSubtree(key: _keyForRow(index), child: row);
          },
        );

        final interactiveList = ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(
            dragDevices: const {
              PointerDeviceKind.touch,
              PointerDeviceKind.mouse,
              PointerDeviceKind.trackpad,
              PointerDeviceKind.stylus,
            },
          ),
          child: NotificationListener<ScrollNotification>(
            onNotification: _handleScrollNotification,
            child: rawList,
          ),
        );

        final isTight = spec.isCompact || spec.isShort;
        final content = immersive
            ? ShaderMask(
                shaderCallback: (bounds) => LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    AppColors.textPrimary,
                    AppColors.textPrimary,
                    Colors.transparent,
                  ],
                  stops: isTight
                      ? const [0.0, 0.07, 0.86, 1.0]
                      : const [0.0, 0.05, 0.88, 1.0],
                ).createShader(bounds),
                blendMode: BlendMode.dstIn,
                child: interactiveList,
              )
            : interactiveList;

        final previewLine =
            _isUserDragging &&
                _previewIndex != null &&
                _previewIndex! >= 0 &&
                _previewIndex! < widget.lyrics.length
            ? widget.lyrics[_previewIndex!]
            : null;
        final anchorTop = (viewportHeight * _anchorFraction).clamp(
          24.0,
          viewportHeight > 48 ? viewportHeight - 24.0 : 24.0,
        );

        return Stack(
          key: _viewportKey,
          children: [
            content,
            if (previewLine != null)
              Positioned(
                left: gutter,
                right: gutter,
                top: anchorTop - 14,
                child: Row(
                  children: [
                    Expanded(
                      child: IgnorePointer(
                        child: Container(
                          height: 1,
                          color: AppColors.accent.withAlpha(110),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Material(
                      key: const ValueKey('player-lyrics-drag-seek-pill'),
                      color: AppColors.bgElevated.withAlpha(235),
                      borderRadius: BorderRadius.circular(
                        AppSpacing.radiusLarge,
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(
                          AppSpacing.radiusLarge,
                        ),
                        onTap: () => _commitPreviewSeek(_previewIndex),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(
                              AppSpacing.radiusLarge,
                            ),
                            border: Border.all(
                              color: AppColors.accent.withAlpha(120),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.play_arrow_rounded,
                                size: 14,
                                color: AppColors.accent,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                _formatTime(previewLine.startTime),
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(
                                      color: AppColors.accent,
                                      fontWeight: FontWeight.w700,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildImmersiveRow(
    BuildContext context, {
    required AppLayoutSpec spec,
    required LyricLine line,
    required BilingualLyricParts parts,
    required bool current,
    required bool showTranslation,
  }) {
    final textTheme = Theme.of(context).textTheme;
    final activeStyle =
        (spec.isCompact || spec.isShort
                ? textTheme.titleLarge
                : textTheme.headlineSmall)
            ?.copyWith(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w800,
              height: 1.45,
            ) ??
        const TextStyle(fontWeight: FontWeight.w800);
    final inactiveStyle =
        (spec.isCompact || spec.isShort
                ? textTheme.bodyLarge
                : textTheme.titleMedium)
            ?.copyWith(
              color: AppColors.textSecondary.withAlpha(155),
              fontWeight: FontWeight.w500,
              height: 1.45,
            ) ??
        const TextStyle(fontWeight: FontWeight.w500);

    return Padding(
      padding: EdgeInsets.symmetric(vertical: spec.isShort ? 4 : AppSpacing.xs),
      child: Material(
        color: current ? AppColors.accent.withAlpha(16) : Colors.transparent,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLarge),
        child: AppTapTarget(
          label: PlayerLyricSemantics.listRow(
            time: _formatTime(line.startTime),
            text: line.text,
            chorus: line.isChorus,
            current: current,
          ),
          hint: PlayerLyricSemantics.seekHint,
          selected: current,
          onTap: () => widget.onLyricTap(line),
          child: InkWell(
            onTap: () => widget.onLyricTap(line),
            borderRadius: BorderRadius.circular(AppSpacing.radiusLarge),
            hoverColor: AppColors.accent.withAlpha(12),
            splashColor: AppColors.accent.withAlpha(24),
            highlightColor: Colors.transparent,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: AppSpacing.lg,
                vertical: spec.isShort ? AppSpacing.xs : AppSpacing.sm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    style: current ? activeStyle : inactiveStyle,
                    textAlign: TextAlign.center,
                    child: Text(parts.primary, textAlign: TextAlign.center),
                  ),
                  if (showTranslation) ...[
                    const SizedBox(height: 4),
                    Text(
                      parts.secondary!,
                      textAlign: TextAlign.center,
                      style: textTheme.bodyMedium?.copyWith(
                        color: current
                            ? AppColors.accent
                            : AppColors.textTertiary.withAlpha(170),
                        height: 1.35,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStandardRow(
    BuildContext context, {
    required AppLayoutSpec spec,
    required LyricLine line,
    required BilingualLyricParts parts,
    required bool current,
    required bool showTranslation,
  }) {
    return Material(
      color: current ? AppColors.accent.withAlpha(18) : Colors.transparent,
      borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
      child: AppTapTarget(
        label: PlayerLyricSemantics.listRow(
          time: _formatTime(line.startTime),
          text: line.text,
          chorus: line.isChorus,
          current: current,
        ),
        hint: PlayerLyricSemantics.seekHint,
        selected: current,
        onTap: () => widget.onLyricTap(line),
        child: InkWell(
          onTap: () => widget.onLyricTap(line),
          borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
          hoverColor: AppColors.accent.withAlpha(12),
          highlightColor: Colors.transparent,
          child: Container(
            constraints: BoxConstraints(
              minHeight: spec.minimumInteractiveExtent,
            ),
            padding: EdgeInsets.symmetric(
              horizontal: spec.isCompact ? AppSpacing.sm : AppSpacing.md,
              vertical: spec.isShort ? 6 : AppSpacing.sm,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: spec.isCompact ? 48 : 58,
                  child: Text(
                    _formatTime(line.startTime),
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: current
                          ? AppColors.accent
                          : AppColors.textTertiary,
                    ),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        parts.primary,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              color: current
                                  ? AppColors.textPrimary
                                  : AppColors.textSecondary,
                              fontWeight: current
                                  ? FontWeight.w800
                                  : FontWeight.w500,
                              height: spec.isShort ? 1.3 : 1.45,
                            ),
                      ),
                      if (showTranslation) ...[
                        const SizedBox(height: 2),
                        Text(
                          parts.secondary!,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: current
                                    ? AppColors.textSecondary
                                    : AppColors.textTertiary,
                                height: 1.35,
                              ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (line.isChorus && !spec.isCompact)
                  Padding(
                    padding: const EdgeInsets.only(left: AppSpacing.sm),
                    child: Icon(
                      Icons.queue_music_rounded,
                      size: 18,
                      color: AppColors.accent,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _KtvFocusLyrics extends StatelessWidget {
  final List<LyricLine> lyrics;
  final int? currentIndex;
  final bool showSecondary;
  final ValueChanged<LyricLine> onLyricTap;

  const _KtvFocusLyrics({
    required this.lyrics,
    required this.currentIndex,
    required this.showSecondary,
    required this.onLyricTap,
  });

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final index = (currentIndex ?? 0).clamp(0, lyrics.length - 1).toInt();
    final previous = index > 0 ? lyrics[index - 1] : null;
    final current = lyrics[index];
    final next = index + 1 < lyrics.length ? lyrics[index + 1] : null;
    final gap = spec.isShort ? AppSpacing.sm : AppSpacing.xl;
    final horizontal = spec.pageGutter.clamp(16, 48).toDouble();

    final previousStyle =
        (spec.isShort || spec.isCompact
                ? Theme.of(context).textTheme.bodyLarge
                : Theme.of(context).textTheme.titleMedium)
            ?.copyWith(color: AppColors.textTertiary);
    final currentStyle =
        (spec.isShort || spec.isCompact
                ? Theme.of(context).textTheme.headlineSmall
                : Theme.of(context).textTheme.headlineMedium)
            ?.copyWith(
              color: AppColors.accent,
              fontWeight: FontWeight.w900,
              height: 1.3,
            );
    final nextStyle =
        (spec.isShort || spec.isCompact
                ? Theme.of(context).textTheme.titleMedium
                : Theme.of(context).textTheme.titleLarge)
            ?.copyWith(color: AppColors.textSecondary);

    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.symmetric(
          horizontal: horizontal,
          vertical: spec.isShort ? AppSpacing.sm : AppSpacing.xxl,
        ),
        child: Column(
          children: [
            _FocusLyricLine(
              line: previous,
              role: PlayerFocusLyricRole.previous,
              style: previousStyle,
              showSecondary: showSecondary,
              onTap: previous == null ? null : () => onLyricTap(previous),
            ),
            SizedBox(height: gap),
            _FocusLyricLine(
              line: current,
              role: PlayerFocusLyricRole.current,
              style: currentStyle,
              showSecondary: showSecondary,
              onTap: () => onLyricTap(current),
            ),
            SizedBox(height: gap),
            _FocusLyricLine(
              line: next,
              role: PlayerFocusLyricRole.next,
              style: nextStyle,
              showSecondary: showSecondary,
              onTap: next == null ? null : () => onLyricTap(next),
            ),
          ],
        ),
      ),
    );
  }
}

class _FocusLyricLine extends StatelessWidget {
  final LyricLine? line;
  final PlayerFocusLyricRole role;
  final TextStyle? style;
  final bool showSecondary;
  final VoidCallback? onTap;

  const _FocusLyricLine({
    required this.line,
    required this.role,
    required this.style,
    required this.showSecondary,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    if (line == null) {
      return SizedBox(height: spec.isShort ? 18 : 32);
    }
    final parts = splitBilingualLyricText(line!.text);
    final showTranslation = showSecondary && parts.hasSecondary;
    final secondaryStyle = style?.copyWith(
      fontSize: ((style?.fontSize ?? 18.0) * 0.65).clamp(12.0, 18.0).toDouble(),
      fontWeight: FontWeight.w500,
      color: role == PlayerFocusLyricRole.current
          ? AppColors.textSecondary
          : AppColors.textTertiary,
      height: 1.35,
    );
    return AppTapTarget(
      label: PlayerLyricSemantics.focusLine(role, line!.text),
      hint: onTap == null ? null : PlayerLyricSemantics.seekHint,
      selected: role == PlayerFocusLyricRole.current,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
        child: Container(
          constraints: BoxConstraints(minHeight: spec.minimumInteractiveExtent),
          padding: EdgeInsets.all(spec.isShort ? 6 : AppSpacing.sm),
          child: showTranslation
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      parts.primary,
                      textAlign: TextAlign.center,
                      style: style,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      parts.secondary!,
                      textAlign: TextAlign.center,
                      style: secondaryStyle,
                    ),
                  ],
                )
              : Text(parts.primary, textAlign: TextAlign.center, style: style),
        ),
      ),
    );
  }
}

class _NoLyricsState extends StatelessWidget {
  final ValueChanged<LyricsSourceChoice?>? onAddLyrics;
  final Future<void> Function()? onRecognizeLocally;
  final bool onlineLyricsAvailable;

  const _NoLyricsState({
    required this.onAddLyrics,
    required this.onRecognizeLocally,
    required this.onlineLyricsAvailable,
  });

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final addLyrics = onAddLyrics;
    final recognizeLocally = AppCapabilities.lyricWorkbench
        ? onRecognizeLocally
        : null;
    final hasActions = addLyrics != null || recognizeLocally != null;
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(spec.pageGutter),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.lyrics_outlined,
              size: 52,
              color: AppColors.textTertiary,
            ),
            const SizedBox(height: AppSpacing.md),
            Text('这首歌还没有歌词', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: AppSpacing.xs),
            Text(
              !hasActions
                  ? '可以继续普通播放，有时间轴的歌词才能进入 KTV 模式。'
                  : recognizeLocally != null
                  ? '可联网获取滚动歌词或非滚动纯文本歌词，也可使用本地 AI 模型识别并应用到歌曲；'
                        '有时间轴的歌词支持同步滚动与 KTV 模式。'
                  : '可以联网获取歌词，或粘贴纯文本歌词作为参考（静态显示、手动滚动）；'
                        '有时间轴的歌词才能进入 KTV 模式。',
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppColors.textTertiary),
            ),
            if (hasActions) ...[
              const SizedBox(height: AppSpacing.md),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: [
                  if (addLyrics != null && onlineLyricsAvailable)
                    FilledButton.icon(
                      key: const ValueKey('player-fetch-lyrics'),
                      onPressed: () => addLyrics(LyricsSourceChoice.online),
                      icon: const Icon(Icons.travel_explore_rounded),
                      label: const Text('联网获取歌词'),
                    ),
                  if (recognizeLocally != null)
                    FilledButton.tonalIcon(
                      key: const ValueKey('player-local-asr-lyrics'),
                      onPressed: recognizeLocally,
                      icon: const Icon(Icons.auto_awesome_outlined),
                      label: const Text('本地 AI 识别歌词'),
                    ),
                  if (addLyrics != null) ...[
                    OutlinedButton.icon(
                      key: const ValueKey('player-paste-lyrics'),
                      onPressed: () => addLyrics(LyricsSourceChoice.paste),
                      icon: const Icon(Icons.content_paste_rounded),
                      label: const Text('粘贴歌词'),
                    ),
                    TextButton.icon(
                      key: const ValueKey('player-import-lyrics-file'),
                      onPressed: () => addLyrics(LyricsSourceChoice.file),
                      icon: const Icon(Icons.file_open_outlined),
                      label: const Text('导入歌词文件'),
                    ),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String _formatTime(Duration value) {
  final minutes = value.inMinutes.toString().padLeft(2, '0');
  final seconds = value.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}
