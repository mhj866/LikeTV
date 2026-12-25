import 'dart:async';

import '../models/moment.dart';
import '../models/watch_history.dart';
import '../widgets/focus_tile.dart';
import '../widgets/poster_card.dart';

import 'package:flutter/material.dart';

import '../models/video_item.dart';
import '../services/app_controller.dart';
import '../services/cms_service.dart';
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
    this.onSearchCreator,
  });

  final AppController controller;
  final List<VideoItem> variants;
  final int initialVariantIndex;
  final bool resume;
  final Moment? moment;
  final ValueChanged<String>? onSearchCreator;

  @override
  State<VideoDetailScreen> createState() => _VideoDetailScreenState();
}

class _VideoDetailScreenState extends State<VideoDetailScreen> {
  static const int _chunkSize = 30;

  final ScrollController _scrollController = ScrollController();
  final TextEditingController _epFilterCtrl = TextEditingController();

  late List<VideoItem> _variants;
  late int _selectedVariantIdx;
  int _selectedLineIdx = 0;
  int _selectedChunkIdx = 0;
  bool _chunkInitializedForHistory = false;
  String _episodeQuery = '';
  String? _rescuedBanner;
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
    _epFilterCtrl.dispose();
    super.dispose();
  }

  String _lineKey(VideoItem item, int lineIndex) =>
      '${item.uniqueKey}::line_$lineIndex';

  void _syncChunkToWatchedEpisode() {
    if (_chunkInitializedForHistory) return;
    final history = widget.controller.historyFor(_current);
    final lines = _current.playLines;
    if (history == null || lines.isEmpty || _selectedLineIdx >= lines.length) {
      return;
    }
    final activeLine = lines[_selectedLineIdx];
    if (activeLine.episodes.length <= _chunkSize) return;
    final matchedIdx = matchingEpisode(
      VideoEpisode(title: history.episodeTitle, url: history.playUrl),
      activeLine.episodes,
      singleton: activeLine.episodes.length == 1,
    );
    final epIdx =
        matchedIdx >= 0
            ? matchedIdx
            : history.episodeIndex.clamp(0, activeLine.episodes.length - 1);
    _chunkInitializedForHistory = true;
    final ordered = _episodeIndices(activeLine.episodes.length);
    final posInOrder = ordered.indexOf(epIdx);
    if (posInOrder >= 0) {
      _selectedChunkIdx = posInOrder ~/ _chunkSize;
    }
  }

  Future<void> _initLoadAndRank() async {
    await _ensureDetailLoaded(_selectedVariantIdx);
    if (!mounted) return;

    final alternateFuture = _aggregateSources();

    // 死链跨源自动救援：原收藏/历史源已失效、被删或无有效剧集时，自动用跨源同名片源无缝接管
    if (!_current.hasPlayableLines || _error != null) {
      await _attemptDeadSourceRescue(alternateFuture);
      if (!mounted) return;
    }

    _syncChunkToWatchedEpisode();
    unawaited(widget.controller.markFavoriteSeen(_current));

    final moment = widget.moment;
    if (moment != null &&
        !_manual &&
        _error == null &&
        ModalRoute.of(context)?.isCurrent == true) {
      final match = _locateMomentAcrossSources(moment, _current);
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

  (int, int)? _locateMomentAcrossSources(Moment moment, VideoItem item) {
    final direct = moment.locate(item);
    if (direct != null) return direct;
    if (item.playLines.isEmpty) return null;
    final target = VideoEpisode(
      title: moment.entry.episodeTitle,
      url: moment.entry.playUrl,
    );
    final preferred = moment.entry.lineIndex.clamp(
      0,
      item.playLines.length - 1,
    );
    return locateEpisode(target, item.playLines, preferred);
  }

  Future<void> _attemptDeadSourceRescue(Future<void> alternateFuture) async {
    setState(() {
      _loadingDetail = true;
    });
    try {
      await alternateFuture.timeout(const Duration(seconds: 6));
    } catch (_) {}
    if (!mounted) return;

    // 若 discoverAlternates 因年份/分类差异未命中，回退用标准化标题全源检索兜底
    if (_variants.length <= 1 && widget.controller.enabledSources.isNotEmpty) {
      try {
        final searchRes = await widget.controller.cms.searchAll(
          widget.controller.enabledSources,
          _current.title,
        );
        if (!mounted) return;
        final norm = CmsService.normalizeTitle(_current.title);
        final ids = _variants.map((v) => v.uniqueKey).toSet();
        for (final g in searchRes.groups) {
          if (g.normalizedTitle == norm) {
            for (final v in g.variants) {
              if (ids.add(v.uniqueKey)) _variants.add(v);
            }
          }
        }
      } catch (_) {}
    }

    for (var i = 0; i < _variants.length; i++) {
      if (i == _selectedVariantIdx && _variants[i].hasPlayableLines) {
        setState(() {
          _error = null;
          _loadingDetail = false;
        });
        return;
      }
      if (i == _selectedVariantIdx) continue;
      final candidate = _variants[i];
      final src = widget.controller.findEnabledSourceById(candidate.sourceId);
      if (src == null) continue;
      try {
        final detailed =
            candidate.hasPlayableLines
                ? candidate
                : await widget.controller.cms.fetchDetail(src, candidate);
        if (!mounted) return;
        if (detailed.hasPlayableLines) {
          final previousSource = _current.sourceName;
          setState(() {
            _variants[i] = detailed;
            _probeResults[detailed.uniqueKey] =
                StreamProbeService.estimateFromMetadata(detailed);
            _selectedVariantIdx = i;
            _selectedLineIdx = 0;
            _selectedChunkIdx = 0;
            _error = null;
            _loadingDetail = false;
            _rescuedBanner =
                '原源「$previousSource」暂不可用，已自动无缝切换至「${detailed.sourceName}」';
          });
          return;
        }
      } catch (_) {}
    }

    if (mounted) {
      setState(() => _loadingDetail = false);
    }
  }

  Future<void> _aggregateSources() {
    return widget.controller.cms.discoverAlternates(
      _current,
      widget.controller.enabledSources,
      (found) {
        if (!mounted) return;
        final ids = _variants.map((v) => v.uniqueKey).toSet();
        final extra = found.where((v) => ids.add(v.uniqueKey)).toList();
        if (extra.isNotEmpty) {
          setState(() {
            for (final v in extra) {
              _probeResults[v.uniqueKey] =
                  StreamProbeService.estimateFromMetadata(v);
            }
            _variants.addAll(extra);
          });
        }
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
    if (source == null || !source.isEnabled) {
      setState(() {
        _loadingDetail = false;
        _error = source == null ? '原播放源已移除' : '原播放源「${source.name}」已停用';
      });
      return;
    }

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
            final src = widget.controller.findEnabledSourceById(item.sourceId);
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
            _probeResults[item.uniqueKey] =
                StreamProbeService.estimateFromMetadata(item);
          }
        }),
      );
    }

    if (!mounted) return;
    setState(() {
      if (!_pausedForPlayer) {
        final currentKey = _current.uniqueKey;
        _variants.sort((a, b) {
          final enabledA =
              widget.controller.findEnabledSourceById(a.sourceId) != null
                  ? 0
                  : 1;
          final enabledB =
              widget.controller.findEnabledSourceById(b.sourceId) != null
                  ? 0
                  : 1;
          if (enabledA != enabledB) return enabledA.compareTo(enabledB);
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
        if (_current.uniqueKey != currentKey) {
          _selectedLineIdx = 0;
          _selectedChunkIdx = 0;
        }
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

  static List<String> _parsePeople(String raw) {
    if (raw.trim().isEmpty) return const [];
    final seen = <String>{};
    final out = <String>[];
    for (final token in raw.split(RegExp(r'[,，/、|;；\t]+'))) {
      final name = token.trim();
      if (name.length < 2 || name.length > 24) continue;
      if (RegExp(r'^(未知|暂无|内详|不详|佚名|N/A|-+)$', caseSensitive: false)
          .hasMatch(name)) {
        continue;
      }
      if (seen.add(name)) out.add(name);
    }
    return out.take(10).toList();
  }

  void _openCreatorSheet(String creatorName, {required bool isDirector}) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder:
          (sheetCtx) => _CreatorWorksSheet(
            controller: widget.controller,
            creatorName: creatorName,
            roleLabel: isDirector ? '导演' : '演员',
            currentTitle: _current.title,
            onOpenWork: (variants) {
              Navigator.pop(sheetCtx);
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder:
                      (_) => VideoDetailScreen(
                        controller: widget.controller,
                        variants: variants,
                        onSearchCreator: widget.onSearchCreator,
                      ),
                ),
              );
            },
          ),
    );
  }

  Future<void> _showWorkSkipDialog() async {
    final existing = widget.controller.workSkipFor(_current);
    final globalSettings = widget.controller.settings;
    var intro = (existing?.introSeconds ?? globalSettings.skipIntroSeconds)
        .toDouble()
        .clamp(0.0, 240.0);
    var outro = (existing?.outroSeconds ?? globalSettings.skipOutroSeconds)
        .toDouble()
        .clamp(0.0, 240.0);
    var useCustom = existing != null && !existing.isEmpty;

    await showDialog<void>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder: (ctx, setModalState) {
              return AlertDialog(
                scrollable: true,
                title: Text('《${_current.title}》片头片尾'),
                content: SizedBox(
                  width: 380,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('为本片启用独立跳过时长'),
                        subtitle: Text(
                          useCustom
                              ? '仅对《${_current.title}》生效'
                              : '当前跟随全局设置（片头 ${globalSettings.skipIntroSeconds}s / 片尾 ${globalSettings.skipOutroSeconds}s）',
                        ),
                        value: useCustom,
                        onChanged: (v) => setModalState(() => useCustom = v),
                      ),
                      if (useCustom) ...[
                        const SizedBox(height: 8),
                        Text('跳过片头：${intro.round()} 秒'),
                        Slider(
                          value: intro,
                          min: 0,
                          max: 240,
                          divisions: 48,
                          label: '${intro.round()}s',
                          onChanged: (v) => setModalState(() => intro = v),
                        ),
                        Text('跳过片尾：${outro.round()} 秒'),
                        Slider(
                          value: outro,
                          min: 0,
                          max: 240,
                          divisions: 48,
                          label: '${outro.round()}s',
                          onChanged: (v) => setModalState(() => outro = v),
                        ),
                      ],
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () async {
                      if (!useCustom) {
                        await widget.controller.clearWorkSkip(_current);
                      } else {
                        await widget.controller.setWorkSkip(
                          _current,
                          introSeconds: intro.round(),
                          outroSeconds: outro.round(),
                        );
                      }
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (mounted) setState(() {});
                    },
                    child: const Text('保存'),
                  ),
                ],
              );
            },
          ),
    );
  }

  void _jumpToWatchedEpisode(
    VideoPlayLine activeLine,
    WatchHistoryEntry history,
  ) {
    final matchedIdx = matchingEpisode(
      VideoEpisode(title: history.episodeTitle, url: history.playUrl),
      activeLine.episodes,
      singleton: activeLine.episodes.length == 1,
    );
    final epIdx =
        matchedIdx >= 0
            ? matchedIdx
            : history.episodeIndex.clamp(0, activeLine.episodes.length - 1);
    final ordered = _episodeIndices(activeLine.episodes.length);
    final posInOrder = ordered.indexOf(epIdx);
    if (posInOrder >= 0) {
      setState(() {
        _episodeQuery = '';
        _epFilterCtrl.clear();
        _selectedChunkIdx = posInOrder ~/ _chunkSize;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final history = widget.controller.historyFor(_current);
        final isFav = widget.controller.isWorkFavorite(_current);
        final playLines = _current.playLines;
        final activeLine =
            (playLines.isNotEmpty && _selectedLineIdx < playLines.length)
                ? playLines[_selectedLineIdx]
                : null;
        final activeLineProbe =
            _lineProbeResults[_lineKey(_current, _selectedLineIdx)] ??
            _probeResults[_current.uniqueKey];
        final moments = widget.controller.momentsFor(_current);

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
                        if (_rescuedBanner != null)
                          Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: AppColors.primary.withValues(alpha: 0.35),
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.auto_fix_high_rounded,
                                  size: 18,
                                  color: AppColors.primary,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    _rescuedBanner!,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      color: AppColors.textPrimary,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.close, size: 16),
                                  onPressed:
                                      () =>
                                          setState(() => _rescuedBanner = null),
                                ),
                              ],
                            ),
                          ),
                        if (_variants.length > 1)
                          ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            title: Text(
                              '切换源 · ${_current.sourceName}（共 ${_variants.length} 个源）',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            children: [
                              Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton.icon(
                                  onPressed:
                                      _probingRank
                                          ? null
                                          : () async {
                                            await _probeAndRankAllVariants();
                                            await _probeLinesForCurrent();
                                          },
                                  icon: const Icon(Icons.speed, size: 16),
                                  label: Text(_probingRank ? '检测中...' : '重新测速优选'),
                                ),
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
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    _current.description,
                                    style: const TextStyle(
                                      height: 1.65,
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        if (moments.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          SectionHeader(
                            title: '本片留住的瞬间（${moments.length}）',
                            subtitle: '轻点即可重温那句台词与画面，不影响追剧进度',
                          ),
                          const SizedBox(height: 10),
                          SizedBox(
                            height: 106,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: moments.length,
                              separatorBuilder:
                                  (_, __) => const SizedBox(width: 10),
                              itemBuilder: (_, i) {
                                final m = moments[i];
                                return FocusTile(
                                  onTap: () async {
                                    final loc = _locateMomentAcrossSources(
                                      m,
                                      _current,
                                    );
                                    if (loc == null) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        const SnackBar(
                                          content: Text('当前源未匹配到该集，请切换线路或源'),
                                        ),
                                      );
                                      return;
                                    }
                                    await _openPlayer(
                                      lineIndex: loc.$1,
                                      episodeIndex: loc.$2,
                                      resumeMs: m.startMs,
                                      replay: true,
                                    );
                                  },
                                  child: Container(
                                    width: 248,
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(13),
                                      color: AppColors.surface,
                                      border: Border.all(
                                        color: AppColors.primary.withValues(
                                          alpha: 0.25,
                                        ),
                                      ),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            const Icon(
                                              Icons.play_circle_fill_rounded,
                                              size: 16,
                                              color: AppColors.primary,
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              m.time,
                                              style: const TextStyle(
                                                color: AppColors.primary,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 13,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                m.entry.episodeTitle,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                textAlign: TextAlign.right,
                                                style: const TextStyle(
                                                  color: AppColors.textMuted,
                                                  fontSize: 11.5,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const Spacer(),
                                        Text(
                                          m.note.isEmpty
                                              ? '重温这一幕画面'
                                              : '“${m.note}”',
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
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
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _error!,
                                  style: const TextStyle(
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                OutlinedButton.icon(
                                  onPressed:
                                      () => _attemptDeadSourceRescue(
                                        _aggregateSources(),
                                      ),
                                  icon: const Icon(
                                    Icons.travel_explore_rounded,
                                    size: 16,
                                  ),
                                  label: const Text('跨源查找可用片源'),
                                ),
                              ],
                            ),
                          )
                        else if (playLines.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 28),
                            child: Center(
                              child: Column(
                                children: [
                                  const Text(
                                    '当前源暂无可播放剧集，请尝试切换其他源',
                                    style: TextStyle(
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  OutlinedButton.icon(
                                    onPressed:
                                        () => _attemptDeadSourceRescue(
                                          _aggregateSources(),
                                        ),
                                    icon: const Icon(
                                      Icons.swap_horiz_rounded,
                                      size: 16,
                                    ),
                                    label: const Text('自动搜索替代源'),
                                  ),
                                ],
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
                                        _selectedChunkIdx = 0;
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
                          _buildEpisodeSection(
                            context,
                            activeLine: activeLine!,
                            activeLineProbe: activeLineProbe,
                            history: history,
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
      },
    );
  }

  Widget _buildEpisodeSection(
    BuildContext context, {
    required VideoPlayLine activeLine,
    required StreamProbeResult? activeLineProbe,
    required WatchHistoryEntry? history,
  }) {
    final total = activeLine.episodes.length;
    final ordered = _episodeIndices(total);
    final useChunks = total > _chunkSize;
    final chunkCount = (total / _chunkSize).ceil();
    final safeChunk = _selectedChunkIdx.clamp(0, chunkCount - 1);

    int? watchedEpIdx;
    if (history != null) {
      if (history.key == _current.uniqueKey &&
          history.lineIndex == _selectedLineIdx &&
          history.episodeIndex >= 0 &&
          history.episodeIndex < total) {
        watchedEpIdx = history.episodeIndex;
      } else {
        final m = matchingEpisode(
          VideoEpisode(title: history.episodeTitle, url: history.playUrl),
          activeLine.episodes,
          singleton: total == 1,
        );
        if (m >= 0) watchedEpIdx = m;
      }
    }

    List<int> visibleIndices;
    if (_episodeQuery.isNotEmpty) {
      final q = _episodeQuery.toLowerCase();
      visibleIndices =
          ordered
              .where(
                (idx) =>
                    activeLine.episodes[idx].title.toLowerCase().contains(q) ||
                    '${idx + 1}'.contains(q),
              )
              .toList();
    } else if (useChunks) {
      final start = safeChunk * _chunkSize;
      final end = (start + _chunkSize).clamp(0, ordered.length);
      visibleIndices = ordered.sublist(start, end);
    } else {
      visibleIndices = ordered;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: '选集（共 $total 集）',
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
                ),
              if (useChunks && history != null && watchedEpIdx != null) ...[
                TextButton.icon(
                  onPressed: () => _jumpToWatchedEpisode(activeLine, history),
                  icon: const Icon(Icons.my_location_rounded, size: 15),
                  label: const Text('定位在追'),
                ),
                const SizedBox(width: 4),
              ],
              OutlinedButton.icon(
                onPressed:
                    () => setState(() {
                      _descending = !_descending;
                      _selectedChunkIdx = 0;
                    }),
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
        if (!_probingLines && activeLineProbe != null) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              GlassPill(
                label: _formatQualityBadge(activeLineProbe),
                icon: Icons.hd_outlined,
                color: AppColors.primary,
              ),
              GlassPill(
                label:
                    activeLineProbe.hasSuspectedAds ? '疑似含广告（代理将自动净化）' : '纯净无广告',
                icon:
                    activeLineProbe.hasSuspectedAds
                        ? Icons.warning_amber_rounded
                        : Icons.verified_outlined,
                color:
                    activeLineProbe.hasSuspectedAds
                        ? AppColors.warning
                        : AppColors.primary,
              ),
            ],
          ),
        ],
        if (useChunks) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var c = 0; c < chunkCount; c++)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            showCheckmark: false,
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              _formatChunkRangeLabel(ordered, c, total),
                            ),
                            selected:
                                _episodeQuery.isEmpty && safeChunk == c,
                            onSelected: (_) {
                              setState(() {
                                _episodeQuery = '';
                                _epFilterCtrl.clear();
                                _selectedChunkIdx = c;
                              });
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (total >= 40 && MediaQuery.sizeOf(context).width >= 520) ...[
                const SizedBox(width: 10),
                SizedBox(
                  width: 156,
                  height: 36,
                  child: TextField(
                    controller: _epFilterCtrl,
                    onChanged:
                        (s) => setState(() => _episodeQuery = s.trim()),
                    style: const TextStyle(fontSize: 12.5),
                    decoration: InputDecoration(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 0,
                      ),
                      hintText: '搜集数/标题',
                      prefixIcon: const Icon(Icons.search, size: 16),
                      suffixIcon:
                          _episodeQuery.isEmpty
                              ? null
                              : IconButton(
                                padding: EdgeInsets.zero,
                                icon: const Icon(Icons.close, size: 14),
                                onPressed: () {
                                  _epFilterCtrl.clear();
                                  setState(() => _episodeQuery = '');
                                },
                              ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
        const SizedBox(height: 14),
        if (visibleIndices.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text(
              '没有匹配的集数',
              style: TextStyle(color: AppColors.textMuted),
            ),
          )
        else
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final epIdx in visibleIndices)
                _EpisodeTile(
                  title: activeLine.episodes[epIdx].title,
                  qualityTag:
                      activeLineProbe != null &&
                              activeLineProbe.qualityLabel != '默认'
                          ? activeLineProbe.qualityLabel
                          : '',
                  isWatched: watchedEpIdx == epIdx,
                  onTap:
                      () => _openPlayer(
                        lineIndex: _selectedLineIdx,
                        episodeIndex: epIdx,
                      ),
                ),
            ],
          ),
      ],
    );
  }

  String _formatChunkRangeLabel(List<int> ordered, int chunkIdx, int total) {
    final start = chunkIdx * _chunkSize;
    final end = (start + _chunkSize - 1).clamp(0, total - 1);
    final firstNum = ordered[start] + 1;
    final lastNum = ordered[end] + 1;
    return firstNum == lastNum ? '第$firstNum集' : '$firstNum-$lastNum';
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
    final directors = _parsePeople(_current.director);
    final actors = _parsePeople(_current.actor);
    final customSkip = widget.controller.workSkipFor(_current);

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
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const BackButton(),
                  const Spacer(),
                  IconButton(
                    tooltip: '本片片头片尾设置',
                    onPressed: _showWorkSkipDialog,
                    icon: Icon(
                      Icons.timer_outlined,
                      color:
                          customSkip != null && !customSkip.isEmpty
                              ? AppColors.primary
                              : AppColors.textSecondary,
                    ),
                  ),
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
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_current.posterUrl.isNotEmpty) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(13),
                      child: Image.network(
                        _current.posterUrl,
                        width: small ? 88 : 148,
                        height: small ? 132 : 208,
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
                        const SizedBox(height: 4),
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
                        if (directors.isNotEmpty || actors.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final d in directors.take(2))
                                _CreatorChip(
                                  label: '导演 · $d',
                                  onTap:
                                      () => _openCreatorSheet(
                                        d,
                                        isDirector: true,
                                      ),
                                ),
                              for (final a in actors.take(small ? 4 : 6))
                                _CreatorChip(
                                  label: a,
                                  onTap:
                                      () => _openCreatorSheet(
                                        a,
                                        isDirector: false,
                                      ),
                                ),
                            ],
                          ),
                        ],
                        if (customSkip != null && !customSkip.isEmpty) ...[
                          const SizedBox(height: 8),
                          GlassPill(
                            icon: Icons.skip_next_rounded,
                            color: AppColors.primary,
                            label: [
                              if (customSkip.introSeconds != null)
                                '片头 ${customSkip.introSeconds}s',
                              if (customSkip.outroSeconds != null)
                                '片尾 ${customSkip.outroSeconds}s',
                            ].join(' · '),
                          ),
                        ],
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          children: [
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
                            OutlinedButton.icon(
                              onPressed: () async {
                                await widget.controller.toggleFavorite(_current);
                                if (mounted) setState(() {});
                              },
                              icon: Icon(
                                isFav
                                    ? Icons.bookmark_added_rounded
                                    : Icons.bookmark_add_outlined,
                                size: 18,
                                color: AppColors.primary,
                              ),
                              label: Text(isFav ? '已追剧收藏' : '加入追剧'),
                            ),
                          ],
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
          _selectedChunkIdx = 0;
          _rescuedBanner = null;
        });
        await _ensureDetailLoaded(index);
        if (!mounted) return;
        unawaited(_aggregateSources());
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

class _CreatorChip extends StatelessWidget {
  const _CreatorChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.person_search_outlined,
                size: 13,
                color: AppColors.primary,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CreatorWorksSheet extends StatefulWidget {
  const _CreatorWorksSheet({
    required this.controller,
    required this.creatorName,
    required this.roleLabel,
    required this.currentTitle,
    required this.onOpenWork,
  });

  final AppController controller;
  final String creatorName;
  final String roleLabel;
  final String currentTitle;
  final ValueChanged<List<VideoItem>> onOpenWork;

  @override
  State<_CreatorWorksSheet> createState() => _CreatorWorksSheetState();
}

class _CreatorWorksSheetState extends State<_CreatorWorksSheet> {
  bool _loading = true;
  List<AggregatedVideo> _works = const [];

  @override
  void initState() {
    super.initState();
    _searchCreatorWorks();
  }

  Future<void> _searchCreatorWorks() async {
    final sources = widget.controller.enabledSources;
    if (sources.isEmpty) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final res = await widget.controller.cms.searchAll(
      sources,
      widget.creatorName,
      onPartial: (partial) {
        if (mounted) {
          setState(() => _works = partial.groups);
        }
      },
    );
    if (!mounted) return;
    setState(() {
      _works = res.groups;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height * 0.72;
    return SafeArea(
      child: SizedBox(
        height: height,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.movie_filter_rounded,
                    color: AppColors.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${widget.roleLabel}「${widget.creatorName}」相关作品',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  if (!_loading)
                    Text(
                      '${_works.length} 部',
                      style: const TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 13,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              if (_loading) const LinearProgressIndicator(minHeight: 2),
              const SizedBox(height: 10),
              Expanded(
                child:
                    !_loading && _works.isEmpty
                        ? Center(
                          child: Text(
                            '当前源暂未按姓名索引到「${widget.creatorName}」的其他作品',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        )
                        : GridView.builder(
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 165,
                                mainAxisSpacing: 14,
                                crossAxisSpacing: 12,
                                childAspectRatio: 0.56,
                              ),
                          itemCount: _works.length,
                          itemBuilder: (_, i) {
                            final g = _works[i];
                            final v = g.primary;
                            final hist = widget.controller.historyFor(v);
                            final fav = widget.controller.favoriteFor(v);
                            return PosterCard(
                              title: v.title,
                              posterUrl: v.posterUrl,
                              remarks: v.remarks,
                              badgeText:
                                  g.sourceCount > 1
                                      ? '${g.sourceCount} 个源'
                                      : '',
                              subtitle: [
                                v.year,
                                v.typeName,
                              ].where((s) => s.isNotEmpty).join(' · '),
                              progress: hist?.progress,
                              isFavorite: fav != null,
                              hasUpdate: fav?.hasUpdate ?? false,
                              onTap: () => widget.onOpenWork(g.variants),
                            );
                          },
                        ),
              ),
            ],
          ),
        ),
      ),
    );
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
    message: [title, qualityTag].where((s) => s.isNotEmpty).join(' · '),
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
          style: TextStyle(
            color: isWatched ? AppColors.bg : Colors.white,
            fontWeight: isWatched ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    ),
  );
}
