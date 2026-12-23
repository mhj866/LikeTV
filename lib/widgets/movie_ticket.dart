import 'package:flutter/material.dart';
import '../models/video_item.dart';
import '../services/app_controller.dart';
import '../theme/app_theme.dart';

List<VideoItem> ticketDeck(AppController controller, List<VideoItem> feed) {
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
          remarks: f.remarks,
        ),
  ]..shuffle();
  final watched = controller.history.map((h) => h.title.trim()).toSet();
  final seen = <String>{};
  final all =
      [...saved, ...(feed.toList()..shuffle())]
          .where((v) => v.title.trim().isNotEmpty && seen.add(v.title.trim()))
          .toList();
  return [
    ...all.where((v) => !watched.contains(v.title.trim())),
    ...all.where((v) => watched.contains(v.title.trim())),
  ];
}

class MovieTicket extends StatefulWidget {
  const MovieTicket({super.key, required this.deck, required this.controller});
  final List<VideoItem> deck;
  final AppController controller;
  @override
  State<MovieTicket> createState() => _MovieTicketState();
}

class _MovieTicketState extends State<MovieTicket> {
  int index = 0;
  @override
  Widget build(BuildContext context) {
    final item = widget.deck[index];
    final info = [
      item.year,
      item.typeName,
      item.remarks,
    ].where((v) => v.isNotEmpty).join(' · ');
    final saved = widget.controller.isFavorite(item.uniqueKey);
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      clipBehavior: Clip.antiAlias,
      backgroundColor: AppColors.surface,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 408),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Stack(
                children: [
                  Image.asset(
                    'assets/dusk.webp',
                    height: 110,
                    width: double.infinity,
                    fit: BoxFit.cover,
                  ),
                  const Positioned(
                    left: 18,
                    bottom: 17,
                    child: Text(
                      '暮色放映券',
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 2,
                        color: Colors.white,
                      ),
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
              Padding(
                padding: const EdgeInsets.all(20),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 210),
                  child: Row(
                    key: ValueKey(index),
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: SizedBox(
                          width: 86,
                          height: 124,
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
                            Text(
                              saved ? '来自我的收藏' : '来自最近更新',
                              style: const TextStyle(
                                color: AppColors.primary,
                                fontSize: 12,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              item.title,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 20,
                              ),
                            ),
                            if (info.isNotEmpty)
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
                    if (widget.deck.length > 1)
                      TextButton.icon(
                        onPressed:
                            () => setState(
                              () => index = (index + 1) % widget.deck.length,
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
