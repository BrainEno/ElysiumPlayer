import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/lyric_timing.dart';
import '../../domain/models/playback_state.dart';
import '../../domain/services/audio_player_service.dart';
import '../../domain/services/playback_lyrics_availability.dart';
import '../../domain/services/playback_session_service.dart';
import 'bilingual_lyric_display.dart';

/// Current displayed line pair for desktop floating lyrics.
class DesktopLyricsLine {
  final String primary;
  final String secondary;

  const DesktopLyricsLine({required this.primary, this.secondary = ''});

  @override
  bool operator ==(Object other) =>
      other is DesktopLyricsLine &&
      other.primary == primary &&
      other.secondary == secondary;

  @override
  int get hashCode => Object.hash(primary, secondary);
}

/// Controls the floating desktop lyrics bar (native macOS floating `NSPanel`
/// via method channel, with an in-app draggable overlay fallback on other
/// platforms or in widget tests).
class DesktopLyricsController {
  DesktopLyricsController({
    required this.session,
    required this.audio,
    required this.lyricsResolver,
    MethodChannel? channel,
  }) : _channel = channel ?? const MethodChannel(_channelName) {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  static const String _channelName = 'lyric_forge/desktop_lyrics';

  final PlaybackSessionService session;
  final AudioPlayerService audio;
  final PlaybackLyricsResolver lyricsResolver;
  final MethodChannel _channel;

  final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);
  final ValueNotifier<DesktopLyricsLine> currentLine =
      ValueNotifier<DesktopLyricsLine>(
        const DesktopLyricsLine(primary: 'Elysium Player'),
      );

  StreamSubscription<PlaybackSessionState>? _sessionSub;
  StreamSubscription<PlaybackState>? _audioSub;
  OverlayState? _fallbackOverlayState;
  OverlayEntry? _fallbackOverlay;
  bool _usingNativePanel = false;
  String? _loadedSongKey;
  LyricDocument? _loadedDocument;
  int _loadGeneration = 0;
  DesktopLyricsLine? _lastPushedLine;
  Offset _overlayOffset = Offset.zero;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'closed') {
      await disable();
    }
  }

  Future<void> toggle(BuildContext context) async {
    if (enabled.value) {
      await disable();
    } else {
      await enable(context);
    }
  }

  Future<void> enable(BuildContext context) async {
    if (enabled.value) return;
    _fallbackOverlayState = Overlay.maybeOf(context, rootOverlay: true);
    enabled.value = true;
    _lastPushedLine = null;

    _sessionSub ??= session.stateStream.listen((_) {
      unawaited(_syncSongAndLine());
    });
    _audioSub ??= audio.stateStream.listen((_) {
      unawaited(_pushCurrentLine());
    });

    await _pushCurrentLine(forceShow: true);
    await _syncSongAndLine(forceShow: true);
  }

  Future<void> disable() async {
    if (!enabled.value && _fallbackOverlay == null && !_usingNativePanel) {
      return;
    }
    enabled.value = false;
    _fallbackOverlayState = null;
    _lastPushedLine = null;
    _removeFallbackOverlay();
    await _sessionSub?.cancel();
    _sessionSub = null;
    await _audioSub?.cancel();
    _audioSub = null;
    if (_usingNativePanel) {
      _usingNativePanel = false;
      try {
        await _channel.invokeMethod<void>('hide');
      } on MissingPluginException {
        // Ignore when native channel is unavailable.
      } on PlatformException {
        // Ignore best-effort hide failures.
      }
    }
  }

  Future<void> _syncSongAndLine({bool forceShow = false}) async {
    if (!enabled.value) return;
    final item = session.currentState.currentItem;
    final key = item == null
        ? null
        : '${item.id}|${item.audioAsset.originalPath}|${item.projectId}|${item.hasLyrics}';

    if (key != _loadedSongKey) {
      _loadedSongKey = key;
      _loadedDocument = null;
      final gen = ++_loadGeneration;
      if (item != null) {
        try {
          final resolved = await lyricsResolver.resolveAndSync(item);
          if (gen != _loadGeneration || !enabled.value) return;
          if (resolved.hasLocalLyrics) {
            _loadedDocument = resolved.localLyrics;
          } else if (resolved.projectId != null &&
              resolved.projectId!.isNotEmpty) {
            final project = await lyricsResolver.projectRepository
                .getProjectById(resolved.projectId!);
            if (gen != _loadGeneration || !enabled.value) return;
            _loadedDocument = project?.lyricDocument;
          }
        } catch (_) {
          if (gen != _loadGeneration || !enabled.value) return;
          _loadedDocument = null;
        }
      }
    }

    await _pushCurrentLine(forceShow: forceShow);
  }

  DesktopLyricsLine _computeLine() {
    final item = session.currentState.currentItem;
    if (item == null) {
      return const DesktopLyricsLine(primary: '暂无正在播放的歌曲');
    }
    final artist = item.artist?.trim();
    final songSubtitle = artist != null && artist.isNotEmpty
        ? '${item.title} · $artist'
        : item.title;

    final doc = _loadedDocument;
    if (doc == null || doc.lines.isEmpty) {
      return DesktopLyricsLine(primary: item.title, secondary: '暂无同步歌词');
    }
    if (!doc.isTimed) {
      return DesktopLyricsLine(
        primary: doc.lines.first.text,
        secondary: songSubtitle,
      );
    }

    final position = audio.currentState.position;
    final index = doc.activeLineIndex(position);
    if (index == null || index < 0 || index >= doc.lines.length) {
      final firstParts = splitBilingualLyricText(doc.lines.first.text);
      return DesktopLyricsLine(
        primary: item.title,
        secondary: firstParts.primary,
      );
    }

    final line = doc.lines[index];
    final parts = splitBilingualLyricText(line.text);
    String secondary = parts.hasSecondary ? parts.secondary! : '';
    if (secondary.isEmpty && index + 1 < doc.lines.length) {
      secondary = splitBilingualLyricText(doc.lines[index + 1].text).primary;
    }
    return DesktopLyricsLine(
      primary: parts.primary.isEmpty ? item.title : parts.primary,
      secondary: secondary.isEmpty ? songSubtitle : secondary,
    );
  }

  Future<void> _pushCurrentLine({bool forceShow = false}) async {
    if (!enabled.value) return;
    final line = _computeLine();
    if (!forceShow && line == _lastPushedLine) return;
    _lastPushedLine = line;
    currentLine.value = line;

    final payload = <String, String>{
      'primary': line.primary,
      'secondary': line.secondary,
    };

    final supportsNativePanel =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
    if (supportsNativePanel && (forceShow || _usingNativePanel)) {
      try {
        final method = forceShow ? 'show' : 'update';
        final handled = await _channel.invokeMethod<bool>(method, payload);
        if (handled == true) {
          _usingNativePanel = true;
          return;
        }
        _usingNativePanel = false;
      } on MissingPluginException {
        _usingNativePanel = false;
      } on PlatformException {
        _usingNativePanel = false;
      }
    }

    final fallbackOverlay = _fallbackOverlayState;
    if (fallbackOverlay != null &&
        fallbackOverlay.mounted &&
        _fallbackOverlay == null) {
      _insertFallbackOverlay(fallbackOverlay);
    }
  }

  void _insertFallbackOverlay(OverlayState overlay) {
    _overlayOffset = Offset.zero;
    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (overlayContext) {
        final media = MediaQuery.of(overlayContext);
        final width = (media.size.width - 48).clamp(280.0, 620.0).toDouble();
        return Positioned(
          left: (media.size.width - width) / 2 + _overlayOffset.dx,
          bottom: 96 - _overlayOffset.dy,
          width: width,
          child: GestureDetector(
            onPanUpdate: (details) {
              _overlayOffset += details.delta;
              entry.markNeedsBuild();
            },
            child: Material(
              key: const ValueKey('desktop-lyrics:fallback-banner'),
              color: AppColors.pureBlack.withAlpha(210),
              elevation: 12,
              borderRadius: BorderRadius.circular(AppSpacing.radiusLarge),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
                child: Row(
                  children: [
                    const SizedBox(width: 28),
                    Expanded(
                      child: ValueListenableBuilder<DesktopLyricsLine>(
                        valueListenable: currentLine,
                        builder: (context, line, _) => Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              line.primary,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.titleLarge
                                  ?.copyWith(
                                    color: AppColors.pureWhite,
                                    fontWeight: FontWeight.w800,
                                  ),
                            ),
                            if (line.secondary.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                line.secondary,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: AppColors.pureWhite.withAlpha(190),
                                    ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('desktop-lyrics:close-fallback'),
                      visualDensity: VisualDensity.compact,
                      tooltip: '关闭桌面歌词',
                      onPressed: () => unawaited(disable()),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: AppColors.pureWhite.withAlpha(200),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
    _fallbackOverlay = entry;
    overlay.insert(entry);
  }

  void _removeFallbackOverlay() {
    _fallbackOverlay?.remove();
    _fallbackOverlay = null;
  }

  void dispose() {
    unawaited(disable());
    _channel.setMethodCallHandler(null);
    enabled.dispose();
    currentLine.dispose();
  }
}
