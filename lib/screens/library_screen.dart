import 'moments_view.dart';
import 'package:flutter/material.dart';

import '../models/video_item.dart';
import '../models/watch_history.dart';
import '../services/app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/poster_card.dart';
import 'video_detail_screen.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  bool _posterGridMode = true;
  bool _onlyUpdatedFavorites = false;

  AppController get controller => widget.controller;

  String _formatMs(int ms) {
    final totalSec = (ms / 1000).floor();
    final min = totalSec ~/ 60;
    final sec = totalSec % 60;
    return '${min.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
  }

  void _openItem(BuildContext context, VideoItem item, {bool resume = false}) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            (_) => VideoDetailScreen(
              controller: controller,
              variants: [item],
              resume: resume,
            ),
      ),
    );
  }

  Future<void> _checkUpdates() async {
    final count = await controller.checkFavoritesUpdates();
    if (!mounted) return;
    final totalUpdated = controller.updatedFavoritesCount;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          count > 0
              ? '发现 $count 部追剧有新集更新'
              : totalUpdated > 0
              ? '当前共有 $totalUpdated 部收藏待看新集'
              : '已检查全部收藏，暂未发现新集更新',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final history = controller.history;
        final favorites = controller.favorites;
        final moments = controller.moments;
        final updatedCount = controller.updatedFavoritesCount;
        final checking = controller.isCheckingUpdates;

        return DefaultTabController(
          length: 3,
          child: Scaffold(
            backgroundColor: Colors.transparent,
            appBar: AppBar(
              title: const Text('收藏与历史'),
              bottom: TabBar(
                indicatorColor: AppColors.primary,
                labelColor: AppColors.primary,
                unselectedLabelColor: AppColors.textSecondary,
                tabs: [
                  const Tab(text: '观看历史'),
                  Tab(
                    text:
                        updatedCount > 0
                            ? '我的收藏 ($updatedCount)'
                            : '我的收藏',
                  ),
                  const Tab(text: '瞬间'),
                ],
              ),
              actions: [
                if (favorites.isNotEmpty)
                  IconButton(
                    tooltip: '检测追剧更新',
                    onPressed: checking ? null : _checkUpdates,
                    icon:
                        checking
                            ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppColors.primary,
                              ),
                            )
                            : const Icon(Icons.sync_rounded),
                  ),
                if (favorites.isNotEmpty)
                  IconButton(
                    tooltip: _posterGridMode ? '切换列表视图' : '切换海报墙视图',
                    onPressed:
                        () =>
                            setState(() => _posterGridMode = !_posterGridMode),
                    icon: Icon(
                      _posterGridMode
                          ? Icons.view_list_rounded
                          : Icons.grid_view_rounded,
                    ),
                  ),
                if (history.isNotEmpty)
                  IconButton(
                    tooltip: '清空历史',
                    onPressed: () async {
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder:
                            (ctx) => AlertDialog(
                              title: const Text('清空观看历史'),
                              content: const Text('确定要清除所有本地观看记录吗？'),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx, false),
                                  child: const Text('取消'),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(ctx, true),
                                  child: const Text('清空'),
                                ),
                              ],
                            ),
                      );
                      if (confirmed == true) {
                        await controller.clearHistory();
                      }
                    },
                    icon: const Icon(Icons.delete_sweep_outlined),
                  ),
              ],
            ),
            body: TabBarView(
              children: [
                _buildHistoryTab(
                  context,
                  history: history,
                  favoritesCount: favorites.length,
                  updatedCount: updatedCount,
                  momentsCount: moments.length,
                ),
                _buildFavoritesTab(
                  context,
                  favorites: favorites,
                  updatedCount: updatedCount,
                ),
                MomentsView(controller: controller),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildFootprintBanner({
    required int historyCount,
    required int favoritesCount,
    required int updatedCount,
    required int momentsCount,
  }) {
    final mins = controller.totalWatchedMinutes;
    final durationText =
        mins >= 60 ? '${(mins / 60).toStringAsFixed(1)} 小时' : '$mins 分钟';
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        gradient: LinearGradient(
          colors: [
            AppColors.primary.withValues(alpha: 0.14),
            AppColors.surface,
          ],
        ),
        border: Border.all(color: AppColors.primary.withValues(alpha: 0.22)),
      ),
      child: Wrap(
        spacing: 18,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        children: [
          _FootprintMetric(
            icon: Icons.schedule_rounded,
            label: '光影陪伴',
            value: durationText,
          ),
          _FootprintMetric(
            icon: Icons.local_movies_outlined,
            label: '看过作品',
            value: '$historyCount 部',
          ),
          _FootprintMetric(
            icon: Icons.bookmarks_outlined,
            label: '追剧收藏',
            value:
                updatedCount > 0
                    ? '$favoritesCount 部 ($updatedCount 新)'
                    : '$favoritesCount 部',
          ),
          _FootprintMetric(
            icon: Icons.auto_awesome_outlined,
            label: '留住瞬间',
            value: '$momentsCount 幕',
          ),
        ],
      ),
    );
  }

  Widget _buildHistoryTab(
    BuildContext context, {
    required List<WatchHistoryEntry> history,
    required int favoritesCount,
    required int updatedCount,
    required int momentsCount,
  }) {
    if (history.isEmpty) {
      return const Center(
        child: Text(
          '暂无观看记录',
          style: TextStyle(color: AppColors.textSecondary),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(20),
      itemCount: history.length + 1,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        if (index == 0) {
          return _buildFootprintBanner(
            historyCount: history.length,
            favoritesCount: favoritesCount,
            updatedCount: updatedCount,
            momentsCount: momentsCount,
          );
        }
        final entry = history[index - 1];
        return Card(
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 8,
            ),
            leading: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 48,
                height: 66,
                child:
                    entry.posterUrl.isNotEmpty
                        ? Image.network(
                          entry.posterUrl,
                          fit: BoxFit.cover,
                          errorBuilder:
                              (_, __, ___) => const Icon(Icons.movie_outlined),
                        )
                        : const Icon(Icons.movie_outlined),
              ),
            ),
            title: Text(
              entry.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontWeight: FontWeight.w700,
              ),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 4),
                Text(
                  '${entry.episodeTitle} · ${entry.sourceName} · ${_formatMs(entry.positionMs)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: entry.progress,
                    minHeight: 4,
                    backgroundColor: Colors.white.withValues(alpha: 0.08),
                    valueColor: const AlwaysStoppedAnimation(AppColors.primary),
                  ),
                ),
              ],
            ),
            trailing: IconButton(
              tooltip: '删除记录',
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: () => controller.removeHistory(entry.key),
            ),
            onTap:
                () => _openItem(
                  context,
                  VideoItem(
                    vodId: entry.vodId,
                    sourceId: entry.sourceId,
                    sourceName: entry.sourceName,
                    title: entry.title,
                    year: entry.year,
                    typeName: entry.typeName,
                    posterUrl: entry.posterUrl,
                  ),
                  resume: true,
                ),
          ),
        );
      },
    );
  }

  Widget _buildFavoritesTab(
    BuildContext context, {
    required List<FavoriteItem> favorites,
    required int updatedCount,
  }) {
    if (favorites.isEmpty) {
      return const Center(
        child: Text(
          '暂无收藏影片',
          style: TextStyle(color: AppColors.textSecondary),
        ),
      );
    }

    // 有更新的追剧优先排在最前
    final sorted = List<FavoriteItem>.from(favorites)..sort((a, b) {
      final upA = a.hasUpdate ? 1 : 0;
      final upB = b.hasUpdate ? 1 : 0;
      if (upA != upB) return upB.compareTo(upA);
      return b.addedAtMs.compareTo(a.addedAtMs);
    });
    final filtered =
        _onlyUpdatedFavorites && updatedCount > 0
            ? sorted.where((f) => f.hasUpdate).toList()
            : sorted;

    return Column(
      children: [
        if (updatedCount > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: Row(
              children: [
                ChoiceChip(
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  label: Text('全部 (${favorites.length})'),
                  selected: !_onlyUpdatedFavorites,
                  onSelected: (_) => setState(() => _onlyUpdatedFavorites = false),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  avatar: const Icon(
                    Icons.fiber_new_rounded,
                    size: 16,
                    color: AppColors.primary,
                  ),
                  label: Text('有新集 ($updatedCount)'),
                  selected: _onlyUpdatedFavorites,
                  onSelected: (_) => setState(() => _onlyUpdatedFavorites = true),
                ),
              ],
            ),
          ),
        Expanded(
          child:
              _posterGridMode
                  ? LayoutBuilder(
                    builder: (context, constraints) {
                      final pad = constraints.maxWidth < 700 ? 16.0 : 20.0;
                      final avail = constraints.maxWidth - pad * 2;
                      final crossAxisCount =
                          avail < 350 ? 2 : (avail / 172).round().clamp(3, 8);
                      return GridView.builder(
                        padding: EdgeInsets.all(pad),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: crossAxisCount,
                          mainAxisSpacing: 16,
                          crossAxisSpacing: 14,
                          mainAxisExtent:
                              (avail - 14 * (crossAxisCount - 1)) /
                                      crossAxisCount *
                                      1.38 +
                                  62,
                        ),
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final fav = filtered[index];
                          final item = _favToVideoItem(fav);
                          final hist = controller.historyFor(item);
                          return PosterCard(
                            title: fav.title,
                            posterUrl: fav.posterUrl,
                            remarks: fav.displayRemarks,
                            badgeText: fav.sourceName,
                            subtitle:
                                hist != null
                                    ? '看到 ${hist.episodeTitle}'
                                    : [
                                      fav.year,
                                      fav.typeName,
                                    ].where((s) => s.isNotEmpty).join(' · '),
                            progress: hist?.progress,
                            isFavorite: true,
                            hasUpdate: fav.hasUpdate,
                            onTap: () => _openItem(context, item),
                          );
                        },
                      );
                    },
                  )
                  : ListView.separated(
                    padding: const EdgeInsets.all(20),
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final fav = filtered[index];
                      final item = _favToVideoItem(fav);
                      return Card(
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          leading: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: SizedBox(
                              width: 48,
                              height: 66,
                              child:
                                  fav.posterUrl.isNotEmpty
                                      ? Image.network(
                                        fav.posterUrl,
                                        fit: BoxFit.cover,
                                        errorBuilder:
                                            (_, __, ___) => const Icon(
                                              Icons.movie_outlined,
                                            ),
                                      )
                                      : const Icon(Icons.movie_outlined),
                            ),
                          ),
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  fav.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: AppColors.textPrimary,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (fav.hasUpdate)
                                const Padding(
                                  padding: EdgeInsets.only(left: 8),
                                  child: GlassPill(
                                    label: '有新集',
                                    color: AppColors.primary,
                                  ),
                                ),
                            ],
                          ),
                          subtitle: Text(
                            fav.displayRemarks.isNotEmpty
                                ? '${fav.sourceName} · ${fav.displayRemarks}'
                                : fav.sourceName,
                            style: const TextStyle(
                              color: AppColors.textMuted,
                              fontSize: 12,
                            ),
                          ),
                          trailing: IconButton(
                            tooltip: '取消收藏',
                            icon: const Icon(Icons.bookmark_remove_outlined),
                            onPressed: () => controller.toggleFavorite(item),
                          ),
                          onTap: () => _openItem(context, item),
                        ),
                      );
                    },
                  ),
        ),
      ],
    );
  }

  VideoItem _favToVideoItem(FavoriteItem fav) {
    return VideoItem(
      vodId: fav.vodId,
      sourceId: fav.sourceId,
      sourceName: fav.sourceName,
      title: fav.title,
      posterUrl: fav.posterUrl,
      remarks: fav.displayRemarks,
      year: fav.year,
      typeName: fav.typeName,
    );
  }
}

class _FootprintMetric extends StatelessWidget {
  const _FootprintMetric({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 17, color: AppColors.primary),
        const SizedBox(width: 6),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              value,
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 13.5,
                color: AppColors.textPrimary,
              ),
            ),
            Text(
              label,
              style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
            ),
          ],
        ),
      ],
    );
  }
}
