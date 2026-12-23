import 'package:flutter/material.dart';
import '../models/moment.dart';
import '../models/video_item.dart';
import '../services/app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/focus_tile.dart';
import 'video_detail_screen.dart';

class MomentsView extends StatelessWidget {
  const MomentsView({super.key, required this.controller});
  final AppController controller;
  Future<void> _edit(BuildContext context, Moment m, bool remove) async {
    var note = m.note;
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            scrollable: true,
            title: Text(remove ? '删除这个瞬间？' : '写下这一刻'),
            content:
                remove
                    ? Text('${m.entry.title} · ${m.time}')
                    : TextFormField(
                      initialValue: note,
                      autofocus: true,
                      maxLength: 80,
                      maxLines: 3,
                      onChanged: (s) => note = s,
                      decoration: const InputDecoration(
                        hintText: '一句台词，或此刻的心情',
                      ),
                    ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(remove ? '删除' : '保存'),
              ),
            ],
          ),
    );
    if (ok != true) return;
    final done = await controller.updateMoment(
      Moment(m.entry, note.trim()),
      remove: remove,
    );
    if (!done && context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('保存失败，请重试')));
    }
  }

  void _open(BuildContext context, Moment m) {
    final e = m.entry;
    final item = VideoItem(
      vodId: e.vodId,
      sourceId: e.sourceId,
      sourceName: e.sourceName,
      title: e.title,
      posterUrl: e.posterUrl,
      typeName: e.typeName,
      year: e.year,
    );
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder:
            (_) => VideoDetailScreen(
              controller: controller,
              variants: [item],
              moment: m,
            ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final moments = controller.moments;
    if (moments.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.bookmark_add_outlined,
                size: 44,
                color: AppColors.primary,
              ),
              SizedBox(height: 16),
              Text(
                '点播时轻点「留住这一幕」\n就可以在这里重温喜欢的片段',
                textAlign: TextAlign.center,
                style: TextStyle(height: 1.8, color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.all(16),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 500,
        mainAxisSpacing: 14,
        crossAxisSpacing: 14,
        mainAxisExtent: MediaQuery.textScalerOf(context).scale(160) + 54,
      ),
      itemCount: moments.length,
      itemBuilder: (_, i) {
        final m = moments[i], e = m.entry;
        return FocusTile(
          onTap: () => _open(context, m),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Image.asset(
                  'assets/dusk.webp',
                  fit: BoxFit.cover,
                  alignment: Alignment(.3 + (i % 3) * .25, 0),
                ),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topRight,
                      end: Alignment.bottomLeft,
                      colors: [
                        Color(0x550e0e16),
                        Color(0xee0e0e16),
                        Color(0xff14131c),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 10, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.play_circle_fill_rounded,
                            color: AppColors.primary,
                          ),
                          const SizedBox(width: 7),
                          Text(
                            m.time,
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.bold,
                              color: AppColors.primary,
                            ),
                          ),
                          const Spacer(),
                          PopupMenuButton<bool>(
                            tooltip: '管理瞬间',
                            onSelected: (v) => _edit(context, m, v),
                            itemBuilder:
                                (_) => const [
                                  PopupMenuItem(
                                    value: false,
                                    child: Text('编辑短评'),
                                  ),
                                  PopupMenuItem(
                                    value: true,
                                    child: Text('删除瞬间'),
                                  ),
                                ],
                          ),
                        ],
                      ),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            m.note.isEmpty ? e.title : '“${m.note}”',
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 18,
                            ),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      Text(
                        [
                          if (m.note.isNotEmpty) e.title,
                          e.episodeTitle,
                          e.sourceName,
                        ].where((s) => s.isNotEmpty).join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (e.durationMs > 0)
                        LinearProgressIndicator(
                          value: e.progress,
                          backgroundColor: Colors.white24,
                          minHeight: 3,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
