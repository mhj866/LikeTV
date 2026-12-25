import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models/iptv_channel.dart';
import '../models/video_item.dart';
import '../player/dusk_video_controls.dart';
import '../player/player_engine_controller.dart';
import '../player/player_side_sheets.dart';
import '../services/app_controller.dart';
import '../services/live_playback.dart';
import '../services/stream_probe_service.dart';
import '../theme/app_theme.dart';

class PlayerScreen extends StatefulWidget {
  const PlayerScreen.vod({
    super.key,
    required this.controller,
    required this.item,
    required this.lineIndex,
    required this.episodeIndex,
    this.manualChoice = false,
    this.replay = false,
    this.variants = const [],
    this.probeResults = const {},
    this.initialPositionMs = 0,
  }) : isLive = false,
       liveTitle = null,
       channel = null,
       routes = const [],
       channelCatalog = const [];

  const PlayerScreen.live({
    super.key,
    required this.controller,
    required String title,
    required this.channel,
    this.routes = const [],
    this.channelCatalog = const [],
  }) : isLive = true,
       replay = false,
       liveTitle = title,
       manualChoice = false,
       item = null,
       variants = const [],
       probeResults = const {},
       lineIndex = 0,
       episodeIndex = 0,
       initialPositionMs = 0;

  final AppController controller;
  final bool isLive, manualChoice, replay;
  final VideoItem? item;
  final List<VideoItem> variants;
  final Map<String, StreamProbeResult> probeResults;
  final int lineIndex;
  final int episodeIndex;
  final int initialPositionMs;
  final String? liveTitle;
  final IptvChannel? channel;
  final List<String> routes;
  final List<MergedLiveChannel> channelCatalog;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final PlayerEngineController _engine;

  bool _isFullscreen = false;
  bool _liveShowChannelsPanel = true;
  String _livePanelGroup = '全部';
  int _vodPanelChunk = 0;
  bool _showTvGuide = false;
  Timer? _tvGuideTimer;

  bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  @override
  void initState() {
    super.initState();
    _vodPanelChunk = widget.episodeIndex ~/ 30;
    _liveShowChannelsPanel = widget.channelCatalog.length > 1;

    _engine = PlayerEngineController(
      app: widget.controller,
      isLive: widget.isLive,
      initialItem: widget.item,
      initialVariants: widget.variants,
      initialProbes: widget.probeResults,
      initialLineIndex: widget.lineIndex,
      initialEpisodeIndex: widget.episodeIndex,
      initialPositionMs: widget.initialPositionMs,
      manualChoice: widget.manualChoice,
      replay: widget.replay,
      initialChannel: widget.channel,
      initialLiveTitle: widget.liveTitle,
      initialLiveRoutes: widget.routes,
      channelCatalog: widget.channelCatalog,
      onToast: _showToast,
    );

    if (AppTheme.television) {
      _isFullscreen = true;
      _triggerTvGuide();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }

    HardwareKeyboard.instance.addHandler(_handleGlobalHardwareKey);
  }

  void _showToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  void _triggerTvGuide() {
    _showTvGuide = true;
    _tvGuideTimer?.cancel();
    _tvGuideTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _showTvGuide = false);
    });
  }

  /// 全局硬件键盘监听器：即便鼠标刚点击过右侧选集栏导致焦点偏移，
  /// 空格暂停、方向键快进/调音量、F/F11 全屏、M 留住瞬间、I 统计浮层依然百发百中。
  bool _handleGlobalHardwareKey(KeyEvent event) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return false;
    // 若当前有文本输入框获取焦点，则放行按键给输入法
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (primaryFocus?.context?.widget is EditableText) return false;

    if (event is KeyUpEvent) {
      if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
          _engine.isSpeedBoosting) {
        _engine.endSpeedBoost();
        return true;
      }
      return false;
    }

    if (event is KeyRepeatEvent) {
      if (!widget.isLive &&
          !AppTheme.television &&
          event.logicalKey == LogicalKeyboardKey.arrowRight) {
        _engine.beginSpeedBoost();
        return true;
      }
      return false;
    }

    if (event is! KeyDownEvent) return false;
    if (HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      return false;
    }

    if (AppTheme.television && _isFullscreen) return false;

    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space && _isDesktop) {
      _engine.togglePlayPause();
      return true;
    }
    if (key == LogicalKeyboardKey.f11 || key == LogicalKeyboardKey.keyF) {
      _toggleFullscreen();
      return true;
    }
    if (key == LogicalKeyboardKey.escape && _isFullscreen) {
      _toggleFullscreen();
      return true;
    }
    if (key == LogicalKeyboardKey.keyI || key == LogicalKeyboardKey.tab) {
      _engine.toggleStatsHud();
      return true;
    }
    if (!widget.isLive && key == LogicalKeyboardKey.keyM) {
      _engine.captureMoment();
      return true;
    }
    if (!widget.isLive && key == LogicalKeyboardKey.keyN) {
      _engine.playNextEpisode();
      return true;
    }
    if (_isDesktop) {
      if (key == LogicalKeyboardKey.arrowLeft) {
        if (widget.isLive) {
          _engine.stepLiveChannel(-1);
        } else {
          _engine.seekRelative(const Duration(seconds: -10));
        }
        return true;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        if (widget.isLive) {
          _engine.stepLiveChannel(1);
        } else {
          _engine.seekRelative(const Duration(seconds: 10));
        }
        return true;
      }
      if (key == LogicalKeyboardKey.arrowUp) {
        _engine.adjustVolume(5);
        return true;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        _engine.adjustVolume(-5);
        return true;
      }
    }
    return false;
  }

  /// 统一沉浸全屏切换：
  /// Windows 下直接驱动原生无边框窗口全屏而不脱离当前 Flutter 组件树，
  /// 从而让全屏模式依然完整拥有选集抽屉、换源抽屉、换台抽屉、长按倍速与实时遥测 HUD！
  Future<void> _toggleFullscreen() async {
    final next = !_isFullscreen;
    setState(() => _isFullscreen = next);

    if (AppTheme.television) {
      if (next) _triggerTvGuide();
      return;
    }

    if (_isDesktop) {
      try {
        if (next) {
          await defaultEnterNativeFullscreen();
        } else {
          await defaultExitNativeFullscreen();
        }
      } catch (_) {}
      return;
    }

    final isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    if (next) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await SystemChrome.setPreferredOrientations(
        isMobile
            ? const [DeviceOrientation.portraitUp]
            : const [
              DeviceOrientation.portraitUp,
              DeviceOrientation.portraitDown,
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ],
      );
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleGlobalHardwareKey);
    _tvGuideTimer?.cancel();
    if (_isFullscreen && _isDesktop) {
      unawaited(defaultExitNativeFullscreen().catchError((Object _) {}));
    }
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (!AppTheme.television && !_isDesktop) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
    _engine.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return ListenableBuilder(
      listenable: _engine,
      builder: (context, _) {
        return PopScope(
          canPop: !_isFullscreen,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _isFullscreen) {
              _toggleFullscreen();
            }
          },
          child: Scaffold(
            backgroundColor: Colors.black,
            appBar:
                _isFullscreen
                    ? null
                    : AppBar(
                      backgroundColor: Colors.black,
                      foregroundColor: Colors.white,
                      title: Text(
                        _engine.headerTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 16),
                      ),
                      actions: [
                        if (widget.isLive &&
                            widget.channelCatalog.length > 1) ...[
                          IconButton(
                            tooltip: '上一频道',
                            onPressed: () => _engine.stepLiveChannel(-1),
                            icon: const Icon(Icons.skip_previous_rounded),
                          ),
                          IconButton(
                            tooltip: '下一频道',
                            onPressed: () => _engine.stepLiveChannel(1),
                            icon: const Icon(Icons.skip_next_rounded),
                          ),
                        ],
                        if (!widget.isLive &&
                            _engine.hasMultipleQualities &&
                            MediaQuery.sizeOf(context).width > 600)
                          TextButton.icon(
                            onPressed:
                                () => PlayerSheets.showSourcesAndQuality(
                                  context,
                                  _engine,
                                ),
                            icon: const Icon(
                              Icons.hd_outlined,
                              size: 18,
                              color: Colors.white,
                            ),
                            label: Text(
                              _engine.activeQualityLabel,
                              style: const TextStyle(color: Colors.white),
                            ),
                          ),
                        if (!widget.isLive)
                          PopupMenuButton<double>(
                            tooltip: '倍速',
                            initialValue: _engine.baseSpeed,
                            onSelected: _engine.setSpeed,
                            itemBuilder:
                                (_) => [
                                  for (final s
                                      in PlayerEngineController.speedOptions)
                                    PopupMenuItem(value: s, child: Text('${s}x')),
                                ],
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              child: Center(
                                child: Text(
                                  '${_engine.baseSpeed}x',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor:
                                _engine.hasActiveSleepTimer
                                    ? AppColors.primary
                                    : Colors.white70,
                            minimumSize: const Size(38, 38),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          onPressed:
                              () => PlayerSheets.showSleepTimerSheet(
                                context,
                                _engine,
                              ),
                          icon: const Icon(Icons.bedtime_outlined, size: 18),
                          label: Text(
                            _engine.sleepBadgeLabel,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                        IconButton(
                          tooltip: _isDesktop ? '全屏 (F / F11)' : '横屏全屏',
                          onPressed: _toggleFullscreen,
                          icon: Icon(
                            _isDesktop
                                ? Icons.fullscreen_rounded
                                : Icons.screen_rotation_outlined,
                          ),
                        ),
                      ],
                    ),
            body: LayoutBuilder(
              builder: (context, constraints) {
                if (_isFullscreen) {
                  if (AppTheme.television && _engine.errorMessage == null) {
                    return Focus(
                      autofocus: true,
                      onKeyEvent: (_, event) {
                        if (event is! KeyDownEvent) {
                          return KeyEventResult.ignored;
                        }
                        final key = event.logicalKey;
                        if ([
                          LogicalKeyboardKey.enter,
                          LogicalKeyboardKey.select,
                          LogicalKeyboardKey.mediaPlayPause,
                          LogicalKeyboardKey.gameButtonA,
                        ].contains(key)) {
                          _engine.togglePlayPause();
                          _triggerTvGuide();
                        } else if (!widget.isLive &&
                            (key == LogicalKeyboardKey.arrowLeft ||
                                key == LogicalKeyboardKey.arrowRight)) {
                          _engine.seekRelative(
                            Duration(
                              seconds:
                                  key == LogicalKeyboardKey.arrowLeft
                                      ? -10
                                      : 10,
                            ),
                          );
                          _triggerTvGuide();
                        } else if (widget.isLive &&
                            widget.channelCatalog.length > 1 &&
                            (key == LogicalKeyboardKey.arrowLeft ||
                                key == LogicalKeyboardKey.arrowRight ||
                                key == LogicalKeyboardKey.channelUp ||
                                key == LogicalKeyboardKey.channelDown)) {
                          final delta =
                              (key == LogicalKeyboardKey.arrowLeft ||
                                      key == LogicalKeyboardKey.channelUp)
                                  ? -1
                                  : 1;
                          _engine.stepLiveChannel(delta);
                          _triggerTvGuide();
                        } else if (key == LogicalKeyboardKey.arrowUp) {
                          _engine.toggleStatsHud();
                        } else if (key == LogicalKeyboardKey.arrowDown) {
                          _toggleFullscreen();
                        } else {
                          return KeyEventResult.ignored;
                        }
                        return KeyEventResult.handled;
                      },
                      child: ExcludeFocus(child: _buildVideoStage(context)),
                    );
                  }
                  return _buildVideoStage(context);
                }

                // 宽屏分栏（Windows 桌面端 / 平板横屏）
                if (constraints.maxWidth >= 900) {
                  return Row(
                    children: [
                      Expanded(
                        child: Container(
                          color: Colors.black,
                          alignment: Alignment.center,
                          child: _buildVideoStage(context),
                        ),
                      ),
                      SizedBox(
                        width: 344,
                        child: Container(
                          color: scheme.surface,
                          child:
                              widget.isLive
                                  ? _buildLiveInfoPanel(context)
                                  : _buildVodControlPanel(context),
                        ),
                      ),
                    ],
                  );
                }

                // 手机竖屏或窄窗口
                final maxVideoHeight = math.min(
                  constraints.maxWidth * 9 / 16,
                  constraints.maxHeight * 0.56,
                );
                return Column(
                  children: [
                    SizedBox(
                      width: constraints.maxWidth,
                      height: maxVideoHeight,
                      child: _buildVideoStage(context),
                    ),
                    Expanded(
                      child: Container(
                        color: scheme.surface,
                        child:
                            widget.isLive
                                ? _buildLiveInfoPanel(context)
                                : _buildVodControlPanel(context),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildVideoStage(BuildContext context) {
    final aspect = _engine.aspectMode;
    return Stack(
      fit: StackFit.expand,
      children: [
        Video(
          controller: _engine.videoController,
          controls: NoVideoControls,
          fit: aspect.fit,
          aspectRatio: aspect.aspectRatio,
          wakelock: true,
        ),
        if (!AppTheme.television)
          DuskVideoControls(
            engine: _engine,
            isFullscreen: _isFullscreen,
            onToggleFullscreen: _toggleFullscreen,
            onBack: () {
              if (_isFullscreen) {
                _toggleFullscreen();
              } else {
                Navigator.maybePop(context);
              }
            },
            onOpenSourcesAndQuality:
                () => PlayerSheets.showSourcesAndQuality(context, _engine),
            onOpenEpisodes:
                () => PlayerSheets.showEpisodesDrawer(context, _engine),
            onOpenTracks: () => PlayerSheets.showTracksSheet(context, _engine),
            onOpenSleepTimer:
                () => PlayerSheets.showSleepTimerSheet(context, _engine),
            onOpenLiveChannels:
                () => PlayerSheets.showLiveChannelsSheet(context, _engine),
            onOpenLiveRoutes:
                () => PlayerSheets.showLiveRoutesSheet(context, _engine),
          ),
        if (AppTheme.television && _isFullscreen && _engine.errorMessage == null)
          Positioned(
            bottom: 34,
            left: 32,
            right: 32,
            child: Center(
              child: (!_showTvGuide && _engine.isPlaying)
                  ? const SizedBox.shrink()
                  : DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black87,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 14,
                      ),
                      child: Text(
                        widget.isLive
                            ? (widget.channelCatalog.length > 1
                                ? '${_engine.activeLiveTitle ?? ""}     ← →  上/下一频道     ↑  流媒体遥测     ↓  换台与线路'
                                : '确认键  播放 / 暂停     ↑  流媒体遥测     ↓  线路设置')
                            : '确认键  播放 / 暂停     ← →  快退 / 快进 10 秒     ↑  流媒体遥测     ↓  选集与换源',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
            ),
          ),
        if (_engine.errorMessage != null)
          Container(
            color: Colors.black.withValues(alpha: 0.82),
            padding: const EdgeInsets.all(20),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    color: Colors.redAccent,
                    size: 38,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '播放受阻：${_engine.errorMessage}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed:
                            () => _engine.openCurrentMedia(
                              resumeMs: _engine.currentPositionMs,
                            ),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('重试连接'),
                      ),
                      if (!widget.isLive)
                        OutlinedButton.icon(
                          onPressed:
                              () => PlayerSheets.showSourcesAndQuality(
                                context,
                                _engine,
                              ),
                          icon: const Icon(Icons.swap_horiz_rounded),
                          label: const Text('秒换备用源'),
                        )
                      else if (widget.channelCatalog.length > 1)
                        OutlinedButton.icon(
                          onPressed:
                              () => PlayerSheets.showLiveChannelsSheet(
                                context,
                                _engine,
                              ),
                          icon: const Icon(Icons.live_tv_rounded),
                          label: const Text('换个频道'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildLiveInfoPanel(BuildContext context) {
    final live = _engine.liveSession;
    if (live == null) return const SizedBox.shrink();
    final catalog = widget.channelCatalog;
    final hasCatalog = catalog.length > 1;
    final groups = <String>{'全部', ...catalog.map((c) => c.group)}.toList();
    final visibleChannels =
        _livePanelGroup == '全部'
            ? catalog
            : catalog.where((c) => c.group == _livePanelGroup).toList();

    return ListenableBuilder(
      listenable: live,
      builder:
          (context, _) => ListView(
            padding: const EdgeInsets.all(16),
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  _engine.activeLiveTitle ?? widget.liveTitle ?? '电视直播',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  '${live.status} · 线路 ${live.index + 1}/${live.routes.length}${live.low ? " · 低码率优先" : ""}',
                ),
                trailing: IconButton(
                  tooltip: '重新连接',
                  onPressed: live.busy ? null : () => _engine.retryLive(),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ),
              if (hasCatalog) ...[
                Row(
                  children: [
                    Expanded(
                      child: ChoiceChip(
                        showCheckmark: false,
                        label: Text('换台 (${catalog.length})'),
                        selected: _liveShowChannelsPanel,
                        onSelected:
                            (_) =>
                                setState(() => _liveShowChannelsPanel = true),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ChoiceChip(
                        showCheckmark: false,
                        label: Text('线路与缓冲 (${live.routes.length})'),
                        selected: !_liveShowChannelsPanel,
                        onSelected:
                            (_) =>
                                setState(() => _liveShowChannelsPanel = false),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              if (hasCatalog && _liveShowChannelsPanel) ...[
                if (groups.length > 2)
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      children: [
                        for (final g in groups)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              showCheckmark: false,
                              visualDensity: VisualDensity.compact,
                              label: Text(g),
                              selected: _livePanelGroup == g,
                              onSelected:
                                  (_) => setState(() => _livePanelGroup = g),
                            ),
                          ),
                      ],
                    ),
                  ),
                for (final ch in visibleChannels)
                  ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    selected:
                        _engine.activeLiveChannel != null &&
                        sameChannel(_engine.activeLiveChannel!, ch.primary),
                    title: Text(
                      ch.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      ch.routeCount > 1
                          ? '${ch.group} · ${ch.routeCount} 线'
                          : ch.group,
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    trailing:
                        _engine.activeLiveChannel != null &&
                                sameChannel(
                                  _engine.activeLiveChannel!,
                                  ch.primary,
                                )
                            ? const Icon(
                              Icons.equalizer_rounded,
                              size: 18,
                              color: AppColors.primary,
                            )
                            : null,
                    onTap: () => _engine.switchLiveChannel(ch),
                  ),
              ] else ...[
                Wrap(
                  spacing: 6,
                  children: [
                    for (final m in LiveMode.values)
                      ChoiceChip(
                        label: Text(m.label),
                        showCheckmark: false,
                        selected: m == live.mode,
                        onSelected: live.busy ? null : (_) => live.setMode(m),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '恢复缓冲等待 ${live.target} 秒 · 预读窗口 ${live.mode.ahead} 秒',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const Divider(height: 28),
                const Text(
                  '播放线路',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                for (final (i, url) in live.routes.indexed)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    selected: live.index == i,
                    title: Text('线路 ${i + 1}', overflow: TextOverflow.ellipsis),
                    subtitle:
                        live.index == i || (live.latency[url] ?? -2) == -2
                            ? null
                            : Text(
                              live.latency[url] == -1
                                  ? '上次探测未响应'
                                  : '首包 ${live.latency[url]} ms',
                            ),
                    trailing: live.index == i ? const Icon(Icons.check) : null,
                    onTap: live.busy ? null : () => _engine.retryLive(i),
                  ),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('播放统计'),
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        live.stats,
                        style: const TextStyle(height: 1.8),
                      ),
                    ),
                    if (live.warnings.isNotEmpty)
                      Text('未确认生效的参数  ${live.warnings.join(", ")}'),
                  ],
                ),
              ],
            ],
          ),
    );
  }

  Widget _buildVodControlPanel(BuildContext context) {
    final item = _engine.activeItem;
    if (item == null) return const SizedBox.shrink();
    final line = _engine.currentLine;
    final adFilterOn = widget.controller.settings.adFilterEnabled;
    final customSkip = widget.controller.workSkipFor(item);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                item.title,
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
            if (_engine.hasNextEpisode)
              FilledButton.tonalIcon(
                onPressed: _engine.playNextEpisode,
                icon: const Icon(Icons.skip_next_rounded, size: 18),
                label: const Text('下一集'),
              ),
          ],
        ),
        if (_engine.isReplayingMoment)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(
              '瞬间回放 · 不更新追剧进度',
              style: TextStyle(color: AppColors.primary, fontSize: 12.5),
            ),
          ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ActionChip(
              avatar: const Icon(
                Icons.bookmark_add_outlined,
                size: 18,
                color: AppColors.primary,
              ),
              label: Text(_isDesktop ? '留住这一幕 · M' : '留住这一幕'),
              onPressed: _engine.captureMoment,
            ),
            ActionChip(
              avatar: const Icon(Icons.swap_horiz_rounded, size: 18),
              label: Text(
                '换源 · ${item.sourceName}',
                overflow: TextOverflow.ellipsis,
              ),
              onPressed:
                  () => PlayerSheets.showSourcesAndQuality(context, _engine),
            ),
            ActionChip(
              avatar: Icon(
                Icons.bedtime_outlined,
                size: 17,
                color:
                    _engine.hasActiveSleepTimer
                        ? AppColors.primary
                        : AppColors.textSecondary,
              ),
              label: Text(
                _engine.hasActiveSleepTimer
                    ? '定时 · ${_engine.sleepBadgeLabel}'
                    : '睡眠定时',
              ),
              onPressed:
                  () => PlayerSheets.showSleepTimerSheet(context, _engine),
            ),
            FilterChip(
              label: const Text('自动切源'),
              selected: !_engine.pinnedSource,
              onSelected: _engine.setAutoSwitchSource,
            ),
            PopupMenuButton<int>(
              tooltip: '更多播放选项',
              onSelected: (i) {
                switch (i) {
                  case 0:
                    PlayerSheets.showTracksSheet(context, _engine);
                  case 1:
                    _engine.toggleStatsHud();
                  case 2:
                    _engine.cycleAspectMode();
                  case 3:
                    _engine.markIntroOrOutro(isIntro: true);
                  case 4:
                    _engine.markIntroOrOutro(isIntro: false);
                  case 5:
                    _engine.clearWorkSkip();
                }
              },
              itemBuilder:
                  (_) => [
                    const PopupMenuItem(value: 0, child: Text('音轨与字幕')),
                    PopupMenuItem(
                      value: 1,
                      child: Text(
                        _engine.showStatsHud ? '隐藏实时统计浮层 (I)' : '显示实时统计浮层 (I)',
                      ),
                    ),
                    PopupMenuItem(
                      value: 2,
                      child: Text('切换画面比例 (${_engine.aspectMode.label})'),
                    ),
                    const PopupMenuDivider(),
                    const PopupMenuItem(value: 3, child: Text('设当前位置为本剧片头')),
                    const PopupMenuItem(value: 4, child: Text('设当前位置为本剧片尾')),
                    if (customSkip != null && !customSkip.isEmpty)
                      const PopupMenuItem(value: 5, child: Text('清除本剧独立片头片尾')),
                  ],
            ),
            if (adFilterOn)
              const Chip(
                avatar: Icon(Icons.shield_outlined, size: 16),
                label: Text('去广告'),
                visualDensity: VisualDensity.compact,
              ),
          ],
        ),
        if (item.playLines.length > 1) ...[
          const SizedBox(height: 16),
          Text('切换线路', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < item.playLines.length; i++)
                ChoiceChip(
                  label: Text(item.playLines[i].name),
                  selected: i == _engine.lineIndex,
                  onSelected: (_) {
                    _engine.switchLine(i);
                    setState(() => _vodPanelChunk = _engine.episodeIndex ~/ 30);
                  },
                ),
            ],
          ),
        ],
        if (line != null) ...[
          const SizedBox(height: 16),
          Text(
            '选集（共 ${line.episodes.length} 集）',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          if (line.episodes.length > 36) ...[
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (
                    var c = 0;
                    c < (line.episodes.length / 30).ceil();
                    c++
                  )
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        showCheckmark: false,
                        visualDensity: VisualDensity.compact,
                        label: Text(
                          '${c * 30 + 1}-${math.min((c + 1) * 30, line.episodes.length)}',
                        ),
                        selected: _vodPanelChunk == c,
                        onSelected: (_) => setState(() => _vodPanelChunk = c),
                      ),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (
                var i =
                    line.episodes.length > 36
                        ? (_vodPanelChunk.clamp(
                              0,
                              (line.episodes.length / 30).ceil() - 1,
                            ) *
                            30)
                        : 0;
                i <
                    (line.episodes.length > 36
                        ? math.min(
                          (_vodPanelChunk.clamp(
                                    0,
                                    (line.episodes.length / 30).ceil() - 1,
                                  ) +
                                  1) *
                              30,
                          line.episodes.length,
                        )
                        : line.episodes.length);
                i++
              )
                ChoiceChip(
                  label: Text(line.episodes[i].title),
                  selected: i == _engine.episodeIndex,
                  onSelected: (_) => _engine.switchEpisode(i),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
