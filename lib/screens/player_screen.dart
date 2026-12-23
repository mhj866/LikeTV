import '../services/vod_session.dart';
import '../models/moment.dart';
import '../theme/app_theme.dart';
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models/video_item.dart';
import '../models/iptv_channel.dart';
import '../services/live_session.dart';
import '../services/playback_failure.dart';
import '../services/vod_playback.dart';
import '../services/live_playback.dart';
import '../models/watch_history.dart';
import '../services/app_controller.dart';
import '../services/stream_probe_service.dart';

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
       routes = const [];

  const PlayerScreen.live({
    super.key,
    required this.controller,
    required String title,
    required this.channel,
    this.routes = const [],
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

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  LiveSession? _live;
  late final Player _player;
  late final VideoController _videoController;

  late VideoItem? _activeItem;
  late List<VideoItem> _variants;
  late Map<String, StreamProbeResult> _probeResults;

  late int _lineIndex;
  late int _episodeIndex;
  late double _speed;
  bool _isLandscape = false;
  final _videoKey = GlobalKey<VideoState>();
  bool get _windows => !kIsWeb && Platform.isWindows;
  bool _isLoadingMedia = true;
  bool _isBuffering = false;
  bool _showSlowSourceBanner = false;
  bool _didSkipIntroForEpisode = false;
  bool _triggeredOutroNext = false;
  bool _hasStartedPlayback = false;
  String? _errorMessage;

  List<QualityOption> _qualityOptions = const [];
  QualityOption? _selectedQuality;

  StreamSubscription<Duration>? _posSub;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _completedSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<VideoParams>? _videoParamsSub;
  StreamSubscription<bool>? _bufferingSub;
  Timer? _tvTimer;
  bool _showGuide = false;
  void _guide() {
    _showGuide = true;
    _tvTimer?.cancel();
    _tvTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _showGuide = false);
    });
  }

  Timer? _progressSaveTimer;
  Timer? _stallTimer;
  AppLifecycleListener? _lifecycle;
  Timer? _monitor;
  final _session = VodSession();
  VodHealth get _health => _session.health;
  final _stats = ValueNotifier<String>('等待播放数据');
  Set<String> get _tried => _session.tried;
  final _startup = VideoStartup();
  String? _failure;
  bool _opening = false, _checking = false, _failed = false, _prepared = false;
  int _resume = 0, _ahead = 0;
  int get _position =>
      _opening || _player.state.position == Duration.zero
          ? _resume
          : _player.state.position.inMilliseconds;
  bool get _atEnd =>
      _hasStartedPlayback &&
      (_player.state.duration == Duration.zero ||
          _player.state.duration.inMilliseconds - _resume <= 3000);
  bool get _currentMediaReady => mounted && !_opening && !_health.stopped;

  Future<void>? _playerConfigReady;
  String? _activeRawUrl;
  int get _openEpoch => _session.epoch;
  int _lastSavedPosMs = -1;
  int _lastSavedLineIndex = -1;
  int _lastSavedEpisodeIndex = -1;

  static const _speedOptions = <double>[0.75, 1.0, 1.25, 1.5, 2.0, 3.0];

  VideoPlayLine? get _currentLine {
    final item = _activeItem;
    if (item == null || item.playLines.isEmpty) return null;
    if (_lineIndex < 0 || _lineIndex >= item.playLines.length) return null;
    return item.playLines[_lineIndex];
  }

  VideoEpisode? get _currentEpisode {
    final line = _currentLine;
    if (line == null || line.episodes.isEmpty) return null;
    if (_episodeIndex < 0 || _episodeIndex >= line.episodes.length) return null;
    return line.episodes[_episodeIndex];
  }

  String get _headerTitle {
    if (widget.isLive) return widget.liveTitle ?? '电视直播';
    final ep = _currentEpisode;
    final title = _activeItem?.title ?? '';
    return ep != null ? '$title · ${ep.title}' : title;
  }

  /// 当前视频流是否存在多个可切换的清晰度档位（排除“自动”项）
  bool get _hasMultipleQualities =>
      _qualityOptions.where((o) => !o.isAuto).length > 1;

  bool get _pinned => _session.pinned;
  set _pinned(bool v) => _session.pinned = v;
  void _stageChange() {
    if (_hasStartedPlayback && !_opening) {
      _session.stage((
        item: _activeItem!,
        line: _lineIndex,
        episode: _episodeIndex,
        position: _position,
        raw: _activeRawUrl,
        options: _qualityOptions,
        quality: _selectedQuality,
        pinned: _pinned,
      ));
    }
  }

  Future<void> _restore(PlaybackPoint old) async {
    setState(() {
      _activeItem = old.item;
      _lineIndex = old.line;
      _episodeIndex = old.episode;
      _qualityOptions = old.options;
      _selectedQuality = old.quality;
    });
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('新线路未能播放，正在恢复原线路')));
    await _openCurrentMedia(
      resumeMs: old.position,
      overrideUrl: old.raw,
      keepQualityOptions: true,
    );
  }

  final _sourceUpdates = ValueNotifier<int>(0);
  bool _finding = false;
  Future<void> _findSources() async {
    if (_finding || _activeItem == null) return;
    _finding = true;
    _sourceUpdates.value++;
    try {
      await widget.controller.cms.discoverAlternates(
        _activeItem!,
        widget.controller.enabledSources,
        (found) {
          if (!mounted) return;
          final ids = _variants.map((v) => v.uniqueKey).toSet();
          final extra = found.where((v) => ids.add(v.uniqueKey)).toList();
          if (extra.isEmpty) return;
          setState(() => _variants.addAll(extra));
          _sourceUpdates.value++;
        },
      );
    } finally {
      if (mounted) {
        _finding = false;
        _sourceUpdates.value++;
      }
    }
  }

  String get _activeQualityButtonText {
    if (_selectedQuality != null) return _selectedQuality!.label;
    final item = _activeItem;
    if (item != null) {
      final probe = _probeResults[item.uniqueKey];
      if (probe != null && probe.qualityLabel != '默认') {
        return probe.qualityLabel;
      }
    }
    return '清晰度';
  }

  @override
  void initState() {
    super.initState();
    if (AppTheme.television) {
      _isLandscape = true;
      _guide();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    if (_windows) HardwareKeyboard.instance.addHandler(_fullscreenShortcut);
    _activeItem = widget.item;
    _variants =
        widget.variants.isNotEmpty
            ? List<VideoItem>.from(widget.variants)
            : (widget.item != null ? [widget.item!] : []);
    _probeResults = Map<String, StreamProbeResult>.from(widget.probeResults);
    _lineIndex = widget.lineIndex;
    _episodeIndex = widget.episodeIndex;
    _speed = widget.isLive ? 1.0 : widget.controller.settings.defaultSpeed;

    final isWindows = !kIsWeb && Platform.isWindows;
    _player = Player(
      configuration: PlayerConfiguration(
        bufferSize:
            widget.isLive
                ? (isWindows ? 96 * 1024 * 1024 : 64 * 1024 * 1024)
                : (isWindows ? 128 * 1024 * 1024 : 64 * 1024 * 1024),
      ),
    );
    _videoController = VideoController(_player);
    if (widget.isLive) {
      _isLoadingMedia = false;
      _live = LiveSession(
        _player,
        widget.controller,
        widget.channel!,
        widget.routes,
        () {
          if (mounted) {
            setState(
              () => _errorMessage = _live?.failure ?? '直播长时间没有播放进度，请重试或切换线路',
            );
          }
        },
      );
      unawaited(_live!.start());
      return;
    }
    _lifecycle = AppLifecycleListener(
      onHide: () {
        if (_currentMediaReady) unawaited(_saveCurrentProgress(force: true));
      },
    );
    _pinned = widget.manualChoice;
    unawaited(_findSources());
    _playerConfigReady = _configureNativePlayer();

    _bufferingSub = _player.stream.buffering.listen((buffering) {
      if (!mounted) return;
      if (buffering) {
        _stallTimer ??= Timer(const Duration(seconds: 7), () {
          if (mounted && _isBuffering && _errorMessage == null) {
            setState(() {
              _showSlowSourceBanner = true;
            });
          }
        });
      } else {
        _stallTimer?.cancel();
        _stallTimer = null;
      }
      if (_isBuffering != buffering || (!buffering && _showSlowSourceBanner)) {
        setState(() {
          _isBuffering = buffering;
          if (!buffering) {
            _showSlowSourceBanner = false;
          }
        });
      }
    });

    _monitor = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _checkPlayback(),
    );
    _errorSub = _player.stream.error.listen((e) {
      final failure = playbackFailure(e);
      if (mounted &&
          !_health.stopped &&
          !_hasStartedPlayback &&
          failure != null) {
        _failure = failure;
        _failed = true;
      }
    });

    _playingSub = _player.stream.playing.listen((playing) {
      if (!_currentMediaReady) return;
      if (playing &&
          (_hasStartedPlayback ||
              _player.state.position > Duration.zero ||
              (_player.state.videoParams.h ?? 0) > 0)) {
        _markPlaybackActive();
      } else if (!playing && _hasStartedPlayback && !widget.isLive) {
        _saveCurrentProgress(force: true, notify: true);
      }
    });

    _videoParamsSub = _player.stream.videoParams.listen((params) {
      if (!_currentMediaReady) return;
      final w = params.w ?? 0;
      final h = params.h ?? 0;
      if (h > 0 && _player.state.playing) {
        _markPlaybackActive();
      }
      final rawUrl = _activeRawUrl;
      if (h > 0 && rawUrl != null && !widget.isLive) {
        widget.controller.probe.updateResolvedResolution(rawUrl, w, h);
        final updated = widget.controller.probe.getCached(rawUrl);
        if (updated != null && mounted && _activeItem != null) {
          setState(() {
            _probeResults[_activeItem!.uniqueKey] = updated;
          });
        }
      }
    });

    _posSub = _player.stream.position.listen((pos) {
      if (!_currentMediaReady) return;
      if (pos > Duration.zero) {
        _resume = pos.inMilliseconds;
        _failed = false;
        _markPlaybackActive();
      }
      if (!widget.isLive) {
        _handlePositionUpdate(pos);
      }
    });

    if (!widget.isLive) {
      _completedSub = _player.stream.completed.listen((completed) {
        if (_currentMediaReady &&
            !_replaying &&
            completed &&
            _atEnd &&
            widget.controller.settings.autoPlayNext) {
          _playNextEpisodeIfAvailable();
        }
      });
      _progressSaveTimer = Timer.periodic(
        const Duration(seconds: 8),
        (_) => _saveCurrentProgress(notify: false),
      );
    }

    _openCurrentMedia(resumeMs: widget.initialPositionMs);
  }

  int _match(VideoPlayLine line) =>
      _currentEpisode == null
          ? -1
          : matchingEpisode(
            _currentEpisode!,
            line.episodes,
            singleton: _currentLine?.episodes.length == 1,
          );
  void _unmatched() => ScaffoldMessenger.of(
    context,
  ).showSnackBar(const SnackBar(content: Text('该线路没有匹配的剧集，已保留当前播放')));

  Future<void> _checkPlayback() async {
    if (!_currentMediaReady || _checking || _currentEpisode == null) return;
    if ([
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.detached,
    ].contains(WidgetsBinding.instance.lifecycleState)) {
      return;
    }
    final epoch = _openEpoch;
    _checking = true;
    try {
      final state = _player.state;
      if (state.completed && _atEnd) return;
      final platform = _player.platform;
      Future<String> read(String key) async {
        if (!mounted || platform is! NativePlayer) return '';
        try {
          return await platform.getProperty(key);
        } catch (_) {
          return '';
        }
      }

      final idle = await read('idle-active') == 'yes';
      final paused =
          !state.completed &&
          !_failed &&
          !idle &&
          !state.playing &&
          await read('pause') == 'yes';
      final bytes = double.tryParse(await read('cache-speed'));
      final rate = double.tryParse(await read('video-bitrate'));
      final cache = double.tryParse(await read('demuxer-cache-duration'));
      final hw = await read('hwdec-current');
      if (!mounted || epoch != _openEpoch) return;
      final speed = (bytes ?? 0) * 8;
      final poor =
          cache != null && cache < 4 && rate != null && speed < rate * _speed;
      final noVideo = _startup.stalled(
        paused: paused,
        videoTrack: state.tracks.video.any(
          (t) => t.id != 'no' && t.id != 'auto',
        ),
        height: state.videoParams.h ?? 0,
        position: state.position,
      );
      if (noVideo) _failure = '视频解码未能启动';
      final recover = _health.sample(
        position: state.position,
        paused: paused,
        failed: noVideo || _failed || idle || state.completed,
        starving: poor,
      );
      if (_health.stopped) {
        unawaited(_saveCurrentProgress(force: true));
        setState(() {
          _errorMessage = '${_failure ?? "长时间没有播放进度"}，请重试或切换线路';
          _isLoadingMedia = false;
        });
        await _player.stop();
        return;
      }
      if (recover) {
        if (noVideo && platform is NativePlayer && _windows) {
          await platform.setProperty('hwdec', 'no');
          if (!mounted || epoch != _openEpoch) return;
        }
        widget.controller.probe.reportStall(_activeItem!.sourceId);
        await _recoverVod(epoch);
        return;
      }
      if (_health.stable == 2 && platform is NativePlayer) {
        await platform.setProperty('cache-pause-wait', '3');
        if (!mounted || epoch != _openEpoch) return;
      }
      if (_health.stable == 30) {
        _tried
          ..clear()
          ..add(_activeRawUrl!);
      }
      if (!paused && platform is NativePlayer && _health.stable % 5 == 3) {
        final target =
            _health.slow >= 3
                ? 20
                : speed > (rate ?? 0) * 1.5
                ? (Platform.isWindows ? 120 : 60)
                : 40;
        if (target != _ahead) {
          _ahead = target;
          await platform.setProperty('demuxer-readahead-secs', '$target');
          if (!mounted || epoch != _openEpoch) return;
          await platform.setProperty('cache-secs', '$target');
        }
      }
      if (!mounted || epoch != _openEpoch) return;
      final line = _currentLine;
      final remaining = state.duration - state.position;
      if (!_prepared &&
          !paused &&
          widget.controller.settings.autoPlayNext &&
          line != null &&
          _episodeIndex + 1 < line.episodes.length &&
          remaining.inSeconds > 0 &&
          remaining.inSeconds <
              60 + widget.controller.settings.skipOutroSeconds &&
          (cache ?? 0) > 8) {
        _prepared = true;
        unawaited(
          widget.controller.probe.probeUrl(
            line.episodes[_episodeIndex + 1].url,
            fallbackItem: _activeItem,
          ),
        );
      }
      String mb(double? b) =>
          b == null ? '—' : '${(b / 1000000).toStringAsFixed(2)} Mbps';
      final v = state.videoParams;
      _stats.value =
          '${_activeItem?.sourceName} · ${line?.name}\n画面  ${v.w ?? "—"} × ${v.h ?? "—"}\n下载  ${mb(bytes == null ? null : speed)}\n视频码率  ${mb(rate)}\n缓存  ${cache?.toStringAsFixed(1) ?? "—"} 秒\n解码  ${hw == "no"
              ? "软件解码"
              : hw.isEmpty
              ? "—"
              : hw}\n卡顿  ${_health.stalls} 次 · 恢复尝试  ${_health.failures}/3';
    } finally {
      _checking = false;
    }
  }

  Future<void> _recoverVod(int epoch) async {
    final pos = _position;
    final selection = _session.selection;
    final current = _currentEpisode!;
    final old = _session.rollback();
    if (old != null) {
      await _restore(old);
      return;
    }
    if (_pinned ||
        (_health.failures == 1 &&
            widget.controller.settings.adFilterEnabled &&
            _failure != null)) {
      await _openCurrentMedia(
        resumeMs: pos,
        overrideUrl: _activeRawUrl,
        keepQualityOptions: true,
        recovery: true,
        direct: true,
      );
      return;
    }
    final height = _player.state.videoParams.h ?? 0;
    final lower = _qualityOptions.where(
      (q) =>
          !q.isAuto &&
          !_tried.contains(q.url) &&
          (height == 0 || q.height < height),
    );
    if (lower.isNotEmpty && (_selectedQuality?.isAuto ?? true)) {
      final q = lower.last;
      _selectedQuality = q;
      await _openCurrentMedia(
        resumeMs: pos,
        overrideUrl: q.url,
        keepQualityOptions: true,
        recovery: true,
      );
      return;
    }
    var requests = 0;
    final wasPlaying = _player.state.playing;
    for (var item in [
      _activeItem!,
      ..._variants.where((v) => v.uniqueKey != _activeItem!.uniqueKey),
    ]) {
      if (!mounted || epoch != _openEpoch || selection != _session.selection) {
        return;
      }
      if (!item.hasPlayableLines) {
        final src = widget.controller.findSourceById(item.sourceId);
        if (src == null || requests++ >= 2) continue;
        try {
          item = await widget.controller.cms
              .fetchDetail(src, item)
              .timeout(const Duration(seconds: 3));
        } catch (_) {
          continue;
        }
        if (!mounted ||
            epoch != _openEpoch ||
            selection != _session.selection ||
            (wasPlaying &&
                !_player.state.playing &&
                !_player.state.completed) ||
            _player.state.position.inMilliseconds > pos + 500) {
          return;
        }
      }
      for (final (i, line) in item.playLines.indexed) {
        final ep = _match(line);
        if (ep < 0 ||
            !line.episodes[ep].isDirectPlayable ||
            _tried.contains(line.episodes[ep].url) ||
            line.episodes[ep].url == current.url) {
          continue;
        }
        _saveCurrentProgress(force: true);
        setState(() {
          _activeItem = item;
          _lineIndex = i;
          _episodeIndex = ep;
        });
        await _openCurrentMedia(resumeMs: pos, recovery: true);
        return;
      }
    }
    if (mounted &&
        epoch == _openEpoch &&
        selection == _session.selection &&
        (!wasPlaying || _player.state.playing || _player.state.completed) &&
        _position <= pos + 500) {
      await _openCurrentMedia(resumeMs: pos, recovery: true, direct: true);
    }
  }

  void _showStats() => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder:
        (_) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ValueListenableBuilder<String>(
              valueListenable: _stats,
              builder:
                  (_, value, _) =>
                      Text(value, style: const TextStyle(height: 1.8)),
            ),
          ),
        ),
  );
  void _tracks() {
    final state = _player.state;
    String label(String id, String? title, String? lang) =>
        id == 'auto'
            ? '自动'
            : id == 'no'
            ? '关闭'
            : [title, lang].whereType<String>().join(' ').trim().isEmpty
            ? '轨道 $id'
            : [title, lang].whereType<String>().join(' ');
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder:
          (sheet) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                const ListTile(title: Text('音轨')),
                for (final t in state.tracks.audio)
                  ListTile(
                    selected: t.id == state.track.audio.id,
                    title: Text(label(t.id, t.title, t.language)),
                    onTap: () {
                      Navigator.pop(sheet);
                      _player.setAudioTrack(t);
                    },
                  ),
                const ListTile(title: Text('字幕')),
                for (final t in state.tracks.subtitle)
                  ListTile(
                    selected: t.id == state.track.subtitle.id,
                    title: Text(label(t.id, t.title, t.language)),
                    onTap: () {
                      Navigator.pop(sheet);
                      _player.setSubtitleTrack(t);
                    },
                  ),
              ],
            ),
          ),
    );
  }

  void _markPlaybackActive() {
    if ((_player.state.videoParams.h ?? 0) > 0 &&
        _player.state.position > Duration.zero) {
      _session.confirm();
    }
    _hasStartedPlayback = true;
    if (!mounted) return;
    if (_errorMessage != null || _isLoadingMedia) {
      setState(() {
        _errorMessage = null;
        _isLoadingMedia = false;
      });
    }
  }

  Future<void> _configureNativePlayer() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;

    final isWindows = !kIsWeb && Platform.isWindows;
    final readaheadSecs = isWindows ? '120' : '60';
    final streamLavfOpts =
        'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5,http_persistent=1';
    final props = <String, String>{
      'cache': 'yes',
      'cache-secs': readaheadSecs,
      'cache-pause': 'yes',
      'cache-pause-initial': 'yes',
      'cache-pause-wait': '1',
      'demuxer-readahead-secs': readaheadSecs,
      'demuxer-max-back-bytes': '33554432',
      'network-timeout': '9',
      'stream-lavf-o': streamLavfOpts,
      'vd-lavc-threads': '0',
      'hr-seek': 'yes',
    };

    for (final entry in props.entries) {
      try {
        await platform.setProperty(entry.key, entry.value);
      } catch (_) {
        debugPrint("播放器参数设置失败 ${entry.key}");
      }
    }
  }

  Future<void> _openCurrentMedia({
    int resumeMs = 0,
    String? overrideUrl,
    bool keepQualityOptions = false,
    bool recovery = false,
    bool direct = false,
  }) async {
    if (widget.isLive) {
      _retryLive();
      return;
    }
    final epoch = _session.begin(recovery: recovery);
    _opening = true;
    _failure = null;
    _startup.reset();
    _failed = false;
    _prepared = false;
    _resume = resumeMs;

    _lastSavedPosMs = -1;
    _stats.value = '正在连接';
    _stallTimer?.cancel();
    _stallTimer = null;
    _hasStartedPlayback = false;
    if (!widget.isLive) widget.controller.adFilter.clearPrefetchCache();

    setState(() {
      _isLoadingMedia = true;
      _isBuffering = false;
      _showSlowSourceBanner = false;
      _errorMessage = null;
      _didSkipIntroForEpisode = false;
      _triggeredOutroNext = false;
      if (!keepQualityOptions) {
        _qualityOptions = const [];
        _selectedQuality = null;
      }
    });

    final rawUrl = overrideUrl ?? (_currentEpisode?.url ?? '');
    _activeRawUrl = rawUrl;
    _tried.add(rawUrl);
    if (rawUrl.isEmpty) {
      _opening = false;
      _health.stopped = true;
      setState(() {
        _isLoadingMedia = false;
        _errorMessage = '未找到可播放地址';
      });
      return;
    }

    await _playerConfigReady;
    if (!mounted || epoch != _openEpoch) return;

    final finalUrl = await widget.controller.adFilter.wrapUrlIfNeeded(
      rawUrl,
      enabled:
          !direct &&
          widget.controller.settings.adFilterEnabled &&
          widget.controller.probe.getCached(rawUrl)?.hasSuspectedAds != false,
      prefetchSegments: false,
    );
    if (!mounted || epoch != _openEpoch) return;

    Duration? startAt;
    if (!widget.isLive) {
      final targetMs = resumeMs;
      if (targetMs > 0) {
        _didSkipIntroForEpisode = true;
        startAt = Duration(milliseconds: targetMs);
      }
    }

    try {
      if (_player.platform case final NativePlayer native) {
        await native.setProperty('cache-pause-wait', '1');
        if (!mounted || epoch != _openEpoch) return;
      }
      await _session.open(
        epoch,
        () => _player.open(
          Media(
            finalUrl,
            start: startAt,
            httpHeaders: const {
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
            },
          ),
        ),
      );
      if (!mounted || epoch != _openEpoch) return;
      if (!widget.isLive) {
        await _player.setRate(_speed);
      }

      if (!mounted || epoch != _openEpoch) return;
      if (mounted && epoch == _openEpoch) {
        setState(() {
          _opening = false;
          _isLoadingMedia = false;
        });
      }

      // 起播后再做清晰度探针；若已有缓存直接复用，否则延后执行避免与首帧切片抢带宽
      if (!widget.isLive && !keepQualityOptions) {
        final cached = widget.controller.probe.getCached(rawUrl);
        if (cached != null) {
          _applyProbeResult(cached);
        } else {
          unawaited(
            Future<void>.delayed(const Duration(seconds: 2)).then((_) async {
              if (!mounted || epoch != _openEpoch) return;
              await _probeCurrentEpisodeQuality(rawUrl, epoch);
            }),
          );
        }
      }
    } catch (e) {
      if (mounted && epoch == _openEpoch) {
        setState(() {
          _isLoadingMedia = false;
          _opening = false;
          _failed = true;
        });
      }
    }
  }

  void _applyProbeResult(StreamProbeResult result) {
    if (!mounted) return;
    final item = _activeItem;
    setState(() {
      if (item != null) {
        _probeResults[item.uniqueKey] = result;
      }
      _qualityOptions = result.qualityOptions;
      if (_qualityOptions.isNotEmpty) {
        _selectedQuality = _qualityOptions.first;
      }
    });
  }

  Future<void> _probeCurrentEpisodeQuality(String episodeUrl, int epoch) async {
    final item = _activeItem;
    final result = await widget.controller.probe.probeUrl(
      episodeUrl,
      fallbackItem: item,
    );
    if (!mounted || epoch != _openEpoch) return;
    _applyProbeResult(result);
  }

  void _handlePositionUpdate(Duration pos) {
    if (_replaying || _session.switching) return;
    final settings = widget.controller.settings;
    final dur = _player.state.duration;

    if (!_didSkipIntroForEpisode &&
        settings.skipIntroSeconds > 0 &&
        dur.inSeconds > settings.skipIntroSeconds + 15 &&
        pos.inSeconds < settings.skipIntroSeconds) {
      _didSkipIntroForEpisode = true;
      _player.seek(Duration(seconds: settings.skipIntroSeconds));
      return;
    }

    if (!_triggeredOutroNext &&
        settings.autoPlayNext &&
        settings.skipOutroSeconds > 0 &&
        dur.inSeconds > settings.skipOutroSeconds + 30) {
      final remaining = dur.inSeconds - pos.inSeconds;
      if (remaining > 0 && remaining <= settings.skipOutroSeconds) {
        _triggeredOutroNext = true;
        _playNextEpisodeIfAvailable();
      }
    }
  }

  void _playNextEpisodeIfAvailable() {
    final line = _currentLine;
    if (line == null) return;
    if (_episodeIndex + 1 < line.episodes.length) {
      _saveCurrentProgress(force: true);
      setState(() {
        _session.confirm();
        _replaying = false;
        _episodeIndex += 1;
      });
      _openCurrentMedia();
    }
  }

  void _switchEpisode(int newIndex) {
    final line = _currentLine;
    if (line == null || newIndex < 0 || newIndex >= line.episodes.length) {
      return;
    }
    _saveCurrentProgress(force: true, notify: true);
    setState(() {
      _session.confirm();
      _replaying = false;
      _episodeIndex = newIndex;
    });
    _openCurrentMedia();
  }

  void _switchLine(int newLineIndex) {
    final item = _activeItem;
    if (item == null ||
        newLineIndex < 0 ||
        newLineIndex >= item.playLines.length) {
      return;
    }
    final targetLine = item.playLines[newLineIndex];
    if (targetLine.episodes.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${targetLine.name} 暂无可播放剧集')));
      return;
    }
    final currentPosMs = _position;
    _saveCurrentProgress(force: true, notify: true);
    final clampedEp = _match(targetLine);
    if (clampedEp < 0) {
      _unmatched();
      return;
    }
    _stageChange();
    setState(() {
      _pinned = true;
      _lineIndex = newLineIndex;
      _episodeIndex = clampedEp;
    });
    _openCurrentMedia(resumeMs: currentPosMs);
  }

  Future<void> _switchQualityOption(QualityOption option) async {
    final currentPosMs = _position;
    _stageChange();
    setState(() {
      _pinned = true;
      _selectedQuality = option;
    });
    await _openCurrentMedia(
      resumeMs: currentPosMs,
      overrideUrl: option.url,
      keepQualityOptions: true,
    );
  }

  Future<void> _switchVariantSource(int variantIndex) async {
    if (variantIndex < 0 || variantIndex >= _variants.length) return;
    final ticket = ++_session.selection;
    var target = _variants[variantIndex];

    if (!target.hasPlayableLines) {
      final src = widget.controller.findSourceById(target.sourceId);
      if (src != null) {
        try {
          target = await widget.controller.cms.fetchDetail(src, target);
          if (!mounted || ticket != _session.selection) return;
          _variants[variantIndex] = target;
        } catch (_) {
          debugPrint("备用源详情加载失败");
        }
      }
    }

    if (!mounted || ticket != _session.selection) return;
    if (!target.hasPlayableLines) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${target.sourceName} 暂无可播放地址')));
      return;
    }

    final validLineIndex = target.playLines.indexWhere((l) => _match(l) >= 0);
    if (validLineIndex < 0) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('该源没有匹配的剧集')));
      return;
    }

    _saveCurrentProgress(force: true, notify: true);
    final currentPosMs = _position;
    final targetLine = target.playLines[validLineIndex];
    final clampedEp = _match(targetLine);
    _stageChange();
    setState(() {
      _activeItem = target;
      _pinned = true;
      _lineIndex = validLineIndex;
      _episodeIndex = clampedEp;
    });
    await _openCurrentMedia(resumeMs: currentPosMs);
  }

  Future<void> _showQualityAndSourceSheet() async {
    unawaited(_findSources());
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder:
          (ctx) => ValueListenableBuilder<int>(
            valueListenable: _sourceUpdates,
            builder: (ctx, _, __) {
              return SafeArea(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  children: [
                    if (_hasMultipleQualities) ...[
                      Text(
                        '当前源画质档位',
                        style: Theme.of(ctx).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children:
                            _qualityOptions.map((opt) {
                              final selected = _selectedQuality?.url == opt.url;
                              return ChoiceChip(
                                label: Text(opt.label),
                                selected: selected,
                                onSelected: (_) {
                                  Navigator.pop(ctx);
                                  _switchQualityOption(opt);
                                },
                              );
                            }).toList(),
                      ),
                      const SizedBox(height: 18),
                    ],
                    if (_finding) const LinearProgressIndicator(),
                    if (_variants.isNotEmpty) ...[
                      Text(
                        '《${_activeItem!.title}》 · 切换资源站',
                        style: Theme.of(ctx).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      ...List<Widget>.generate(_variants.length, (i) {
                        final v = _variants[i];
                        final probe =
                            _probeResults[v.uniqueKey] ??
                            StreamProbeService.estimateFromMetadata(v);
                        final isCurrent = _activeItem?.uniqueKey == v.uniqueKey;
                        return ListTile(
                          dense: true,
                          selected: isCurrent,
                          leading: Icon(
                            probe.hasSuspectedAds
                                ? Icons.warning_amber_rounded
                                : Icons.verified_outlined,
                            color:
                                probe.hasSuspectedAds
                                    ? Colors.orangeAccent
                                    : Colors.tealAccent,
                          ),
                          title: Text('#${i + 1} ${v.sourceName}'),
                          subtitle: Text(
                            [
                              probe.hasSuspectedAds ? '疑似含广告' : '无广告优先',
                              probe.qualityLabel,
                              if (probe.probed && probe.latencyMs < 9000)
                                '${probe.latencyMs}ms',
                            ].join(' · '),
                          ),
                          trailing:
                              isCurrent
                                  ? const Icon(Icons.check_circle, size: 18)
                                  : const Text('切换'),
                          onTap: () {
                            Navigator.pop(ctx);
                            if (!isCurrent) {
                              _switchVariantSource(i);
                            }
                          },
                        );
                      }),
                    ],
                    TextButton.icon(
                      onPressed:
                          _finding
                              ? null
                              : () {
                                widget.controller.cms.refreshTitle(
                                  _activeItem!.title,
                                );
                                _findSources();
                              },
                      icon: const Icon(Icons.refresh),
                      label: const Text('重新查找资源站'),
                    ),
                  ],
                ),
              );
            },
          ),
    );
  }

  late bool _replaying = widget.replay;
  WatchHistoryEntry _snapshot(int posMs, int durMs) => WatchHistoryEntry(
    key: _activeItem!.uniqueKey,
    sourceId: _activeItem!.sourceId,
    sourceName: _activeItem!.sourceName,
    vodId: _activeItem!.vodId,
    title: _activeItem!.title,
    year: _activeItem!.year,
    typeName: _activeItem!.typeName,
    posterUrl: _activeItem!.posterUrl,
    lineIndex: _lineIndex,
    episodeIndex: _episodeIndex,
    episodeTitle: _currentEpisode!.title,
    playUrl: _currentEpisode!.url,
    positionMs: posMs,
    durationMs: durMs,
    updatedAtMs: DateTime.now().millisecondsSinceEpoch,
  );
  Future<void> _remember() async {
    final host = ScaffoldMessenger.of(context);
    void toast(String message) {
      if (!mounted) return;
      host
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(message),
            duration: const Duration(seconds: 2),
          ),
        );
    }

    if (!_currentMediaReady ||
        !_hasStartedPlayback ||
        _currentEpisode == null ||
        _activeItem == null) {
      toast('画面开始播放后就能记录');
      return;
    }
    final m = Moment(
      _snapshot(
        _player.state.position.inMilliseconds,
        _player.state.duration.inMilliseconds,
      ),
    );
    if (widget.controller.moments.any((v) => v.id == m.id)) {
      toast('这一幕已经收藏');
      return;
    }
    final ok = await widget.controller.updateMoment(m);
    toast(ok ? '已留住 ${m.time} · 在收藏的「瞬间」里重看' : '未能保存，请重试');
  }

  Future<void> _saveCurrentProgress({
    bool force = false,
    bool notify = true,
  }) async {
    if (_session.switching ||
        _replaying ||
        _opening ||
        !_hasStartedPlayback ||
        widget.isLive ||
        _activeItem == null ||
        _currentEpisode == null) {
      return;
    }
    final posMs = _position;
    final durMs = _player.state.duration.inMilliseconds;
    if (posMs <= 0) return;

    if (!force &&
        _lastSavedLineIndex == _lineIndex &&
        _lastSavedEpisodeIndex == _episodeIndex &&
        (posMs - _lastSavedPosMs).abs() < 5000) {
      return;
    }

    _lastSavedPosMs = posMs;
    _lastSavedLineIndex = _lineIndex;
    _lastSavedEpisodeIndex = _episodeIndex;

    await widget.controller.saveWatchProgress(
      _snapshot(posMs, durMs),
      notify: notify,
    );
  }

  bool _fullscreenShortcut(KeyEvent event) {
    if (!mounted ||
        event is! KeyDownEvent ||
        !(event.logicalKey == LogicalKeyboardKey.f11 ||
            (!widget.isLive &&
                event.logicalKey == LogicalKeyboardKey.keyM &&
                !HardwareKeyboard.instance.isControlPressed))) {
      return false;
    }
    final video = _videoKey.currentState;
    if (video == null ||
        (!video.isFullscreen() && ModalRoute.of(context)?.isCurrent != true)) {
      return false;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyM) {
      _remember();
      return true;
    }
    unawaited(video.toggleFullscreen());
    return true;
  }

  Future<void> _toggleLandscape() async {
    if (_windows) {
      await _videoKey.currentState?.toggleFullscreen();
      return;
    }
    final nextLandscape = !_isLandscape;
    setState(() {
      _isLandscape = nextLandscape;
    });
    if (AppTheme.television) {
      if (nextLandscape) _guide();
      return;
    }
    final isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    if (nextLandscape) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await SystemChrome.setPreferredOrientations([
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

  Future<void> _changeSpeed(double nextSpeed) async {
    setState(() {
      _speed = nextSpeed;
    });
    await _player.setRate(nextSpeed);
  }

  @override
  void dispose() {
    _lifecycle?.dispose();

    if (_windows) HardwareKeyboard.instance.removeHandler(_fullscreenShortcut);
    _monitor?.cancel();
    _sourceUpdates.dispose();
    _stats.dispose();
    _live?.dispose();
    _stallTimer?.cancel();
    _tvTimer?.cancel();
    _progressSaveTimer?.cancel();
    _posSub?.cancel();
    _playingSub?.cancel();
    _completedSub?.cancel();
    _errorSub?.cancel();
    _videoParamsSub?.cancel();
    _bufferingSub?.cancel();
    if (!widget.isLive) widget.controller.adFilter.clearPrefetchCache();
    _saveCurrentProgress(force: true, notify: true);
    _session.invalidate();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (!AppTheme.television) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final line = _currentLine;
    final hasNext =
        !widget.isLive &&
        line != null &&
        _episodeIndex + 1 < line.episodes.length;

    return PopScope(
      canPop: !_isLandscape,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _isLandscape) {
          _toggleLandscape();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar:
            _isLandscape
                ? null
                : AppBar(
                  backgroundColor: Colors.black,
                  foregroundColor: Colors.white,
                  title: Text(
                    _headerTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 16),
                  ),
                  actions: [
                    if (!widget.isLive &&
                        _hasMultipleQualities &&
                        MediaQuery.sizeOf(context).width > 600)
                      TextButton.icon(
                        onPressed: _showQualityAndSourceSheet,
                        icon: const Icon(
                          Icons.hd_outlined,
                          size: 18,
                          color: Colors.white,
                        ),
                        label: Text(
                          _activeQualityButtonText,
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),
                    if (!widget.isLive)
                      PopupMenuButton<double>(
                        tooltip: '倍速',
                        initialValue: _speed,
                        onSelected: _changeSpeed,
                        itemBuilder:
                            (_) =>
                                _speedOptions
                                    .map(
                                      (s) => PopupMenuItem<double>(
                                        value: s,
                                        child: Text('${s}x'),
                                      ),
                                    )
                                    .toList(),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Center(
                            child: Text(
                              '${_speed}x',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    IconButton(
                      tooltip: _windows ? '全屏 (F11)' : '横屏全屏',
                      onPressed: _toggleLandscape,
                      icon: Icon(
                        _windows
                            ? Icons.fullscreen
                            : Icons.screen_rotation_outlined,
                      ),
                    ),
                  ],
                ),
        body: LayoutBuilder(
          builder: (context, constraints) {
            if (_isLandscape) {
              if (AppTheme.television && _errorMessage == null) {
                return Focus(
                  autofocus: true,
                  onKeyEvent: (_, event) {
                    final key = event.logicalKey;
                    if (event is! KeyDownEvent) return KeyEventResult.ignored;
                    if ([
                      LogicalKeyboardKey.enter,
                      LogicalKeyboardKey.select,
                      LogicalKeyboardKey.mediaPlayPause,
                      LogicalKeyboardKey.gameButtonA,
                    ].contains(key)) {
                      _player.playOrPause();
                    } else if (!widget.isLive &&
                        (key == LogicalKeyboardKey.arrowLeft ||
                            key == LogicalKeyboardKey.arrowRight)) {
                      final ms =
                          _player.state.position.inMilliseconds +
                          (key == LogicalKeyboardKey.arrowLeft
                              ? -10000
                              : 10000);
                      _player.seek(
                        Duration(
                          milliseconds: ms.clamp(
                            0,
                            _player.state.duration.inMilliseconds,
                          ),
                        ),
                      );
                    } else if (key == LogicalKeyboardKey.arrowDown ||
                        key == LogicalKeyboardKey.arrowUp) {
                      _toggleLandscape();
                    } else {
                      return KeyEventResult.ignored;
                    }
                    return KeyEventResult.handled;
                  },
                  child: ExcludeFocus(child: _buildVideoSurface()),
                );
              }
              return _buildVideoSurface();
            }
            // 宽屏（如 Windows 桌面端）：采用左右分栏，避免 16:9 视频占满整个窗口高度把选集区挤没
            if (constraints.maxWidth >= 900) {
              return Row(
                children: [
                  Expanded(
                    child: Container(
                      color: Colors.black,
                      alignment: Alignment.center,
                      child: _buildVideoSurface(),
                    ),
                  ),
                  SizedBox(
                    width: 340,
                    child: Container(
                      color: scheme.surface,
                      child:
                          widget.isLive
                              ? _buildLiveInfoPanel(context)
                              : _buildVodControlPanel(context, hasNext),
                    ),
                  ),
                ],
              );
            }

            // 手机竖屏或较窄窗口：限制视频区域最大高度，确保下方选集区始终可见
            final maxVideoHeight = math.min(
              constraints.maxWidth * 9 / 16,
              constraints.maxHeight * 0.56,
            );
            return Column(
              children: [
                SizedBox(
                  width: constraints.maxWidth,
                  height: maxVideoHeight,
                  child: _buildVideoSurface(),
                ),
                Expanded(
                  child: Container(
                    color: scheme.surface,
                    child:
                        widget.isLive
                            ? _buildLiveInfoPanel(context)
                            : _buildVodControlPanel(context, hasNext),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildVideoSurface() {
    return Stack(
      fit: StackFit.expand,
      children: [
        Video(
          key: _windows ? _videoKey : null,
          controller: _videoController,
          controls:
              AppTheme.television ? NoVideoControls : AdaptiveVideoControls,
          wakelock: true,
          onEnterFullscreen:
              _windows
                  ? defaultEnterNativeFullscreen
                  : () async {
                    if (!_isLandscape && mounted) {
                      await _toggleLandscape();
                    }
                  },
          onExitFullscreen:
              _windows
                  ? defaultExitNativeFullscreen
                  : () async {
                    if (_isLandscape && mounted) {
                      await _toggleLandscape();
                    }
                  },
        ),
        if (_isLandscape && !AppTheme.television)
          Positioned(
            top: 12,
            left: 12,
            child: SafeArea(
              child: Row(
                children: [
                  IconButton.filledTonal(
                    onPressed: _toggleLandscape,
                    icon: const Icon(Icons.fullscreen_exit),
                  ),
                  if (!widget.isLive)
                    IconButton.filledTonal(
                      tooltip: "留住这一幕",
                      onPressed: _remember,
                      icon: const Icon(Icons.bookmark_add_outlined),
                    ),
                  if (!widget.isLive && _hasMultipleQualities) ...[
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(
                      onPressed: _showQualityAndSourceSheet,
                      icon: const Icon(Icons.hd_outlined, size: 16),
                      label: Text(_activeQualityButtonText),
                    ),
                  ],
                ],
              ),
            ),
          ),
        if (AppTheme.television && _isLandscape && _errorMessage == null)
          Positioned(
            bottom: 34,
            left: 32,
            right: 32,
            child: Center(
              child: StreamBuilder<bool>(
                stream: _player.stream.playing,
                initialData: _player.state.playing,
                builder: (_, state) {
                  if (!_showGuide && state.data == true) {
                    return const SizedBox.shrink();
                  }
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black87,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 14,
                      ),
                      child: Text(
                        widget.isLive
                            ? '确认键  播放 / 暂停     ↓  线路设置'
                            : '确认键  播放 / 暂停     ← →  快退 / 快进 10 秒     ↓  选集与换源',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        if (_isLoadingMedia) const Center(child: CircularProgressIndicator()),
        if (_showSlowSourceBanner && _errorMessage == null)
          Positioned(
            top: 12,
            right: 12,
            child: SafeArea(
              child: Material(
                color: Colors.black.withValues(alpha: 0.78),
                borderRadius: BorderRadius.circular(24),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.speed,
                        color: Colors.amberAccent,
                        size: 16,
                      ),
                      const SizedBox(width: 6),
                      const Text(
                        '当前线路较慢',
                        style: TextStyle(color: Colors.white, fontSize: 12),
                      ),
                      const SizedBox(width: 8),
                      if (!widget.isLive)
                        TextButton(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 28),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: _showQualityAndSourceSheet,
                          child: const Text('切源'),
                        )
                      else
                        TextButton(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 28),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed:
                              () => _openCurrentMedia(resumeMs: _position),
                          child: const Text('重连'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (_errorMessage != null)
          Container(
            color: Colors.black.withValues(alpha: 0.78),
            padding: const EdgeInsets.all(20),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.error_outline,
                    color: Colors.redAccent,
                    size: 36,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '播放失败：$_errorMessage',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    children: [
                      FilledButton.icon(
                        onPressed: () => _openCurrentMedia(resumeMs: _position),
                        icon: const Icon(Icons.refresh),
                        label: const Text('重试'),
                      ),
                      if (!widget.isLive)
                        OutlinedButton.icon(
                          onPressed: _showQualityAndSourceSheet,
                          icon: const Icon(Icons.swap_horiz),
                          label: const Text('切换其他源'),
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

  void _retryLive([int? index]) {
    if (_live!.busy) return;
    setState(() => _errorMessage = null);
    unawaited(_live!.open(route: index));
  }

  Widget _buildLiveInfoPanel(BuildContext context) {
    final live = _live!;
    return ListenableBuilder(
      listenable: live,
      builder:
          (context, _) => ListView(
            padding: const EdgeInsets.all(16),
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(widget.liveTitle!),
                subtitle: Text(
                  '${live.status} · 线路 ${live.index + 1}/${live.routes.length}${live.low ? " · 低码率优先" : ""}',
                ),
                trailing: IconButton(
                  tooltip: '重新连接',
                  onPressed: live.busy ? null : () => _retryLive(),
                  icon: const Icon(Icons.refresh),
                ),
              ),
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
                '起播目标 ${live.mode.start} 秒 · 卡顿后缓冲目标 ${live.mode.resume} 秒',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const Divider(height: 28),
              const Text('播放线路', style: TextStyle(fontWeight: FontWeight.bold)),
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
                  onTap: live.busy ? null : () => _retryLive(i),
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
          ),
    );
  }

  Widget _buildVodControlPanel(BuildContext context, bool hasNext) {
    final item = _activeItem!;
    final line = _currentLine;
    final adFilterOn = widget.controller.settings.adFilterEnabled;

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
            if (hasNext)
              FilledButton.tonalIcon(
                onPressed: _playNextEpisodeIfAvailable,
                icon: const Icon(Icons.skip_next, size: 18),
                label: const Text('下一集'),
              ),
          ],
        ),
        if (_replaying)
          const Text(
            '瞬间回放 · 不更新追剧进度',
            style: TextStyle(color: AppColors.primary),
          ),
        const SizedBox(height: 8),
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
              label: Text(_windows ? '留住这一幕 · M' : '留住这一幕'),
              onPressed: _remember,
            ),
            ActionChip(
              avatar: const Icon(Icons.swap_horiz, size: 18),
              label: Text(
                '换源 · ${item.sourceName}',
                overflow: TextOverflow.ellipsis,
              ),
              onPressed: _showQualityAndSourceSheet,
            ),
            FilterChip(
              label: const Text('自动切源'),
              selected: !_pinned,
              onSelected: (v) {
                setState(() {
                  _session.selection++;
                  _session.confirm();
                  _pinned = !v;
                });
                if (v && _health.stopped) {
                  _openCurrentMedia(resumeMs: _position);
                }
              },
            ),
            PopupMenuButton<int>(
              tooltip: '更多播放选项',
              onSelected: (i) {
                if (i == 0) {
                  _tracks();
                } else {
                  _showStats();
                }
              },
              itemBuilder:
                  (_) => const [
                    PopupMenuItem(value: 0, child: Text('音轨与字幕')),
                    PopupMenuItem(value: 1, child: Text('播放统计')),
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
                  selected: i == _lineIndex,
                  onSelected: (_) => _switchLine(i),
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
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < line.episodes.length; i++)
                ChoiceChip(
                  label: Text(line.episodes[i].title),
                  selected: i == _episodeIndex,
                  onSelected: (_) => _switchEpisode(i),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
