import 'package:flutter/material.dart';

import '../../../../core/layout/app_capabilities.dart';
import '../../../../core/navigation/routes.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/lyric_timing.dart';
import '../../domain/models/playback_state.dart';
import '../../domain/services/playback_lyrics_availability.dart';
import '../../domain/services/playback_session_service.dart';
import '../local_library_dependencies.dart';
import '../playback_screen_dependencies.dart';
import '../screens/immersive_ktv_screen.dart';
import 'local_song_lyrics_import_action.dart';
import 'lyrics_source_sheet.dart';
import 'player_lyrics_pane.dart';
import 'reference_lyrics_view.dart';

/// Resolved lyrics payload for [NowPlayingLyricsPanel].
class _ResolvedNowPlayingLyrics {
  final String? projectId;
  final LyricDocument? document;

  const _ResolvedNowPlayingLyrics({this.projectId, this.document});
}

/// Embedded listening-mode lyrics panel for [NowPlayingScreen].
///
/// Displays direct local song lyrics (saved without creating a lyric project)
/// or linked project lyrics with scrolling highlight and tap-to-seek. When no
/// lyrics exist yet, presents the player's three-path acquisition options
/// (online search, paste/file import, and desktop local AI recognition).
class NowPlayingLyricsPanel extends StatefulWidget {
  final PlaybackItem item;
  final PlaybackState playback;
  final PlaybackSessionService session;
  final PlaybackLyricsResolver lyricsResolver;
  final ImmersiveKtvDependencies immersiveKtv;
  final LyricsImportDependencies? lyricsImport;

  const NowPlayingLyricsPanel({
    super.key,
    required this.item,
    required this.playback,
    required this.session,
    required this.lyricsResolver,
    required this.immersiveKtv,
    this.lyricsImport,
  });

  @override
  State<NowPlayingLyricsPanel> createState() => _NowPlayingLyricsPanelState();
}

class _NowPlayingLyricsPanelState extends State<NowPlayingLyricsPanel> {
  late Future<_ResolvedNowPlayingLyrics> _future;
  bool _openingLocalAsr = false;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void didUpdateWidget(covariant NowPlayingLyricsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldItem = oldWidget.item;
    final nextItem = widget.item;
    if (oldItem.id != nextItem.id ||
        oldItem.projectId != nextItem.projectId ||
        oldItem.hasLyrics != nextItem.hasLyrics ||
        oldItem.title != nextItem.title ||
        oldItem.artist != nextItem.artist ||
        oldItem.audioAsset.originalPath != nextItem.audioAsset.originalPath ||
        oldWidget.lyricsResolver != widget.lyricsResolver) {
      _future = _load();
    }
  }

  Future<_ResolvedNowPlayingLyrics> _load() async {
    final resolution = await widget.lyricsResolver.resolveAndSync(widget.item);
    if (resolution.hasLocalLyrics) {
      return _ResolvedNowPlayingLyrics(
        projectId: resolution.projectId,
        document: resolution.localLyrics,
      );
    }
    final projectId = resolution.projectId;
    if (projectId != null && projectId.isNotEmpty) {
      final project = await widget.lyricsResolver.projectRepository
          .getProjectById(projectId);
      return _ResolvedNowPlayingLyrics(
        projectId: projectId,
        document: project?.lyricDocument,
      );
    }
    return const _ResolvedNowPlayingLyrics();
  }

  void _reload() {
    if (!mounted) return;
    setState(() {
      _future = _load();
    });
  }

  Future<void> _handleAddLyrics(LyricsSourceChoice? choice) async {
    final lyricsImport = widget.lyricsImport;
    if (lyricsImport == null || widget.item.isRemoteStream) return;
    await importLyricsForLocalPlaybackItem(
      context,
      widget.item,
      lyricsImport,
      initialChoice: choice,
      navigateAfterSave: false,
    );
    _reload();
  }

  Future<void> _handleRecognizeLocally() async {
    final lyricsImport = widget.lyricsImport;
    if (_openingLocalAsr ||
        lyricsImport == null ||
        widget.item.isRemoteStream) {
      return;
    }
    setState(() => _openingLocalAsr = true);
    try {
      final project = await ensureLyricProjectForLocalItem(
        item: widget.item,
        dependencies: lyricsImport,
      );
      if (!mounted) return;
      await Navigator.pushNamed(context, Routes.lyricEditorPath(project.id));
      _reload();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('无法启动本地 AI 识别：$error')));
    } finally {
      if (mounted) setState(() => _openingLocalAsr = false);
    }
  }

  Future<void> _handleOpenEditor(String? projectId) async {
    final lyricsImport = widget.lyricsImport;
    if (projectId != null && projectId.isNotEmpty) {
      await Navigator.pushNamed(context, Routes.lyricEditorPath(projectId));
      _reload();
      return;
    }
    if (lyricsImport == null || widget.item.isRemoteStream) return;
    final project = await ensureLyricProjectForLocalItem(
      item: widget.item,
      dependencies: lyricsImport,
    );
    if (!mounted) return;
    await Navigator.pushNamed(context, Routes.lyricEditorPath(project.id));
    _reload();
  }

  void _openFullScreenKtv(String? projectId) {
    if (projectId == null || projectId.isEmpty) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ImmersiveKtvScreen(
          initialProjectId: projectId,
          dependencies: widget.immersiveKtv,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_ResolvedNowPlayingLyrics>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('歌词读取失败', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: AppSpacing.sm),
                OutlinedButton.icon(
                  onPressed: _reload,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('重试'),
                ),
              ],
            ),
          );
        }

        final resolved = snapshot.data ?? const _ResolvedNowPlayingLyrics();
        final document = resolved.document;
        final lines = document?.lines ?? const <LyricLine>[];
        final untimed = document?.isUntimed ?? false;
        final timed = document?.isTimed ?? false;
        final currentIndex = timed
            ? document?.activeLineIndex(widget.playback.position)
            : null;
        final canImport =
            widget.lyricsImport != null && !widget.item.isRemoteStream;

        return PlayerLyricsPane(
          lyrics: lines,
          untimed: untimed,
          sourceLabel: document == null
              ? null
              : lyricSourceLabel(document.metadata),
          ktvMode: false,
          immersiveListening: true,
          currentIndex: currentIndex,
          onLyricTap: (line) => widget.session.seek(line.startTime),
          onOpenFullScreenKtv: timed && resolved.projectId != null
              ? () => _openFullScreenKtv(resolved.projectId)
              : null,
          onOpenLyricEditor: AppCapabilities.lyricWorkbench && canImport
              ? () => _handleOpenEditor(resolved.projectId)
              : null,
          onRecognizeLocally: AppCapabilities.lyricWorkbench && canImport
              ? _handleRecognizeLocally
              : null,
          onAddLyrics: canImport ? _handleAddLyrics : null,
          onlineLyricsAvailable: widget.lyricsImport?.songLyricsLookup != null,
        );
      },
    );
  }
}
