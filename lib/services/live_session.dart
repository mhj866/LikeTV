import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:media_kit/media_kit.dart';
import '../models/iptv_channel.dart';
import 'app_controller.dart';
import 'live_playback.dart';
import 'live_probe.dart';
import 'playback_failure.dart';

class LiveSession extends ChangeNotifier {
  LiveSession(
    this.player,
    this.app,
    this.channel,
    List<String> initial,
    this.onFailure,
  ) : routes = {channel.url, ...initial}.toList() {
    mode = LiveMode.values.firstWhere(
      (m) => m.name == app.storage.liveMode,
      orElse: () => LiveMode.balanced,
    );
    index = routes.indexOf(_best(routes));
  }
  String _id(String r) => '${routeId(key)}:${routeId(r)}';
  int _score(String r) {
    try {
      return app.storage.database?.score(
            _id(r),
            DateTime.now().millisecondsSinceEpoch,
          ) ??
          0;
    } catch (_) {
      return 0;
    }
  }

  void _report(bool success) {
    try {
      app.storage.database?.report(
        _id(url),
        success,
        DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {
      debugPrint('线路统计未保存');
    }
  }

  String _best(List<String> choices) {
    final saved = app.storage.preferredRoute(key);
    int rank(String r) {
      final ms = latency[r] ?? -2;
      return (ms == -1
              ? 30000
              : ms < 0
              ? 3000
              : ms) -
          _score(r) * 60 -
          (routeId(r) == saved ? 800 : 0);
    }

    return choices.reduce((a, b) => rank(a) <= rank(b) ? a : b);
  }

  final Player player;
  final AppController app;
  final IptvChannel channel;
  final List<String> routes;
  final VoidCallback onFailure;
  final health = LiveHealth();
  late LiveMode mode;
  int index = 0;
  String get key => '${channel.subscriptionId}_${channelKey(channel.name)}';
  String get url => routes[index];
  bool low = false,
      busy = false,
      _closed = false,
      _reading = false,
      _failed = false,
      stopped = false;
  Timer? _timer;
  final _startup = VideoStartup();
  String? failure;
  StreamSubscription<String>? _errors;
  int target = 0;
  final warnings = <String>{};
  String stats = '等待播放数据';
  String status = '正在连接';
  final tried = <String>{};
  final latency = <String, int>{};
  int generation = 0;
  final samples = <String, int>{};
  bool get foreground =>
      !const [
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.detached,
      ].contains(WidgetsBinding.instance.lifecycleState);

  Future<void> start() async {
    _errors = player.stream.error.listen((e) {
      final reason = playbackFailure(e);
      if (!_closed && !health.started && reason != null) {
        failure = reason;
        _failed = true;
      }
    });
    final discovery = _discover();
    final saved = app.storage.preferredRoute(key);
    if (saved != null && !routes.any((r) => routeId(r) == saved)) {
      await discovery.timeout(
        const Duration(milliseconds: 900),
        onTimeout: () {},
      );
      if (_closed || generation > 0) return _startTimer();
      final found = routes.indexWhere((r) => routeId(r) == saved);
      if (found >= 0) index = routes.indexOf(_best(routes));
    }
    await open();
    _startTimer();
  }

  void _startTimer() {
    if (!_closed) {
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    }
  }

  Future<void> _discover() async {
    unawaited(_probe());
    for (final sub in app.iptvSubscriptions) {
      if (_closed) return;
      if (!sub.isEnabled || sub.id == channel.subscriptionId) continue;
      try {
        final list = await app.m3u.backupChannels(
          sub,
          app.storage.loadLocalIptvContent,
        );
        if (_closed) return;
        for (final c in list) {
          if (sameChannel(channel, c) && !routes.contains(c.url)) {
            routes.add(c.url);
          }
        }
        unawaited(_probe());
        notifyListeners();
      } catch (_) {
        debugPrint('备用直播列表暂不可用');
      }
    }
  }

  int _probing = 0;
  Future<void> _probe() async {
    final pending =
        routes
            .where((r) => r != url && !latency.containsKey(r))
            .take((2 - _probing).clamp(0, 2))
            .toList();
    for (final r in pending) {
      latency[r] = -2;
      _probing++;
    }
    await Future.wait(
      pending.map((r) async {
        try {
          latency[r] = await liveLatency(r) ?? -2;
        } finally {
          _probing--;
        }
      }),
    );
    if (!_closed && pending.isNotEmpty) notifyListeners();
  }

  Future<String> read(String name) async {
    if (_closed) return '';
    try {
      return await (player.platform as NativePlayer).getProperty(name);
    } catch (_) {
      return '';
    }
  }

  Future<void> _apply(Map<String, String> props) async {
    for (final e in props.entries) {
      if (_closed) return;
      try {
        await (player.platform as NativePlayer).setProperty(e.key, e.value);
        final actual = await read(e.key);
        if (actual == e.value ||
            (num.tryParse(e.value) != null &&
                num.tryParse(actual) == num.tryParse(e.value))) {
          warnings.remove(e.key);
          continue;
        }
      } catch (_) {}
      if (warnings.add(e.key)) debugPrint('直播播放参数未能确认 ${e.key}');
    }
  }

  Future<void> setMode(LiveMode value) async {
    mode = value;
    unawaited(app.storage.saveLiveMode(mode.name));
    await _buffer();
    if (!_closed) notifyListeners();
  }

  Future<void> _buffer() async {
    // 关键修复：不能将 LiveHealth 的断流容忍秒数（7s/12s）直接塞给 mpv 的 cache-pause-wait！
    // 绝大多数直播 HLS 滑动窗口仅有 3 片 × 2s = 6s，超过窗口长度会导致轻微抖动后永久暂停憋死。
    final pauseWait = switch (mode) {
      LiveMode.fast => 1,
      LiveMode.balanced => 2,
      LiveMode.smooth => 3,
    };
    target = pauseWait;
    await _apply({
      'cache-pause-wait': '$pauseWait',
      'cache-secs': '${mode.ahead}',
      'demuxer-readahead-secs': '${mode.ahead}',
    });
  }

  Future<void> open({int? route, bool automatic = false}) async {
    if (_closed || busy) return;
    generation++;
    busy = true;
    _startup.reset();
    stopped = _failed = false;
    failure = null;
    if (!automatic) {
      tried.clear();
      low = false;
      try {
        if (player.platform case final NativePlayer native) {
          await native.setProperty('hwdec', 'auto-safe');
        }
      } catch (_) {}
    }
    if (route != null) index = route;
    samples[url] = 0;
    tried.add(url);
    health.opened(manual: !automatic);
    stats = '等待播放数据';
    status = automatic ? '自动恢复 ${health.attempts}/3' : '正在连接';
    notifyListeners();
    try {
      await _apply({
        'cache': 'yes',
        'cache-pause': 'yes',
        'cache-pause-initial': 'yes',
        'demuxer-max-back-bytes': '4194304',
        'network-timeout': '5',
        'hls-bitrate': low ? 'min' : 'max',
        'stream-lavf-o':
            'reconnect=1,reconnect_streamed=1,reconnect_delay_max=3',
      });
      await _buffer();
      if (_closed) return;
      await player
          .open(
            Media(
              url,
              httpHeaders: const {
                'User-Agent':
                    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
              },
            ),
          )
          .timeout(const Duration(seconds: 6));
    } on TimeoutException {
      failure = '直播连接超时';
      _failed = true;
    } catch (_) {
      _failed = true;
    } finally {
      busy = false;
      if (!_closed) notifyListeners();
    }
  }

  Future<void> _tick() async {
    if (_closed || stopped || busy || _reading || !foreground) return;
    _reading = true;
    try {
      final epoch = generation;
      final state = player.state;
      final idle = await read('idle-active') == 'yes';
      if (_closed || busy || epoch != generation) return;
      if (state.position > health.last && !state.completed) {
        _failed = false;
        failure = null;
      }
      final ended =
          _failed ||
          state.completed ||
          (idle && (health.started || health.idle >= 3));
      final paused =
          !ended && !state.playing && !idle && await read('pause') == 'yes';
      if (_closed || busy || epoch != generation || !foreground) return;
      final started = health.started;
      final multi =
          state.tracks.video
              .where((v) => v.id != 'auto' && v.id != 'no')
              .length >
          1;
      final noVideo = _startup.stalled(
        paused: paused,
        videoTrack: state.tracks.video.any(
          (t) => t.id != 'no' && t.id != 'auto',
        ),
        height: state.videoParams.h ?? 0,
        position: state.position,
      );
      if (noVideo) failure = '直播视频解码未能启动';
      final action = health.tick(
        position: state.position,
        paused: paused,
        ended: ended || noVideo,
        target: mode.resume,
        canSwitch: routes.length > 1 || (multi && !low),
      );
      if (action != Recovery.wait) _report(false);
      if (action == Recovery.stop) {
        stopped = true;
        status = '自动恢复已停止';
        await player.stop();
        if (epoch != generation) return;
        if (!_closed) onFailure();
        return;
      }
      if (action == Recovery.retry) {
        if (noVideo && defaultTargetPlatform == TargetPlatform.windows) {
          await _apply({'hwdec': 'no'});
          if (_closed || epoch != generation) return;
        }
        final candidates = routes.where((r) => !tried.contains(r)).toList();
        if (multi && !low && !ended && health.started) {
          low = true;
          await open(automatic: true);
        } else {
          low = candidates.isEmpty;
          await open(
            route:
                candidates.isEmpty ? index : routes.indexOf(_best(candidates)),
            automatic: true,
          );
        }
        return;
      }
      if (!started && health.started) await _buffer();
      if (_closed || epoch != generation) return;
      if (health.stable == 30) {
        _report(true);
        tried
          ..clear()
          ..add(url);
        unawaited(app.storage.rememberRoute(key, url));
      }
      final speed = double.tryParse(await read('cache-speed'));
      final bitrate = double.tryParse(await read('video-bitrate'));
      final duration = double.tryParse(await read('demuxer-cache-duration'));
      final hw = await read('hwdec-current');
      if (_closed || busy || epoch != generation) return;
      final v = state.videoParams;
      final size = v.h == null ? '—' : '${v.w} × ${v.h}';
      final decoder =
          hw.isEmpty
              ? '—'
              : hw == 'no'
              ? '软件解码'
              : hw;
      String rate(double? bits) =>
          bits == null ? '—' : '${(bits / 1e6).toStringAsFixed(2)} Mbps';
      final down = speed == null ? null : speed * 8;
      if (down != null && bitrate != null && bitrate > 0 && !paused) {
        final poor = duration != null && duration < 3 && down < bitrate;
        samples[url] = poor ? (samples[url] ?? 0) + 1 : 0;
      }
      if (health.started && !paused && health.stable > 0) {
        final poor = samples[url] ?? 0;
        if (poor == 4 || poor == 0 && health.stable % 15 == 0) {
          final desired = poor >= 4 ? mode.ahead + 15 : mode.ahead;
          await _apply({
            'cache-secs': '$desired',
            'demuxer-readahead-secs': '$desired',
          });
          if (_closed || epoch != generation) return;
        }
      }
      status =
          paused
              ? '已暂停'
              : ended
              ? '等待重连'
              : !health.started
              ? '正在连接'
              : health.idle >= 2
              ? '正在缓冲'
              : (samples[url] ?? 0) >= 4
              ? '缓存偏低，下载跟不上播放'
              : '播放中';
      stats =
          '可用候选  ${routes.length} 条 · 目标缓冲 ${target}s\n下载  ${rate(down)}\n视频码率  ${rate(bitrate)}\n可播缓存  ${duration?.toStringAsFixed(1) ?? "—"} 秒\n画面  $size\n解码  $decoder\n累计卡顿  ${health.stalls} 次\n恢复尝试  ${health.attempts} / 3';
      notifyListeners();
    } finally {
      _reading = false;
    }
  }

  @override
  void dispose() {
    _closed = true;
    _errors?.cancel();
    _timer?.cancel();
    super.dispose();
  }
}
