import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../domain/services/playback_session_service.dart';

class PlaybackModeControls extends StatelessWidget {
  final PlaybackSessionService session;
  final PlaybackSessionState? sessionState;
  final bool compact;

  const PlaybackModeControls({
    super.key,
    required this.session,
    this.sessionState,
    this.compact = false,
  });

  PlaybackRepeatMode _nextRepeatMode(PlaybackRepeatMode current) {
    switch (current) {
      case PlaybackRepeatMode.off:
        return PlaybackRepeatMode.all;
      case PlaybackRepeatMode.all:
        return PlaybackRepeatMode.one;
      case PlaybackRepeatMode.one:
        return PlaybackRepeatMode.off;
    }
  }

  String _repeatTooltip(PlaybackRepeatMode mode) {
    switch (mode) {
      case PlaybackRepeatMode.off:
        return '循环关闭 · 点击开启列表循环';
      case PlaybackRepeatMode.all:
        return '列表循环 · 点击切换单曲循环';
      case PlaybackRepeatMode.one:
        return '单曲循环 · 点击关闭循环';
    }
  }

  @override
  Widget build(BuildContext context) {
    final providedState = sessionState;
    if (providedState != null) return _buildForState(context, providedState);

    return StreamBuilder<PlaybackSessionState>(
      stream: session.stateStream,
      initialData: session.currentState,
      builder: (context, snapshot) =>
          _buildForState(context, snapshot.data ?? session.currentState),
    );
  }

  Widget _buildForState(BuildContext context, PlaybackSessionState state) {
    final shuffle = state.shuffleEnabled;
    final repeat = state.repeatMode;
    final activeColor = Theme.of(context).colorScheme.primary;
    final inactiveColor = AppColors.textTertiary;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          visualDensity: compact ? VisualDensity.compact : null,
          tooltip: shuffle ? '关闭随机播放' : '开启随机播放',
          onPressed: state.queue.length < 2
              ? null
              : () => session.setShuffleEnabled(!shuffle),
          color: shuffle ? activeColor : inactiveColor,
          icon: const Icon(Icons.shuffle_rounded),
        ),
        IconButton(
          visualDensity: compact ? VisualDensity.compact : null,
          tooltip: _repeatTooltip(repeat),
          onPressed: state.currentItem == null
              ? null
              : () => session.setRepeatMode(_nextRepeatMode(repeat)),
          color: repeat == PlaybackRepeatMode.off ? inactiveColor : activeColor,
          icon: Icon(
            repeat == PlaybackRepeatMode.one
                ? Icons.repeat_one_rounded
                : Icons.repeat_rounded,
          ),
        ),
      ],
    );
  }
}

/// Single-icon cycle button for compact bars:
/// 顺序播放 -> 列表循环 -> 单曲循环 -> 随机播放 -> 顺序播放.
class CompactPlaybackModeButton extends StatelessWidget {
  final PlaybackSessionService session;
  final PlaybackSessionState? sessionState;
  final double? iconSize;
  final double? buttonSize;

  const CompactPlaybackModeButton({
    super.key,
    required this.session,
    this.sessionState,
    this.iconSize,
    this.buttonSize,
  });

  Future<void> _cycle(PlaybackSessionState state) async {
    if (state.shuffleEnabled) {
      await session.setShuffleEnabled(false);
      await session.setRepeatMode(PlaybackRepeatMode.off);
      return;
    }
    switch (state.repeatMode) {
      case PlaybackRepeatMode.off:
        await session.setRepeatMode(PlaybackRepeatMode.all);
        return;
      case PlaybackRepeatMode.all:
        await session.setRepeatMode(PlaybackRepeatMode.one);
        return;
      case PlaybackRepeatMode.one:
        await session.setRepeatMode(PlaybackRepeatMode.all);
        await session.setShuffleEnabled(true);
        return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final provided = sessionState;
    if (provided != null) return _buildForState(context, provided);
    return StreamBuilder<PlaybackSessionState>(
      stream: session.stateStream,
      initialData: session.currentState,
      builder: (context, snapshot) =>
          _buildForState(context, snapshot.data ?? session.currentState),
    );
  }

  Widget _buildForState(BuildContext context, PlaybackSessionState state) {
    final activeColor = Theme.of(context).colorScheme.primary;
    final inactiveColor = AppColors.textTertiary;

    final IconData icon;
    final String tooltip;
    final Color color;
    if (state.shuffleEnabled) {
      icon = Icons.shuffle_rounded;
      tooltip = '随机播放 · 点击切换顺序播放';
      color = activeColor;
    } else if (state.repeatMode == PlaybackRepeatMode.one) {
      icon = Icons.repeat_one_rounded;
      tooltip = '单曲循环 · 点击切换随机播放';
      color = activeColor;
    } else if (state.repeatMode == PlaybackRepeatMode.all) {
      icon = Icons.repeat_rounded;
      tooltip = '列表循环 · 点击切换单曲循环';
      color = activeColor;
    } else {
      icon = Icons.repeat_rounded;
      tooltip = '顺序播放 · 点击切换列表循环';
      color = inactiveColor;
    }

    final fixedStyle = buttonSize == null
        ? null
        : IconButton.styleFrom(
            minimumSize: Size.square(buttonSize!),
            fixedSize: Size.square(buttonSize!),
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          );
    return IconButton(
      key: const ValueKey('playback-mode:compact-cycle'),
      visualDensity: buttonSize == null ? VisualDensity.compact : null,
      style: fixedStyle,
      tooltip: tooltip,
      color: color,
      onPressed: state.currentItem == null ? null : () => _cycle(state),
      icon: Icon(icon, size: iconSize),
    );
  }
}
