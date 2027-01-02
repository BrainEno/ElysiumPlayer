import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_tap_pulse.dart';
import '../../domain/services/playlist_cover_storage.dart';
import '../../domain/models/local_playlist.dart';
import '../../domain/repositories/local_media_collection_repository.dart';
import 'local_store_integrity_banner.dart';
import 'playlist_cover_artwork.dart';

/// The heart of the player bar and the album rows.
class LocalFavoriteButton extends StatefulWidget {
  final String sourcePath;
  final double? iconSize;
  final double? buttonSize;
  final LocalMediaCollectionRepository repository;

  const LocalFavoriteButton({
    super.key,
    required this.sourcePath,
    required this.repository,
    this.iconSize,
    this.buttonSize,
  });

  @override
  State<LocalFavoriteButton> createState() => _LocalFavoriteButtonState();
}

class _LocalFavoriteButtonState extends State<LocalFavoriteButton> {
  late LocalMediaCollectionRepository _collections;
  StreamSubscription<int>? _changeSubscription;
  bool _favorite = false;
  bool _ready = false;
  bool _toggling = false;
  int _fills = 0;

  @override
  void initState() {
    super.initState();
    _subscribe(widget.repository);
  }

  @override
  void didUpdateWidget(covariant LocalFavoriteButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.repository, widget.repository)) {
      unawaited(_changeSubscription?.cancel());
      _subscribe(widget.repository);
      return;
    }
    if (oldWidget.sourcePath != widget.sourcePath) {
      unawaited(_load());
    }
  }

  void _subscribe(LocalMediaCollectionRepository repository) {
    _collections = repository;
    _changeSubscription = _collections.changes.listen((_) {
      unawaited(_load());
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(_changeSubscription?.cancel());
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final value = await _collections.isFavorite(widget.sourcePath);
      if (mounted && !_toggling) setState(() => _favorite = value);
    } finally {
      if (mounted) setState(() => _ready = true);
    }
  }

  Future<void> _toggle() async {
    if (!_ready || _toggling) return;
    final before = _favorite;
    HapticFeedback.selectionClick();
    setState(() {
      _toggling = true;
      _favorite = !before;
      if (_favorite) _fills++;
    });
    try {
      final value = await _collections.toggleFavorite(widget.sourcePath);
      if (mounted) setState(() => _favorite = value);
    } catch (error) {
      if (mounted) {
        setState(() => _favorite = before);
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('收藏未保存：${describeLocalLibraryError(error)}')),
        );
      }
    } finally {
      if (mounted) setState(() => _toggling = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final extent = widget.buttonSize ?? spec.minimumInteractiveExtent;
    final fixedStyle = widget.buttonSize == null
        ? null
        : IconButton.styleFrom(
            minimumSize: Size.square(extent),
            fixedSize: Size.square(extent),
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          );
    return SizedBox(
      width: extent,
      height: extent,
      child: IconButton(
        tooltip: _favorite ? '取消收藏' : '收藏歌曲',
        onPressed: _ready ? _toggle : null,
        style: fixedStyle,
        iconSize: widget.iconSize,
        isSelected: _favorite,
        icon: AppTapPulse(
          trigger: _fills,
          peakScale: 1.35,
          child: Icon(
            _favorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          ),
        ),
      ),
    );
  }
}

/// Picks a local cover image file for a playlist.
Future<String?> pickPlaylistCoverImageFile() async {
  final result = await FilePicker.platform.pickFiles(
    type: FileType.image,
    allowMultiple: false,
    dialogTitle: '选择歌单封面图片',
  );
  final path = result?.files.singleOrNull?.path?.trim();
  if (path == null || path.isEmpty) return null;
  return path;
}

Future<void> _safeDeleteManagedCover(
  PlaylistCoverStorage? coverStorage,
  String? coverPath,
) async {
  if (coverStorage == null || coverPath == null || coverPath.trim().isEmpty) {
    return;
  }
  try {
    await coverStorage.deleteManagedCoverIfOwned(coverPath);
  } catch (_) {
    // Best-effort cleanup; never fail or roll back an already saved playlist.
  }
}

Future<LocalPlaylist?> showCreateLocalPlaylistDialog(
  BuildContext context, {
  required LocalMediaCollectionRepository repository,
  required PlaylistCoverStorage? coverStorage,
  Future<String?> Function()? coverPicker,
}) async {
  final collections = repository;
  final draft = await showDialog<_PlaylistFormDraft>(
    context: context,
    builder: (dialogContext) => _PlaylistFormDialog(
      mode: _PlaylistFormMode.create,
      canPickCover: coverStorage != null,
      coverPicker: coverPicker,
    ),
  );

  if (draft == null || draft.name.trim().isEmpty) return null;
  final rawCover = draft.coverImagePath?.trim();
  final hasCover = rawCover != null && rawCover.isNotEmpty;
  if (hasCover && coverStorage == null) {
    throw StateError(
      'PlaylistCoverStorage is required to import custom playlist covers.',
    );
  }

  final created = await collections.createPlaylist(
    draft.name,
    description: draft.description.isEmpty ? null : draft.description,
  );
  if (!hasCover) return created;

  String? storedCover;
  try {
    storedCover = await coverStorage!.importCover(
      playlistId: created.id,
      sourcePath: rawCover,
    );
  } catch (_) {
    try {
      await collections.deletePlaylist(created.id);
    } catch (_) {
      // Best-effort rollback of the freshly created playlist; preserve the original cover import error.
    }
    rethrow;
  }

  try {
    return await collections.updatePlaylist(
      created.id,
      coverImagePath: storedCover,
    );
  } catch (_) {
    await _safeDeleteManagedCover(coverStorage, storedCover);
    try {
      await collections.deletePlaylist(created.id);
    } catch (_) {
      // Best-effort rollback of the freshly created playlist; preserve the original update error.
    }
    rethrow;
  }
}

Future<LocalPlaylist?> showEditLocalPlaylistDialog(
  BuildContext context,
  LocalPlaylist playlist, {
  required LocalMediaCollectionRepository repository,
  required PlaylistCoverStorage? coverStorage,
  String? firstTrackArtworkPath,
  Future<String?> Function()? coverPicker,
}) async {
  final collections = repository;
  final draft = await showDialog<_PlaylistFormDraft>(
    context: context,
    builder: (dialogContext) => _PlaylistFormDialog(
      mode: _PlaylistFormMode.edit,
      playlist: playlist,
      firstTrackArtworkPath: firstTrackArtworkPath,
      canPickCover: coverStorage != null,
      coverPicker: coverPicker,
    ),
  );

  if (draft == null) return null;
  final rawCover = draft.coverImagePath?.trim();
  String? storedCoverPath;
  if (rawCover != null && rawCover.isNotEmpty) {
    if (coverStorage == null) {
      throw StateError(
        'PlaylistCoverStorage is required to import custom playlist covers.',
      );
    }
    storedCoverPath = await coverStorage.importCover(
      playlistId: playlist.id,
      sourcePath: rawCover,
    );
  }

  final LocalPlaylist updated;
  try {
    updated = await collections.updatePlaylist(
      playlist.id,
      name: draft.name,
      description: draft.description,
      clearDescription: draft.description.isEmpty,
      coverImagePath: storedCoverPath,
      clearCoverImage: draft.clearCover,
    );
  } catch (_) {
    if (storedCoverPath != null) {
      await _safeDeleteManagedCover(coverStorage, storedCoverPath);
    }
    rethrow;
  }

  // Only after metadata persistence succeeds, best-effort delete old managed cover.
  if (storedCoverPath != null || draft.clearCover) {
    await _safeDeleteManagedCover(coverStorage, playlist.coverImagePath);
  }
  return updated;
}

Future<LocalPlaylist?> showRenameLocalPlaylistDialog(
  BuildContext context,
  LocalPlaylist playlist, {
  required LocalMediaCollectionRepository repository,
}) async {
  final collections = repository;
  final controller = TextEditingController(text: playlist.name);
  String? validationMessage;

  final name = await showDialog<String>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) {
        final spec = AppResponsive.of(dialogContext);
        return AlertDialog(
          insetPadding: EdgeInsets.all(spec.pageGutter),
          title: const Text('重命名歌单'),
          content: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: _collectionDialogWidth(spec, desktopMax: 420),
            ),
            child: TextField(
              controller: controller,
              autofocus: true,
              maxLength: 80,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: '名称',
                errorText: validationMessage,
              ),
              onSubmitted: (value) {
                final trimmed = value.trim();
                if (trimmed.isEmpty) {
                  setDialogState(() => validationMessage = '名称不能为空');
                  return;
                }
                Navigator.pop(dialogContext, trimmed);
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              style: TextButton.styleFrom(
                minimumSize: Size(0, spec.minimumInteractiveExtent),
              ),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final trimmed = controller.text.trim();
                if (trimmed.isEmpty) {
                  setDialogState(() => validationMessage = '名称不能为空');
                  return;
                }
                Navigator.pop(dialogContext, trimmed);
              },
              style: FilledButton.styleFrom(
                minimumSize: Size(0, spec.minimumInteractiveExtent),
              ),
              child: const Text('保存'),
            ),
          ],
        );
      },
    ),
  );
  controller.dispose();

  if (name == null || name == playlist.name) return playlist;
  return collections.renamePlaylist(playlist.id, name);
}

String _normalizePlaylistPathKey(String path) {
  final canonical = File(path).absolute.path;
  return Platform.isWindows ? canonical.toLowerCase() : canonical;
}

/// Mainstream "添加到歌单" picker: bottom sheet on mobile, dialog on desktop.
Future<LocalPlaylist?> showAddToLocalPlaylistDialog(
  BuildContext context, {
  required String sourcePath,
  required String title,
  required LocalMediaCollectionRepository repository,
  required PlaylistCoverStorage? coverStorage,
  String? Function(String trackPath)? artworkForPath,
  Future<String?> Function()? coverPicker,
}) async {
  final collections = repository;
  final playlists = await collections.getPlaylists();
  if (!context.mounted) return null;

  final targetKey = _normalizePlaylistPathKey(sourcePath);
  bool alreadyContains(LocalPlaylist playlist) => playlist.sourcePaths.any(
    (path) => _normalizePlaylistPathKey(path) == targetKey,
  );

  final spec = AppResponsive.of(context);
  Widget buildPickerBody(BuildContext pickerContext, double listMaxHeight) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          key: const ValueKey('add-to-playlist-create-new'),
          minTileHeight: spec.minimumInteractiveExtent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
          ),
          tileColor: AppColors.accent.withAlpha(24),
          leading: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: AppColors.accent.withAlpha(40),
              borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
            ),
            child: Icon(Icons.add_rounded, color: AppColors.accent),
          ),
          title: Text(
            '新建歌单',
            style: TextStyle(
              color: AppColors.accent,
              fontWeight: FontWeight.w700,
            ),
          ),
          subtitle: const Text('创建新歌单并立即收藏这首歌'),
          onTap: () =>
              Navigator.pop(pickerContext, _CreatePlaylistIntent.instance),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (playlists.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
            child: Text(
              '还没有自建歌单，点击上方「新建歌单」即可创建。',
              style: Theme.of(
                pickerContext,
              ).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
            ),
          )
        else
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: listMaxHeight),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var index = 0; index < playlists.length; index++) ...[
                    if (index > 0) const SizedBox(height: 2),
                    Builder(
                      builder: (context) {
                        final playlist = playlists[index];
                        final contained = alreadyContains(playlist);
                        final firstArtwork = artworkForPath == null
                            ? null
                            : resolveFirstTrackArtworkPath(
                                playlist,
                                artworkForPath,
                              );
                        return ListTile(
                          key: ValueKey('add-to-playlist-item:${playlist.id}'),
                          minTileHeight: spec.minimumInteractiveExtent,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              AppSpacing.radiusMedium,
                            ),
                          ),
                          leading: PlaylistCoverArtwork(
                            playlist: playlist,
                            firstTrackArtworkPath: firstArtwork,
                            size: 44,
                            borderRadius: AppSpacing.radiusSmall,
                          ),
                          title: Text(
                            playlist.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text('${playlist.sourcePaths.length} 首歌曲'),
                          trailing: contained
                              ? Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.check_circle_rounded,
                                      size: 16,
                                      color: AppColors.accent,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      '已收录',
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelSmall
                                          ?.copyWith(color: AppColors.accent),
                                    ),
                                  ],
                                )
                              : null,
                          onTap: () => Navigator.pop(pickerContext, playlist),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
  }

  Object? selected;
  if (spec.isCompact) {
    selected = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.bgElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppSpacing.radiusLarge),
        ),
      ),
      builder: (sheetContext) {
        final media = MediaQuery.of(sheetContext);
        final listMaxHeight = (media.size.height * 0.48)
            .clamp(180.0, 420.0)
            .toDouble();
        return Padding(
          padding: EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.md,
            AppSpacing.md,
            AppSpacing.md + media.viewInsets.bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '添加到歌单 · $title',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(sheetContext).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(sheetContext),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              buildPickerBody(sheetContext, listMaxHeight),
            ],
          ),
        );
      },
    );
  } else {
    selected = await showDialog<Object>(
      context: context,
      builder: (dialogContext) {
        final dialogSpec = AppResponsive.of(dialogContext);
        final media = MediaQuery.of(dialogContext);
        final availableHeight =
            media.size.height -
            media.viewInsets.bottom -
            dialogSpec.pageGutter * 2;
        final listMaxHeight =
            (availableHeight * (dialogSpec.isShort ? 0.44 : 0.54))
                .clamp(160.0, 400.0)
                .toDouble();

        return AlertDialog(
          insetPadding: EdgeInsets.all(dialogSpec.pageGutter),
          title: Text(
            '将“$title”添加到歌单',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          content: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: _collectionDialogWidth(dialogSpec, desktopMax: 460),
            ),
            child: buildPickerBody(dialogContext, listMaxHeight),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              style: TextButton.styleFrom(
                minimumSize: Size(0, dialogSpec.minimumInteractiveExtent),
              ),
              child: const Text('取消'),
            ),
          ],
        );
      },
    );
  }

  if (!context.mounted || selected == null) return null;
  LocalPlaylist? playlist;
  if (selected is LocalPlaylist) {
    playlist = selected;
  } else if (selected == _CreatePlaylistIntent.instance) {
    playlist = await showCreateLocalPlaylistDialog(
      context,
      repository: collections,
      coverStorage: coverStorage,
      coverPicker: coverPicker,
    );
  }
  if (playlist == null) return null;

  return collections.addToPlaylist(playlist.id, [sourcePath]);
}

/// Candidate track entry for batch-adding songs into a playlist.
class PlaylistSongPickCandidate {
  final String sourcePath;
  final String title;
  final String subtitle;
  final String? artworkPath;

  const PlaylistSongPickCandidate({
    required this.sourcePath,
    required this.title,
    required this.subtitle,
    this.artworkPath,
  });
}

/// Opens a searchable multi-select picker so the user can batch-add local
/// library songs into [playlist].
Future<List<String>?> showPickSongsForPlaylistDialog(
  BuildContext context, {
  required LocalPlaylist playlist,
  required List<PlaylistSongPickCandidate> candidates,
}) async {
  final existingKeys = {
    for (final path in playlist.sourcePaths) _normalizePlaylistPathKey(path),
  };
  final selectedPaths = <String>{};
  var query = '';

  return showDialog<List<String>>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) {
        final spec = AppResponsive.of(dialogContext);
        final media = MediaQuery.of(dialogContext);
        final availableHeight =
            (media.size.height - media.viewInsets.bottom - 240)
                .clamp(160.0, 460.0)
                .toDouble();
        final lower = query.trim().toLowerCase();
        final filtered = [
          for (final item in candidates)
            if (lower.isEmpty ||
                item.title.toLowerCase().contains(lower) ||
                item.subtitle.toLowerCase().contains(lower))
              item,
        ];
        final dialogWidth = _collectionDialogWidth(spec, desktopMax: 520);

        return AlertDialog(
          insetPadding: EdgeInsets.all(spec.pageGutter),
          title: Text('向「${playlist.name}」添加歌曲'),
          content: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: dialogWidth,
              maxHeight: availableHeight,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search_rounded),
                    hintText: '搜索歌名、歌手或专辑',
                    isDense: true,
                  ),
                  onChanged: (value) => setDialogState(() => query = value),
                ),
                const SizedBox(height: AppSpacing.sm),
                if (filtered.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
                    child: Center(child: Text('没有匹配的本地歌曲')),
                  )
                else
                  Flexible(
                    child: SizedBox(
                      width: dialogWidth,
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final item = filtered[index];
                          final key = _normalizePlaylistPathKey(
                            item.sourcePath,
                          );
                          final alreadyIn = existingKeys.contains(key);
                          final checked =
                              alreadyIn ||
                              selectedPaths.contains(item.sourcePath);
                          return CheckboxListTile(
                            value: checked,
                            onChanged: alreadyIn
                                ? null
                                : (value) => setDialogState(() {
                                    if (value == true) {
                                      selectedPaths.add(item.sourcePath);
                                    } else {
                                      selectedPaths.remove(item.sourcePath);
                                    }
                                  }),
                            title: Text(
                              item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              alreadyIn
                                  ? '${item.subtitle} · 已在歌单中'
                                  : item.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            controlAffinity: ListTileControlAffinity.leading,
                            dense: true,
                          );
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: selectedPaths.isEmpty
                  ? null
                  : () => Navigator.pop(
                      dialogContext,
                      selectedPaths.toList(growable: false),
                    ),
              child: Text(
                selectedPaths.isEmpty ? '添加' : '添加 ${selectedPaths.length} 首',
              ),
            ),
          ],
        );
      },
    ),
  );
}

double _collectionDialogWidth(
  AppLayoutSpec spec, {
  required double desktopMax,
}) {
  if (!spec.isCompact) return desktopMax;
  return (spec.width - spec.pageGutter * 2).clamp(260.0, desktopMax).toDouble();
}

enum _PlaylistFormMode { create, edit }

class _PlaylistFormDialog extends StatefulWidget {
  final _PlaylistFormMode mode;
  final LocalPlaylist? playlist;
  final String? firstTrackArtworkPath;
  final bool canPickCover;
  final Future<String?> Function()? coverPicker;

  const _PlaylistFormDialog({
    required this.mode,
    this.playlist,
    this.firstTrackArtworkPath,
    this.canPickCover = true,
    this.coverPicker,
  });

  @override
  State<_PlaylistFormDialog> createState() => _PlaylistFormDialogState();
}

class _PlaylistFormDialogState extends State<_PlaylistFormDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _descController;
  String? _validationMessage;
  String? _customCoverPath;
  var _coverChanged = false;
  var _coverCleared = false;

  bool get _isCreate => widget.mode == _PlaylistFormMode.create;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.playlist?.name ?? '');
    _descController = TextEditingController(
      text: widget.playlist?.description ?? '',
    );
    _customCoverPath = widget.playlist?.coverImagePath;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _descController.dispose();
    super.dispose();
  }

  Future<void> _chooseCover() async {
    final path = await (widget.coverPicker ?? pickPlaylistCoverImageFile)();
    if (path == null || !mounted) return;
    setState(() {
      _customCoverPath = path;
      _coverChanged = true;
      _coverCleared = false;
    });
  }

  void _submit() {
    final trimmed = _nameController.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _validationMessage = _isCreate ? '请输入歌单名称' : '名称不能为空');
      return;
    }
    Navigator.pop(
      context,
      _PlaylistFormDraft(
        name: trimmed,
        description: _descController.text.trim(),
        coverImagePath: _isCreate
            ? _customCoverPath
            : (_coverChanged ? _customCoverPath : null),
        clearCover: _isCreate ? false : _coverCleared,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final previewTitle = _nameController.text.isEmpty
        ? (widget.playlist?.name ?? '新歌单')
        : _nameController.text;
    final previewSeed = _isCreate
        ? (_nameController.text.isEmpty ? 'new-playlist' : _nameController.text)
        : (widget.playlist?.id ?? previewTitle);

    return AlertDialog(
      insetPadding: EdgeInsets.all(spec.pageGutter),
      title: Text(_isCreate ? '新建歌单' : '编辑歌单'),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: _collectionDialogWidth(spec, desktopMax: 460),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  InkWell(
                    key: ValueKey(
                      _isCreate
                          ? 'playlist-create-cover-picker'
                          : 'playlist-edit-cover-picker',
                    ),
                    borderRadius: BorderRadius.circular(AppSpacing.radiusLarge),
                    onTap: widget.canPickCover ? _chooseCover : null,
                    child: Stack(
                      children: [
                        PlaylistCoverArtwork(
                          customCoverPath: _coverCleared
                              ? null
                              : _customCoverPath,
                          firstTrackArtworkPath: widget.firstTrackArtworkPath,
                          title: previewTitle,
                          seed: previewSeed,
                          size: 80,
                          borderRadius: AppSpacing.radiusLarge,
                        ),
                        if (_isCreate)
                          Positioned(
                            right: 4,
                            bottom: 4,
                            child: Container(
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: AppColors.pureBlack.withAlpha(160),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.photo_camera_outlined,
                                size: 14,
                                color: AppColors.pureWhite,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (_isCreate) ...[
                          Text(
                            '歌单封面（可选）',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '未设置时自动使用首首歌的专辑封面，无封面时由系统生成',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: AppColors.textSecondary),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                        ],
                        Wrap(
                          spacing: AppSpacing.xs,
                          runSpacing: AppSpacing.xs,
                          children: [
                            OutlinedButton.icon(
                              onPressed: widget.canPickCover
                                  ? _chooseCover
                                  : null,
                              icon: const Icon(Icons.image_outlined, size: 16),
                              label: Text(
                                _isCreate
                                    ? (_customCoverPath == null
                                          ? '自定义封面'
                                          : '更换图片')
                                    : '更换封面',
                              ),
                            ),
                            if (!_coverCleared && _customCoverPath != null)
                              TextButton(
                                key: _isCreate
                                    ? null
                                    : const ValueKey(
                                        'playlist-edit-clear-cover',
                                      ),
                                onPressed: () => setState(() {
                                  _customCoverPath = null;
                                  _coverChanged = false;
                                  _coverCleared = true;
                                }),
                                child: Text(_isCreate ? '恢复默认' : '恢复默认封面'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                key: _isCreate
                    ? const ValueKey('playlist-create-name-field')
                    : null,
                controller: _nameController,
                autofocus: true,
                maxLength: 80,
                textInputAction: TextInputAction.next,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: '歌单名称',
                  hintText: _isCreate ? '例如：深夜循环、日语练习、开车必听' : null,
                  errorText: _validationMessage,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              TextField(
                key: _isCreate
                    ? const ValueKey('playlist-create-description-field')
                    : null,
                controller: _descController,
                maxLength: 200,
                maxLines: 2,
                minLines: 1,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: '歌单简介（可选）',
                  hintText: _isCreate ? '记录这个歌单的氛围或主题' : null,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          style: TextButton.styleFrom(
            minimumSize: Size(0, spec.minimumInteractiveExtent),
          ),
          child: const Text('取消'),
        ),
        FilledButton(
          key: _isCreate ? const ValueKey('playlist-create-submit') : null,
          onPressed: _submit,
          style: FilledButton.styleFrom(
            minimumSize: Size(0, spec.minimumInteractiveExtent),
          ),
          child: Text(_isCreate ? '创建' : '保存'),
        ),
      ],
    );
  }
}

class _PlaylistFormDraft {
  final String name;
  final String description;
  final String? coverImagePath;
  final bool clearCover;

  const _PlaylistFormDraft({
    required this.name,
    required this.description,
    required this.coverImagePath,
    required this.clearCover,
  });
}

class _CreatePlaylistIntent {
  static const instance = _CreatePlaylistIntent._();
  const _CreatePlaylistIntent._();
}
