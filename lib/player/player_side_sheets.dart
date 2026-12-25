import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/live_playback.dart';
import '../services/stream_probe_service.dart';
import '../theme/app_theme.dart';
import 'player_engine_controller.dart';

/// 播放器通用控制面板与全屏透明抽屉集合：
/// 同时服务于桌面右分栏、手机竖屏下分栏，以及**全屏模式下的免退出侧边/底部毛玻璃抽屉**。
class PlayerSheets {
  static Future<void> showSourcesAndQuality(
    BuildContext context,
    PlayerEngineController engine,
  ) async {
    engine.findAlternateSources();
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: AppColors.surfaceElevated.withValues(alpha: 0.96),
      builder:
          (ctx) => ListenableBuilder(
            listenable: engine,
            builder: (ctx, _) {
              final item = engine.activeItem;
              return SafeArea(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
                  ),
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(18, 4, 18, 20),
                    children: [
                      if (engine.hasMultipleQualities) ...[
                        const Text(
                          '当前源画质档位',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final opt in engine.qualityOptions)
                              ChoiceChip(
                                label: Text(opt.label),
                                selected:
                                    engine.selectedQuality?.url == opt.url,
                                onSelected: (_) {
                                  Navigator.pop(ctx);
                                  engine.switchQualityOption(opt);
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: 18),
                      ],
                      if (item != null && item.playLines.length > 1) ...[
                        const Text(
                          '当前源播放线路',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (var i = 0; i < item.playLines.length; i++)
                              ChoiceChip(
                                label: Text(item.playLines[i].name),
                                selected: i == engine.lineIndex,
                                onSelected: (_) {
                                  Navigator.pop(ctx);
                                  engine.switchLine(i);
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: 18),
                      ],
                      if (engine.isFindingSources)
                        const Padding(
                          padding: EdgeInsets.only(bottom: 10),
                          child: LinearProgressIndicator(minHeight: 2),
                        ),
                      if (item != null && engine.variants.isNotEmpty) ...[
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '《${item.title}》 · 跨源秒切 (${engine.variants.length})',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                            ),
                            TextButton.icon(
                              onPressed:
                                  engine.isFindingSources
                                      ? null
                                      : () => engine.findAlternateSources(
                                        forceRefresh: true,
                                      ),
                              icon: const Icon(Icons.refresh_rounded, size: 16),
                              label: const Text('刷新'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        for (var i = 0; i < engine.variants.length; i++)
                          Builder(
                            builder: (_) {
                              final v = engine.variants[i];
                              final probe =
                                  engine.probeResults[v.uniqueKey] ??
                                  StreamProbeService.estimateFromMetadata(v);
                              final isCurrent =
                                  engine.activeItem?.uniqueKey == v.uniqueKey;
                              return ListTile(
                                dense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                selected: isCurrent,
                                leading: Icon(
                                  probe.hasSuspectedAds
                                      ? Icons.warning_amber_rounded
                                      : Icons.verified_outlined,
                                  color:
                                      probe.hasSuspectedAds
                                          ? AppColors.warning
                                          : AppColors.primary,
                                ),
                                title: Text('#${i + 1} ${v.sourceName}'),
                                subtitle: Text(
                                  [
                                    probe.hasSuspectedAds
                                        ? '疑似插播广告（代理自动净化）'
                                        : '纯净无广告优先',
                                    probe.qualityLabel,
                                    if (probe.probed && probe.latencyMs < 9000)
                                      '${probe.latencyMs}ms',
                                  ].join(' · '),
                                ),
                                trailing:
                                    isCurrent
                                        ? const Icon(
                                          Icons.check_circle_rounded,
                                          size: 18,
                                          color: AppColors.primary,
                                        )
                                        : const Text('切换'),
                                onTap: () {
                                  Navigator.pop(ctx);
                                  if (!isCurrent) {
                                    engine.switchVariantSource(i);
                                  }
                                },
                              );
                            },
                          ),
                      ],
                    ],
                  ),
                ),
              );
            },
          ),
    );
  }

  static Future<void> showEpisodesDrawer(
    BuildContext context,
    PlayerEngineController engine,
  ) async {
    final line = engine.currentLine;
    if (line == null) return;
    var activeChunk = engine.episodeIndex ~/ 30;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: AppColors.surfaceElevated.withValues(alpha: 0.96),
      builder:
          (ctx) => StatefulBuilder(
            builder: (ctx, setModalState) {
              final total = line.episodes.length;
              final useChunks = total > 36;
              final chunkCount = (total / 30).ceil();
              final safeChunk = activeChunk.clamp(0, chunkCount - 1);
              final start = useChunks ? safeChunk * 30 : 0;
              final end =
                  useChunks ? math.min(start + 30, total) : total;

              return SafeArea(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(ctx).height * 0.68,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '快速选集（${line.name} · 共 $total 集）',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (useChunks) ...[
                          const SizedBox(height: 10),
                          SingleChildScrollView(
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
                                        '${c * 30 + 1}-${math.min((c + 1) * 30, total)}',
                                      ),
                                      selected: safeChunk == c,
                                      onSelected:
                                          (_) => setModalState(
                                            () => activeChunk = c,
                                          ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                        Flexible(
                          child: SingleChildScrollView(
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (var i = start; i < end; i++)
                                  ChoiceChip(
                                    label: Text(line.episodes[i].title),
                                    selected: i == engine.episodeIndex,
                                    onSelected: (_) {
                                      Navigator.pop(ctx);
                                      engine.switchEpisode(i);
                                    },
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
    );
  }

  static Future<void> showTracksSheet(
    BuildContext context,
    PlayerEngineController engine,
  ) async {
    final state = engine.player.state;
    String label(String id, String? title, String? lang) =>
        id == 'auto'
            ? '自动'
            : id == 'no'
            ? '关闭'
            : [title, lang].whereType<String>().join(' ').trim().isEmpty
            ? '轨道 $id'
            : [title, lang].whereType<String>().join(' ');
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: AppColors.surfaceElevated.withValues(alpha: 0.96),
      builder:
          (sheet) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                const ListTile(
                  title: Text(
                    '音轨选择',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                for (final t in state.tracks.audio)
                  ListTile(
                    selected: t.id == state.track.audio.id,
                    title: Text(label(t.id, t.title, t.language)),
                    trailing:
                        t.id == state.track.audio.id
                            ? const Icon(Icons.check, color: AppColors.primary)
                            : null,
                    onTap: () {
                      Navigator.pop(sheet);
                      engine.player.setAudioTrack(t);
                    },
                  ),
                const ListTile(
                  title: Text(
                    '字幕轨道',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                for (final t in state.tracks.subtitle)
                  ListTile(
                    selected: t.id == state.track.subtitle.id,
                    title: Text(label(t.id, t.title, t.language)),
                    trailing:
                        t.id == state.track.subtitle.id
                            ? const Icon(Icons.check, color: AppColors.primary)
                            : null,
                    onTap: () {
                      Navigator.pop(sheet);
                      engine.player.setSubtitleTrack(t);
                    },
                  ),
              ],
            ),
          ),
    );
  }

  static Future<void> showSleepTimerSheet(
    BuildContext context,
    PlayerEngineController engine,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: AppColors.surfaceElevated.withValues(alpha: 0.96),
      builder:
          (sheetCtx) => ListenableBuilder(
            listenable: engine,
            builder: (_, __) {
              final sec = engine.sleepRemainingSeconds;
              final subtitle =
                  engine.sleepAfterEpisode
                      ? '当前：播完本集后自动停播'
                      : (sec != null && sec > 0)
                      ? '当前：剩余 ${(sec ~/ 60).toString().padLeft(2, "0")}:${(sec % 60).toString().padLeft(2, "0")}'
                      : '夜晚观影不怕睡着，到点自动为您柔和停播';
              return SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(
                            Icons.bedtime_outlined,
                            color: AppColors.primary,
                          ),
                          SizedBox(width: 8),
                          Text(
                            '暮色睡眠定时',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        style: const TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          ChoiceChip(
                            label: const Text('关闭定时'),
                            selected: !engine.hasActiveSleepTimer,
                            onSelected: (_) {
                              engine.setSleepTimer();
                              Navigator.pop(sheetCtx);
                            },
                          ),
                          if (!engine.isLive)
                            ChoiceChip(
                              label: const Text('播完本集停播'),
                              selected: engine.sleepAfterEpisode,
                              onSelected: (_) {
                                engine.setSleepTimer(afterEpisode: true);
                                Navigator.pop(sheetCtx);
                              },
                            ),
                          for (final m in const [15, 30, 60, 90])
                            ChoiceChip(
                              label: Text('$m 分钟'),
                              selected:
                                  !engine.sleepAfterEpisode &&
                                  sec != null &&
                                  ((sec - m * 60).abs() < 45),
                              onSelected: (_) {
                                engine.setSleepTimer(minutes: m);
                                Navigator.pop(sheetCtx);
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
    );
  }

  static Future<void> showLiveChannelsSheet(
    BuildContext context,
    PlayerEngineController engine,
  ) async {
    final catalog = engine.channelCatalog;
    if (catalog.isEmpty) return;
    var selectedGroup = '全部';
    final groups = <String>{'全部', ...catalog.map((c) => c.group)}.toList();

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: AppColors.surfaceElevated.withValues(alpha: 0.96),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (sheetCtx, setModalState) {
            final filtered =
                selectedGroup == '全部'
                    ? catalog
                    : catalog.where((c) => c.group == selectedGroup).toList();
            return SafeArea(
              child: SizedBox(
                height: MediaQuery.sizeOf(context).height * 0.68,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                      child: Text(
                        '快速换台（${catalog.length} 台）',
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (groups.length > 2)
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                        child: Row(
                          children: [
                            for (final g in groups)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ChoiceChip(
                                  showCheckmark: false,
                                  visualDensity: VisualDensity.compact,
                                  label: Text(g),
                                  selected: selectedGroup == g,
                                  onSelected:
                                      (_) => setModalState(
                                        () => selectedGroup = g,
                                      ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (_, i) {
                          final ch = filtered[i];
                          final active =
                              engine.activeLiveChannel != null &&
                              sameChannel(
                                engine.activeLiveChannel!,
                                ch.primary,
                              );
                          return ListTile(
                            selected: active,
                            leading: const Icon(Icons.live_tv_rounded),
                            title: Text(ch.displayName),
                            subtitle: Text(
                              ch.routeCount > 1
                                  ? '${ch.group} · ${ch.routeCount} 条线路'
                                  : ch.group,
                            ),
                            trailing:
                                active
                                    ? const Icon(
                                      Icons.equalizer_rounded,
                                      color: AppColors.primary,
                                    )
                                    : null,
                            onTap: () {
                              Navigator.pop(sheetCtx);
                              engine.switchLiveChannel(ch);
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  static Future<void> showLiveRoutesSheet(
    BuildContext context,
    PlayerEngineController engine,
  ) async {
    final live = engine.liveSession;
    if (live == null) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: AppColors.surfaceElevated.withValues(alpha: 0.96),
      builder:
          (sheetCtx) => ListenableBuilder(
            listenable: live,
            builder: (_, __) {
              return SafeArea(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(18, 4, 18, 20),
                  children: [
                    const Text(
                      '缓冲与延迟模式',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final m in LiveMode.values)
                          ChoiceChip(
                            showCheckmark: false,
                            label: Text(m.label),
                            selected: m == live.mode,
                            onSelected:
                                live.busy ? null : (_) => live.setMode(m),
                          ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    const Text(
                      '切换直播线路',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 6),
                    for (final (i, url) in live.routes.indexed)
                      ListTile(
                        dense: true,
                        selected: live.index == i,
                        title: Text('线路 ${i + 1}'),
                        subtitle:
                            live.index == i || (live.latency[url] ?? -2) == -2
                                ? null
                                : Text(
                                  live.latency[url] == -1
                                      ? '探测未响应'
                                      : '首包延迟 ${live.latency[url]} ms',
                                ),
                        trailing:
                            live.index == i
                                ? const Icon(
                                  Icons.check_circle_rounded,
                                  color: AppColors.primary,
                                  size: 18,
                                )
                                : null,
                        onTap:
                            live.busy
                                ? null
                                : () {
                                  Navigator.pop(sheetCtx);
                                  engine.retryLive(i);
                                },
                      ),
                  ],
                ),
              );
            },
          ),
    );
  }
}
