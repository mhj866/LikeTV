import '../models/moment.dart';
import '../widgets/focus_tile.dart';

import 'package:flutter/material.dart';

import '../models/video_item.dart';
import '../services/app_controller.dart';
import '../services/vod_playback.dart';
import '../services/stream_probe_service.dart';
import '../theme/app_theme.dart';
import 'player_screen.dart';

class VideoDetailScreen extends StatefulWidget {
  const VideoDetailScreen({
    super.key,
    required this.controller,
    required this.variants,
    this.initialVariantIndex = 0,
    this.resume = false,
    this.moment,
  });

  final AppController controller;
  final List<VideoItem> variants;
  final int initialVariantIndex;
  final bool resume;
  final Moment? moment;

  @override
  State<VideoDetailScreen> createState() => _VideoDetailScreenState();
}

class _VideoDetailScreenState extends State<VideoDetailScreen> {
  final ScrollController _scrollController = ScrollController();

  late List<VideoItem> _variants;
  late int _selectedVariantIdx;
  int _selectedLineIdx = 0;
  bool _manual = false;
  bool _explicitChoice = false;
  int _detailEpoch = 0;
  bool _loadingDetail = false;
  bool _probingRank = false;
  bool _probingLines = false;
  bool _pausedForPlayer = false;
  bool _descending = false;
  String? _error;

  final Map<String, StreamProbeResult> _probeResults = {};
  final Map<String, StreamProbeResult> _lineProbeResults = {};

  VideoItem get _current => _variants[_selectedVariantIdx];

  @override
  void initState() {
    super.initState();
    _variants = List<VideoItem>.from(widget.variants);
    for (final v in _variants) {
      _probeResults[v.uniqueKey] = StreamProbeService.estimateFromMetadata(v);
    }
    _selectedVariantIdx = widget.initialVariantIndex.clamp(
      0,
      _variants.length - 1,
    );
    _initLoadAndRank();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  String _lineKey(VideoItem item, int lineIndex) =>
      '${item.uniqueKey}::line_$lineIndex';

  Future<void> _initLoadAndRank() async {
    await _ensureDetailLoaded(_selectedVariantIdx);
    if (!mounted) return;
    _aggregateSources();
    final moment = widget.moment;
    if (moment != null &&
        !_manual &&
        _error == null &&
        ModalRoute.of(context)?.isCurrent == true) {
      final match = moment.locate(_current);
      if (match == null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('原剧集已变更，请手动选择')));
      } else {
        _selectedLineIdx = match.$1;
        await _openPlayer(
          lineIndex: match.$1,
          episodeIndex: match.$2,
          resumeMs: moment.startMs,
          replay: true,
        );
        if (!mounted) return;
      }
    } else if (widget.resume &&
        !_manual &&
        _error == null &&
        ModalRoute.of(context)?.isCurrent == true) {
      await _playCurrent();
      if (!mounted) return;
    }
    await _probeLinesForCurrent();
    if (_variants.length > 1) {
      await _probeAndRankAllVariants();
      await _probeLinesForCurrent();
    }
  }

  void _aggregateSources() {
    widget.controller.cms.discoverAlternates(
      _current,
      widget.controller.enabledSources,
      (found) {
        if (!mounted) return;
        final ids = _variants.map((v) => v.uniqueKey).toSet();
        final extra = found.where((v) => ids.add(v.uniqueKey)).toList();
        if (extra.isNotEmpty) setState(() => _variants.addAll(extra));
      },
    );
  }

  Future<void> _ensureDetailLoaded(int index) async {
    if (!mounted) return;
    final epoch = ++_detailEpoch;
    final target = _variants[index];
    if (_loadingDetail || _error != null) {
      setState(() {
        _loadingDetail = false;
        _error = null;
      });
    }
    if (target.hasPlayableLines && target.description.isNotEmpty) return;

    final source = widget.controller.findSourceById(target.sourceId);
    if (source == null) return;

    setState(() {
      _loadingDetail = true;
      _error = null;
    });
    try {
      final detailed = await widget.controller.cms.fetchDetail(source, target);
      if (!mounted || epoch != _detailEpoch) return;
      final slot = _variants.indexWhere((v) => v.uniqueKey == target.uniqueKey);
      if (slot < 0) return;
      setState(() {
        _variants[slot] = detailed;
        _probeResults[detailed.uniqueKey] =
            _probeResults[detailed.uniqueKey]?.probed == true
                ? _probeResults[detailed.uniqueKey]!
                : StreamProbeService.estimateFromMetadata(detailed);
        if (_current.uniqueKey == target.uniqueKey &&
            _selectedLineIdx >= detailed.playLines.length) {
          _selectedLineIdx = 0;
        }
        _loadingDetail = false;
      });
    } catch (e) {
      if (!mounted || epoch != _detailEpoch) return;
      setState(() {
        _loadingDetail = false;
        _error = '拉取详情失败：$e';
      });
    }
  }

  String? _firstM3u8UrlOf(VideoItem item) {
    for (final line in item.playLines) {
      for (final ep in line.episodes) {
        if (ep.url.toLowerCase().contains('.m3u8')) return ep.url;
      }
    }
    if (item.playLines.isNotEmpty && item.playLines.first.episodes.isNotEmpty) {
      return item.playLines.first.episodes.first.url;
    }
    return null;
  }

  Future<void> _probeLinesForCurrent() async {
    if (!mounted) return;
    final item = _current;
    if (item.playLines.isEmpty || _pausedForPlayer) return;
    setState(() => _probingLines = true);

    for (var lineIdx = 0; lineIdx < item.playLines.length; lineIdx++) {
      if (!mounted || _pausedForPlayer) break;
      final line = item.playLines[lineIdx];
      if (line.episodes.isEmpty) continue;
      final url = line.episodes.first.url;
      final res = await widget.controller.probe.probeUrl(
        url,
        fallbackItem: item,
      );
      if (!mounted) return;
      _lineProbeResults[_lineKey(item, lineIdx)] = res;
      if (lineIdx == _selectedLineIdx) {
        _probeResults[item.uniqueKey] = res;
      }
    }

    if (!mounted) return;
    setState(() => _probingLines = false);
  }

  Future<void> _probeAndRankAllVariants() async {
    if (!mounted || _probingRank || _variants.isEmpty || _pausedForPlayer) {
      return;
    }
    setState(() => _probingRank = true);

    // 分批温和探测（每批最多 2 个源），若用户已进入播放页则立即暂停，避免与首帧切片抢带宽
    const batchSize = 2;
    for (var start = 0; start < _variants.length; start += batchSize) {
      if (!mounted || _pausedForPlayer) break;
      final end = (start + batchSize).clamp(0, _variants.length);
      final indices = List<int>.generate(end - start, (k) => start + k);
      await Future.wait(
        indices.map((i) async {
          if (!mounted || _pausedForPlayer) return;
          var item = _variants[i];
          if (!item.hasPlayableLines) {
            final src = widget.controller.findSourceById(item.sourceId);
            if (src != null) {
              try {
                item = await widget.controller.cms.fetchDetail(src, item);
                _variants[i] = item;
              } catch (_) {}
            }
          }
          if (!mounted || _pausedForPlayer) return;
          final url = _firstM3u8UrlOf(item);
          if (url != null) {
            final res = await widget.controller.probe.probeUrl(
              url,
              fallbackItem: item,
            );
            _probeResults[item.uniqueKey] = res;
            if (item.playLines.isNotEmpty) {
              _lineProbeResults[_lineKey(item, 0)] = res;
            }
          } else {
            _probeResults[item
                .uniqueKey] = StreamProbeService.estimateFromMetadata(item);
          }
        }),
      );
    }

    if (!mounted) return;
    setState(() {
      if (!_pausedForPlayer) {
        final currentKey = _current.uniqueKey;
        _variants.sort((a, b) {
          final probe = widget.controller.probe;
          final order = probe
              .penalty(a.sourceId)
              .compareTo(probe.penalty(b.sourceId));
          if (order != 0) return order;
          final probeA =
              _probeResults[a.uniqueKey] ??
              StreamProbeService.estimateFromMetadata(a);
          final probeB =
              _probeResults[b.uniqueKey] ??
              StreamProbeService.estimateFromMetadata(b);
          return StreamProbeService.compareRankedVariants(a, probeA, b, probeB);
        });
        if (!_manual &&
            widget.initialVariantIndex == 0 &&
            widget.controller.historyFor(
                  _variants.firstWhere((v) => v.uniqueKey == currentKey),
                ) ==
                null) {
          _selectedVariantIdx = 0;
        } else {
          final foundIdx = _variants.indexWhere(
            (v) => v.uniqueKey == currentKey,
          );
          _selectedVariantIdx = foundIdx >= 0 ? foundIdx : 0;
        }
        if (_current.uniqueKey != currentKey) _selectedLineIdx = 0;
      }
      _probingRank = false;
    });
  }

  Future<void> _openPlayer({
    required int lineIndex,
    required int episodeIndex,
    int resumeMs = 0,
    bool replay = false,
  }) async {
    _manual = true;
    _pausedForPlayer = true;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            (_) => PlayerScreen.vod(
              controller: widget.controller,
              item: _current,
              manualChoice: _explicitChoice,
              variants: _variants,
              probeResults: Map<String, StreamProbeResult>.from(_probeResults),
              lineIndex: lineIndex,
              episodeIndex: episodeIndex,
              initialPositionMs: resumeMs,
              replay: replay,
            ),
      ),
    );
    _pausedForPlayer = false;
    if (!mounted) return;
    setState(() {});
    final line =
        (_current.playLines.isNotEmpty &&
                _selectedLineIdx < _current.playLines.length)
            ? _current.playLines[_selectedLineIdx]
            : null;
    if (line != null && line.episodes.isNotEmpty) {
      final cached = widget.controller.probe.getCached(line.episodes.first.url);
      if (cached != null) {
        setState(() {
          _lineProbeResults[_lineKey(_current, _selectedLineIdx)] = cached;
          _probeResults[_current.uniqueKey] = cached;
        });
      }
    }
  }

  String _formatQualityBadge(StreamProbeResult? probe) {
    if (probe == null) return '检测中...';
    final parts = <String>[probe.qualityLabel];
    if (probe.resolutionText.isNotEmpty) {
      parts.add(probe.resolutionText);
    } else if (probe.bitrateKbps > 0) {
      parts.add('${(probe.bitrateKbps / 1000).toStringAsFixed(1)}Mbps');
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final history = widget.controller.historyFor(_current);
    final isFav = widget.controller.isFavorite(_current.uniqueKey);
    final playLines = _current.playLines;
    final activeLine =
        (playLines.isNotEmpty && _selectedLineIdx < playLines.length)
            ? playLines[_selectedLineIdx]
            : null;
    final activeLineProbe =
        _lineProbeResults[_lineKey(_current, _selectedLineIdx)] ??
        _probeResults[_current.uniqueKey];

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: RefreshIndicator(
        color: AppColors.primary,
        onRefresh: () async {
          await _ensureDetailLoaded(_selectedVariantIdx);
          await _probeAndRankAllVariants();
          await _probeLinesForCurrent();
        },
        child: Scrollbar(
          controller: _scrollController,
          thumbVisibility: true,
          child: CustomScrollView(
            controller: _scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(child: _header(isFav, activeLine)),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 36),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    if (_variants.length > 1)
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: Text(
                          '切换源 · ${_current.sourceName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        children: [
                          TextButton(
                            onPressed:
                                _probingRank
                                    ? null
                                    : () async {
                                      await _probeAndRankAllVariants();
                                      await _probeLinesForCurrent();
                                    },
                            child: Text(_probingRank ? '检测中' : '重新测速'),
                          ),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (var i = 0; i < _variants.length; i++)
                                _buildSourceCard(i),
                            ],
                          ),
                          const SizedBox(height: 12),
                        ],
                      ),
                    if (_current.description.isNotEmpty)
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('剧情简介'),
                        children: [Text(_current.description)],
                      ),
                    const SizedBox(height: 12),
                    if (_loadingDetail)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 32),
                        child: Center(
                          child: CircularProgressIndicator(
                            color: AppColors.primary,
                          ),
                        ),
                      )
                    else if (_error != null)
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: AppColors.danger.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: AppColors.danger.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Text(
                          _error!,
                          style: const TextStyle(color: AppColors.textPrimary),
                        ),
                      )
                    else if (playLines.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 28),
                        child: Center(
                          child: Text(
                            '当前源暂无可播放剧集，请尝试切换其他源',
                            style: TextStyle(color: AppColors.textSecondary),
                          ),
                        ),
                      )
                    else ...[
                      if (playLines.length > 1) ...[
                        const SectionHeader(title: '播放线路'),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (var i = 0; i < playLines.length; i++)
                              ChoiceChip(
                                label: Text(
                                  _formatLineChipLabel(i, playLines[i].name),
                                ),
                                selected: i == _selectedLineIdx,
                                onSelected: (_) {
                                  setState(() {
                                    _manual = true;
                                    _explicitChoice = true;
                                    _selectedLineIdx = i;
                                  });
                                  if (!_lineProbeResults.containsKey(
                                    _lineKey(_current, i),
                                  )) {
                                    _probeLinesForCurrent();
                                  }
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: 22),
                      ],
                      SectionHeader(
                        title: '选集（共 ${activeLine!.episodes.length} 集）',
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_probingLines)
                              const Padding(
                                padding: EdgeInsets.only(right: 10),
                                child: SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: AppColors.primary,
                                  ),
                                ),
                              )
                            else if (activeLineProbe != null &&
                                MediaQuery.sizeOf(context).width > 800) ...[
                              GlassPill(
                                label: _formatQualityBadge(activeLineProbe),
                                icon: Icons.hd_outlined,
                                color: AppColors.primary,
                              ),
                              const SizedBox(width: 6),
                              GlassPill(
                                label:
                                    activeLineProbe.hasSuspectedAds
                                        ? '疑似含广告'
                                        : '无广告',
                                icon:
                                    activeLineProbe.hasSuspectedAds
                                        ? Icons.warning_amber_rounded
                                        : Icons.verified_outlined,
                                color:
                                    activeLineProbe.hasSuspectedAds
                                        ? AppColors.warning
                                        : AppColors.primary,
                              ),
                              const SizedBox(width: 8),
                            ],
                            OutlinedButton.icon(
                              onPressed:
                                  () => setState(
                                    () => _descending = !_descending,
                                  ),
                              icon: Icon(
                                _descending
                                    ? Icons.arrow_downward_rounded
                                    : Icons.arrow_upward_rounded,
                                size: 15,
                              ),
                              label: Text(_descending ? '倒序' : '正序'),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          for (final epIdx in _episodeIndices(
                            activeLine.episodes.length,
                          ))
                            _EpisodeTile(
                              title: activeLine.episodes[epIdx].title,
                              qualityTag:
                                  activeLineProbe != null &&
                                          activeLineProbe.qualityLabel != '默认'
                                      ? activeLineProbe.qualityLabel
                                      : '',
                              isWatched:
                                  history != null &&
                                  history.lineIndex == _selectedLineIdx &&
                                  history.episodeIndex == epIdx,
                              onTap:
                                  () => _openPlayer(
                                    lineIndex: _selectedLineIdx,
                                    episodeIndex: epIdx,
                                  ),
                            ),
                        ],
                      ),
                    ],
                  ]),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _playCurrent() async {
    final history = widget.controller.historyFor(_current);
    final lines = _current.playLines;
    if (lines.isEmpty || _selectedLineIdx >= lines.length) return;
    final line =
        history != null &&
                !_manual &&
                history.key == _current.uniqueKey &&
                history.lineIndex >= 0 &&
                history.lineIndex < lines.length
            ? history.lineIndex
            : _selectedLineIdx;
    if (history != null) {
      final match = locateEpisode(
        VideoEpisode(title: history.episodeTitle, url: history.playUrl),
        lines,
        line,
        onlyPreferred: _explicitChoice,
      );
      if (match == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('未找到 ${history.episodeTitle}，请手动选集或换源')),
        );
        return;
      }
      _selectedLineIdx = match.$1;
      await _openPlayer(
        lineIndex: match.$1,
        episodeIndex: match.$2,
        resumeMs: history.positionMs,
      );
    } else if (lines[_selectedLineIdx].episodes.isNotEmpty) {
      await _openPlayer(lineIndex: _selectedLineIdx, episodeIndex: 0);
    }
  }

  Widget _header(bool isFav, VideoPlayLine? line) {
    final small = MediaQuery.sizeOf(context).width < 550;
    final history = widget.controller.historyFor(_current);
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xff402a2c), AppColors.bg],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 18),
          child: Column(
            children: [
              Row(
                children: [
                  const BackButton(),
                  const Spacer(),
                  IconButton(
                    tooltip: isFav ? '取消收藏' : '收藏',
                    onPressed: () async {
                      await widget.controller.toggleFavorite(_current);
                      if (mounted) setState(() {});
                    },
                    icon: Icon(
                      isFav ? Icons.bookmark : Icons.bookmark_outline,
                      color: AppColors.primary,
                    ),
                  ),
                ],
              ),
              Row(
                children: [
                  if (_current.posterUrl.isNotEmpty) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(13),
                      child: Image.network(
                        _current.posterUrl,
                        width: small ? 88 : 148,
                        height: small ? 141 : 208,
                        fit: BoxFit.cover,
                        errorBuilder:
                            (_, __, ___) => const Icon(Icons.movie_outlined),
                      ),
                    ),
                    const SizedBox(width: 16),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _current.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: small ? 22 : 34,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          [
                            _current.year,
                            _current.area,
                            _current.typeName,
                            _current.remarks,
                          ].where((v) => v.isNotEmpty).join('   ·   '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                          ),
                        ),
                        if (_current.actor.isNotEmpty)
                          Text(
                            _current.actor,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: AppColors.textMuted),
                          ),
                        const SizedBox(height: 14),
                        if (line != null && line.episodes.isNotEmpty)
                          FilledButton.icon(
                            autofocus: AppTheme.television,
                            onPressed: _playCurrent,
                            icon: const Icon(Icons.play_arrow_rounded),
                            label: Text(
                              history == null
                                  ? '立即播放'
                                  : '续播 ${history.episodeTitle}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatLineChipLabel(int lineIdx, String lineName) {
    final probe = _lineProbeResults[_lineKey(_current, lineIdx)];
    if (probe == null || probe.qualityLabel == '默认') return lineName;
    return '$lineName · ${probe.qualityLabel}';
  }

  Widget _buildSourceCard(int index) {
    final v = _variants[index];
    final probe =
        _probeResults[v.uniqueKey] ??
        StreamProbeService.estimateFromMetadata(v);
    final selected = index == _selectedVariantIdx;
    final adColor =
        probe.hasSuspectedAds ? AppColors.warning : AppColors.primary;

    return FocusTile(
      onTap: () async {
        setState(() {
          _manual = true;
          _explicitChoice = true;
          _selectedVariantIdx = index;
          _selectedLineIdx = 0;
        });
        await _ensureDetailLoaded(index);
        if (!mounted) return;
        _aggregateSources();
        await _probeLinesForCurrent();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color:
              selected
                  ? AppColors.primary.withValues(alpha: 0.14)
                  : AppColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? AppColors.primary : AppColors.border,
            width: selected ? 1.4 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color:
                    index == 0
                        ? AppColors.primary.withValues(alpha: 0.2)
                        : Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '#${index + 1}',
                style: TextStyle(
                  color:
                      index == 0 ? AppColors.primary : AppColors.textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              probe.hasSuspectedAds
                  ? Icons.warning_amber_rounded
                  : Icons.verified_outlined,
              size: 15,
              color: adColor,
            ),
            const SizedBox(width: 6),
            Text(
              v.sourceName,
              style: TextStyle(
                color:
                    selected ? AppColors.textPrimary : AppColors.textSecondary,
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              probe.qualityLabel,
              style: const TextStyle(
                color: AppColors.primary,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (probe.probed && probe.latencyMs < 9000) ...[
              const SizedBox(width: 6),
              Text(
                '${probe.latencyMs}ms',
                style: const TextStyle(
                  color: AppColors.textMuted,
                  fontSize: 11,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  List<int> _episodeIndices(int length) {
    final list = List<int>.generate(length, (i) => i);
    return _descending ? list.reversed.toList() : list;
  }
}

class _EpisodeTile extends StatelessWidget {
  const _EpisodeTile({
    required this.title,
    required this.qualityTag,
    required this.isWatched,
    required this.onTap,
  });

  final String title;
  final String qualityTag;
  final bool isWatched;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: [title, qualityTag].join(' '),
    child: FocusTile(
      onTap: onTap,
      child: Container(
        width: 108,
        height: 50,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: isWatched ? AppColors.primary : AppColors.surfaceElevated,
          borderRadius: BorderRadius.circular(13),
        ),
        child: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: isWatched ? AppColors.bg : Colors.white),
        ),
      ),
    ),
  );
}
