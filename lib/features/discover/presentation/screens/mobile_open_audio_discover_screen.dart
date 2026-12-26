import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_artwork.dart';
import '../../domain/models/open_audio_models.dart';
import '../discover_dependencies.dart';
import '../widgets/open_audio_release_sheet.dart';

/// Mobile screen for searching, streaming, and downloading open-licensed
/// audio releases (Internet Archive experimental noise, free jazz, netlabels,
/// tape collage, live archives) directly into the offline local library.
class MobileOpenAudioDiscoverScreen extends StatefulWidget {
  final OpenAudioDiscoverDependencies dependencies;

  const MobileOpenAudioDiscoverScreen({super.key, required this.dependencies});

  @override
  State<MobileOpenAudioDiscoverScreen> createState() =>
      _MobileOpenAudioDiscoverScreenState();
}

class _MobileOpenAudioDiscoverScreenState
    extends State<MobileOpenAudioDiscoverScreen> {
  static const int _pageSize = 24;
  static const List<String> _quickKeywords = <String>[
    'harsh noise',
    'free improvisation',
    'tape collage',
    'no wave',
    'krautrock',
    'ambient drone',
    'Sun Ra',
    'Derek Bailey',
  ];

  final TextEditingController _searchController = TextEditingController();

  OpenAudioPreset _preset = OpenAudioPreset.experimentalNoise;
  List<OpenAudioRelease> _releases = const <OpenAudioRelease>[];
  int _page = 1;
  bool _hasMore = false;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_search());
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _page = 1;
      _error = null;
    });
    try {
      final results = await widget.dependencies.discoveryService.search(
        query: _searchController.text,
        preset: _preset,
        page: 1,
        pageSize: _pageSize,
      );
      if (!mounted) return;
      setState(() {
        _releases = results;
        _hasMore = results.length >= _pageSize;
      });
    } catch (error) {
      if (mounted) setState(() => _error = '搜索开放音频失败：$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    final nextPage = _page + 1;
    setState(() {
      _loadingMore = true;
      _error = null;
    });
    try {
      final more = await widget.dependencies.discoveryService.search(
        query: _searchController.text,
        preset: _preset,
        page: nextPage,
        pageSize: _pageSize,
      );
      if (!mounted) return;
      final existingIds = _releases.map((r) => r.id).toSet();
      final merged = <OpenAudioRelease>[
        ..._releases,
        for (final item in more)
          if (existingIds.add(item.id)) item,
      ];
      setState(() {
        _releases = merged;
        _page = nextPage;
        _hasMore = more.length >= _pageSize;
      });
    } catch (error) {
      if (mounted) setState(() => _error = '加载更多失败：$error');
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _selectPreset(OpenAudioPreset preset) {
    if (_preset == preset) return;
    setState(() => _preset = preset);
    unawaited(_search());
  }

  void _applyQuickKeyword(String keyword) {
    _searchController.text = keyword;
    setState(() {});
    unawaited(_search());
  }

  Future<void> _openRelease(OpenAudioRelease release) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.bgSurface,
      builder: (_) => OpenAudioReleaseSheet(
        release: release,
        discoveryService: widget.dependencies.discoveryService,
        localLibrary: widget.dependencies.localLibrary,
        playbackSession: widget.dependencies.playbackSession,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final layout = AppResponsive.of(context);

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(
        backgroundColor: AppColors.bgBase,
        title: const Text('开放音频发现'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _search,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: layout.contentMaxWidth),
            child: Column(
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    layout.pageGutter,
                    AppSpacing.sm,
                    layout.pageGutter,
                    AppSpacing.xs,
                  ),
                  child: TextField(
                    controller: _searchController,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => unawaited(_search()),
                    decoration: InputDecoration(
                      hintText: '搜索实验噪音、自由爵士、艺人或厂牌…',
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_searchController.text.isNotEmpty)
                            IconButton(
                              tooltip: '清除',
                              onPressed: () {
                                _searchController.clear();
                                setState(() {});
                                unawaited(_search());
                              },
                              icon: const Icon(Icons.close_rounded),
                            ),
                          IconButton(
                            tooltip: '搜索',
                            onPressed: _loading ? null : _search,
                            icon: const Icon(Icons.arrow_forward_rounded),
                          ),
                        ],
                      ),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                SizedBox(
                  height: 48,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: EdgeInsets.symmetric(
                      horizontal: layout.pageGutter,
                    ),
                    itemCount: OpenAudioPreset.values.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(width: AppSpacing.xs),
                    itemBuilder: (context, index) {
                      final preset = OpenAudioPreset.values[index];
                      return ChoiceChip(
                        label: Text(preset.label),
                        selected: _preset == preset,
                        onSelected: (_) => _selectPreset(preset),
                      );
                    },
                  ),
                ),
                SizedBox(
                  height: 40,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: EdgeInsets.symmetric(
                      horizontal: layout.pageGutter,
                    ),
                    itemCount: _quickKeywords.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(width: AppSpacing.xs),
                    itemBuilder: (context, index) {
                      final keyword = _quickKeywords[index];
                      return ActionChip(
                        visualDensity: VisualDensity.compact,
                        label: Text('# $keyword'),
                        onPressed: () => _applyQuickKeyword(keyword),
                      );
                    },
                  ),
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    layout.pageGutter,
                    AppSpacing.xs,
                    layout.pageGutter,
                    AppSpacing.xs,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.public_rounded,
                        size: 14,
                        color: AppColors.textTertiary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '数据源：Internet Archive 开放/CC 音频档案 · 下载后自动入本地离线库',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: AppColors.textTertiary),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: layout.pageGutter,
                      vertical: AppSpacing.xs,
                    ),
                    child: Card(
                      color: AppColors.bgElevated,
                      child: ListTile(
                        dense: true,
                        leading: Icon(
                          Icons.error_outline_rounded,
                          color: AppColors.error,
                        ),
                        title: Text(
                          _error!,
                          style: TextStyle(color: AppColors.errorText),
                        ),
                        trailing: TextButton(
                          onPressed: _search,
                          child: const Text('重试'),
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: _loading && _releases.isEmpty
                      ? const Center(child: CircularProgressIndicator())
                      : _releases.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(AppSpacing.lg),
                            child: Text(
                              '没有找到匹配的开放音频合集，试试更换关键词或流派标签。',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(color: AppColors.textSecondary),
                            ),
                          ),
                        )
                      : RefreshIndicator(
                          onRefresh: _search,
                          child: ListView.separated(
                            padding: EdgeInsets.fromLTRB(
                              layout.pageGutter,
                              AppSpacing.xs,
                              layout.pageGutter,
                              AppSpacing.xl,
                            ),
                            itemCount: _releases.length + (_hasMore ? 1 : 0),
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: AppSpacing.sm),
                            itemBuilder: (context, index) {
                              if (index >= _releases.length) {
                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: AppSpacing.sm,
                                  ),
                                  child: Center(
                                    child: OutlinedButton.icon(
                                      onPressed: _loadingMore
                                          ? null
                                          : _loadMore,
                                      icon: _loadingMore
                                          ? const SizedBox(
                                              width: 16,
                                              height: 16,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            )
                                          : const Icon(
                                              Icons.expand_more_rounded,
                                            ),
                                      label: Text(
                                        _loadingMore ? '正在加载更多...' : '加载更多',
                                      ),
                                    ),
                                  ),
                                );
                              }
                              final release = _releases[index];
                              return _ReleaseCard(
                                release: release,
                                onTap: () => unawaited(_openRelease(release)),
                              );
                            },
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ReleaseCard extends StatelessWidget {
  final OpenAudioRelease release;
  final VoidCallback onTap;

  const _ReleaseCard({required this.release, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final subtitleParts = <String>[
      if (release.creator?.trim().isNotEmpty == true) release.creator!.trim(),
      if (release.year?.trim().isNotEmpty == true) release.year!.trim(),
      if (release.downloads > 0) '${release.downloads} 次收听',
    ];

    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Row(
            children: [
              AppArtwork(
                remoteUri: release.artworkUri,
                size: 56,
                borderRadius: AppSpacing.radiusSmall,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      release.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (subtitleParts.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        subtitleParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Icon(Icons.chevron_right_rounded, color: AppColors.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}
