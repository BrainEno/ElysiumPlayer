import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../player/domain/repositories/local_media_library_repository.dart';
import '../../domain/models/collector_wishlist_models.dart';
import '../../domain/services/collector_wishlist_matcher.dart';
import '../../domain/services/collector_wishlist_store.dart';

enum _WishlistFilter { all, missing, needsReview, owned }

/// Modal sheet for importing personal collector wishlists (Douban CSV, M3U8,
/// or plain text), matching entries against the local library, and launching
/// in-app Discover searches or official storefront/archive lookups.
class CollectorWishlistSheet extends StatefulWidget {
  final CollectorWishlistStore store;
  final LocalMediaLibraryRepository localLibrary;
  final ValueChanged<String>? onSearchInDiscover;

  const CollectorWishlistSheet({
    super.key,
    required this.store,
    required this.localLibrary,
    this.onSearchInDiscover,
  });

  @override
  State<CollectorWishlistSheet> createState() => _CollectorWishlistSheetState();
}

class _CollectorWishlistSheetState extends State<CollectorWishlistSheet> {
  final TextEditingController _pasteController = TextEditingController();
  CollectorWishlistSummary _summary = const CollectorWishlistSummary(
    items: <CollectorWishlistItem>[],
    ownedCount: 0,
    missingCount: 0,
  );
  _WishlistFilter _filter = _WishlistFilter.all;
  bool _loading = true;
  bool _importing = false;
  String? _statusMessage;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _pasteController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _errorMessage = null;
    });
    try {
      final items = await widget.store.loadItems();
      final libraryEntries = await widget.localLibrary.getAll();
      final matched = CollectorWishlistMatcher.matchAgainstLibrary(
        items: items,
        libraryEntries: libraryEntries,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _summary = matched;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _errorMessage = '读取收藏清单失败：$e';
      });
    }
  }

  Future<void> _importPasted() async {
    final text = _pasteController.text.trim();
    if (text.isEmpty) {
      return;
    }
    setState(() {
      _importing = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      final result = await widget.store.importText(text);
      _pasteController.clear();
      await _refresh();
      if (!mounted) {
        return;
      }
      setState(() {
        _importing = false;
        _statusMessage =
            '已导入 ${result.items.length} 条'
            '${result.skippedPlaceholderCount > 0 ? '（跳过 ${result.skippedPlaceholderCount} 条空占位）' : ''}'
            '${result.duplicateCount > 0 ? '（去重 ${result.duplicateCount} 条）' : ''}';
      });
    } catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _importing = false;
        _errorMessage = '解析清单失败：$e';
      });
    }
  }

  Future<void> _pickCsvOrM3uFile() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const <String>['csv', 'm3u', 'm3u8', 'txt'],
    );
    if (picked == null || picked.files.isEmpty) {
      return;
    }
    final path = picked.files.single.path;
    if (path == null || path.isEmpty) {
      if (mounted) {
        setState(() => _errorMessage = '未能获取文件路径（移动端临时文件可能不可读，请将文件保存至本地后重试）');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _importing = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      final result = await widget.store.importFile(path);
      await _refresh();
      if (!mounted) {
        return;
      }
      setState(() {
        _importing = false;
        _statusMessage =
            '已从文件导入 ${result.items.length} 条'
            '${result.skippedPlaceholderCount > 0 ? '（跳过 ${result.skippedPlaceholderCount} 条空占位）' : ''}';
      });
    } catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _importing = false;
        _errorMessage = '导入文件失败：$e';
      });
    }
  }

  Future<void> _copyLookupLink(String label, Uri uri) async {
    await Clipboard.setData(ClipboardData(text: uri.toString()));
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('已复制 $label 检索链接，可在浏览器打开')));
  }

  List<CollectorWishlistItem> get _filteredItems {
    switch (_filter) {
      case _WishlistFilter.all:
        return _summary.items;
      case _WishlistFilter.missing:
        return _summary.items.where((i) => i.isMissing).toList(growable: false);
      case _WishlistFilter.needsReview:
        return _summary.items
            .where((i) => i.needsReview)
            .toList(growable: false);
      case _WishlistFilter.owned:
        return _summary.items.where((i) => i.isOwned).toList(growable: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = _filteredItems;
    return SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        builder: (context, scrollController) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.sm,
              AppSpacing.md,
              AppSpacing.md,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '收藏清单与本地匹配',
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _summary.needsReviewCount > 0
                                ? '共 ${_summary.total} 条 · 本地已有 ${_summary.ownedCount} · 待确认 ${_summary.needsReviewCount} · 待收集 ${_summary.missingCount}'
                                : '共 ${_summary.total} 条 · 本地已有 ${_summary.ownedCount} · 待收集 ${_summary.missingCount}',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: AppColors.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: '重新比对本地曲库',
                      onPressed: _loading ? null : _refresh,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _importing ? null : _pickCsvOrM3uFile,
                        icon: const Icon(Icons.upload_file_rounded, size: 18),
                        label: const Text('导入 CSV / M3U8'),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    if (_summary.total > 0)
                      TextButton(
                        onPressed: () async {
                          await widget.store.clear();
                          await _refresh();
                        },
                        child: const Text('清空清单'),
                      ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _pasteController,
                        minLines: 1,
                        maxLines: 2,
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: '粘贴豆瓣 CSV 行或「艺人 - 专辑」清单',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    FilledButton(
                      onPressed: _importing ? null : _importPasted,
                      child: const Text('添加'),
                    ),
                  ],
                ),
                if (_statusMessage != null) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    _statusMessage!,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
                if (_errorMessage != null) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    _errorMessage!,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: AppColors.errorText),
                  ),
                ],
                const SizedBox(height: AppSpacing.xs),
                Wrap(
                  spacing: AppSpacing.xs,
                  children: [
                    ChoiceChip(
                      label: Text('全部 (${_summary.total})'),
                      selected: _filter == _WishlistFilter.all,
                      onSelected: (_) =>
                          setState(() => _filter = _WishlistFilter.all),
                    ),
                    ChoiceChip(
                      label: Text('待收集 (${_summary.missingCount})'),
                      selected: _filter == _WishlistFilter.missing,
                      onSelected: (_) =>
                          setState(() => _filter = _WishlistFilter.missing),
                    ),
                    if (_summary.needsReviewCount > 0)
                      ChoiceChip(
                        label: Text('待确认 (${_summary.needsReviewCount})'),
                        selected: _filter == _WishlistFilter.needsReview,
                        onSelected: (_) => setState(
                          () => _filter = _WishlistFilter.needsReview,
                        ),
                      ),
                    ChoiceChip(
                      label: Text('本地已有 (${_summary.ownedCount})'),
                      selected: _filter == _WishlistFilter.owned,
                      onSelected: (_) =>
                          setState(() => _filter = _WishlistFilter.owned),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : visible.isEmpty
                      ? Center(
                          child: Text(
                            _summary.total == 0
                                ? '导入你的豆瓣音乐 CSV、M3U8 或文本歌单，自动核对本地已有与缺口曲目。'
                                : '当前筛选下暂无条目。',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(color: AppColors.textSecondary),
                          ),
                        )
                      : ListView.separated(
                          controller: scrollController,
                          itemCount: visible.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: AppSpacing.xs),
                          itemBuilder: (context, index) {
                            final item = visible[index];
                            final links = CollectorLookupLinks.forItem(item);
                            return Card(
                              child: Padding(
                                padding: const EdgeInsets.all(AppSpacing.sm),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Icon(
                                          item.isOwned
                                              ? Icons.check_circle_rounded
                                              : item.needsReview
                                              ? Icons.help_outline_rounded
                                              : Icons.radio_button_unchecked,
                                          size: 18,
                                          color: item.isOwned
                                              ? AppColors.accent
                                              : item.needsReview
                                              ? AppColors.warning
                                              : AppColors.textSecondary,
                                        ),
                                        const SizedBox(width: AppSpacing.xs),
                                        Expanded(
                                          child: Text(
                                            item.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: Theme.of(context)
                                                .textTheme
                                                .titleSmall
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w600,
                                                ),
                                          ),
                                        ),
                                        Chip(
                                          visualDensity: VisualDensity.compact,
                                          label: Text(
                                            item.isOwned
                                                ? '已入库'
                                                : item.needsReview
                                                ? '待确认'
                                                : '待收集',
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (item.needsReview &&
                                        item.matchReason != null)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 2),
                                        child: Text(
                                          '${item.matchReason}'
                                          '${item.matchConfidence != null ? '（置信度 ${(item.matchConfidence! * 100).round()}%）' : ''}',
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall
                                              ?.copyWith(
                                                color: AppColors.warning,
                                              ),
                                        ),
                                      ),
                                    if (item.artist.isNotEmpty ||
                                        item.year.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 2),
                                        child: Text(
                                          <String>[
                                            if (item.artist.isNotEmpty)
                                              item.artist,
                                            if (item.year.isNotEmpty) item.year,
                                          ].join(' · '),
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall
                                              ?.copyWith(
                                                color: AppColors.textSecondary,
                                              ),
                                        ),
                                      ),
                                    const SizedBox(height: AppSpacing.xs),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 4,
                                      children: [
                                        if (widget.onSearchInDiscover != null)
                                          ActionChip(
                                            visualDensity:
                                                VisualDensity.compact,
                                            avatar: const Icon(
                                              Icons.search_rounded,
                                              size: 15,
                                            ),
                                            label: const Text('站内搜'),
                                            onPressed: () {
                                              Navigator.of(context).pop();
                                              widget.onSearchInDiscover!(
                                                item.displayQuery,
                                              );
                                            },
                                          ),
                                        ActionChip(
                                          visualDensity: VisualDensity.compact,
                                          label: const Text('Bandcamp'),
                                          onPressed: () => _copyLookupLink(
                                            'Bandcamp',
                                            links.bandcamp,
                                          ),
                                        ),
                                        ActionChip(
                                          visualDensity: VisualDensity.compact,
                                          label: const Text('OTOTOY'),
                                          onPressed: () => _copyLookupLink(
                                            'OTOTOY',
                                            links.ototoy,
                                          ),
                                        ),
                                        ActionChip(
                                          visualDensity: VisualDensity.compact,
                                          label: const Text('Discogs'),
                                          onPressed: () => _copyLookupLink(
                                            'Discogs',
                                            links.discogs,
                                          ),
                                        ),
                                        ActionChip(
                                          visualDensity: VisualDensity.compact,
                                          label: const Text('Archive'),
                                          onPressed: () => _copyLookupLink(
                                            'Internet Archive',
                                            links.internetArchive,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
