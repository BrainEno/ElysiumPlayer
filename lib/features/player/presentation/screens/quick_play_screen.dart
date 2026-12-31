import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../../../core/diagnostics/app_logger.dart';
import '../../../../core/layout/app_capabilities.dart';
import '../../../../core/layout/app_responsive.dart';
import '../../../../core/navigation/routes.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_artwork.dart';
import '../../../../core/widgets/app_empty_state.dart';
import '../../../project/domain/models/audio_asset.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../domain/models/play_history.dart';
import '../../domain/models/playback_state.dart';
import '../../domain/repositories/local_media_collection_repository.dart';
import '../../domain/services/audio_library_import_service.dart';
import '../../domain/services/audio_player_service.dart';
import '../../domain/services/playback_session_service.dart';
import '../../domain/services/playlist_cover_storage.dart';
import '../local_library_dependencies.dart';
import '../widgets/local_media_metadata_dialog.dart';
import '../widgets/local_song_lyrics_import_action.dart';
import '../widgets/playback_facts.dart';
import '../widgets/playback_queue_panel.dart';
import '../widgets/player_lyrics_display_panel.dart';
import '../widgets/seekable_progress_bar.dart';
import '../widgets/session_transport_bar.dart';

/// Primary local-music player.
///
/// Songs remain ordinary local music until the user explicitly attaches lyrics
/// or starts a transcription workflow. Playback state/history is app-scoped and
/// survives route changes.
class QuickPlayScreen extends StatefulWidget {
  final PlayHistory? initialHistory;

  /// Supplied by the routing table (`lib/app/local_library_assembly.dart`).
  final LocalLibraryDependencies dependencies;

  const QuickPlayScreen({
    super.key,
    this.initialHistory,
    required this.dependencies,
  });

  @override
  State<QuickPlayScreen> createState() => _QuickPlayScreenState();
}

class _QuickPlayScreenState extends State<QuickPlayScreen> {
  late final AudioPlayerService _audio;
  late final AudioLibraryImportService _importer;
  late final PlaybackSessionService _session;
  StreamSubscription<PlaybackSessionState>? _sessionSubscription;

  File? _selectedFile;
  bool _isLoading = false;
  String? _error;

  /// The main screen's lyric display (round 68): one button cycles
  /// hidden → 默认显示 → 滚动歌词, and the panel below the player shows the
  /// paired lyric project's lines.
  PlayerLyricsDisplayMode _lyricsMode = PlayerLyricsDisplayMode.hidden;
  List<LyricLine> _lyricLines = const [];
  String? _lyricLinesItemId;

  @override
  void initState() {
    super.initState();
    final dependencies = widget.dependencies;
    _audio = dependencies.audioPlayer;
    _importer = dependencies.libraryImportService;
    _session = dependencies.playbackSession;

    final current = _session.currentState.currentItem;
    if (current != null && current.projectId == null) {
      _selectedFile = File(current.audioAsset.originalPath);
    }
    _sessionSubscription = _session.stateStream.listen(_syncSessionState);
    if (current != null && current.projectId == null) {
      unawaited(_refreshLyricsFor(current));
    }

    if (widget.initialHistory != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _loadHistory(widget.initialHistory!);
      });
    }
  }

  Future<void> _loadHistory(PlayHistory history) async {
    final file = File(history.filePath);
    if (!await file.exists()) {
      if (!mounted) return;
      setState(() => _error = '找不到这首音乐的本地文件，可能已被移动或删除。');
      return;
    }

    if (!mounted) return;
    setState(() {
      _selectedFile = file;
      _error = null;
    });
    await _playFile(file, resumeFrom: history.lastPosition);
  }

  Future<void> _pickFiles() async {
    try {
      final paths = await _importer.pickAudioFiles();
      if (paths.isNotEmpty) await _queuePaths(paths);
    } catch (error, stackTrace) {
      appLog.warning(
        'player',
        'Audio multi-select failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) setState(() => _error = '无法导入音频: $error');
    }
  }

  Future<void> _pickFolder() async {
    if (mounted) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }

    try {
      final paths = await _importer.pickAudioDirectory();
      if (paths.isEmpty) {
        if (mounted) setState(() => _error = '这个文件夹里没有找到支持的音频文件');
        return;
      }
      await _queuePaths(paths);
    } catch (error, stackTrace) {
      appLog.warning(
        'player',
        'Audio folder import failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) setState(() => _error = '无法读取音乐文件夹: $error');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _queuePaths(List<String> paths) async {
    final items = <PlaybackItem>[];
    for (final path in paths) {
      final file = File(path);
      if (!await file.exists()) continue;
      final format = _extension(path);
      if (!_importer.supportedExtensions.contains(format)) continue;

      final audioAsset = AudioAsset(originalPath: path, format: format);
      items.add(
        PlaybackItem(
          id: 'local:$path',
          title: _fileTitle(path),
          audioAsset: audioAsset,
          preferredSource: AudioSourceType.original,
          artworkPath: audioAsset.thumbnailPath,
        ),
      );
    }

    if (items.isEmpty) {
      if (mounted) setState(() => _error = '没有可播放的音频文件');
      return;
    }

    if (_selectedFile != null && _session.currentState.queue.isNotEmpty) {
      for (final item in items) {
        await _session.enqueue(item);
      }
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('已添加 ${items.length} 首到播放队列')));
      }
      return;
    }

    await _session.setQueue(items, startIndex: 0);
    if (!mounted) return;
    setState(() {
      _selectedFile = File(items.first.audioAsset.originalPath);
      _error = null;
    });
  }

  void _syncSessionState(PlaybackSessionState session) {
    if (!mounted) return;
    final current = session.currentItem;

    if (current == null) {
      if (_selectedFile != null) {
        setState(() {
          _selectedFile = null;
          _error = null;
        });
      }
      return;
    }

    if (current.projectId != null) {
      final projectId = current.projectId!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Navigator.pushReplacementNamed(context, Routes.playerPath(projectId));
        }
      });
      return;
    }

    setState(() {
      _selectedFile = File(current.audioAsset.originalPath);
      _error = null;
    });
    unawaited(_refreshLyricsFor(current));
  }

  /// Loads the paired lyric project's lines for the playing song, once per
  /// item. Resolution also repairs the queue's `hasLyrics` cache, so the
  /// badge and the toggle button agree with reality. [force] re-resolves
  /// after the user imports lyrics for the same item.
  Future<void> _refreshLyricsFor(
    PlaybackItem item, {
    bool force = false,
  }) async {
    if (!force && _lyricLinesItemId == item.id) return;
    _lyricLinesItemId = item.id;
    List<LyricLine> lines = const [];
    try {
      final resolver = widget.dependencies.lyricsImport.lyricsResolver;
      final resolution = await resolver.resolveAndSync(item);
      final projectId = resolution.projectId;
      if (projectId != null) {
        final project = await resolver.projectRepository.getProjectById(
          projectId,
        );
        lines = project?.lyricDocument?.lines ?? const [];
      }
    } catch (error, stackTrace) {
      appLog.warning(
        'player',
        'Lyric display resolution failed',
        error: error,
        stackTrace: stackTrace,
      );
      lines = const [];
    }
    if (!mounted || _lyricLinesItemId != item.id) return;
    setState(() => _lyricLines = lines);
  }

  /// The one icon button (图1): 关闭 → 默认显示 → 滚动歌词 → 关闭.
  void _cycleLyricsMode() {
    setState(() {
      _lyricsMode = switch (_lyricsMode) {
        PlayerLyricsDisplayMode.hidden => PlayerLyricsDisplayMode.display,
        PlayerLyricsDisplayMode.display => PlayerLyricsDisplayMode.follow,
        PlayerLyricsDisplayMode.follow => PlayerLyricsDisplayMode.hidden,
      };
    });
  }

  Future<void> _playFile(File file, {Duration? resumeFrom}) async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final asset = AudioAsset(
        originalPath: file.path,
        format: _extension(file.path),
      );
      await _session.playItem(
        PlaybackItem(
          id: 'local:${file.path}',
          title: _fileTitle(file.path),
          audioAsset: asset,
          preferredSource: AudioSourceType.original,
          artworkPath: asset.thumbnailPath,
        ),
        resumeFrom: resumeFrom,
      );
    } catch (error) {
      if (mounted) setState(() => _error = '无法播放文件: $error');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  String _fileName(String path) => path.split(Platform.pathSeparator).last;

  String _extension(String path) {
    final parts = path.split('.');
    return parts.length > 1 ? parts.last.toLowerCase() : '';
  }

  String _fileTitle(String path) {
    return _fileName(path).replaceAll(
      RegExp(r'\.(mp3|flac|wav|m4a|ogg|aac)$', caseSensitive: false),
      '',
    );
  }

  Future<void> _seekRelative(Duration delta) async {
    final state = _audio.currentState;
    final duration = state.duration;
    var target = state.position + delta;
    if (target < Duration.zero) target = Duration.zero;
    if (duration != null && target > duration) target = duration;
    await _session.seek(target);
  }

  Future<void> _showQueue() async {
    final height = (MediaQuery.sizeOf(context).height * 0.62)
        .clamp(280.0, 520.0)
        .toDouble();
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: AppColors.bgSurface,
      builder: (sheetContext) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            0,
            AppSpacing.md,
            AppSpacing.md,
          ),
          child: PlaybackQueuePanel(
            session: _session,
            collectionRepository: widget.dependencies.collectionRepository,
            playlistCoverStorage: widget.dependencies.playlistCoverStorage,
            height: height,
            allowClearAll: true,
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final file = _selectedFile;
    final current = _session.currentState.currentItem;
    final localItem = current != null && current.projectId == null
        ? current
        : null;
    final screenLayout = AppResponsive.of(context);

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(
        title: const Text('本地音乐'),
        backgroundColor: AppColors.bgBase,
        actions: [
          if (file != null) ...[
            if (screenLayout.isCompact)
              IconButton(
                onPressed: _showQueue,
                icon: const Icon(Icons.queue_music_rounded),
                tooltip: '播放队列',
              ),
            IconButton(
              onPressed: _pickFiles,
              icon: const Icon(Icons.library_add_rounded),
              tooltip: '添加音乐到队列',
            ),
            IconButton(
              onPressed: _pickFolder,
              icon: const Icon(Icons.folder_copy_rounded),
              tooltip: '导入音乐文件夹',
            ),
          ],
          const SizedBox(width: AppSpacing.sm),
        ],
      ),
      body: SafeArea(
        child: file == null || localItem == null
            ? _EmptyPlayer(
                isLoading: _isLoading,
                error: _error,
                onPickFiles: _pickFiles,
                onPickFolder: _pickFolder,
                // A phone cannot run recognition (D-058).
                onCreateProject: AppCapabilities.lyricWorkbench
                    ? () => Navigator.pushNamed(context, Routes.import)
                    : null,
              )
            : _PlayerWorkspace(
                audio: _audio,
                session: _session,
                collectionRepository: widget.dependencies.collectionRepository,
                playlistCoverStorage: widget.dependencies.playlistCoverStorage,
                item: localItem,
                fileName: _fileName(file.path),
                isLoading: _isLoading,
                error: _error,
                onSkipBack: () => _seekRelative(const Duration(seconds: -10)),
                onSkipForward: () => _seekRelative(const Duration(seconds: 10)),
                lyricsMode: _lyricsMode,
                lyricLines: _lyricLines,
                onCycleLyricsMode: _cycleLyricsMode,
                onEditMetadata: () => showLocalMediaMetadataDialog(
                  context,
                  localItem,
                  repository: widget.dependencies.metadataRepository,
                  session: widget.dependencies.playbackSession,
                  projectRepository: widget
                      .dependencies
                      .lyricsImport
                      .lyricsResolver
                      .projectRepository,
                  albumCoverSearchService:
                      widget.dependencies.albumCoverSearchService,
                ),
                onLyrics: () async {
                  await importLyricsForLocalPlaybackItem(
                    context,
                    localItem,
                    widget.dependencies.lyricsImport,
                  );
                  // The import may have paired lyrics; the panel and the
                  // toggle button should reflect them at once (round 68).
                  await _refreshLyricsFor(localItem, force: true);
                },
              ),
      ),
    );
  }

  @override
  void dispose() {
    _sessionSubscription?.cancel();
    super.dispose();
  }
}

class _EmptyPlayer extends StatelessWidget {
  final bool isLoading;
  final String? error;
  final VoidCallback onPickFiles;
  final VoidCallback onPickFolder;
  final VoidCallback? onCreateProject;

  const _EmptyPlayer({
    required this.isLoading,
    required this.error,
    required this.onPickFiles,
    required this.onPickFolder,
    required this.onCreateProject,
  });

  @override
  Widget build(BuildContext context) {
    final layout = AppResponsive.of(context);
    final minimumSize = Size(
      layout.minimumInteractiveExtent,
      layout.minimumInteractiveExtent,
    );
    return AppEmptyState(
      density: AppEmptyStateDensity.hero,
      icon: Icons.library_music_rounded,
      title: '你的本地音乐',
      message: onCreateProject == null
          ? '先像普通播放器一样打开音乐，需要时再给歌曲配歌词、进入 KTV。'
          : '先像普通播放器一样打开音乐。歌词、AI 识别、KTV 和工程制作都是需要时再使用的能力。',
      status: _status(),
      actions: [
        FilledButton.icon(
          style: FilledButton.styleFrom(minimumSize: minimumSize),
          onPressed: isLoading ? null : onPickFiles,
          icon: const Icon(Icons.library_add_rounded),
          label: const Text('选择音乐'),
        ),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(minimumSize: minimumSize),
          onPressed: isLoading ? null : onPickFolder,
          icon: const Icon(Icons.folder_copy_rounded),
          label: const Text('打开音乐文件夹'),
        ),
      ],
      footer: onCreateProject == null
          ? null
          : TextButton.icon(
              onPressed: onCreateProject,
              icon: const Icon(Icons.auto_awesome_rounded),
              label: const Text('需要 AI 识别？进入歌词制作'),
            ),
    );
  }

  Widget? _status() {
    final message = error;
    if (message == null && !isLoading) return null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (message != null)
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.errorText),
          ),
        if (message != null && isLoading) const SizedBox(height: AppSpacing.md),
        if (isLoading) const CircularProgressIndicator(),
      ],
    );
  }
}

class _PlayerWorkspace extends StatelessWidget {
  final AudioPlayerService audio;
  final PlaybackSessionService session;
  final LocalMediaCollectionRepository collectionRepository;
  final PlaylistCoverStorage? playlistCoverStorage;
  final PlaybackItem item;
  final String fileName;
  final bool isLoading;
  final String? error;
  final VoidCallback onSkipBack;
  final VoidCallback onSkipForward;
  final VoidCallback onEditMetadata;
  final VoidCallback onLyrics;
  final PlayerLyricsDisplayMode lyricsMode;
  final List<LyricLine> lyricLines;
  final VoidCallback onCycleLyricsMode;

  const _PlayerWorkspace({
    required this.audio,
    required this.session,
    required this.collectionRepository,
    this.playlistCoverStorage,
    required this.item,
    required this.fileName,
    required this.isLoading,
    required this.error,
    required this.onSkipBack,
    required this.onSkipForward,
    required this.onEditMetadata,
    required this.onLyrics,
    required this.lyricsMode,
    required this.lyricLines,
    required this.onCycleLyricsMode,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<PlaybackState>(
      stream: audio.stateStream,
      initialData: audio.currentState,
      builder: (context, snapshot) {
        final state = snapshot.data ?? const PlaybackState.idle();
        return LayoutBuilder(
          builder: (context, constraints) {
            final layout = AppResponsive.fromConstraints(constraints);
            final player = _PlayerCard(
              layout: layout,
              item: item,
              fileName: fileName,
              state: state,
              isLoading: isLoading,
              error: error ?? state.error,
              session: session,
              audio: audio,
              onSkipBack: onSkipBack,
              onSkipForward: onSkipForward,
              onEditMetadata: onEditMetadata,
              onLyrics: onLyrics,
              lyricsMode: lyricsMode,
              hasLyrics: item.hasLyrics || lyricLines.isNotEmpty,
              onCycleLyricsMode: onCycleLyricsMode,
            );
            // The lyric display (round 68, 图1): 默认显示 or 滚动歌词 under
            // the player card, in step with the playback position.
            final lyricsPanel = PlayerLyricsDisplayPanel(
              lines: lyricLines,
              mode: lyricsMode,
              position: state.position,
              onSeek: session.seek,
              height: layout.isShort ? 200 : 280,
            );
            final showLyrics = lyricsMode != PlayerLyricsDisplayMode.hidden;
            final queueHeight = layout.isShort
                ? 220.0
                : layout.isCompact
                ? 300.0
                : 360.0;

            if (layout.isCompact) {
              final playerWidth = (constraints.maxWidth - layout.pageGutter * 2)
                  .clamp(0.0, layout.playerContentMaxWidth)
                  .toDouble();
              return Padding(
                padding: EdgeInsets.all(layout.pageGutter),
                child: Column(
                  children: [
                    Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.topCenter,
                        child: SizedBox(width: playerWidth, child: player),
                      ),
                    ),
                    if (showLyrics) ...[
                      SizedBox(height: layout.sectionGap),
                      lyricsPanel,
                    ],
                  ],
                ),
              );
            }

            if (!layout.supportsTwoPane) {
              return Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: layout.playerContentMaxWidth,
                  ),
                  child: SingleChildScrollView(
                    padding: EdgeInsets.all(layout.pageGutter),
                    child: Column(
                      children: [
                        player,
                        if (showLyrics) ...[
                          SizedBox(height: layout.sectionGap),
                          lyricsPanel,
                        ],
                        SizedBox(height: layout.sectionGap),
                        PlaybackQueuePanel(
                          session: session,
                          collectionRepository: collectionRepository,
                          playlistCoverStorage: playlistCoverStorage,
                          height: queueHeight,
                          allowClearAll: true,
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }

            final availableQueueHeight = constraints.maxHeight.isFinite
                ? (constraints.maxHeight - layout.pageGutter * 2)
                      .clamp(260.0, 720.0)
                      .toDouble()
                : 520.0;
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: layout.playerContentMaxWidth,
                ),
                child: Padding(
                  padding: EdgeInsets.all(layout.pageGutter),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          child: Column(
                            children: [
                              player,
                              if (showLyrics) ...[
                                SizedBox(height: layout.sectionGap),
                                lyricsPanel,
                              ],
                            ],
                          ),
                        ),
                      ),
                      SizedBox(width: layout.sectionGap),
                      SizedBox(
                        width: layout.sidePanelWidth,
                        child: PlaybackQueuePanel(
                          session: session,
                          collectionRepository: collectionRepository,
                          playlistCoverStorage: playlistCoverStorage,
                          height: availableQueueHeight,
                          allowClearAll: true,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _PlayerCard extends StatelessWidget {
  final AppLayoutSpec layout;
  final PlaybackItem item;
  final String fileName;
  final PlaybackState state;
  final bool isLoading;
  final String? error;
  final PlaybackSessionService session;
  final AudioPlayerService audio;
  final VoidCallback onSkipBack;
  final VoidCallback onSkipForward;
  final VoidCallback onEditMetadata;
  final VoidCallback onLyrics;
  final PlayerLyricsDisplayMode lyricsMode;
  final bool hasLyrics;
  final VoidCallback onCycleLyricsMode;

  const _PlayerCard({
    required this.layout,
    required this.item,
    required this.fileName,
    required this.state,
    required this.isLoading,
    required this.error,
    required this.session,
    required this.audio,
    required this.onSkipBack,
    required this.onSkipForward,
    required this.onEditMetadata,
    required this.onLyrics,
    required this.lyricsMode,
    required this.hasLyrics,
    required this.onCycleLyricsMode,
  });

  @override
  Widget build(BuildContext context) {
    final horizontal =
        !layout.isShort &&
        (layout.isExpanded || layout.isLarge || layout.isExtraLarge);
    final artworkExtent = layout.isCompact
        ? (layout.height * 0.28).clamp(180.0, 240.0).toDouble()
        : horizontal
        ? layout.playerArtworkMaxExtent.clamp(210.0, 300.0).toDouble()
        : layout.playerArtworkMaxExtent.clamp(200.0, 360.0).toDouble();
    final cardPadding = layout.isCompact
        ? AppSpacing.md
        : layout.isMedium
        ? AppSpacing.lg
        : AppSpacing.xl;

    final artwork = SizedBox(
      width: artworkExtent,
      child: RepaintBoundary(
        child: _Artwork(
          path: item.artworkPath ?? item.audioAsset.thumbnailPath,
          isLoading: isLoading || state.isLoading,
        ),
      ),
    );
    final details = _PlayerDetails(
      layout: layout,
      item: item,
      fileName: fileName,
      state: state,
      error: error,
      session: session,
      audio: audio,
      onSkipBack: onSkipBack,
      onSkipForward: onSkipForward,
      onEditMetadata: onEditMetadata,
      onLyrics: onLyrics,
      lyricsMode: lyricsMode,
      hasLyrics: hasLyrics,
      onCycleLyricsMode: onCycleLyricsMode,
    );

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 860),
        child: Container(
          width: double.infinity,
          padding: EdgeInsets.all(cardPadding),
          decoration: BoxDecoration(
            gradient: AppColors.cardGradient,
            borderRadius: BorderRadius.circular(AppSpacing.radiusXLarge),
            border: Border.all(color: AppColors.borderMuted),
          ),
          child: horizontal
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    artwork,
                    SizedBox(width: layout.sectionGap),
                    Expanded(child: details),
                  ],
                )
              : Column(
                  children: [
                    artwork,
                    SizedBox(height: layout.sectionGap),
                    details,
                  ],
                ),
        ),
      ),
    );
  }
}

class _PlayerDetails extends StatelessWidget {
  final AppLayoutSpec layout;
  final PlaybackItem item;
  final String fileName;
  final PlaybackState state;
  final String? error;
  final PlaybackSessionService session;
  final AudioPlayerService audio;
  final VoidCallback onSkipBack;
  final VoidCallback onSkipForward;
  final VoidCallback onEditMetadata;
  final VoidCallback onLyrics;
  final PlayerLyricsDisplayMode lyricsMode;
  final bool hasLyrics;
  final VoidCallback onCycleLyricsMode;

  const _PlayerDetails({
    required this.layout,
    required this.item,
    required this.fileName,
    required this.state,
    required this.error,
    required this.session,
    required this.audio,
    required this.onSkipBack,
    required this.onSkipForward,
    required this.onEditMetadata,
    required this.onLyrics,
    required this.lyricsMode,
    required this.hasLyrics,
    required this.onCycleLyricsMode,
  });

  @override
  Widget build(BuildContext context) {
    final artist = item.artist?.trim();
    final titleStyle =
        (layout.isCompact
                ? Theme.of(context).textTheme.headlineSmall
                : Theme.of(context).textTheme.headlineMedium)
            ?.copyWith(
              fontWeight: FontWeight.w900,
              height: 1.08,
              letterSpacing: -0.5,
            );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '本地音乐',
          style: Theme.of(context).textTheme.labelLarge?.copyWith(
            color: AppColors.accent,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          item.title,
          maxLines: layout.isCompact ? 2 : 3,
          overflow: TextOverflow.ellipsis,
          style: titleStyle,
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          artist?.isNotEmpty == true ? artist! : '未知艺人',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            color: AppColors.textSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        // The fact badges on the left; on the right, the one icon button that
        // turns the lyric display on and switches 默认显示 ⇄ 滚动歌词 (图1).
        Row(
          children: [
            Expanded(child: PlaybackFactBadges(item: item)),
            PlayerLyricsModeButton(
              mode: lyricsMode,
              hasLyrics: hasLyrics,
              onCycle: onCycleLyricsMode,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          fileName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: AppColors.textTertiary),
        ),
        if (error != null) ...[
          const SizedBox(height: AppSpacing.md),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppSpacing.sm),
            decoration: BoxDecoration(
              color: AppColors.error.withAlpha(18),
              borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
            ),
            child: Text(error!, style: TextStyle(color: AppColors.errorText)),
          ),
        ],
        SizedBox(height: layout.isShort ? AppSpacing.md : AppSpacing.xl),
        SeekableProgressBar(
          state: state,
          onSeek: session.seek,
          activeColor: AppColors.textPrimary,
          thumbColor: AppColors.textPrimary,
        ),
        const SizedBox(height: AppSpacing.md),
        // The transport shrinks to its buttons (Wrap/Row min width), so a bare
        // bar in this left-aligned Column hugs the left edge. Center gives the
        // five-button group the middle of the card (round 68, 图1).
        Center(
          child: SessionTransportBar(
            layout: layout,
            wrap: true,
            session: session,
            playback: state,
            onSeekBack: onSkipBack,
            onSeekForward: onSkipForward,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: [
            Icon(
              Icons.volume_down_rounded,
              size: 20,
              color: AppColors.textTertiary,
            ),
            Expanded(
              child: Slider(
                value: state.volume.clamp(0.0, 1.0).toDouble(),
                min: 0,
                max: 1,
                onChanged: audio.setVolume,
              ),
            ),
            Icon(
              Icons.volume_up_rounded,
              size: 20,
              color: AppColors.textTertiary,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                minimumSize: Size(
                  layout.minimumInteractiveExtent,
                  layout.minimumInteractiveExtent,
                ),
              ),
              onPressed: onLyrics,
              icon: const Icon(Icons.lyrics_rounded),
              label: Text(item.hasLyrics ? '打开歌词' : '导入歌词'),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                minimumSize: Size(
                  layout.minimumInteractiveExtent,
                  layout.minimumInteractiveExtent,
                ),
              ),
              onPressed: onEditMetadata,
              icon: const Icon(Icons.edit_outlined),
              label: const Text('编辑资料与封面'),
            ),
          ],
        ),
      ],
    );
  }
}

class _Artwork extends StatelessWidget {
  final String? path;
  final bool isLoading;

  const _Artwork({required this.path, required this.isLoading});

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 1,
      child: isLoading
          ? ClipRRect(
              borderRadius: BorderRadius.circular(AppSpacing.radiusXLarge),
              child: DecoratedBox(
                decoration: BoxDecoration(gradient: AppColors.cardGradient),
                child: Center(child: CircularProgressIndicator()),
              ),
            )
          : AppArtwork(path: path, borderRadius: AppSpacing.radiusXLarge),
    );
  }
}
