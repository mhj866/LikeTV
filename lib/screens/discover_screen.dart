import '../widgets/movie_ticket.dart';
import 'package:flutter/material.dart';

import '../models/video_item.dart';
import '../models/video_source.dart';
import '../models/watch_history.dart';
import '../services/app_controller.dart';
import '../services/cms_service.dart';
import '../theme/app_theme.dart';
import '../widgets/poster_card.dart';
import 'video_detail_screen.dart';

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({
    super.key,
    required this.controller,
    required this.onGoToSettings,
    required this.onHome,
    required this.onSearch,
    required this.onLive,
  });

  final AppController controller;
  final VoidCallback onGoToSettings, onHome, onSearch, onLive;

  @override
  State<DiscoverScreen> createState() => DiscoverScreenState();
}

class DiscoverScreenState extends State<DiscoverScreen> {
  final ScrollController _scrollCtrl = ScrollController();

  bool _searching = false;
  bool _loadingLatest = false;
  String _activeKeyword = '';
  String? _feedSourceId;
  AggregatedSearchResult? _searchResult;
  List<VideoItem> _latestFeed = [];
  String? _latestError;
  int _searchEpoch = 0;
  int _latestEpoch = 0;

  VideoSource? get _currentFeedSource {
    final enabled = widget.controller.enabledSources;
    if (enabled.isEmpty) return null;
    if (_feedSourceId != null) {
      for (final s in enabled) {
        if (s.id == _feedSourceId) return s;
      }
    }
    return enabled.first;
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _loadLatestIfNeeded();
  }

  void _onControllerChanged() {
    if (mounted) {
      final currentSourceId = _currentFeedSource?.id;
      final sourceChanged = currentSourceId != _feedSourceId;
      setState(() {});
      if (sourceChanged ||
          (!_loadingLatest &&
              widget.controller.enabledSources.isNotEmpty &&
              (_latestFeed.isEmpty && _latestError == null))) {
        _latestFeed = [];
        _loadLatestIfNeeded(force: true);
      }
    }
  }

  Future<void> _loadLatestIfNeeded({bool force = false}) async {
    final feedSource = _currentFeedSource;
    if (feedSource == null) {
      _latestEpoch++;
      setState(() {
        _feedSourceId = null;
        _latestFeed = [];
        _latestError = null;
        _loadingLatest = false;
      });
      return;
    }
    if (_loadingLatest && !force) return;
    final epoch = ++_latestEpoch;
    setState(() {
      _feedSourceId = feedSource.id;
      _loadingLatest = true;
      _latestError = null;
    });
    try {
      final items = await widget.controller.cms.fetchLatest(feedSource);
      if (!mounted || epoch != _latestEpoch) return;
      setState(() {
        _latestFeed = items;
        _loadingLatest = false;
      });
    } catch (e) {
      if (!mounted || epoch != _latestEpoch) return;
      setState(() {
        _latestError = '拉取最新推荐失败：$e';
        _loadingLatest = false;
      });
    }
  }

  Future<void> search(String rawKeyword) async {
    if (_scrollCtrl.hasClients) _scrollCtrl.jumpTo(0);
    final keyword = rawKeyword.trim();
    if (keyword.isEmpty) {
      _searchEpoch++;
      setState(() {
        _activeKeyword = '';
        _searching = false;
        _searchResult = null;
      });
      return;
    }

    if (widget.controller.enabledSources.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请先在“源管理”中添加并启用至少一个点播源')));
      return;
    }

    final epoch = ++_searchEpoch;
    FocusScope.of(context).unfocus();
    await widget.controller.addSearchKeyword(keyword);
    if (!mounted || epoch != _searchEpoch) return;

    setState(() {
      _activeKeyword = keyword;
      _searching = true;
      _searchResult = null;
    });

    final result = await widget.controller.cms.searchAll(
      widget.controller.enabledSources,
      keyword,
      onPartial: (partial) {
        if (mounted && epoch == _searchEpoch) {
          setState(() => _searchResult = partial);
        }
      },
    );
    if (!mounted || epoch != _searchEpoch) return;
    setState(() {
      _searching = false;
      _searchResult = result;
    });
  }

  Future<void> _drawTicket() async {
    final deck = ticketDeck(widget.controller, _latestFeed);
    if (deck.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('片单暂时为空，请刷新最近更新')));
      return;
    }
    final pick = await showDialog<VideoItem>(
      context: context,
      builder: (_) => MovieTicket(deck: deck, controller: widget.controller),
    );
    if (mounted && pick != null) _openDetail([pick]);
  }

  void _openDetail(List<VideoItem> variants) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            (_) => VideoDetailScreen(
              controller: widget.controller,
              variants: variants,
            ),
      ),
    );
  }

  void _resumeFromHistory(WatchHistoryEntry entry) {
    final item = VideoItem(
      vodId: entry.vodId,
      sourceId: entry.sourceId,
      sourceName: entry.sourceName,
      title: entry.title,
      year: entry.year,
      typeName: entry.typeName,
      posterUrl: entry.posterUrl,
    );
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder:
            (_) => VideoDetailScreen(
              controller: widget.controller,
              variants: [item],
              resume: true,
            ),
      ),
    );
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final history = widget.controller.history;
    final last = history.firstOrNull;
    final results = _searchResult?.groups;
    final searching = _activeKeyword.isNotEmpty;
    final compact = MediaQuery.sizeOf(context).width < 700;
    final pad = compact ? 16.0 : 28.0;
    final source = _currentFeedSource;
    final count = searching ? (results?.length ?? 0) : _latestFeed.length;
    return CustomScrollView(
      controller: _scrollCtrl,
      slivers: [
        if (!searching)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(pad, 4, pad, 12),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(22),
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: Image.asset(
                        'assets/dusk.webp',
                        fit: BoxFit.cover,
                        alignment: Alignment(compact ? .34 : .22, 0),
                      ),
                    ),
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin:
                                compact
                                    ? Alignment.bottomCenter
                                    : Alignment.centerLeft,
                            end:
                                compact
                                    ? Alignment.topCenter
                                    : Alignment.centerRight,
                            colors: const [
                              Color(0xf0090912),
                              Color(0x00090912),
                            ],
                            stops: [0, compact ? .85 : .63],
                          ),
                        ),
                      ),
                    ),
                    Container(
                      alignment: Alignment.bottomLeft,
                      constraints: BoxConstraints(
                        minHeight:
                            compact
                                ? 268
                                : MediaQuery.sizeOf(
                                      context,
                                    ).height.clamp(680, 1000) *
                                    .414,
                      ),
                      padding: EdgeInsets.fromLTRB(
                        compact ? 19 : 42,
                        compact ? 64 : 42,
                        compact ? 19 : 42,
                        compact ? 19 : 42,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const SizedBox(
                                width: 24,
                                child: Divider(
                                  color: AppColors.primary,
                                  thickness: 2,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                last == null ? '光 影 放 映 室' : '继 续 观 看',
                                style: const TextStyle(
                                  color: AppColors.primary,
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                  letterSpacing: 2,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 9),
                          FractionallySizedBox(
                            widthFactor: compact ? 1 : .64,
                            child: Text(
                              last?.title ??
                                  (DateTime.now().hour < 18
                                      ? '今天想看什么？'
                                      : '今晚想看什么？'),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: compact ? 28 : 44,
                                height: 1.28,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          if (last != null) ...[
                            const SizedBox(height: 8),
                            Text(
                              [
                                last.episodeTitle,
                                last.durationMs <= 0
                                    ? '已看 ${last.positionMs ~/ 60000} 分钟'
                                    : last.positionMs >= last.durationMs
                                    ? '已看完'
                                    : '还剩 ${((last.durationMs - last.positionMs) / 60000).ceil()} 分钟',
                              ].where((s) => s.isNotEmpty).join('   ·   '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                          if (last != null && last.durationMs > 0)
                            Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: SizedBox(
                                width: 240,
                                child: LinearProgressIndicator(
                                  value: last.progress,
                                  borderRadius: BorderRadius.circular(4),
                                  backgroundColor: Colors.white24,
                                ),
                              ),
                            ),
                          const SizedBox(height: 22),
                          Wrap(
                            spacing: 10,
                            runSpacing: 6,
                            children: [
                              FilledButton.icon(
                                onPressed:
                                    last == null
                                        ? widget.onSearch
                                        : () => _resumeFromHistory(last),
                                icon: Icon(
                                  last == null
                                      ? Icons.search
                                      : Icons.play_arrow_rounded,
                                ),
                                label: Text(last == null ? '找影片' : '继续看'),
                              ),
                              FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: Colors.white.withValues(
                                    alpha: .16,
                                  ),
                                  foregroundColor: Colors.white,
                                ),
                                onPressed: widget.onLive,
                                icon: const Icon(
                                  Icons.live_tv_rounded,
                                  size: 19,
                                ),
                                label: const Text('看直播'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (_latestFeed.isNotEmpty ||
                        widget.controller.favorites.isNotEmpty)
                      Positioned(
                        right: 12,
                        top: 10,
                        child: TextButton.icon(
                          style: TextButton.styleFrom(
                            backgroundColor: Colors.black54,
                            foregroundColor: AppColors.primary,
                          ),
                          onPressed: _drawTicket,
                          icon: const Icon(
                            Icons.confirmation_number_outlined,
                            size: 18,
                          ),
                          label: const Text('抽张放映券'),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        if (!searching && history.length > 1)
          SliverToBoxAdapter(
            child: SizedBox(
              height: 84,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.symmetric(horizontal: pad, vertical: 4),
                itemCount: history.length - 1,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (_, i) {
                  final h = history[i + 1];
                  return Material(
                    borderRadius: BorderRadius.circular(13),
                    color: AppColors.surface,
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => _resumeFromHistory(h),
                      child: SizedBox(
                        width: 205,
                        child: Column(
                          children: [
                            Expanded(
                              child: ListTile(
                                leading: const Icon(
                                  Icons.play_circle_outline,
                                  color: AppColors.primary,
                                ),
                                title: Text(
                                  h.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  h.episodeTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            LinearProgressIndicator(value: h.progress),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(pad, 6, pad, 12),
            child: Row(
              children: [
                if (searching) BackButton(onPressed: widget.onHome),
                Expanded(
                  child: Text(
                    searching ? '“$_activeKeyword” · $count 部' : '最近更新',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: compact ? 19 : 23,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (!searching && source != null) ...[
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: PopupMenuButton<VideoSource>(
                        tooltip: '切换推荐源',
                        initialValue: source,
                        onSelected: (s) {
                          _feedSourceId = s.id;
                          _latestFeed = [];
                          _loadLatestIfNeeded(force: true);
                        },
                        itemBuilder:
                            (_) => [
                              for (final s in widget.controller.enabledSources)
                                PopupMenuItem(value: s, child: Text(s.name)),
                            ],
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  source.name,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ),
                              const Icon(Icons.keyboard_arrow_down_rounded),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '刷新',
                    onPressed: () => _loadLatestIfNeeded(force: true),
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ],
                if (searching && (_searchResult?.failures.isNotEmpty ?? false))
                  IconButton(
                    tooltip: '未响应的源',
                    icon: const Icon(Icons.info_outline),
                    onPressed:
                        () => showDialog<void>(
                          context: context,
                          builder:
                              (_) => AlertDialog(
                                scrollable: true,
                                title: const Text('未响应的源'),
                                content: Text(
                                  _searchResult!.failures
                                      .map((f) => f.sourceName)
                                      .join('、'),
                                ),
                              ),
                        ),
                  ),
              ],
            ),
          ),
        ),
        if (searching ? _searching : _loadingLatest)
          const SliverToBoxAdapter(child: LinearProgressIndicator(minHeight: 2))
        else if (count == 0)
          SliverToBoxAdapter(
            child: Center(
              child: TextButton(
                onPressed:
                    searching
                        ? widget.onSearch
                        : source == null
                        ? widget.onGoToSettings
                        : () => _loadLatestIfNeeded(force: true),
                child: Text(
                  searching
                      ? '没有结果，换个关键词'
                      : source == null
                      ? '添加点播源'
                      : _latestError != null
                      ? '暂时无法加载，点击重试'
                      : '暂无更新，点击刷新',
                ),
              ),
            ),
          ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(pad, 0, pad, 28),
          sliver: _buildPosterSliverGrid(
            context,
            itemCount: count,
            itemBuilder: (_, i) {
              final group = searching ? results![i] : null;
              final v = group?.primary ?? _latestFeed[i];
              return PosterCard(
                title: v.title,
                posterUrl: v.posterUrl,
                remarks: v.remarks,
                badgeText: group == null ? '' : '${group.sourceCount} 个源',
                subtitle: [
                  v.year,
                  v.typeName,
                ].where((s) => s.isNotEmpty).join(' · '),
                onTap: () => _openDetail(group?.variants ?? [v]),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildPosterSliverGrid(
    BuildContext context, {
    required int itemCount,
    required IndexedWidgetBuilder itemBuilder,
  }) {
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.crossAxisExtent;
        final crossAxisCount =
            width < 350 ? 2 : (width / 184).round().clamp(3, 8);
        return SliverGrid(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            mainAxisSpacing: 18,
            crossAxisSpacing: 14,
            mainAxisExtent:
                (width - 14 * (crossAxisCount - 1)) / crossAxisCount * 1.38 +
                62,
          ),
          delegate: SliverChildBuilderDelegate(
            itemBuilder,
            childCount: itemCount,
          ),
        );
      },
    );
  }
}
