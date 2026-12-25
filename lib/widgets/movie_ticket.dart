import 'package:flutter/material.dart';
import '../models/video_item.dart';
import '../services/app_controller.dart';
import '../services/cms_service.dart';
import '../theme/app_theme.dart';

enum TicketMood {
  all('随缘盲盒', Icons.auto_awesome_outlined),
  movie('电影之夜', Icons.local_movies_outlined),
  series('下饭剧综', Icons.live_tv_outlined),
  saved('收藏待看', Icons.bookmark_outline_rounded);

  const TicketMood(this.label, this.icon);
  final String label;
  final IconData icon;
}

List<VideoItem> ticketDeck(
  AppController controller,
  List<VideoItem> feed, {
  TicketMood mood = TicketMood.all,
}) {
  final enabled = controller.enabledSources.map((s) => s.id).toSet();
  final saved = [
    for (final f in controller.favorites)
      if (enabled.contains(f.sourceId))
        VideoItem(
          vodId: f.vodId,
          sourceId: f.sourceId,
          sourceName: f.sourceName,
          title: f.title,
          posterUrl: f.posterUrl,
          remarks: f.displayRemarks,
          year: f.year,
          typeName: f.typeName,
        ),
  ]..shuffle();
  final watched = controller.history.map((h) => h.title.trim()).toSet();
  final seen = <String>{};
  final all =
      [...saved, ...(feed.toList()..shuffle())]
          .where((v) => v.title.trim().isNotEmpty && seen.add(v.title.trim()))
          .toList();
  final ordered = [
    ...all.where((v) => !watched.contains(v.title.trim())),
    ...all.where((v) => watched.contains(v.title.trim())),
  ];
  if (mood == TicketMood.all) return ordered;
  if (mood == TicketMood.saved) {
    final savedTitles = saved.map((s) => s.title.trim()).toSet();
    return ordered.where((v) => savedTitles.contains(v.title.trim())).toList();
  }
  return ordered.where((v) {
    final kind = CmsService.classifyCategory(v.typeName);
    if (mood == TicketMood.movie) return kind == '电影';
    return kind == '剧集' || kind == '综艺' || kind == '动漫';
  }).toList();
}

class MovieTicket extends StatefulWidget {
  const MovieTicket({
    super.key,
    required this.deck,
    required this.controller,
    this.feed = const [],
  });

  final List<VideoItem> deck;
  final AppController controller;
  final List<VideoItem> feed;

  @override
  State<MovieTicket> createState() => _MovieTicketState();
}

class _MovieTicketState extends State<MovieTicket> {
  int index = 0;
  TicketMood _mood = TicketMood.all;
  late List<VideoItem> _activeDeck = widget.deck;

  void _selectMood(TicketMood next) {
    if (_mood == next) return;
    final sourceFeed = widget.feed.isNotEmpty ? widget.feed : widget.deck;
    final filtered = ticketDeck(widget.controller, sourceFeed, mood: next);
    setState(() {
      _mood = next;
      _activeDeck = filtered.isEmpty ? widget.deck : filtered;
      index = 0;
    });
    if (filtered.isEmpty && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('当前暂无「${next.label}」候选，已展示全部片单')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = _activeDeck[index % _activeDeck.length];
    final info = [
      item.year,
      item.typeName,
      item.remarks,
    ].where((v) => v.isNotEmpty).join(' · ');
    final saved = widget.controller.isWorkFavorite(item);
    final history = widget.controller.historyFor(item);
    final now = DateTime.now();
    final serial =
        'NO.${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}-${(index + 1).toString().padLeft(2, '0')}';

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      clipBehavior: Clip.antiAlias,
      backgroundColor: AppColors.surface,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 428),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Stack(
                children: [
                  Image.asset(
                    'assets/dusk.webp',
                    height: 112,
                    width: double.infinity,
                    fit: BoxFit.cover,
                  ),
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.15),
                            Colors.black.withValues(alpha: 0.65),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 18,
                    bottom: 14,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '$serial · 私人暮色场',
                          style: const TextStyle(
                            fontSize: 11,
                            letterSpacing: 1.5,
                            color: AppColors.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        const Text(
                          '暮色放映券',
                          style: TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 2,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    right: 6,
                    top: 6,
                    child: IconButton.filledTonal(
                      tooltip: '关闭',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close, size: 19),
                    ),
                  ),
                ],
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Row(
                  children: [
                    for (final m in TicketMood.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          showCheckmark: false,
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(m.icon, size: 15, color: AppColors.primary),
                          label: Text(m.label),
                          selected: _mood == m,
                          onSelected: (_) => _selectMood(m),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 210),
                  child: Row(
                    key: ValueKey('${_mood.name}_$index'),
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: SizedBox(
                          width: 88,
                          height: 126,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              const ColoredBox(
                                color: AppColors.surfaceElevated,
                                child: Icon(
                                  Icons.theaters_outlined,
                                  color: AppColors.primary,
                                  size: 36,
                                ),
                              ),
                              if (item.posterUrl.isNotEmpty)
                                Image.network(
                                  item.posterUrl,
                                  cacheWidth: 240,
                                  fit: BoxFit.cover,
                                  errorBuilder:
                                      (_, __, ___) => const SizedBox.shrink(),
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    saved
                                        ? (history == null ? '来自我的收藏 · 待看' : '来自我的收藏')
                                        : (history != null ? '曾看过 · 重温推荐' : '来自最近更新 · 盲盒'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: AppColors.primary,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  tooltip: saved ? '取消收藏' : '先收藏待看',
                                  onPressed: () async {
                                    await widget.controller.toggleFavorite(item);
                                    if (mounted) setState(() {});
                                  },
                                  icon: Icon(
                                    saved
                                        ? Icons.bookmark_rounded
                                        : Icons.bookmark_add_outlined,
                                    size: 19,
                                    color: AppColors.primary,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              item.title,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 20,
                              ),
                            ),
                            if (info.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                info,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AppColors.textMuted,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Row(
                children: [
                  for (int i = 0; i < 25; i++)
                    const Expanded(
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: 3),
                        child: Divider(color: Colors.white24),
                      ),
                    ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 10, 10, 18),
                child: Wrap(
                  spacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    if (_activeDeck.length > 1)
                      TextButton.icon(
                        onPressed:
                            () => setState(
                              () => index = (index + 1) % _activeDeck.length,
                            ),
                        icon: const Icon(Icons.shuffle_rounded),
                        label: const Text('换一张'),
                      ),
                    FilledButton(
                      autofocus: true,
                      onPressed: () => Navigator.pop(context, item),
                      child: const Text('就看这部'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
