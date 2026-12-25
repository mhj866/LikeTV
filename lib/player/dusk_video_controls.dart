import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'player_engine_controller.dart';

class DuskVideoControls extends StatefulWidget {
  const DuskVideoControls({
    super.key,
    required this.engine,
    required this.isFullscreen,
    required this.onToggleFullscreen,
    required this.onBack,
    required this.onOpenSourcesAndQuality,
    required this.onOpenEpisodes,
    required this.onOpenTracks,
    required this.onOpenSleepTimer,
    required this.onOpenLiveChannels,
    required this.onOpenLiveRoutes,
  });

  final PlayerEngineController engine;
  final bool isFullscreen;
  final VoidCallback onToggleFullscreen;
  final VoidCallback onBack;
  final VoidCallback onOpenSourcesAndQuality;
  final VoidCallback onOpenEpisodes;
  final VoidCallback onOpenTracks;
  final VoidCallback onOpenSleepTimer;
  final VoidCallback onOpenLiveChannels;
  final VoidCallback onOpenLiveRoutes;

  @override
  State<DuskVideoControls> createState() => _DuskVideoControlsState();
}

class _DuskVideoControlsState extends State<DuskVideoControls> {
  bool _visible = true;
  Timer? _hideTimer;

  // 手势临时状态
  double? _scrubPreviewMs;
  int _scrubDeltaSec = 0;
  double? _dragStartPosMs;

  bool _adjustingVolume = false;
  double _gestureStartVolume = 100;

  String? _transientRippleText;
  IconData? _transientRippleIcon;
  Timer? _rippleTimer;

  bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  PlayerEngineController get engine => widget.engine;

  @override
  void initState() {
    super.initState();
    _scheduleAutoHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _rippleTimer?.cancel();
    super.dispose();
  }

  void _showControls({bool autoHide = true}) {
    _hideTimer?.cancel();
    if (!_visible) {
      setState(() => _visible = true);
    }
    if (autoHide) _scheduleAutoHide();
  }

  void _toggleControls() {
    if (_visible) {
      _hideTimer?.cancel();
      setState(() => _visible = false);
    } else {
      _showControls();
    }
  }

  void _scheduleAutoHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(milliseconds: 3600), () {
      if (!mounted) return;
      if (_scrubPreviewMs != null ||
          _adjustingVolume ||
          (!engine.isLive && !engine.isPlaying && !engine.isLoadingMedia)) {
        return;
      }
      setState(() => _visible = false);
    });
  }

  void _flashRipple(IconData icon, String text) {
    _rippleTimer?.cancel();
    setState(() {
      _transientRippleIcon = icon;
      _transientRippleText = text;
    });
    _rippleTimer = Timer(const Duration(milliseconds: 750), () {
      if (mounted) {
        setState(() => _transientRippleText = null);
      }
    });
  }

  static String _fmtDuration(Duration d) {
    final totalSec = math.max(0, d.inSeconds);
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '${two(h)}:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  void _handleDoubleTapDown(TapDownDetails details, double width) {
    if (engine.isLocked) {
      _showControls();
      return;
    }
    if (_isDesktop) {
      widget.onToggleFullscreen();
      return;
    }
    if (engine.isLive) {
      engine.togglePlayPause();
      _showControls();
      return;
    }
    final x = details.localPosition.dx;
    if (x < width * 0.3) {
      engine.seekRelative(const Duration(seconds: -10));
      _flashRipple(Icons.fast_rewind_rounded, '快退 10 秒');
    } else if (x > width * 0.7) {
      engine.seekRelative(const Duration(seconds: 10));
      _flashRipple(Icons.fast_forward_rounded, '快进 10 秒');
    } else {
      engine.togglePlayPause();
      _flashRipple(
        engine.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
        engine.isPlaying ? '已暂停' : '继续播放',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: engine,
      builder: (context, _) {
        final locked = engine.isLocked;
        final hideCursor =
            widget.isFullscreen && !_visible && _isDesktop && !locked;

        return MouseRegion(
          cursor: hideCursor ? SystemMouseCursors.none : MouseCursor.defer,
          onHover: (_) {
            if (_isDesktop) _showControls();
          },
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final height = constraints.maxHeight;
              final compact = width < 580;

              return Stack(
                fit: StackFit.expand,
                children: [
                  // 1. 全屏手势捕捉层（单击显隐、双击快退/暂停/快进、长按倍速、水平滑动预览Seek、右侧垂直滑音量）
                  GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: _toggleControls,
                    onDoubleTapDown: (d) => _handleDoubleTapDown(d, width),
                    onDoubleTap: () {},
                    onLongPressStart:
                        locked || engine.isLive
                            ? null
                            : (_) => engine.beginSpeedBoost(),
                    onLongPressEnd:
                        locked || engine.isLive
                            ? null
                            : (_) => engine.endSpeedBoost(),
                    onLongPressCancel: () => engine.endSpeedBoost(),
                    onHorizontalDragStart:
                        locked || engine.isLive || engine.duration.inSeconds <= 0
                            ? null
                            : (_) {
                              _hideTimer?.cancel();
                              _dragStartPosMs =
                                  engine.position.inMilliseconds.toDouble();
                              setState(() {
                                _scrubPreviewMs = _dragStartPosMs;
                                _scrubDeltaSec = 0;
                              });
                            },
                    onHorizontalDragUpdate:
                        locked || engine.isLive || _dragStartPosMs == null
                            ? null
                            : (d) {
                              final totalMs =
                                  engine.duration.inMilliseconds.toDouble();
                              if (totalMs <= 0) return;
                              // 全宽滑动对应最多 180 秒精细跨度，兼顾长片与短视频手感
                              final spanMs = math.min(totalMs, 180000.0);
                              final next = ((_scrubPreviewMs ?? _dragStartPosMs!) +
                                      (d.delta.dx / math.max(180.0, width)) *
                                          spanMs)
                                  .clamp(0.0, totalMs);
                              setState(() {
                                _scrubPreviewMs = next;
                                _scrubDeltaSec =
                                    ((next - _dragStartPosMs!) / 1000).round();
                              });
                            },
                    onHorizontalDragEnd:
                        locked || engine.isLive
                            ? null
                            : (_) {
                              final target = _scrubPreviewMs;
                              setState(() {
                                _scrubPreviewMs = null;
                                _dragStartPosMs = null;
                              });
                              if (target != null) {
                                engine.seekTo(
                                  Duration(milliseconds: target.round()),
                                );
                              }
                              _scheduleAutoHide();
                            },
                    onVerticalDragStart:
                        locked
                            ? null
                            : (d) {
                              if (d.localPosition.dx >= width * 0.45) {
                                _hideTimer?.cancel();
                                _gestureStartVolume = engine.volume;
                                setState(() => _adjustingVolume = true);
                              }
                            },
                    onVerticalDragUpdate:
                        locked
                            ? null
                            : (d) {
                              if (!_adjustingVolume) return;
                              final delta =
                                  -(d.delta.dy / math.max(140.0, height * 0.75)) *
                                  100.0;
                              _gestureStartVolume = (_gestureStartVolume + delta)
                                  .clamp(0.0, 100.0);
                              engine.setVolume(_gestureStartVolume);
                            },
                    onVerticalDragEnd:
                        locked
                            ? null
                            : (_) {
                              if (_adjustingVolume) {
                                setState(() => _adjustingVolume = false);
                                _scheduleAutoHide();
                              }
                            },
                    child: const SizedBox.expand(),
                  ),

                  // 2. 实时专业流媒体遥测 HUD（左上角可选常驻）
                  if (engine.showStatsHud)
                    Positioned(
                      top: widget.isFullscreen ? 58 : 12,
                      left: 14,
                      child: IgnorePointer(
                        child: ValueListenableBuilder<PlayerTelemetry>(
                          valueListenable: engine.telemetry,
                          builder: (_, t, __) => _NerdStatsOverlay(
                            engine: engine,
                            telemetry: t,
                          ),
                        ),
                      ),
                    ),

                  // 3. 长按倍速快进发光胶囊提示
                  if (engine.isSpeedBoosting)
                    Positioned(
                      top: 22,
                      left: 0,
                      right: 0,
                      child: IgnorePointer(
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.76),
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(
                                color: AppColors.primary.withValues(alpha: 0.6),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.bolt_rounded,
                                  size: 18,
                                  color: AppColors.primary,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '倍速快进中 ${engine.effectiveSpeed}x',
                                  style: const TextStyle(
                                    color: AppColors.primary,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),

                  // 4. 中央手势反馈 HUD（水平拖拽时间预览 / 音量反馈 / 双击快退快进波纹 / 缓冲指示）
                  _buildCenterFeedbackHud(),

                  // 5. 线路较慢柔和提示胶囊
                  if (engine.showSlowSourceBanner && engine.errorMessage == null)
                    Positioned(
                      top: widget.isFullscreen ? 62 : 12,
                      right: 14,
                      child: SafeArea(
                        child: Material(
                          color: Colors.black.withValues(alpha: 0.8),
                          borderRadius: BorderRadius.circular(24),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 5,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.speed_rounded,
                                  color: AppColors.primary,
                                  size: 16,
                                ),
                                const SizedBox(width: 6),
                                const Text(
                                  '当前线路缓冲较慢',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                    minimumSize: const Size(0, 26),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  onPressed:
                                      engine.isLive
                                          ? () => engine.retryLive()
                                          : widget.onOpenSourcesAndQuality,
                                  child: Text(engine.isLive ? '重连' : '秒换源'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),

                  // 6. 锁屏状态仅显示解锁键；未锁屏时显示完整暮色上下渐变控制栏
                  if (locked)
                    AnimatedOpacity(
                      opacity: _visible ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      child: IgnorePointer(
                        ignoring: !_visible,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 20),
                            child: IconButton.filledTonal(
                              tooltip: '解锁屏幕控制',
                              style: IconButton.styleFrom(
                                backgroundColor: Colors.black87,
                                foregroundColor: AppColors.primary,
                              ),
                              onPressed: () {
                                engine.toggleLock();
                                _showControls();
                              },
                              icon: const Icon(Icons.lock_rounded),
                            ),
                          ),
                        ),
                      ),
                    )
                  else
                    AnimatedOpacity(
                      opacity: _visible ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 220),
                      child: IgnorePointer(
                        ignoring: !_visible,
                        child: Stack(
                          children: [
                            // 顶部暮色渐变控制栏（全屏或移动端/桌面端悬浮自动隐藏，绝不常驻挡画面）
                            Positioned(
                              top: 0,
                              left: 0,
                              right: 0,
                              child: _buildTopBar(compact),
                            ),
                            // 左侧防误触锁屏键（仅全屏模式显示）
                            if (widget.isFullscreen)
                              Align(
                                alignment: Alignment.centerLeft,
                                child: Padding(
                                  padding: const EdgeInsets.only(left: 16),
                                  child: IconButton(
                                    tooltip: '锁定画面防误触',
                                    style: IconButton.styleFrom(
                                      backgroundColor: Colors.black54,
                                      foregroundColor: Colors.white70,
                                    ),
                                    onPressed: () {
                                      engine.toggleLock();
                                      _showControls();
                                    },
                                    icon: const Icon(
                                      Icons.lock_open_rounded,
                                      size: 20,
                                    ),
                                  ),
                                ),
                              ),
                            // 底部专属控制栏（点播高精度时间轴 vs 直播专属广播控制台）
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              child:
                                  engine.isLive
                                      ? _buildLiveBottomBar(compact)
                                      : _buildVodBottomBar(compact),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildCenterFeedbackHud() {
    if (_scrubPreviewMs != null) {
      final preview = Duration(milliseconds: _scrubPreviewMs!.round());
      final sign = _scrubDeltaSec >= 0 ? '+' : '';
      return Center(
        child: IgnorePointer(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.82),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${_fmtDuration(preview)} / ${_fmtDuration(engine.duration)}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '$sign$_scrubDeltaSec 秒',
                  style: const TextStyle(
                    color: AppColors.primary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_adjustingVolume) {
      return Center(
        child: IgnorePointer(
          child: Container(
            width: 156,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.82),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  engine.isMuted
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                  color: AppColors.primary,
                  size: 26,
                ),
                const SizedBox(height: 6),
                Text(
                  '音量 ${engine.volume.round()}%',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: (engine.volume / 100.0).clamp(0.0, 1.0),
                    minHeight: 4,
                    backgroundColor: Colors.white24,
                    valueColor: const AlwaysStoppedAnimation(AppColors.primary),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_transientRippleText != null) {
      return Center(
        child: IgnorePointer(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.78),
              borderRadius: BorderRadius.circular(24),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_transientRippleIcon != null) ...[
                  Icon(
                    _transientRippleIcon,
                    color: AppColors.primary,
                    size: 20,
                  ),
                  const SizedBox(width: 6),
                ],
                Text(
                  _transientRippleText!,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if ((engine.isLoadingMedia || engine.isBuffering) &&
        engine.errorMessage == null) {
      return Center(
        child: IgnorePointer(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.58),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.6,
                    color: AppColors.primary,
                  ),
                ),
                ValueListenableBuilder<PlayerTelemetry>(
                  valueListenable: engine.telemetry,
                  builder: (_, t, __) {
                    if (t.downloadBps <= 0) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        t.downloadSpeedLabel,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11.5,
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      );
    }

    return const SizedBox.shrink();
  }

  Widget _buildTopBar(bool compact) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xCC000000), Color(0x00000000)],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            widget.isFullscreen ? 12 : 6,
            widget.isFullscreen ? 8 : 4,
            widget.isFullscreen ? 12 : 6,
            18,
          ),
          child: Row(
            children: [
              if (widget.isFullscreen)
                IconButton(
                  tooltip: '退出全屏',
                  color: Colors.white,
                  onPressed: widget.onBack,
                  icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(left: widget.isFullscreen ? 2 : 8),
                  child: ValueListenableBuilder<PlayerTelemetry>(
                    valueListenable: engine.telemetry,
                    builder: (_, t, __) {
                      return Row(
                        children: [
                          if (widget.isFullscreen)
                            Flexible(
                              child: Text(
                                engine.headerTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          if (!compact && t.height > 0) ...[
                            if (widget.isFullscreen) const SizedBox(width: 10),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black54,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: Colors.white24),
                              ),
                              child: Text(
                                '${t.height}P · ${t.hwdec == "no" ? "软解" : "硬解"}',
                                style: const TextStyle(
                                  color: AppColors.primary,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ),
              ),
              if (!engine.isLive && widget.isFullscreen)
                IconButton(
                  tooltip: '留住这一幕 (M)',
                  color: Colors.white,
                  onPressed: () {
                    engine.captureMoment();
                    _showControls();
                  },
                  icon: const Icon(Icons.bookmark_add_outlined, size: 20),
                ),
              IconButton(
                tooltip: '睡眠定时',
                color:
                    engine.hasActiveSleepTimer
                        ? AppColors.primary
                        : Colors.white,
                onPressed: () {
                  _showControls();
                  widget.onOpenSleepTimer();
                },
                icon: const Icon(Icons.bedtime_outlined, size: 20),
              ),
              IconButton(
                tooltip: '实时流媒体统计 (I)',
                color: engine.showStatsHud ? AppColors.primary : Colors.white,
                onPressed: () {
                  engine.toggleStatsHud();
                  _showControls();
                },
                icon: const Icon(Icons.analytics_outlined, size: 20),
              ),
              PopupMenuButton<String>(
                tooltip: '画面与播放选项',
                iconColor: Colors.white,
                onSelected: (action) {
                  _showControls();
                  switch (action) {
                    case 'aspect':
                      engine.cycleAspectMode();
                    case 'tracks':
                      widget.onOpenTracks();
                    case 'intro':
                      engine.markIntroOrOutro(isIntro: true);
                    case 'outro':
                      engine.markIntroOrOutro(isIntro: false);
                  }
                },
                itemBuilder:
                    (_) => [
                      PopupMenuItem(
                        value: 'aspect',
                        child: Text('切换画面比例（当前：${engine.aspectMode.label}）'),
                      ),
                      if (!engine.isLive) ...[
                        const PopupMenuItem(
                          value: 'tracks',
                          child: Text('音轨与字幕轨道'),
                        ),
                        const PopupMenuDivider(),
                        const PopupMenuItem(
                          value: 'intro',
                          child: Text('设当前位置为本剧片头'),
                        ),
                        const PopupMenuItem(
                          value: 'outro',
                          child: Text('设当前位置为本剧片尾'),
                        ),
                      ],
                    ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVodBottomBar(bool compact) {
    final posMs =
        _scrubPreviewMs ?? engine.position.inMilliseconds.toDouble();
    final durMs = engine.duration.inMilliseconds.toDouble();
    final bufMs = engine.buffered.inMilliseconds.toDouble();

    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xDE000000), Color(0x00000000)],
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            widget.isFullscreen ? 18 : 10,
            18,
            widget.isFullscreen ? 18 : 10,
            widget.isFullscreen ? 10 : 6,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _DuskTimelineBar(
                positionMs: posMs,
                bufferedMs: bufMs,
                durationMs: durMs,
                onScrubUpdate: (ms) {
                  _hideTimer?.cancel();
                  setState(() {
                    _scrubDeltaSec =
                        ((ms - engine.position.inMilliseconds) / 1000).round();
                    _scrubPreviewMs = ms;
                  });
                },
                onScrubEnd: (ms) {
                  setState(() => _scrubPreviewMs = null);
                  engine.seekTo(Duration(milliseconds: ms.round()));
                  _scheduleAutoHide();
                },
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  IconButton(
                    tooltip: engine.isPlaying ? '暂停 (Space)' : '播放 (Space)',
                    color: Colors.white,
                    onPressed: () {
                      engine.togglePlayPause();
                      _showControls();
                    },
                    icon: Icon(
                      engine.isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: 28,
                    ),
                  ),
                  if (engine.hasNextEpisode)
                    IconButton(
                      tooltip: '下一集 (N)',
                      color: Colors.white,
                      onPressed: () {
                        engine.playNextEpisode();
                        _showControls();
                      },
                      icon: const Icon(Icons.skip_next_rounded, size: 24),
                    ),
                  const SizedBox(width: 4),
                  Text(
                    '${_fmtDuration(Duration(milliseconds: posMs.round()))} / ${_fmtDuration(engine.duration)}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  const Spacer(),
                  if (!compact) _buildDesktopVolumeControl(),
                  // 倍速快捷选择
                  PopupMenuButton<double>(
                    tooltip: '播放倍速',
                    initialValue: engine.baseSpeed,
                    onSelected: (s) {
                      engine.setSpeed(s);
                      _showControls();
                    },
                    itemBuilder:
                        (_) => [
                          for (final s in PlayerEngineController.speedOptions)
                            PopupMenuItem(value: s, child: Text('${s}x')),
                        ],
                    child: _OsdPillButton(
                      label:
                          engine.baseSpeed == 1.0
                              ? '倍速'
                              : '${engine.baseSpeed}x',
                      highlighted: engine.baseSpeed != 1.0,
                    ),
                  ),
                  // 全屏内免退出的换源/画质抽屉按钮
                  if (widget.isFullscreen || engine.hasMultipleQualities) ...[
                    const SizedBox(width: 6),
                    _OsdPillButton(
                      label:
                          engine.hasMultipleQualities
                              ? engine.activeQualityLabel
                              : '换源',
                      onTap: () {
                        _showControls();
                        widget.onOpenSourcesAndQuality();
                      },
                    ),
                  ],
                  // 全屏内免退出的选集抽屉按钮
                  if (widget.isFullscreen &&
                      (engine.currentLine?.episodes.length ?? 0) > 1) ...[
                    const SizedBox(width: 6),
                    _OsdPillButton(
                      label: '选集',
                      onTap: () {
                        _showControls();
                        widget.onOpenEpisodes();
                      },
                    ),
                  ],
                  if (!compact) ...[
                    const SizedBox(width: 6),
                    _OsdPillButton(
                      label: engine.aspectMode.label,
                      highlighted: engine.aspectMode != VideoAspectMode.contain,
                      onTap: () {
                        engine.cycleAspectMode();
                        _showControls();
                      },
                    ),
                  ],
                  const SizedBox(width: 2),
                  IconButton(
                    tooltip: widget.isFullscreen ? '退出全屏 (F / Esc)' : '全屏观看 (F)',
                    color: Colors.white,
                    onPressed: widget.onToggleFullscreen,
                    icon: Icon(
                      widget.isFullscreen
                          ? Icons.fullscreen_exit_rounded
                          : Icons.fullscreen_rounded,
                      size: 26,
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

  Widget _buildLiveBottomBar(bool compact) {
    final live = engine.liveSession;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xDE000000), Color(0x00000000)],
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            widget.isFullscreen ? 18 : 10,
            20,
            widget.isFullscreen ? 18 : 10,
            widget.isFullscreen ? 10 : 6,
          ),
          child: Row(
            children: [
              IconButton(
                tooltip: engine.isPlaying ? '暂停' : '播放',
                color: Colors.white,
                onPressed: () {
                  engine.togglePlayPause();
                  _showControls();
                },
                icon: Icon(
                  engine.isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  size: 26,
                ),
              ),
              IconButton(
                tooltip: '重新连接直播流',
                color: Colors.white,
                onPressed: () {
                  engine.retryLive();
                  _showControls();
                },
                icon: const Icon(Icons.refresh_rounded, size: 21),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: AppColors.primary.withValues(alpha: 0.5),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        color: AppColors.primary,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      live == null
                          ? 'LIVE'
                          : 'LIVE · 线路 ${live.index + 1}/${live.routes.length}',
                      style: const TextStyle(
                        color: AppColors.primary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              if (!compact && live != null) ...[
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    live.status,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 12.5,
                    ),
                  ),
                ),
              ],
              const Spacer(),
              if (!compact) _buildDesktopVolumeControl(),
              if (engine.channelCatalog.length > 1) ...[
                _OsdPillButton(
                  label: '换台',
                  onTap: () {
                    _showControls();
                    widget.onOpenLiveChannels();
                  },
                ),
                const SizedBox(width: 6),
              ],
              if (widget.isFullscreen && live != null) ...[
                _OsdPillButton(
                  label: live.mode.label,
                  onTap: () {
                    _showControls();
                    widget.onOpenLiveRoutes();
                  },
                ),
                const SizedBox(width: 6),
              ],
              IconButton(
                tooltip: widget.isFullscreen ? '退出全屏' : '全屏直播',
                color: Colors.white,
                onPressed: widget.onToggleFullscreen,
                icon: Icon(
                  widget.isFullscreen
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  size: 26,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopVolumeControl() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: engine.isMuted ? '取消静音 (M)' : '静音',
          color: Colors.white,
          onPressed: () {
            engine.toggleMute();
            _showControls();
          },
          icon: Icon(
            engine.isMuted
                ? Icons.volume_off_rounded
                : engine.volume < 50
                ? Icons.volume_down_rounded
                : Icons.volume_up_rounded,
            size: 20,
          ),
        ),
        SizedBox(
          width: 78,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
              activeTrackColor: AppColors.primary,
              inactiveTrackColor: Colors.white24,
              thumbColor: AppColors.primary,
            ),
            child: Slider(
              value: engine.isMuted ? 0 : engine.volume.clamp(0.0, 100.0),
              min: 0,
              max: 100,
              onChanged: (v) {
                engine.setVolume(v);
                _showControls();
              },
            ),
          ),
        ),
        const SizedBox(width: 6),
      ],
    );
  }
}

class _OsdPillButton extends StatelessWidget {
  const _OsdPillButton({
    required this.label,
    this.highlighted = false,
    this.onTap,
  });

  final String label;
  final bool highlighted;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final content = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color:
            highlighted
                ? AppColors.primary.withValues(alpha: 0.22)
                : Colors.white.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color:
              highlighted
                  ? AppColors.primary.withValues(alpha: 0.6)
                  : Colors.white24,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: highlighted ? AppColors.primary : Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    if (onTap == null) return content;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: content,
    );
  }
}

class _DuskTimelineBar extends StatelessWidget {
  const _DuskTimelineBar({
    required this.positionMs,
    required this.bufferedMs,
    required this.durationMs,
    required this.onScrubUpdate,
    required this.onScrubEnd,
  });

  final double positionMs;
  final double bufferedMs;
  final double durationMs;
  final ValueChanged<double> onScrubUpdate;
  final ValueChanged<double> onScrubEnd;

  @override
  Widget build(BuildContext context) {
    final valid = durationMs > 0;
    final playedRatio =
        valid ? (positionMs / durationMs).clamp(0.0, 1.0) : 0.0;
    final bufferedRatio =
        valid ? (bufferedMs / durationMs).clamp(0.0, 1.0) : 0.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final barWidth = math.max(1.0, constraints.maxWidth - 16);
        double dxToMs(double localDx) {
          if (!valid) return 0;
          final ratio = ((localDx - 8) / barWidth).clamp(0.0, 1.0);
          return ratio * durationMs;
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart:
              valid ? (d) => onScrubUpdate(dxToMs(d.localPosition.dx)) : null,
          onHorizontalDragUpdate:
              valid ? (d) => onScrubUpdate(dxToMs(d.localPosition.dx)) : null,
          onHorizontalDragEnd:
              valid ? (_) => onScrubEnd(positionMs) : null,
          onTapUp: valid ? (d) => onScrubEnd(dxToMs(d.localPosition.dx)) : null,
          child: SizedBox(
            height: 24,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Center(
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.centerLeft,
                  children: [
                    // 底轨
                    Container(
                      height: 4,
                      width: barWidth,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    // 缓冲轨
                    Container(
                      height: 4,
                      width: barWidth * bufferedRatio,
                      decoration: BoxDecoration(
                        color: Colors.white54,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    // 已播放暮色琥珀渐变轨
                    Container(
                      height: 4,
                      width: barWidth * playedRatio,
                      decoration: BoxDecoration(
                        gradient: AppColors.brandGradient,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    // 拖拽发光圆点
                    if (valid)
                      Positioned(
                        left: (barWidth * playedRatio - 6).clamp(
                          -6.0,
                          barWidth - 6.0,
                        ),
                        child: Container(
                          width: 12,
                          height: 12,
                          decoration: const BoxDecoration(
                            color: AppColors.primary,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: Color(0x99FFCE80),
                                blurRadius: 6,
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _NerdStatsOverlay extends StatelessWidget {
  const _NerdStatsOverlay({
    required this.engine,
    required this.telemetry,
  });

  final PlayerEngineController engine;
  final PlayerTelemetry telemetry;

  @override
  Widget build(BuildContext context) {
    final live = engine.liveSession;
    final text =
        engine.isLive && live != null
            ? '直播频道  ${engine.activeLiveTitle ?? ""}\n'
                '当前状态  ${live.status} (线路 ${live.index + 1}/${live.routes.length})\n'
                '${live.stats}'
            : telemetry.toMultilineSummary();

    return Container(
      constraints: const BoxConstraints(maxWidth: 310),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xCC0D0D14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Color(0xFFE2E8F0),
          fontSize: 11.5,
          height: 1.55,
          fontFeatures: [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}
