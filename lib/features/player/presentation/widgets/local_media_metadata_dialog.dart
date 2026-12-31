import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_artwork.dart';
import '../../../../core/widgets/app_button_spinner.dart';
import '../../domain/models/local_media_metadata.dart';
import '../../domain/repositories/local_media_metadata_repository.dart';
import '../../../project/domain/repositories/project_repository.dart';
import '../../domain/services/album_cover_search_service.dart';
import '../../domain/services/media_file_names.dart';
import '../../domain/services/playback_session_service.dart';
import '../../domain/services/song_info_update.dart';
import 'album_cover_search_dialog.dart';

Future<void> showLocalMediaMetadataDialog(
  BuildContext context,
  PlaybackItem item, {
  required LocalMediaMetadataRepository repository,
  required PlaybackSessionService session,
  ProjectRepository? projectRepository,
  AlbumCoverSearchService? albumCoverSearchService,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => LocalMediaMetadataDialog(
      item: item,
      repository: repository,
      session: session,
      projectRepository: projectRepository,
      albumCoverSearchService: albumCoverSearchService,
    ),
  );
}

class LocalMediaMetadataDialog extends StatefulWidget {
  final PlaybackItem item;

  /// The two collaborators this dialog writes through: the metadata store it
  /// edits and the session whose queue item must be re-labelled afterwards.
  final LocalMediaMetadataRepository repository;
  final PlaybackSessionService session;

  /// Renames the song's lyric project with it, so the lyrics player shows
  /// the new name (D-059); null leaves projects alone.
  final ProjectRepository? projectRepository;

  /// Optional online album cover search service (#617); null hides the online
  /// search button.
  final AlbumCoverSearchService? albumCoverSearchService;

  const LocalMediaMetadataDialog({
    super.key,
    required this.item,
    required this.repository,
    required this.session,
    this.projectRepository,
    this.albumCoverSearchService,
  });

  @override
  State<LocalMediaMetadataDialog> createState() =>
      _LocalMediaMetadataDialogState();
}

class _LocalMediaMetadataDialogState extends State<LocalMediaMetadataDialog> {
  late final LocalMediaMetadataRepository _repository;
  late final PlaybackSessionService _session;
  late final TextEditingController _titleController;
  late final TextEditingController _artistController;
  late final TextEditingController _albumController;

  LocalMediaMetadata? _stored;
  String? _previewArtworkPath;
  String? _newArtworkSource;
  final Set<String> _downloadedTempCovers = <String>{};
  bool _removeArtwork = false;
  bool _loading = true;
  bool _saving = false;
  bool _pickingArtwork = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _repository = widget.repository;
    _session = widget.session;
    _titleController = TextEditingController(text: widget.item.title);
    _artistController = TextEditingController(text: widget.item.artist ?? '');
    _albumController = TextEditingController();
    _previewArtworkPath = widget.item.artworkPath;
    _loadStoredMetadata();
  }

  Future<void> _loadStoredMetadata() async {
    try {
      final stored = await _repository.getForAudio(
        widget.item.audioAsset.originalPath,
      );
      if (!mounted) return;
      setState(() {
        _stored = stored;
        if (stored != null) {
          _titleController.text = stored.title?.trim().isNotEmpty == true
              ? stored.title!
              : widget.item.title;
          _artistController.text = stored.artist ?? widget.item.artist ?? '';
          _albumController.text = stored.album ?? '';
          _previewArtworkPath = stored.artworkPath ?? widget.item.artworkPath;
        }
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '无法读取歌曲资料: $error';
      });
    }
  }

  Future<void> _pickArtwork() async {
    if (_saving || _pickingArtwork) return;
    _pickingArtwork = true;
    try {
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: '选择歌曲封面',
        type: FileType.custom,
        allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'],
        allowMultiple: false,
      );
      final path = result?.files.single.path;
      if (path == null || path.isEmpty || !mounted) return;
      final replaced = _newArtworkSource;
      setState(() {
        _newArtworkSource = path;
        _previewArtworkPath = path;
        _removeArtwork = false;
        _error = null;
      });
      if (replaced != null && replaced != path) {
        unawaited(_cleanupTempCoverIfTracked(replaced));
      }
    } finally {
      _pickingArtwork = false;
    }
  }

  Future<void> _searchCoverOnline() async {
    final service = widget.albumCoverSearchService;
    if (service == null || _saving || _pickingArtwork) return;
    _pickingArtwork = true;
    try {
      final path = await showAlbumCoverSearchDialog(
        context,
        searchService: service,
        albumTitle: _albumController.text,
        artistName: _artistController.text,
        songTitle: _titleController.text,
      );
      if (path == null || path.isEmpty) return;
      if (!mounted) {
        unawaited(_deleteTempCoverBestEffort(service, path));
        return;
      }
      final replaced = _newArtworkSource;
      _downloadedTempCovers.add(path);
      setState(() {
        _newArtworkSource = path;
        _previewArtworkPath = path;
        _removeArtwork = false;
        _error = null;
      });
      if (replaced != null && replaced != path) {
        unawaited(_cleanupTempCoverIfTracked(replaced));
      }
    } finally {
      _pickingArtwork = false;
    }
  }

  void _clearArtwork() {
    if (_saving) return;
    final replaced = _newArtworkSource;
    setState(() {
      _newArtworkSource = null;
      _previewArtworkPath = null;
      _removeArtwork = true;
    });
    if (replaced != null) {
      unawaited(_cleanupTempCoverIfTracked(replaced));
    }
  }

  Future<void> _deleteTempCoverBestEffort(
    AlbumCoverSearchService service,
    String path,
  ) async {
    try {
      await service.deleteTemporaryCover(path);
    } catch (_) {
      // Best-effort cleanup: temp file cleanup errors must never break dialog
      // state or metadata persistence.
    }
  }

  Future<void> _cleanupTempCoverIfTracked(String path) async {
    final service = widget.albumCoverSearchService;
    if (service == null) return;
    if (!_downloadedTempCovers.remove(path)) return;
    await _deleteTempCoverBestEffort(service, path);
  }

  Future<void> _cleanupDownloadedTempCovers() async {
    final service = widget.albumCoverSearchService;
    if (service == null || _downloadedTempCovers.isEmpty) return;
    final paths = _downloadedTempCovers.toList(growable: false);
    _downloadedTempCovers.clear();
    for (final path in paths) {
      await _deleteTempCoverBestEffort(service, path);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    final title = _nullable(_titleController.text);
    if (title == null) {
      setState(() => _error = '歌曲名称不能为空');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    final previousArtwork = _stored?.artworkPath;
    String? newlyImportedArtwork;

    try {
      // Lyrics or metadata may have been updated while the dialog was open:
      // read the newest record before writing so concurrent links are kept.
      final latest = await _latestStored();
      final currentStoredArtwork = latest?.artworkPath ?? previousArtwork;

      String? targetArtworkPath = currentStoredArtwork;
      if (_removeArtwork) {
        targetArtworkPath = null;
      } else if (_newArtworkSource != null) {
        newlyImportedArtwork = await _repository.importArtwork(
          sourcePath: widget.item.audioAsset.originalPath,
          imagePath: _newArtworkSource!,
        );
        targetArtworkPath = newlyImportedArtwork;
      }

      final metadata = LocalMediaMetadata(
        sourcePath: widget.item.audioAsset.originalPath,
        title: title,
        artist: _nullable(_artistController.text),
        album: _nullable(_albumController.text),
        artworkPath: targetArtworkPath,
        updatedAt: DateTime.now(),
        metadata: {
          ...?_stored?.metadata,
          ...?latest?.metadata,
          'titleStorage': 'utf-8-user-override',
        },
      );
      final saved = await _repository.save(metadata);

      // Only delete the old managed artwork AFTER metadata persistence succeeds,
      // and treat cleanup errors as non-fatal so the saved state stays intact.
      final shouldDeleteOldArtwork =
          currentStoredArtwork != null &&
          currentStoredArtwork.isNotEmpty &&
          (_removeArtwork ||
              (newlyImportedArtwork != null &&
                  newlyImportedArtwork != currentStoredArtwork));
      if (shouldDeleteOldArtwork) {
        try {
          await _repository.removeManagedArtwork(currentStoredArtwork);
        } catch (_) {
          // Best-effort cleanup: metadata is already saved safely.
        }
      }

      await _cleanupDownloadedTempCovers();

      await applySongInfoUpdate(
        saved: saved,
        fallbackTitle: songTitleFromPath(widget.item.audioAsset.originalPath),
        session: _session,
        projectRepository: widget.projectRepository,
        now: saved.updatedAt,
      );

      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (error) {
      // Save failed: roll back ONLY the newly imported copy and keep old cover.
      if (newlyImportedArtwork != null &&
          newlyImportedArtwork != previousArtwork) {
        try {
          await _repository.removeManagedArtwork(newlyImportedArtwork);
        } catch (_) {
          // Best-effort rollback cleanup.
        }
      }
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = '保存歌曲资料失败: $error';
      });
    }
  }

  String? _nullable(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<LocalMediaMetadata?> _latestStored() async {
    try {
      return await _repository.getForAudio(widget.item.audioAsset.originalPath);
    } on Object {
      return _stored;
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final media = MediaQuery.of(context);
    final compact = spec.isCompactOrMedium || spec.isShort;
    final maxDialogWidth = spec.isCompact
        ? (spec.width - spec.pageGutter * 2).clamp(280.0, 560.0).toDouble()
        : spec.isMedium
        ? 560.0
        : 680.0;
    final chromeReserve = spec.isShort ? 132.0 : 156.0;
    final maxDialogHeight =
        (media.size.height -
                media.viewInsets.bottom -
                spec.pageGutter * 2 -
                chromeReserve)
            .clamp(64.0, 760.0)
            .toDouble();

    return AlertDialog(
      backgroundColor: AppColors.bgElevated,
      insetPadding: EdgeInsets.all(spec.pageGutter),
      titlePadding: EdgeInsets.fromLTRB(
        spec.pageGutter,
        spec.pageGutter,
        spec.pageGutter,
        AppSpacing.sm,
      ),
      contentPadding: EdgeInsets.fromLTRB(
        spec.pageGutter,
        0,
        spec.pageGutter,
        AppSpacing.sm,
      ),
      actionsPadding: EdgeInsets.fromLTRB(
        spec.pageGutter,
        AppSpacing.sm,
        spec.pageGutter,
        spec.pageGutter,
      ),
      title: const Text('编辑歌曲资料'),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: maxDialogWidth,
          maxHeight: maxDialogHeight,
        ),
        child: _loading
            ? const SizedBox(
                height: 220,
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _ArtworkEditor(
                      path: _previewArtworkPath,
                      compact: compact,
                      saving: _saving,
                      onPick: _pickArtwork,
                      onSearchOnline: widget.albumCoverSearchService == null
                          ? null
                          : _searchCoverOnline,
                      onClear: _previewArtworkPath == null
                          ? null
                          : _clearArtwork,
                    ),
                    SizedBox(
                      height: spec.isShort ? AppSpacing.md : AppSpacing.xl,
                    ),
                    TextField(
                      controller: _titleController,
                      enabled: !_saving,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: '歌曲名称',
                        helperText: '支持中文、日文、emoji；以 UTF-8 保存，不写回原文件标签。',
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    TextField(
                      controller: _artistController,
                      enabled: !_saving,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(labelText: '艺人'),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    TextField(
                      controller: _albumController,
                      enabled: !_saving,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) {
                        if (!_saving && !_loading) unawaited(_save());
                      },
                      decoration: const InputDecoration(labelText: '专辑'),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: AppSpacing.md),
                      Container(
                        padding: const EdgeInsets.all(AppSpacing.sm),
                        decoration: BoxDecoration(
                          color: AppColors.error.withAlpha(18),
                          borderRadius: BorderRadius.circular(
                            AppSpacing.radiusMedium,
                          ),
                        ),
                        child: Text(
                          _error!,
                          style: TextStyle(color: AppColors.errorText),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
      ),
      actionsAlignment: MainAxisAlignment.end,
      actionsOverflowDirection: VerticalDirection.down,
      actionsOverflowAlignment: OverflowBarAlignment.end,
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(
            minimumSize: Size(0, spec.minimumInteractiveExtent),
          ),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _loading || _saving ? null : _save,
          style: FilledButton.styleFrom(
            minimumSize: Size(0, spec.minimumInteractiveExtent),
          ),
          icon: _saving
              ? const AppButtonSpinner(size: 16)
              : const Icon(Icons.save_outlined),
          label: const Text('保存'),
        ),
      ],
    );
  }

  @override
  void dispose() {
    unawaited(_cleanupDownloadedTempCovers());
    _titleController.dispose();
    _artistController.dispose();
    _albumController.dispose();
    super.dispose();
  }
}

class _ArtworkEditor extends StatelessWidget {
  final String? path;
  final bool compact;
  final bool saving;
  final VoidCallback onPick;
  final VoidCallback? onSearchOnline;
  final VoidCallback? onClear;

  const _ArtworkEditor({
    required this.path,
    required this.compact,
    required this.saving,
    required this.onPick,
    this.onSearchOnline,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final preview = _ArtworkPreview(path: path, extent: compact ? 112 : 132);
    final copy = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '封面图片',
          style: Theme.of(
            context,
          ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '图片会复制到 Elysium Player 自己的媒体目录，不修改原音频文件。',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
        ),
        const SizedBox(height: AppSpacing.md),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            OutlinedButton.icon(
              onPressed: saving ? null : onPick,
              style: OutlinedButton.styleFrom(
                minimumSize: Size(0, spec.minimumInteractiveExtent),
              ),
              icon: const Icon(Icons.image_outlined),
              label: Text(path == null ? '选择封面' : '更换封面'),
            ),
            if (onSearchOnline != null)
              OutlinedButton.icon(
                key: const ValueKey('metadata-dialog-search-cover-online'),
                onPressed: saving ? null : onSearchOnline,
                style: OutlinedButton.styleFrom(
                  minimumSize: Size(0, spec.minimumInteractiveExtent),
                ),
                icon: const Icon(Icons.travel_explore_rounded),
                label: const Text('在线搜索封面'),
              ),
            if (onClear != null)
              TextButton.icon(
                onPressed: saving ? null : onClear,
                style: TextButton.styleFrom(
                  minimumSize: Size(0, spec.minimumInteractiveExtent),
                ),
                icon: const Icon(Icons.close_rounded),
                label: const Text('移除封面'),
              ),
          ],
        ),
      ],
    );

    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Align(alignment: Alignment.centerLeft, child: preview),
          const SizedBox(height: AppSpacing.md),
          copy,
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        preview,
        const SizedBox(width: AppSpacing.lg),
        Expanded(child: copy),
      ],
    );
  }
}

class _ArtworkPreview extends StatelessWidget {
  final String? path;
  final double extent;

  const _ArtworkPreview({this.path, required this.extent});

  // A picked image that cannot be decoded shows the placeholder instead of a
  // broken image (audit C-04).
  @override
  Widget build(BuildContext context) => AppArtwork(
    path: path,
    size: extent,
    borderRadius: AppSpacing.radiusLarge,
  );
}
