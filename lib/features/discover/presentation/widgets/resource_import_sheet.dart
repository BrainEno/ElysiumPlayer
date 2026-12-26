import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../player/domain/repositories/local_media_library_repository.dart';
import '../../../transfer/domain/models/unified_download_task.dart';
import '../../../transfer/domain/services/bittorrent_engine_adapter.dart';
import '../../../transfer/domain/services/unified_download_manager.dart';
import '../../domain/models/open_audio_models.dart';
import '../../domain/services/album_archive_import_service.dart';
import '../../domain/services/user_resource_import_service.dart';

/// Mobile bottom sheet for importing user-supplied music resources:
/// direct audio URLs, public cloud share links, M3U/M3U8 playlists, `.torrent`
/// files (with multi-file audio selection), Magnet URIs, local audio files,
/// lossless `.zip` album archives, and multi-line text manifests.
class ResourceImportSheet extends StatefulWidget {
  final UserResourceImportService importService;
  final LocalMediaLibraryRepository localLibrary;
  final UnifiedDownloadManager? downloadManager;
  final BitTorrentEngineAdapter bitTorrentAdapter;
  final AlbumArchiveImportService? albumArchiveImportService;

  const ResourceImportSheet({
    super.key,
    required this.importService,
    required this.localLibrary,
    this.downloadManager,
    this.bitTorrentAdapter = const UnavailableBitTorrentEngineAdapter(),
    this.albumArchiveImportService,
  });

  @override
  State<ResourceImportSheet> createState() => _ResourceImportSheetState();
}

class _ResourceImportSheetState extends State<ResourceImportSheet> {
  final TextEditingController _inputController = TextEditingController();

  List<ImportedResourceItem> _items = const <ImportedResourceItem>[];
  List<String> _warnings = const <String>[];
  final Map<String, Set<int>> _selectedTorrentFiles = <String, Set<int>>{};
  bool _parsing = false;
  bool _importing = false;
  bool _importingZip = false;
  AlbumArchiveImportCancellationToken? _zipCancelToken;
  String? _statusMessage;

  @override
  void dispose() {
    _zipCancelToken?.cancel();
    _inputController.dispose();
    super.dispose();
  }

  Future<void> _parseText() async {
    setState(() {
      _parsing = true;
      _statusMessage = null;
    });
    try {
      final result = await widget.importService.importFromText(
        _inputController.text,
      );
      if (!mounted) return;
      _applyResult(result);
    } catch (error) {
      if (mounted) {
        setState(() => _warnings = <String>['解析失败：$error']);
      }
    } finally {
      if (mounted) setState(() => _parsing = false);
    }
  }

  Future<void> _pickFile() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const <String>[
          'torrent',
          'm3u',
          'm3u8',
          'txt',
          'mp3',
          'flac',
          'ogg',
          'wav',
          'm4a',
          'aac',
          'opus',
        ],
      );
      if (picked == null || picked.files.isEmpty) return;
      final path = picked.files.single.path;
      if (path == null || path.isEmpty) {
        if (mounted) {
          setState(
            () => _warnings = const <String>[
              '未能获取本地文件路径（移动端临时文件可能不可读，请将文件保存到本地目录后重试）',
            ],
          );
        }
        return;
      }
      if (!await File(path).exists()) {
        if (mounted) {
          setState(() => _warnings = const <String>['所选临时文件已被系统清理或不存在，请重新选择']);
        }
        return;
      }
      if (!mounted) return;
      setState(() {
        _parsing = true;
        _statusMessage = null;
      });
      final result = await widget.importService.importLocalFile(path);
      if (!mounted) return;
      _applyResult(result);
    } catch (error) {
      if (mounted) {
        setState(() => _warnings = <String>['选择文件失败：$error']);
      }
    } finally {
      if (mounted) setState(() => _parsing = false);
    }
  }

  Future<void> _pickDirectory() async {
    try {
      final dirPath = await FilePicker.platform.getDirectoryPath();
      if (dirPath == null || dirPath.isEmpty) return;
      setState(() {
        _parsing = true;
        _statusMessage = null;
      });
      final result = await widget.importService.importLocalDirectory(dirPath);
      if (!mounted) return;
      _applyResult(result);
    } catch (error) {
      if (mounted) {
        setState(() => _warnings = <String>['扫描目录失败：$error']);
      }
    } finally {
      if (mounted) setState(() => _parsing = false);
    }
  }

  Future<void> _pickZipArchive() async {
    final service = widget.albumArchiveImportService;
    if (service == null || _importingZip) return;
    final cancelToken = AlbumArchiveImportCancellationToken();
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const <String>['zip'],
      );
      if (picked == null || picked.files.isEmpty) return;
      final path = picked.files.single.path;
      if (path == null || path.isEmpty) {
        if (mounted) {
          setState(
            () => _warnings = const <String>[
              '未能获取压缩包路径（移动端文件选择器未返回可读路径，请将 .zip 移至本地存储后重试）',
            ],
          );
        }
        return;
      }
      if (!await File(path).exists()) {
        if (mounted) {
          setState(() => _warnings = const <String>['压缩包临时文件已被系统清理或不可读，请重新选择']);
        }
        return;
      }
      if (!mounted) return;
      _zipCancelToken = cancelToken;
      setState(() {
        _parsing = true;
        _importingZip = true;
        _statusMessage = '正在校验并解压专辑压缩包…';
        _warnings = const <String>[];
      });
      final report = await service.importZipArchive(
        path,
        cancelToken: cancelToken,
        onProgress: (processed, total) {
          if (!mounted || cancelToken.isCancelled) return;
          setState(() {
            _statusMessage = '正在解压并校验曲目 ($processed/$total)…';
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _warnings = report.warnings;
        _statusMessage =
            '已解压并入库《${report.albumTitle}》共 ${report.tracks.length} 首曲目'
            '${report.coverImagePath != null ? '（含封面图）' : ''}';
      });
    } on AlbumArchiveImportException catch (error) {
      if (mounted) {
        setState(() {
          _statusMessage = null;
          _warnings = <String>[
            error.code == AlbumArchiveImportErrorCode.cancelled
                ? '已取消导入并清理临时文件'
                : '导入专辑压缩包失败：${error.message}',
          ];
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _statusMessage = null;
          _warnings = <String>['导入专辑压缩包失败：$error'];
        });
      }
    } finally {
      if (identical(_zipCancelToken, cancelToken)) {
        _zipCancelToken = null;
      }
      if (mounted) {
        setState(() {
          _parsing = false;
          _importingZip = false;
        });
      }
    }
  }

  void _applyResult(ResourceImportResult result) {
    final nextSelections = <String, Set<int>>{};
    for (final item in result.items) {
      final torrent = item.torrentMetadata;
      if (torrent != null) {
        nextSelections[item.id] = torrent.audioFiles
            .map((f) => f.index)
            .toSet();
      }
    }
    setState(() {
      _items = result.items;
      _warnings = result.warnings;
      _selectedTorrentFiles
        ..clear()
        ..addAll(nextSelections);
    });
  }

  Future<void> _commitImport() async {
    if (_items.isEmpty || _importing) return;
    setState(() {
      _importing = true;
      _statusMessage = null;
    });
    try {
      final localPaths = <String>[];
      var queuedDownloads = 0;
      var preservedManual = 0;

      Directory? downloadDir;
      if (widget.downloadManager != null) {
        final support = await getApplicationSupportDirectory();
        downloadDir = Directory(
          '${support.path}${Platform.pathSeparator}LyricForge${Platform.pathSeparator}ImportedDownloads',
        );
        await downloadDir.create(recursive: true);
      }

      for (final item in _items) {
        if (item.kind == MusicResourceKind.audioFile &&
            item.isLocalFile &&
            File(item.localPath!).existsSync()) {
          localPaths.add(item.localPath!);
          continue;
        }

        if (item.kind == MusicResourceKind.torrent ||
            item.kind == MusicResourceKind.magnet) {
          if (widget.downloadManager != null && downloadDir != null) {
            final safeName = _safeFileName(item.title, fallback: 'torrent');
            final selected =
                _selectedTorrentFiles[item.id]?.toList(growable: false) ??
                const <int>[];
            await widget.downloadManager!.enqueue(
              UnifiedDownloadRequest(
                resourceName: item.title,
                sourceLabel: item.sourceLabel,
                sourceType: item.kind == MusicResourceKind.torrent
                    ? UnifiedDownloadSourceType.bitTorrent
                    : UnifiedDownloadSourceType.magnet,
                sourceUri: item.downloadUri,
                destinationPath:
                    '${downloadDir.path}${Platform.pathSeparator}$safeName',
                totalBytes: item.sizeBytes,
                dedupKey: item.id,
                torrentInfoHash:
                    item.torrentMetadata?.infoHash ??
                    item.magnetMetadata?.infoHash,
                selectedFileIndices: selected,
              ),
            );
            queuedDownloads++;
          } else {
            preservedManual++;
          }
          continue;
        }

        if (item.isDownloadableHttp &&
            widget.downloadManager != null &&
            downloadDir != null) {
          final safeName = _safeFileName(
            item.title,
            fallback: 'audio.${item.format ?? 'mp3'}',
          );
          await widget.downloadManager!.enqueue(
            UnifiedDownloadRequest(
              resourceName: item.title,
              sourceLabel: item.sourceLabel,
              sourceType: item.kind == MusicResourceKind.networkShare
                  ? UnifiedDownloadSourceType.cloudShare
                  : UnifiedDownloadSourceType.httpDirect,
              sourceUri: item.downloadUri,
              destinationPath:
                  '${downloadDir.path}${Platform.pathSeparator}$safeName',
              totalBytes: item.sizeBytes,
              dedupKey: item.id,
            ),
          );
          queuedDownloads++;
        } else {
          preservedManual++;
        }
      }

      if (localPaths.isNotEmpty) {
        await widget.localLibrary.addPaths(localPaths);
      }

      if (!mounted) return;
      final summary = <String>[
        if (localPaths.isNotEmpty) '已入本地库 ${localPaths.length} 首',
        if (queuedDownloads > 0) '已加入下载队列 $queuedDownloads 项',
        if (preservedManual > 0) '保留待补充条目 $preservedManual 项',
      ].join(' · ');
      setState(() => _statusMessage = summary.isEmpty ? '已完成处理' : summary);
    } catch (error) {
      if (mounted) {
        setState(() => _warnings = <String>['导入执行失败：$error']);
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  static String _safeFileName(String raw, {required String fallback}) {
    final cleaned = raw
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .trim();
    return cleaned.isEmpty ? fallback : cleaned;
  }

  @override
  Widget build(BuildContext context) {
    final btCapability = widget.bitTorrentAdapter.checkCapability();
    final hasTorrentItem = _items.any(
      (i) =>
          i.kind == MusicResourceKind.torrent ||
          i.kind == MusicResourceKind.magnet,
    );

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      minChildSize: 0.55,
      maxChildSize: 0.95,
      builder: (context, controller) {
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.md,
                AppSpacing.md,
                AppSpacing.xs,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '导入音乐资源',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                controller: controller,
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  0,
                  AppSpacing.md,
                  AppSpacing.lg,
                ),
                children: [
                  TextField(
                    controller: _inputController,
                    maxLines: 4,
                    minLines: 3,
                    decoration: const InputDecoration(
                      hintText: '粘贴音频直链、网盘公开分享链接、Magnet URI、M3U 内容或多行地址清单…',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Wrap(
                    spacing: AppSpacing.xs,
                    runSpacing: AppSpacing.xs,
                    children: [
                      FilledButton.icon(
                        onPressed: _parsing ? null : _parseText,
                        icon: const Icon(Icons.auto_fix_high_rounded),
                        label: Text(_parsing ? '正在解析…' : '解析粘贴内容'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _parsing ? null : _pickFile,
                        icon: const Icon(Icons.attach_file_rounded),
                        label: const Text('选文件 / .torrent / M3U'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _parsing ? null : _pickDirectory,
                        icon: const Icon(Icons.folder_open_rounded),
                        label: const Text('导入音频目录'),
                      ),
                      if (widget.albumArchiveImportService != null)
                        OutlinedButton.icon(
                          onPressed: _parsing ? null : _pickZipArchive,
                          icon: const Icon(Icons.folder_zip_rounded),
                          label: const Text('导入专辑压缩包 (.zip)'),
                        ),
                      if (_importingZip)
                        OutlinedButton.icon(
                          onPressed: () => _zipCancelToken?.cancel(),
                          icon: const Icon(Icons.cancel_outlined),
                          label: const Text('取消解压'),
                        ),
                    ],
                  ),
                  if (hasTorrentItem) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Card(
                      color: AppColors.bgElevated,
                      child: Padding(
                        padding: const EdgeInsets.all(AppSpacing.sm),
                        child: Text(
                          'BitTorrent 引擎状态（${btCapability.platform}）：${btCapability.statusMessage}',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: AppColors.textSecondary),
                        ),
                      ),
                    ),
                  ],
                  if (_warnings.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.sm),
                    for (final warning in _warnings)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          warning,
                          style: TextStyle(color: AppColors.errorText),
                        ),
                      ),
                  ],
                  if (_statusMessage != null) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      _statusMessage!,
                      style: TextStyle(
                        color: AppColors.success,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                  if (_items.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.md),
                    Row(
                      children: [
                        Text(
                          '已解析 ${_items.length} 项资源',
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        const Spacer(),
                        FilledButton.icon(
                          onPressed: _importing ? null : _commitImport,
                          icon: const Icon(Icons.download_done_rounded),
                          label: Text(_importing ? '处理中…' : '确认导入 / 加入队列'),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    for (final item in _items) _buildItemCard(context, item),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildItemCard(BuildContext context, ImportedResourceItem item) {
    final torrent = item.torrentMetadata;
    final selectedSet = _selectedTorrentFiles[item.id] ?? <int>{};

    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(item.kind.label),
                ),
              ],
            ),
            Text(
              <String>[
                item.sourceLabel,
                if (item.note != null) item.note!,
              ].join(' · '),
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
            ),
            if (torrent != null && torrent.files.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xs),
              for (final file in torrent.files)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: selectedSet.contains(file.index),
                  title: Text(
                    file.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${file.isAudio ? '音频' : '其他文件'} · ${(file.sizeBytes / 1024).toStringAsFixed(0)} KB',
                  ),
                  onChanged: (checked) {
                    setState(() {
                      final next = Set<int>.from(selectedSet);
                      if (checked == true) {
                        next.add(file.index);
                      } else {
                        next.remove(file.index);
                      }
                      _selectedTorrentFiles[item.id] = next;
                    });
                  },
                ),
            ],
          ],
        ),
      ),
    );
  }
}
