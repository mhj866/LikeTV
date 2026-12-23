import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/app_controller.dart';
import '../theme/app_theme.dart';
import 'discover_screen.dart';
import 'iptv_screen.dart';
import 'library_screen.dart';
import 'settings_screen.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.controller});
  final AppController controller;
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int index = 0;
  String query = '';
  final discover = GlobalKey<DiscoverScreenState>();
  static const tabs = [
    ('首页', Icons.home_rounded),
    ('直播', Icons.live_tv_rounded),
    ('收藏', Icons.bookmarks_rounded),
    ('源管理', Icons.tune_rounded),
  ];
  void go(int i) {
    if (i == 0 && index == 0) {
      query = '';
      discover.currentState?.search('');
    }
    setState(() => index = i);
  }

  Future<void> findFilm() async {
    var term = query;
    final result = await showDialog<String>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            insetPadding: const EdgeInsets.all(14),
            scrollable: true,
            title: const Text('搜索影视'),
            content: SizedBox(
              width: 480,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFormField(
                    initialValue: query,
                    autofocus: true,
                    textInputAction: TextInputAction.search,
                    onChanged: (s) => term = s,
                    onFieldSubmitted: (s) => Navigator.pop(ctx, s),
                    decoration: const InputDecoration(
                      hintText: '输入影片名称',
                      prefixIcon: Icon(Icons.search),
                    ),
                  ),
                  ListenableBuilder(
                    listenable: widget.controller,
                    builder: (_, __) {
                      final recent = widget.controller.searchHistory;
                      if (recent.isEmpty) return const SizedBox.shrink();
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Text('最近搜索'),
                              const Spacer(),
                              TextButton(
                                onPressed: widget.controller.clearSearchHistory,
                                child: const Text('清空'),
                              ),
                            ],
                          ),
                          Wrap(
                            spacing: 8,
                            children: [
                              for (final s in recent)
                                ActionChip(
                                  label: Text(
                                    s,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  onPressed: () => Navigator.pop(ctx, s),
                                ),
                            ],
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, term),
                child: const Text('搜索'),
              ),
            ],
          ),
    );
    if (result == null || !mounted) return;
    setState(() {
      index = 0;
      query = result.trim();
    });
    discover.currentState?.search(query);
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 760 || AppTheme.television;
    final pages = [
      DiscoverScreen(
        key: discover,
        controller: widget.controller,
        onGoToSettings: () => go(3),
        onLive: () => go(1),
        onSearch: findFilm,
        onHome: () => go(0),
      ),
      IptvScreen(controller: widget.controller, onGoToSettings: () => go(3)),
      LibraryScreen(controller: widget.controller),
      SettingsScreen(controller: widget.controller),
    ];
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): findFilm,
        if (index != 0 || query.isNotEmpty)
          const SingleActivator(LogicalKeyboardKey.escape): () => go(0),
      },
      child: PopScope(
        canPop: index == 0 && query.isEmpty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) go(0);
        },
        child: Scaffold(
          bottomNavigationBar:
              wide
                  ? null
                  : NavigationBar(
                    height: 66,
                    backgroundColor: AppColors.surface,
                    indicatorColor: AppColors.primary.withValues(alpha: .2),
                    selectedIndex: index,
                    onDestinationSelected: go,
                    destinations: [
                      for (final t in tabs)
                        NavigationDestination(
                          icon: Icon(t.$2),
                          selectedIcon: Icon(t.$2, color: AppColors.primary),
                          label: t.$1,
                        ),
                    ],
                  ),
          body: SafeArea(
            minimum:
                AppTheme.television
                    ? const EdgeInsets.symmetric(horizontal: 26, vertical: 14)
                    : EdgeInsets.zero,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1700),
                child: Column(
                  children: [
                    if (wide || index == 0)
                      Container(
                        height: wide ? 82 : 64,
                        padding: EdgeInsets.symmetric(
                          horizontal: wide ? 28 : 16,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                gradient: AppColors.brandGradient,
                                borderRadius: BorderRadius.circular(11),
                              ),
                              child: const Icon(
                                Icons.play_arrow_rounded,
                                color: AppColors.bg,
                                size: 29,
                              ),
                            ),
                            const SizedBox(width: 9),
                            const Text(
                              'LikeTV',
                              style: TextStyle(
                                fontSize: 22,
                                letterSpacing: -.8,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            if (wide) ...[
                              const SizedBox(width: 36),
                              for (var i = 0; i < tabs.length; i++)
                                TextButton(
                                  autofocus: i == 0,
                                  onPressed: () => go(i),
                                  style: TextButton.styleFrom(
                                    foregroundColor:
                                        i == index
                                            ? AppColors.primary
                                            : AppColors.textSecondary,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 18,
                                      vertical: 15,
                                    ),
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        tabs[i].$1,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 16,
                                        ),
                                      ),
                                      const SizedBox(height: 5),
                                      Container(
                                        height: 3,
                                        width: 18,
                                        color:
                                            i == index
                                                ? AppColors.primary
                                                : Colors.transparent,
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: TextButton.icon(
                                  style: TextButton.styleFrom(
                                    backgroundColor: AppColors.surfaceElevated,
                                    foregroundColor: AppColors.textSecondary,
                                    minimumSize: Size(wide ? 232 : 120, 44),
                                  ),
                                  onPressed: findFilm,
                                  icon: const Icon(Icons.search_rounded),
                                  label: Text(
                                    query.isEmpty ? '搜索影视' : query,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    Expanded(
                      child: IndexedStack(
                        index: index,
                        children: [
                          for (var i = 0; i < pages.length; i++)
                            ExcludeFocus(
                              excluding: index != i,
                              child: TickerMode(
                                enabled: i == index,
                                child: pages[i],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
