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
  final _search = TextEditingController();
  String _key(IptvChannel c) {
    final id = c.tvgId.trim();
    return '${channelKey(c.name)}|${id == "0" ? "" : id.split("@").first}';
  }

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
  List<IptvChannel> _channels = [];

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
    if (listEquals(subs, _observed)) return;
    _observed = subs;
    if (subs.isEmpty) {
      setState(() {
        ++_request;
        _loading = false;
        _error = null;
        _loadedUrl = null;
        _selectedSubId = null;
        _channels = [];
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
        _channels = [];
        _filterQuery = '';
        _search.clear();
        _onlyStars = false;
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
        _channels = list;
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
    final groups = <String>{'全部', ..._channels.map((c) => c.group)}.toList();
    final filtered =
        _channels.where((c) {
          final groupMatch =
              _onlyStars
                  ? _stars.contains(_key(c))
                  : _selectedGroup == '全部' || c.group == _selectedGroup;
          final queryMatch =
              _filterQuery.isEmpty ||
              c.name
                  .toLowerCase()
                  .replaceAll('-', '')
                  .contains(_filterQuery.toLowerCase().replaceAll('-', ''));
          return groupMatch && queryMatch;
        }).toList();

    final compact = MediaQuery.sizeOf(context).width < 700;
    final sub = subs.where((s) => s.id == _selectedSubId).firstOrNull;
    final pad = compact ? 16.0 : 28.0;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(pad, 12, pad, 14),
          sliver: SliverToBoxAdapter(
            child: Column(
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
                      hintText: '搜索频道名称或台号',
                    ),
                  ),
                  const SizedBox(height: 14),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(
                      spacing: 8,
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
                                _selectedGroup = '全部';
                              }),
                        ),
                        for (final g in groups)
                          ChoiceChip(
                            showCheckmark: false,
                            label: Text(g),
                            selected: !_onlyStars && _selectedGroup == g,
                            onSelected:
                                (_) => setState(() {
                                  _onlyStars = false;
                                  _selectedGroup = g;
                                }),
                          ),
                      ],
                    ),
                  ),
                ],
                if (_loading)
                  const LinearProgressIndicator()
                else if (sub == null || _error != null)
                  TextButton(
                    onPressed: widget.onGoToSettings,
                    child: Text(sub == null ? '添加直播源' : '暂时无法加载，检查直播源'),
                  )
                else if (filtered.isEmpty)
                  Text(
                    _onlyStars && _filterQuery.isEmpty
                        ? '点频道右侧的星星，就能在这里找到它'
                        : '没有匹配的频道',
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
                final ch = filtered[i];
                final key = _key(ch);
                final starred = _stars.contains(key);
                final name = ch.name.replaceFirst(
                  RegExp(r'\s+\d{3,4}P.*$'),
                  '',
                );
                final icon = Icon(
                  Icons.live_tv_rounded,
                  color: AppColors.primary,
                  size: 26,
                );
                return FocusTile(
                  onTap: () => _playChannel(ch),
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
                              ch.logoUrl.isEmpty
                                  ? icon
                                  : Image.network(
                                    ch.logoUrl,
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
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 5),
                              Text(
                                ch.group,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AppColors.textMuted,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: starred ? '取消星标' : '添加星标',
                          onPressed: () => _toggleStar(key),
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

  void _playChannel(IptvChannel ch) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            (_) => PlayerScreen.live(
              controller: widget.controller,
              title: ch.name,
              channel: ch,
              routes:
                  _channels
                      .where((c) => sameChannel(ch, c))
                      .map((c) => c.url)
                      .toList(),
            ),
      ),
    );
  }
}
