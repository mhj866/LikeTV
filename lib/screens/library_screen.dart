import 'moments_view.dart';
import 'package:flutter/material.dart';

import '../models/video_item.dart';
import '../services/app_controller.dart';
import '../theme/app_theme.dart';
import 'video_detail_screen.dart';

class LibraryScreen extends StatelessWidget {
  const LibraryScreen({super.key, required this.controller});

  final AppController controller;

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

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final history = controller.history;
        final favorites = controller.favorites;

        return DefaultTabController(
          length: 3,
          child: Scaffold(
            backgroundColor: Colors.transparent,
            appBar: AppBar(
              title: const Text('收藏与历史'),
              bottom: const TabBar(
                indicatorColor: AppColors.primary,
                labelColor: AppColors.primary,
                unselectedLabelColor: AppColors.textSecondary,
                tabs: [Tab(text: '观看历史'), Tab(text: '我的收藏'), Tab(text: '瞬间')],
              ),
              actions: [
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
                history.isEmpty
                    ? const Center(
                      child: Text(
                        '暂无观看记录',
                        style: TextStyle(color: AppColors.textSecondary),
                      ),
                    )
                    : ListView.separated(
                      padding: const EdgeInsets.all(20),
                      itemCount: history.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final entry = history[index];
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
                                              (_, __, ___) => const Icon(
                                                Icons.movie_outlined,
                                              ),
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
                                    backgroundColor: Colors.white.withValues(
                                      alpha: 0.08,
                                    ),
                                    valueColor: const AlwaysStoppedAnimation(
                                      AppColors.primary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            trailing: IconButton(
                              tooltip: '删除记录',
                              icon: const Icon(Icons.close_rounded, size: 18),
                              onPressed:
                                  () => controller.removeHistory(entry.key),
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
                    ),
                favorites.isEmpty
                    ? const Center(
                      child: Text(
                        '暂无收藏影片',
                        style: TextStyle(color: AppColors.textSecondary),
                      ),
                    )
                    : ListView.separated(
                      padding: const EdgeInsets.all(20),
                      itemCount: favorites.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final fav = favorites[index];
                        final item = VideoItem(
                          vodId: fav.vodId,
                          sourceId: fav.sourceId,
                          sourceName: fav.sourceName,
                          title: fav.title,
                          posterUrl: fav.posterUrl,
                          remarks: fav.remarks,
                        );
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
                            title: Text(
                              fav.title,
                              style: const TextStyle(
                                color: AppColors.textPrimary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            subtitle: Text(
                              fav.remarks.isNotEmpty
                                  ? '${fav.sourceName} · ${fav.remarks}'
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
                MomentsView(controller: controller),
              ],
            ),
          ),
        );
      },
    );
  }
}
