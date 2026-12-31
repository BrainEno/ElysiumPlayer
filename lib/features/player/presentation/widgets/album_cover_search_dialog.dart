import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_artwork.dart';
import '../../../../core/widgets/app_button_spinner.dart';
import '../../domain/services/album_cover_search_service.dart';

/// Opens the multi-source album cover search dialog (Douban Music, iTunes,
/// MusicBrainz). Downloads the selected cover into a local temporary file and
/// returns that file path, or null when cancelled.
Future<String?> showAlbumCoverSearchDialog(
  BuildContext context, {
  required AlbumCoverSearchService searchService,
  String? albumTitle,
  String? artistName,
  String? songTitle,
}) {
  final initialQuery = AlbumCoverSearchPolicy.buildInitialQuery(
    album: albumTitle,
    artist: artistName,
    title: songTitle,
  );
  return showDialog<String>(
    context: context,
    builder: (_) => AlbumCoverSearchDialog(
      initialQuery: initialQuery,
      albumHint: albumTitle,
      artistHint: artistName,
      searchService: searchService,
    ),
  );
}

/// Dialog for searching, filtering, previewing, and downloading album cover art.
class AlbumCoverSearchDialog extends StatefulWidget {
  final String initialQuery;
  final String? albumHint;
  final String? artistHint;
  final AlbumCoverSearchService searchService;

  const AlbumCoverSearchDialog({
    super.key,
    required this.initialQuery,
    required this.searchService,
    this.albumHint,
    this.artistHint,
  });

  @override
  State<AlbumCoverSearchDialog> createState() => _AlbumCoverSearchDialogState();
}

class _AlbumCoverSearchDialogState extends State<AlbumCoverSearchDialog> {
  late final TextEditingController _queryController;
  AlbumCoverSource? _selectedSource;
  AlbumCoverSearchResult? _result;
  bool _loading = false;
  String? _downloadingId;
  String? _error;

  /// Monotonic tokens to discard stale async search/download completions.
  int _searchGeneration = 0;
  int _downloadGeneration = 0;
  String? _inFlightQuery;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _queryController = TextEditingController(text: widget.initialQuery);
    if (widget.initialQuery.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_search());
      });
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _searchGeneration++;
    _downloadGeneration++;
    _queryController.dispose();
    super.dispose();
  }

  Future<void> _search({bool force = false}) async {
    if (_downloadingId != null) return;
    final query = _queryController.text.trim();
    if (query.isEmpty) {
      _searchGeneration++;
      _inFlightQuery = null;
      setState(() {
        _loading = false;
        _error = '请输入专辑名或艺人名';
      });
      return;
    }
    if (!force && _loading && _inFlightQuery == query) {
      return;
    }

    final requestId = ++_searchGeneration;
    _inFlightQuery = query;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.searchService.search(
        query,
        artistHint: widget.artistHint,
        albumHint: widget.albumHint,
      );
      if (_disposed || !mounted || requestId != _searchGeneration) return;
      setState(() {
        _result = result;
        _loading = false;
        _inFlightQuery = null;
        if (result.candidates.isEmpty && result.failedSources.isNotEmpty) {
          _error = '封面源请求失败，请检查网络或稍后重试';
        }
      });
    } catch (error) {
      if (_disposed || !mounted || requestId != _searchGeneration) return;
      setState(() {
        _loading = false;
        _inFlightQuery = null;
        _error = '搜索封面失败：$error';
      });
    }
  }

  Future<void> _deleteTempCoverBestEffort(String path) async {
    try {
      await widget.searchService.deleteTemporaryCover(path);
    } catch (_) {
      // Best-effort cleanup of orphan temporary cover.
    }
  }

  Future<void> _selectCandidate(AlbumCoverCandidate candidate) async {
    if (_downloadingId != null) return;
    final downloadId = ++_downloadGeneration;
    setState(() {
      _downloadingId = candidate.id;
      _error = null;
    });
    try {
      final localPath = await widget.searchService.downloadCover(candidate);
      if (_disposed || !mounted || downloadId != _downloadGeneration) {
        // Dialog was closed or cancelled while downloading: clean up orphan.
        unawaited(_deleteTempCoverBestEffort(localPath));
        return;
      }
      Navigator.of(context).pop(localPath);
    } catch (error) {
      if (_disposed || !mounted || downloadId != _downloadGeneration) return;
      setState(() {
        _downloadingId = null;
        _error = '下载封面失败：$error';
      });
    }
  }

  void _cancel() {
    _searchGeneration++;
    _downloadGeneration++;
    Navigator.of(context).pop();
  }

  List<AlbumCoverCandidate> get _filteredCandidates {
    final all = _result?.candidates ?? const <AlbumCoverCandidate>[];
    final source = _selectedSource;
    if (source == null) return all;
    return all.where((item) => item.source == source).toList(growable: false);
  }

  Widget _buildEmptyOrFailureBody(
    BuildContext context,
    Map<AlbumCoverSource, String> failedSources,
  ) {
    final textTheme = Theme.of(context).textTheme;
    final selected = _selectedSource;
    final allCandidates = _result?.candidates ?? const <AlbumCoverCandidate>[];

    if (_result == null) {
      if (_error != null) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: textTheme.bodyMedium?.copyWith(
                  color: AppColors.errorText,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              OutlinedButton.icon(
                key: const ValueKey('album-cover-search-retry'),
                onPressed: () => unawaited(_search(force: true)),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('重试'),
              ),
            ],
          ),
        );
      }
      return Center(
        child: Text(
          '输入专辑或艺人名称开始搜索',
          style: textTheme.bodyMedium?.copyWith(color: AppColors.textSecondary),
        ),
      );
    }

    if (selected != null && failedSources.containsKey(selected)) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${selected.label} 暂时不可用：${failedSources[selected]}',
              textAlign: TextAlign.center,
              style: textTheme.bodyMedium?.copyWith(color: AppColors.errorText),
            ),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              children: [
                OutlinedButton(
                  onPressed: () => setState(() => _selectedSource = null),
                  child: const Text('查看全部来源'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('album-cover-search-retry'),
                  onPressed: () => unawaited(_search(force: true)),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('重试'),
                ),
              ],
            ),
          ],
        ),
      );
    }

    if (allCandidates.isEmpty && failedSources.isNotEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '所有封面源均请求失败（${failedSources.keys.map((s) => s.label).join('、')}）',
              textAlign: TextAlign.center,
              style: textTheme.bodyMedium?.copyWith(color: AppColors.errorText),
            ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              key: const ValueKey('album-cover-search-retry'),
              onPressed: () => unawaited(_search(force: true)),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('重试搜索'),
            ),
          ],
        ),
      );
    }

    if (selected != null && allCandidates.isNotEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${selected.label} 暂无匹配封面',
              style: textTheme.bodyMedium?.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton(
              onPressed: () => setState(() => _selectedSource = null),
              child: const Text('查看全部来源'),
            ),
          ],
        ),
      );
    }

    return Center(
      child: Text(
        '没有找到匹配的封面，可尝试简化关键词',
        style: textTheme.bodyMedium?.copyWith(color: AppColors.textSecondary),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final media = MediaQuery.of(context);
    final width = spec.isCompact
        ? (spec.width - spec.pageGutter * 2).clamp(280.0, 560.0).toDouble()
        : 740.0;
    final maxContentHeight = (media.size.height - 200)
        .clamp(220.0, 580.0)
        .toDouble();
    final filtered = _filteredCandidates;
    final failedSources = _result?.failedSources ?? const {};

    return AlertDialog(
      backgroundColor: AppColors.bgElevated,
      insetPadding: EdgeInsets.all(spec.pageGutter),
      title: const Text('在线搜索专辑封面'),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: width,
          minWidth: width,
          maxHeight: maxContentHeight,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('album-cover-search-field'),
                    controller: _queryController,
                    enabled: _downloadingId == null,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => unawaited(_search()),
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search_rounded),
                      hintText: '输入专辑名 + 艺人名（如：范特西 周杰伦）',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                FilledButton(
                  key: const ValueKey('album-cover-search-submit'),
                  onPressed: _downloadingId != null
                      ? null
                      : () => unawaited(_search()),
                  child: _loading
                      ? const AppButtonSpinner(size: 16)
                      : const Text('搜索'),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              children: [
                ChoiceChip(
                  label: const Text('全部来源'),
                  selected: _selectedSource == null,
                  onSelected: _downloadingId != null
                      ? null
                      : (_) => setState(() => _selectedSource = null),
                ),
                for (final source in AlbumCoverSource.values)
                  ChoiceChip(
                    key: ValueKey('album-cover-source:${source.name}'),
                    label: Text(source.label),
                    selected: _selectedSource == source,
                    onSelected: _downloadingId != null
                        ? null
                        : (_) => setState(() => _selectedSource = source),
                  ),
              ],
            ),
            if (failedSources.isNotEmpty && filtered.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                '部分源暂时不可用：${failedSources.keys.map((s) => s.label).join('、')}',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: AppColors.textTertiary),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                _error!,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: AppColors.errorText),
              ),
            ],
            const SizedBox(height: AppSpacing.sm),
            Expanded(
              child: _loading && filtered.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : filtered.isEmpty
                  ? _buildEmptyOrFailureBody(context, failedSources)
                  : GridView.builder(
                      key: const ValueKey('album-cover-results-grid'),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: spec.isCompact ? 2 : 4,
                        crossAxisSpacing: AppSpacing.sm,
                        mainAxisSpacing: AppSpacing.sm,
                        childAspectRatio: 0.78,
                      ),
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final candidate = filtered[index];
                        final busy = _downloadingId == candidate.id;
                        return _CoverCandidateTile(
                          candidate: candidate,
                          downloading: busy,
                          disabled: _downloadingId != null && !busy,
                          onTap: () => unawaited(_selectCandidate(candidate)),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('album-cover-search-cancel'),
          onPressed: _cancel,
          child: const Text('取消'),
        ),
      ],
    );
  }
}

class _CoverCandidateTile extends StatelessWidget {
  final AlbumCoverCandidate candidate;
  final bool downloading;
  final bool disabled;
  final VoidCallback onTap;

  const _CoverCandidateTile({
    required this.candidate,
    required this.downloading,
    required this.disabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final previewUri = AlbumCoverSearchPolicy.tryParseAllowedImageUri(
      candidate.previewUrl,
    );
    final previewHeaders = previewUri == null
        ? null
        : AlbumCoverSearchPolicy.headersForUri(previewUri);

    return Material(
      color: AppColors.bgSurface,
      borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('album-cover-candidate:${candidate.id}'),
        onTap: disabled || downloading ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    AppArtwork(
                      remoteUri: previewUri,
                      remoteHeaders: previewHeaders,
                      borderRadius: AppSpacing.radiusSmall,
                    ),
                    Positioned(
                      left: 4,
                      bottom: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.pureBlack.withAlpha(175),
                          borderRadius: BorderRadius.circular(
                            AppSpacing.radiusSmall,
                          ),
                        ),
                        child: Text(
                          '${candidate.source.label} · ${candidate.resolutionLabel}',
                          style: textTheme.labelSmall?.copyWith(
                            color: AppColors.pureWhite,
                          ),
                        ),
                      ),
                    ),
                    if (downloading)
                      ColoredBox(
                        color: AppColors.pureBlack.withAlpha(140),
                        child: const Center(
                          child: CircularProgressIndicator(strokeWidth: 2.5),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                candidate.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                candidate.subtitleLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.labelSmall?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
