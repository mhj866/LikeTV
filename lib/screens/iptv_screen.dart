import 'package:flutter/foundation.dart' show listEquals;
import '../widgets/focus_tile.dart';
import 'package:flutter/material.dart';

import '../models/iptv_channel.dart';
import '../services/app_controller.dart';
import '../services/live_playback.dart';
import '../theme/app_theme.dart';
import 'player_screen.dart';

class IptvScreen extends StatefulWidget {
  const IptvScreen({
    super.key,
    required this.controller,
    required this.onGoToSettings,
  });

  final AppController controller;
  final VoidCallback onGoToSettings;

  @override
  State<IptvScreen> createState() => _IptvScreenState();
}

class _IptvScreenState extends State<IptvScreen> {
  late final Set<String> _stars = widget.controller.storage.starredChannels;
  bool _onlyStars = false;
  bool _onlyRecent = false;
  final _search = TextEditingController();

  Future<void> _toggleStar(String key) async {
    setState(() {
      if (!_stars.remove(key)) _stars.add(key);
    });
    if (!await widget.controller.storage.saveStarredChannels(_stars) &&
        mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('未能保存星标，请重试')));
    }
  }

  String? _selectedSubId;
  String? _loadedUrl;
  late List<IptvSubscription> _observed;
  List<IptvSubscription> get _subs =>
      widget.controller.iptvSubscriptions.where((s) => s.isEnabled).toList();
  String _selectedGroup = '全部';
  String _filterQuery = '';
  bool _loading = false;
  String? _error;
  int _request = 0;
  List<MergedLiveChannel> _mergedChannels = [];

  @override
  void initState() {
    super.initState();
    _observed = _subs;
    widget.controller.addListener(_onControllerChanged);
    _initSelection();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final subs = _subs;
    if (listEquals(subs, _observed)) {
      setState(() {});
      return;
    }
    _observed = subs;
    if (subs.isEmpty) {
      setState(() {
        ++_request;
        _loading = false;
        _error = null;
        _loadedUrl = null;
        _selectedSubId = null;
        _mergedChannels = [];
      });
    } else if (_selectedSubId == null ||
        !subs.any((s) => s.id == _selectedSubId)) {
      _initSelection();
    } else {
      final current = subs.firstWhere((s) => s.id == _selectedSubId);
      if (current.url != _loadedUrl) {
        _loadSubscription(current);
      } else {
        setState(() {});
      }
    }
  }

  void _initSelection() {
    final subs = _subs;
    if (subs.isEmpty) return;
    _loadSubscription(subs.first);
  }

  Future<void> _loadSubscription(IptvSubscription sub) async {
    final request = ++_request;
    setState(() {
      if (_selectedSubId != sub.id || _loadedUrl != sub.url) {
        _loadedUrl = sub.url;
        _mergedChannels = [];
        _filterQuery = '';
        _search.clear();
        _onlyStars = false;
        _onlyRecent = false;
      }
      _selectedSubId = sub.id;
      _selectedGroup = '全部';
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.controller.m3u.fetchSubscription(
        sub,
        localContentLoader: widget.controller.storage.loadLocalIptvContent,
      );
      if (!mounted || request != _request || sub.id != _selectedSubId) return;
      setState(() {
        _mergedChannels = mergeLiveChannels(list);
        _loading = false;
      });
    } catch (e) {
      if (!mounted || request != _request || sub.id != _selectedSubId) return;
      setState(() {
        _error = '加载直播源失败：$e';
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final subs = _subs;
    final recents = widget.controller.recentChannels;
    final hasRecents = _mergedChannels.any(
      (c) => recents.contains(c.identity),
    );
    final groups =
        <String>{'全部', ..._mergedChannels.map((c) => c.group)}.toList();

    List<MergedLiveChannel> filtered;
    if (_onlyRecent) {
      final byId = {for (final c in _mergedChannels) c.identity: c};
      filtered = [
        for (final key in recents)
          if (byId[key] != null) byId[key]!,
      ];
    } else {
      filtered =
          _mergedChannels.where((c) {
            final groupMatch =
                _onlyStars
                    ? _stars.contains(c.identity)
                    : _selectedGroup == '全部' || c.group == _selectedGroup;
            return groupMatch;
          }).toList();
    }

    if (_filterQuery.isNotEmpty) {
      final q = _filterQuery.toLowerCase().replaceAll('-', '');
      filtered =
          filtered
              .where(
                (c) =>
                    c.displayName.toLowerCase().replaceAll('-', '').contains(q) ||
                    c.group.toLowerCase().contains(q),
              )
              .toList();
    }

    final compact = MediaQuery.sizeOf(context).width < 700;
    final sub = subs.where((s) => s.id == _selectedSubId).firstOrNull;
    final pad = compact ? 16.0 : 28.0;

    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(pad, 12, pad, 14),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text(
                      '电视直播',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (_mergedChannels.isNotEmpty) ...[
                      const SizedBox(width: 10),
                      Text(
                        '${_mergedChannels.length} 台',
                        style: const TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 13,
                        ),
                      ),
                    ],
                    const SizedBox(width: 14),
                    if (sub != null) ...[
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: PopupMenuButton<IptvSubscription>(
                            tooltip: '切换直播源',
                            initialValue: sub,
                            onSelected: _loadSubscription,
                            itemBuilder:
                                (_) => [
                                  for (final s in subs)
                                    PopupMenuItem(
                                      value: s,
                                      child: Text(s.name),
                                    ),
                                ],
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      sub.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: AppColors.textSecondary,
                                      ),
                                    ),
                                  ),
                                  const Icon(Icons.expand_more),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '刷新频道',
                        onPressed: () => _loadSubscription(sub),
                        icon: const Icon(Icons.refresh),
                      ),
                    ],
                  ],
                ),
                if (sub != null) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: _search,
                    onChanged: (s) => setState(() => _filterQuery = s.trim()),
                    decoration: InputDecoration(
                      suffixIcon:
                          _filterQuery.isEmpty
                              ? null
                              : IconButton(
                                tooltip: '清除搜索',
                                onPressed: () {
                                  _search.clear();
                                  setState(() => _filterQuery = '');
                                },
                                icon: const Icon(Icons.close),
                              ),
                      prefixIcon: const Icon(Icons.search),
                      hintText: '搜索频道名称、分组或台号',
                    ),
                  ),
                  const SizedBox(height: 12),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        ChoiceChip(
                          avatar: const Icon(
                            Icons.star_rounded,
                            color: AppColors.primary,
                            size: 18,
                          ),
                          showCheckmark: false,
                          label: const Text('星标'),
                          selected: _onlyStars,
                          onSelected:
                              (v) => setState(() {
                                _onlyStars = v;
                                _onlyRecent = false;
                                _selectedGroup = '全部';
                              }),
                        ),
                        const SizedBox(width: 8),
                        if (hasRecents) ...[
                          ChoiceChip(
                            avatar: const Icon(
                              Icons.history_rounded,
                              color: AppColors.primary,
                              size: 17,
                            ),
                            showCheckmark: false,
                            label: const Text('常看'),
                            selected: _onlyRecent,
                            onSelected:
                                (v) => setState(() {
                                  _onlyRecent = v;
                                  _onlyStars = false;
                                  _selectedGroup = '全部';
                                }),
                          ),
                          const SizedBox(width: 8),
                        ],
                        for (final g in groups)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              showCheckmark: false,
                              label: Text(g),
                              selected:
                                  !_onlyStars &&
                                  !_onlyRecent &&
                                  _selectedGroup == g,
                              onSelected:
                                  (_) => setState(() {
                                    _onlyStars = false;
                                    _onlyRecent = false;
                                    _selectedGroup = g;
                                  }),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: LinearProgressIndicator(),
                  )
                else if (sub == null || _error != null)
                  Center(
                    child: TextButton(
                      onPressed: widget.onGoToSettings,
                      child: Text(sub == null ? '添加直播源' : '暂时无法加载，检查直播源'),
                    ),
                  )
                else if (filtered.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Center(
                      child: Text(
                        _onlyStars && _filterQuery.isEmpty
                            ? '点频道右侧的星星，就能在这里找到它'
                            : '没有匹配的频道',
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (!_loading && _error == null)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, 0, pad, 28),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: compact ? 320 : 340,
                mainAxisExtent: 96,
                crossAxisSpacing: 14,
                mainAxisSpacing: 12,
              ),
              itemCount: filtered.length,
              itemBuilder: (_, i) {
                final item = filtered[i];
                final starred = _stars.contains(item.identity);
                const icon = Icon(
                  Icons.live_tv_rounded,
                  color: AppColors.primary,
                  size: 26,
                );
                return FocusTile(
                  onTap: () => _playChannel(item),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      gradient: LinearGradient(
                        colors: [
                          i.isEven
                              ? const Color(0xff262431)
                              : const Color(0xff25212a),
                          AppColors.surface,
                        ],
                      ),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 54,
                          height: 46,
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            color: const Color(0xff464454),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child:
                              item.logoUrl.isEmpty
                                  ? icon
                                  : Image.network(
                                    item.logoUrl,
                                    cacheWidth: 128,
                                    fit: BoxFit.contain,
                                    errorBuilder: (_, __, ___) => icon,
                                  ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 5),
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      item.group,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: AppColors.textMuted,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                  if (item.routeCount > 1) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 1.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppColors.primary.withValues(
                                          alpha: 0.14,
                                        ),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        '${item.routeCount} 线',
                                        style: const TextStyle(
                                          color: AppColors.primary,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: starred ? '取消星标' : '添加星标',
                          onPressed: () => _toggleStar(item.identity),
                          icon: Icon(
                            starred
                                ? Icons.star_rounded
                                : Icons.star_outline_rounded,
                            color:
                                starred
                                    ? AppColors.primary
                                    : AppColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  void _playChannel(MergedLiveChannel target) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            (_) => PlayerScreen.live(
              controller: widget.controller,
              title: target.displayName,
              channel: target.primary,
              routes: target.routes,
              channelCatalog: _mergedChannels,
            ),
      ),
    );
  }
}
