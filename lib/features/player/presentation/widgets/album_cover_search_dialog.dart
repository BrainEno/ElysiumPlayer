import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_artwork.dart';
import '../../../../core/widgets/app_button_spinner.dart';
import '../../domain/services/album_cover_search_service.dart';

/// Opens the multi-source album cover search dialog (Douban Music, iTunes,
/// MusicBrainz). Downloads the selected cover into a local file and returns
/// that file path, or null when cancelled.
Future<String?> showAlbumCoverSearchDialog(
  BuildContext context, {
  String? albumTitle,
  String? artistName,
  String? songTitle,
  AlbumCoverSearchService? searchService,
}) {
  final initialQuery = AlbumCoverSearchService.buildInitialQuery(
    album: albumTitle,
    artist: artistName,
    title: songTitle,
  );
  return showDialog<String>(
    context: context,
    builder: (_) => AlbumCoverSearchDialog(
      initialQuery: initialQuery,
      searchService: searchService,
    ),
  );
}

/// Dialog for searching, filtering, previewing, and downloading album cover art.
class AlbumCoverSearchDialog extends StatefulWidget {
  final String initialQuery;
  final AlbumCoverSearchService? searchService;

  const AlbumCoverSearchDialog({
    super.key,
    required this.initialQuery,
    this.searchService,
  });

  @override
  State<AlbumCoverSearchDialog> createState() => _AlbumCoverSearchDialogState();
}

class _AlbumCoverSearchDialogState extends State<AlbumCoverSearchDialog> {
  late final AlbumCoverSearchService _service;
  late final TextEditingController _queryController;
  AlbumCoverSource? _selectedSource;
  AlbumCoverSearchResult? _result;
  bool _loading = false;
  String? _downloadingId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _service = widget.searchService ?? AlbumCoverSearchService();
    _queryController = TextEditingController(text: widget.initialQuery);
    if (widget.initialQuery.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _search());
    }
  }

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final query = _queryController.text.trim();
    if (query.isEmpty) {
      setState(() => _error = '请输入专辑名或艺人名');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _service.search(query);
      if (!mounted) return;
      setState(() {
        _result = result;
        _loading = false;
        if (result.candidates.isEmpty && result.failedSources.isNotEmpty) {
          _error = '暂未获取到封面，请检查网络或尝试更换关键词';
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '搜索封面失败：$error';
      });
    }
  }

  Future<void> _selectCandidate(AlbumCoverCandidate candidate) async {
    if (_downloadingId != null) return;
    setState(() {
      _downloadingId = candidate.id;
      _error = null;
    });
    try {
      final localPath = await _service.downloadCover(candidate);
      if (!mounted) return;
      Navigator.of(context).pop(localPath);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _downloadingId = null;
        _error = '下载封面失败：$error';
      });
    }
  }

  List<AlbumCoverCandidate> get _filteredCandidates {
    final all = _result?.candidates ?? const <AlbumCoverCandidate>[];
    final source = _selectedSource;
    if (source == null) return all;
    return all.where((item) => item.source == source).toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final media = MediaQuery.of(context);
    final width = spec.isCompact
        ? (spec.width - spec.pageGutter * 2).clamp(280.0, 560.0).toDouble()
        : 740.0;
    final bodyHeight = (media.size.height * 0.56)
        .clamp(220.0, 480.0)
        .toDouble();
    final filtered = _filteredCandidates;
    final failedSources = _result?.failedSources ?? const {};

    return AlertDialog(
      backgroundColor: AppColors.bgElevated,
      insetPadding: EdgeInsets.all(spec.pageGutter),
      title: const Text('在线搜索专辑封面'),
      content: SizedBox(
        width: width,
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
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _search(),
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
                  onPressed: _loading ? null : _search,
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
                  onSelected: (_) => setState(() => _selectedSource = null),
                ),
                for (final source in AlbumCoverSource.values)
                  ChoiceChip(
                    key: ValueKey('album-cover-source:${source.name}'),
                    label: Text(source.label),
                    selected: _selectedSource == source,
                    onSelected: (_) => setState(() => _selectedSource = source),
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
                ).textTheme.bodySmall?.copyWith(color: AppColors.error),
              ),
            ],
            const SizedBox(height: AppSpacing.sm),
            SizedBox(
              height: bodyHeight,
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : filtered.isEmpty
                  ? Center(
                      child: Text(
                        _result == null
                            ? '输入专辑或艺人名称开始搜索'
                            : '没有找到匹配的封面，可尝试简化关键词',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    )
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
                          onTap: () => _selectCandidate(candidate),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _downloadingId != null
              ? null
              : () => Navigator.of(context).pop(),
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
                      remoteUri: Uri.tryParse(candidate.previewUrl),
                      remoteHeaders: candidate.headers,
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
                candidate.artist.isEmpty ? '未知艺人' : candidate.artist,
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
