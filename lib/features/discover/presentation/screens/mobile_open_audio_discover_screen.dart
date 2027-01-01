import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_artwork.dart';
import '../../../transfer/domain/models/unified_download_task.dart';
import '../../domain/models/open_audio_models.dart';
import '../../domain/services/music_resource_provider.dart';
import '../discover_dependencies.dart';
import '../widgets/collector_wishlist_sheet.dart';
import '../widgets/open_audio_release_sheet.dart';
import '../widgets/playlist_auto_download_sheet.dart';
import '../widgets/resource_import_sheet.dart';
import '../widgets/unified_downloads_sheet.dart';

/// Mobile screen for multi-provider music resource discovery, advanced
/// filtering, search history / saved searches, user resource import, and
/// unified download queue access.
class MobileOpenAudioDiscoverScreen extends StatefulWidget {
  final OpenAudioDiscoverDependencies dependencies;
  final bool initialOpenPlaylistDownload;

  const MobileOpenAudioDiscoverScreen({
    super.key,
    required this.dependencies,
    this.initialOpenPlaylistDownload = false,
  });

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
  final TextEditingController _artistController = TextEditingController();
  final TextEditingController _albumController = TextEditingController();
  final TextEditingController _trackController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  OpenAudioPreset _preset = OpenAudioPreset.experimentalNoise;
  String? _selectedProviderId;
  MusicResourceKind? _selectedKind;
  bool _showAdvancedFilters = false;

  List<OpenAudioRelease> _releases = const <OpenAudioRelease>[];
  List<MusicProviderIssue> _providerIssues = const <MusicProviderIssue>[];
  List<String> _searchHistory = const <String>[];
  List<SavedSearchEntry> _savedSearches = const <SavedSearchEntry>[];

  int _page = 1;
  bool _hasMore = false;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    unawaited(_loadHistoryAndSaved());
    unawaited(_search());
    if (widget.initialOpenPlaylistDownload) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _downloadableProviders.isNotEmpty) {
          unawaited(_openPlaylistAutoDownload());
        }
      });
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchController.dispose();
    _artistController.dispose();
    _albumController.dispose();
    _trackController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 280) {
      unawaited(_loadMore());
    }
  }

  Future<void> _loadHistoryAndSaved() async {
    final store = widget.dependencies.searchHistoryStore;
    if (store == null) return;
    final history = await store.loadHistory();
    final saved = await store.loadSavedSearches();
    if (!mounted) return;
    setState(() {
      _searchHistory = history;
      _savedSearches = saved;
    });
  }

  MusicResourceSearchQuery _buildQuery({required int page}) {
    return MusicResourceSearchQuery(
      keyword: _searchController.text.trim(),
      artist: _artistController.text.trim().isEmpty
          ? null
          : _artistController.text.trim(),
      album: _albumController.text.trim().isEmpty
          ? null
          : _albumController.text.trim(),
      track: _trackController.text.trim().isEmpty
          ? null
          : _trackController.text.trim(),
      preset: _preset,
      kind: _selectedKind,
      providerIds: _selectedProviderId == null
          ? const <String>{}
          : <String>{_selectedProviderId!},
      page: page,
      pageSize: _pageSize,
    );
  }

  Future<void> _search() async {
    if (_loading) return;
    final query = _buildQuery(page: 1);
    setState(() {
      _loading = true;
      _loadingMore = false;
      _page = 1;
      _error = null;
      _providerIssues = const <MusicProviderIssue>[];
    });
    if (query.keyword.isNotEmpty &&
        widget.dependencies.searchHistoryStore != null) {
      unawaited(
        widget.dependencies.searchHistoryStore!.recordQuery(query.keyword).then(
          (updated) {
            if (mounted) setState(() => _searchHistory = updated);
          },
        ),
      );
    }
    try {
      final result = await widget.dependencies.discoveryService.searchResources(
        query,
      );
      if (!mounted) return;
      setState(() {
        _releases = result.releases;
        _hasMore = result.hasMore;
        _providerIssues = result.providerIssues;
      });
    } catch (error) {
      if (mounted) setState(() => _error = '搜索音频资源失败：$error');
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
      final more = await widget.dependencies.discoveryService.searchResources(
        _buildQuery(page: nextPage),
      );
      if (!mounted) return;
      final existingKeys = _releases.map((r) => r.dedupKey).toSet();
      final merged = <OpenAudioRelease>[
        ..._releases,
        for (final item in more.releases)
          if (existingKeys.add(item.dedupKey)) item,
      ];
      setState(() {
        _releases = merged;
        _page = nextPage;
        _hasMore = more.hasMore;
        _providerIssues = more.providerIssues;
      });
    } catch (error) {
      if (mounted) setState(() => _error = '加载更多失败：$error');
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _saveCurrentSearch() async {
    final store = widget.dependencies.searchHistoryStore;
    if (store == null) return;
    final query = _buildQuery(page: 1);
    final entry = SavedSearchEntry(
      id: 'saved_${DateTime.now().microsecondsSinceEpoch}',
      label: query.displaySummary,
      keyword: query.keyword,
      artist: query.artist,
      album: query.album,
      track: query.track,
      presetId: _preset.id,
      kindId: _selectedKind?.id,
      providerId: _selectedProviderId,
      createdAt: DateTime.now(),
    );
    final updated = await store.saveSearch(entry);
    if (!mounted) return;
    setState(() => _savedSearches = updated);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('已收藏搜索条件：${entry.label}')));
  }

  void _applySavedSearch(SavedSearchEntry entry) {
    _searchController.text = entry.keyword;
    _artistController.text = entry.artist ?? '';
    _albumController.text = entry.album ?? '';
    _trackController.text = entry.track ?? '';
    setState(() {
      _preset = OpenAudioPreset.fromId(entry.presetId);
      _selectedKind = MusicResourceKind.tryParse(entry.kindId);
      _selectedProviderId = entry.providerId;
    });
    unawaited(_search());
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

  BoxConstraints? _sheetConstraints() {
    return AppResponsive.of(context).isCompactOrMedium
        ? null
        : const BoxConstraints(maxWidth: 760);
  }

  Future<void> _openRelease(OpenAudioRelease release) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: _sheetConstraints(),
      backgroundColor: AppColors.bgSurface,
      builder: (_) => OpenAudioReleaseSheet(
        release: release,
        discoveryService: widget.dependencies.discoveryService,
        localLibrary: widget.dependencies.localLibrary,
        playbackSession: widget.dependencies.playbackSession,
      ),
    );
  }

  Future<void> _openResourceImport() async {
    final importService = widget.dependencies.resourceImportService;
    if (importService == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: _sheetConstraints(),
      backgroundColor: AppColors.bgSurface,
      builder: (_) => ResourceImportSheet(
        importService: importService,
        localLibrary: widget.dependencies.localLibrary,
        downloadManager: widget.dependencies.downloadManager,
        bitTorrentAdapter: widget.dependencies.bitTorrentAdapter,
        albumArchiveImportService:
            widget.dependencies.albumArchiveImportService,
      ),
    );
  }

  Future<void> _openCollectorWishlist() async {
    final wishlistStore = widget.dependencies.collectorWishlistStore;
    if (wishlistStore == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: _sheetConstraints(),
      backgroundColor: AppColors.bgSurface,
      builder: (_) => CollectorWishlistSheet(
        store: wishlistStore,
        localLibrary: widget.dependencies.localLibrary,
        onSearchInDiscover: (query) {
          _searchController.text = query;
          setState(() {});
          unawaited(_search());
        },
      ),
    );
  }

  List<MusicResourceProvider> get _downloadableProviders =>
      widget.dependencies.discoveryService.downloadableProviders;

  Future<void> _openPlaylistAutoDownload() async {
    final downloadableProviders = _downloadableProviders;
    if (downloadableProviders.isEmpty) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: _sheetConstraints(),
      backgroundColor: AppColors.bgSurface,
      builder: (_) => PlaylistAutoDownloadSheet(
        providers: downloadableProviders,
        localLibrary: widget.dependencies.localLibrary,
        wishlistStore: widget.dependencies.collectorWishlistStore,
      ),
    );
  }

  Future<void> _openDownloads() async {
    final manager = widget.dependencies.downloadManager;
    if (manager == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: _sheetConstraints(),
      backgroundColor: AppColors.bgSurface,
      builder: (_) => UnifiedDownloadsSheet(manager: manager),
    );
  }

  @override
  Widget build(BuildContext context) {
    final layout = AppResponsive.of(context);
    final providers = widget.dependencies.discoveryService.availableProviders;
    final downloadManager = widget.dependencies.downloadManager;

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(
        backgroundColor: AppColors.bgBase,
        title: const Text('音频资源发现'),
        actions: [
          if (_downloadableProviders.isNotEmpty)
            IconButton(
              tooltip: '导入歌单自动下载',
              onPressed: _openPlaylistAutoDownload,
              icon: const Icon(Icons.download_for_offline_rounded),
            ),
          if (widget.dependencies.collectorWishlistStore != null)
            IconButton(
              tooltip: '收藏清单 / CSV 匹配',
              onPressed: _openCollectorWishlist,
              icon: const Icon(Icons.playlist_add_check_rounded),
            ),
          if (widget.dependencies.resourceImportService != null)
            IconButton(
              tooltip: '导入链接 / 种子 / 本地',
              onPressed: _openResourceImport,
              icon: const Icon(Icons.add_link_rounded),
            ),
          if (downloadManager != null)
            StreamBuilder<List<UnifiedDownloadTask>>(
              stream: downloadManager.tasksStream,
              initialData: downloadManager.tasks,
              builder: (context, snapshot) {
                final activeCount = (snapshot.data ?? downloadManager.tasks)
                    .where((t) => t.status.isActive)
                    .length;
                return IconButton(
                  tooltip: '统一下载管理',
                  onPressed: _openDownloads,
                  icon: Badge(
                    isLabelVisible: activeCount > 0,
                    label: Text('$activeCount'),
                    child: const Icon(Icons.download_for_offline_outlined),
                  ),
                );
              },
            ),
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
                    AppSpacing.md,
                  ),
                  child: TextField(
                    controller: _searchController,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => unawaited(_search()),
                    decoration: InputDecoration(
                      hintText: '搜索实验噪音、自由爵士、艺人、专辑或独立电台…',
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
                            tooltip: '高级筛选',
                            onPressed: () => setState(
                              () =>
                                  _showAdvancedFilters = !_showAdvancedFilters,
                            ),
                            icon: Icon(
                              _showAdvancedFilters
                                  ? Icons.tune_rounded
                                  : Icons.tune_outlined,
                              color: _showAdvancedFilters
                                  ? AppColors.accent
                                  : null,
                            ),
                          ),
                          if (widget.dependencies.searchHistoryStore != null)
                            IconButton(
                              tooltip: '收藏当前搜索条件',
                              onPressed: _saveCurrentSearch,
                              icon: const Icon(Icons.bookmark_add_outlined),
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
                if (!layout.isCompactOrMedium)
                  _buildDesktopQuickActions(layout.pageGutter),
                if (_showAdvancedFilters)
                  _buildAdvancedFilters(layout.pageGutter),
                if (providers.length > 1) ...[
                  SizedBox(
                    height: 36,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: EdgeInsets.symmetric(
                        horizontal: layout.pageGutter,
                      ),
                      children: [
                        ChoiceChip(
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact,
                          label: const Text('全部来源'),
                          selected: _selectedProviderId == null,
                          onSelected: (_) {
                            setState(() => _selectedProviderId = null);
                            unawaited(_search());
                          },
                        ),
                        for (final provider in providers) ...[
                          const SizedBox(width: AppSpacing.sm),
                          ChoiceChip(
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            visualDensity: VisualDensity.compact,
                            label: Text(provider.displayName),
                            selected:
                                _selectedProviderId == provider.providerId,
                            onSelected: (_) {
                              setState(
                                () => _selectedProviderId = provider.providerId,
                              );
                              unawaited(_search());
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
                SizedBox(
                  height: 36,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: EdgeInsets.symmetric(
                      horizontal: layout.pageGutter,
                    ),
                    itemCount: OpenAudioPreset.values.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(width: AppSpacing.sm),
                    itemBuilder: (context, index) {
                      final preset = OpenAudioPreset.values[index];
                      return ChoiceChip(
                        materialTapTargetSize:
                            MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                        label: Text(preset.label),
                        selected: _preset == preset,
                        onSelected: (_) => _selectPreset(preset),
                      );
                    },
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                SizedBox(
                  height: 32,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: EdgeInsets.symmetric(
                      horizontal: layout.pageGutter,
                    ),
                    itemCount: _quickKeywords.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(width: AppSpacing.sm),
                    itemBuilder: (context, index) {
                      final keyword = _quickKeywords[index];
                      return ActionChip(
                        materialTapTargetSize:
                            MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                        backgroundColor: AppColors.bgElevated,
                        side: BorderSide(color: AppColors.borderSubtle),
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xs,
                        ),
                        labelStyle: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: AppColors.textSecondary),
                        label: Text('# $keyword'),
                        onPressed: () => _applyQuickKeyword(keyword),
                      );
                    },
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Divider(height: 1, thickness: 1, color: AppColors.borderSubtle),
                if (_savedSearches.isNotEmpty || _searchHistory.isNotEmpty)
                  _buildHistoryAndSavedBar(layout.pageGutter),
                if (_providerIssues.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: layout.pageGutter,
                      vertical: 4,
                    ),
                    child: Text(
                      '部分来源暂不可用：${_providerIssues.map((i) => i.providerName).join('、')}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: AppColors.textSecondary,
                      ),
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
                          color: AppColors.errorText,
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
                              '没有找到匹配的音频资源，试试更换关键词、来源或直接导入链接。',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(color: AppColors.textSecondary),
                            ),
                          ),
                        )
                      : RefreshIndicator(
                          onRefresh: _search,
                          child: _buildReleaseResults(context, layout),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopQuickActions(double gutter) {
    final downloadManager = widget.dependencies.downloadManager;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        gutter,
        AppSpacing.xs,
        gutter,
        AppSpacing.xs,
      ),
      child: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (_downloadableProviders.isNotEmpty)
            FilledButton.icon(
              key: const ValueKey('discover-playlist-auto-download-cta'),
              onPressed: _openPlaylistAutoDownload,
              icon: const Icon(Icons.playlist_add_rounded, size: 18),
              label: const Text('导入歌单并自动下载'),
            ),
          if (widget.dependencies.resourceImportService != null)
            OutlinedButton.icon(
              key: const ValueKey('discover-resource-import-cta'),
              onPressed: _openResourceImport,
              icon: const Icon(Icons.add_link_rounded, size: 18),
              label: const Text('导入链接 / 种子'),
            ),
          if (widget.dependencies.collectorWishlistStore != null)
            OutlinedButton.icon(
              key: const ValueKey('discover-wishlist-cta'),
              onPressed: _openCollectorWishlist,
              icon: const Icon(Icons.playlist_add_check_rounded, size: 18),
              label: const Text('收藏心愿单'),
            ),
          if (downloadManager != null)
            StreamBuilder<List<UnifiedDownloadTask>>(
              stream: downloadManager.tasksStream,
              initialData: downloadManager.tasks,
              builder: (context, snapshot) {
                final activeCount = (snapshot.data ?? downloadManager.tasks)
                    .where((t) => t.status.isActive)
                    .length;
                return OutlinedButton.icon(
                  key: const ValueKey('discover-downloads-cta'),
                  onPressed: _openDownloads,
                  icon: const Icon(Icons.downloading_rounded, size: 18),
                  label: Text(activeCount > 0 ? '下载队列 ($activeCount)' : '下载队列'),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildReleaseResults(BuildContext context, AppLayoutSpec layout) {
    final useGrid = MediaQuery.sizeOf(context).width >= 900;
    if (!useGrid) {
      return ListView.separated(
        controller: _scrollController,
        padding: EdgeInsets.fromLTRB(
          layout.pageGutter,
          AppSpacing.xs,
          layout.pageGutter,
          AppSpacing.xl,
        ),
        itemCount: _releases.length + (_hasMore ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.sm),
        itemBuilder: (context, index) {
          if (index >= _releases.length) return _buildLoadMoreButton();
          final release = _releases[index];
          return _ReleaseCard(
            release: release,
            onTap: () => unawaited(_openRelease(release)),
          );
        },
      );
    }

    return CustomScrollView(
      controller: _scrollController,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            layout.pageGutter,
            AppSpacing.xs,
            layout.pageGutter,
            AppSpacing.sm,
          ),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisExtent: 98,
              crossAxisSpacing: AppSpacing.sm,
              mainAxisSpacing: AppSpacing.sm,
            ),
            delegate: SliverChildBuilderDelegate((context, index) {
              final release = _releases[index];
              return _ReleaseCard(
                release: release,
                onTap: () => unawaited(_openRelease(release)),
              );
            }, childCount: _releases.length),
          ),
        ),
        if (_hasMore)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xl),
              child: _buildLoadMoreButton(),
            ),
          ),
      ],
    );
  }

  Widget _buildLoadMoreButton() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Center(
        child: OutlinedButton.icon(
          onPressed: _loadingMore ? null : _loadMore,
          icon: _loadingMore
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.expand_more_rounded),
          label: Text(_loadingMore ? '正在加载更多...' : '加载更多'),
        ),
      ),
    );
  }

  Widget _buildAdvancedFilters(double gutter) {
    const filterKinds = <MusicResourceKind>[
      MusicResourceKind.album,
      MusicResourceKind.liveRecording,
      MusicResourceKind.demo,
      MusicResourceKind.radioRecording,
      MusicResourceKind.podcast,
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpacing.xs),
      child: Card(
        color: AppColors.bgElevated,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _artistController,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: '艺人',
                      ),
                      onSubmitted: (_) => unawaited(_search()),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: TextField(
                      controller: _albumController,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: '专辑',
                      ),
                      onSubmitted: (_) => unawaited(_search()),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: TextField(
                      controller: _trackController,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: '曲目',
                      ),
                      onSubmitted: (_) => unawaited(_search()),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              Wrap(
                spacing: AppSpacing.xs,
                children: [
                  ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('全部类型'),
                    selected: _selectedKind == null,
                    onSelected: (_) {
                      setState(() => _selectedKind = null);
                      unawaited(_search());
                    },
                  ),
                  for (final kind in filterKinds)
                    ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(kind.label),
                      selected: _selectedKind == kind,
                      onSelected: (_) {
                        setState(() => _selectedKind = kind);
                        unawaited(_search());
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHistoryAndSavedBar(double gutter) {
    return SizedBox(
      height: 36,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: gutter),
        children: [
          for (final saved in _savedSearches) ...[
            InputChip(
              visualDensity: VisualDensity.compact,
              avatar: const Icon(Icons.bookmark_rounded, size: 14),
              label: Text(saved.label),
              onPressed: () => _applySavedSearch(saved),
              onDeleted: () async {
                final updated = await widget.dependencies.searchHistoryStore
                    ?.removeSavedSearch(saved.id);
                if (mounted && updated != null) {
                  setState(() => _savedSearches = updated);
                }
              },
            ),
            const SizedBox(width: AppSpacing.xs),
          ],
          for (final item in _searchHistory.take(6)) ...[
            ActionChip(
              visualDensity: VisualDensity.compact,
              avatar: const Icon(Icons.history_rounded, size: 14),
              label: Text(item),
              onPressed: () => _applyQuickKeyword(item),
            ),
            const SizedBox(width: AppSpacing.xs),
          ],
        ],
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
      release.sourceName,
      release.kind.label,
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
