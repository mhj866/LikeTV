import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models/iptv_channel.dart';
import '../models/moment.dart';
import '../models/video_item.dart';
import '../models/watch_history.dart';
import '../services/app_controller.dart';
import '../services/live_playback.dart';
import '../services/live_session.dart';
import '../services/playback_failure.dart';
import '../services/stream_probe_service.dart';
import '../services/vod_playback.dart';
import '../services/vod_session.dart';

enum VideoAspectMode {
  contain('适应画面', BoxFit.contain, null),
  cover('裁切铺满', BoxFit.cover, null),
  ratio16x9('16 : 9', BoxFit.fill, 16 / 9),
  ratio21x9('21 : 9 影院', BoxFit.fill, 21 / 9),
  ratio4x3('4 : 3 经典', BoxFit.fill, 4 / 3);

  const VideoAspectMode(this.label, this.fit, this.aspectRatio);
  final String label;
  final BoxFit fit;
  final double? aspectRatio;
}

class PlayerTelemetry {
  const PlayerTelemetry({
    this.sourceName = '',
    this.lineName = '',
    this.width = 0,
    this.height = 0,
    this.downloadBps = 0,
    this.videoBitrateBps = 0,
    this.cacheDurationSec = 0,
    this.hwdec = 'auto-safe',
    this.stalls = 0,
    this.recoveries = 0,
    this.adFilteredProxy = false,
  });

  final String sourceName;
  final String lineName;
  final int width;
  final int height;
  final double downloadBps;
  final double videoBitrateBps;
  final double cacheDurationSec;
  final String hwdec;
  final int stalls;
  final int recoveries;
  final bool adFilteredProxy;

  String get resolutionLabel =>
      width > 0 && height > 0 ? '$width × $height' : '解析中';

  String get downloadSpeedLabel {
    if (downloadBps <= 0) return '0 KB/s';
    final mbps = downloadBps / (1024 * 1024 * 8);
    if (mbps >= 1.0) {
      return '${(downloadBps / (1024 * 1024 * 8)).toStringAsFixed(2)} MB/s';
    }
    return '${(downloadBps / (1024 * 8)).round()} KB/s';
  }

  String get bitrateLabel =>
      videoBitrateBps > 0
          ? '${(videoBitrateBps / 1000000).toStringAsFixed(2)} Mbps'
          : '动态码率';

  String get decoderLabel =>
      hwdec.isEmpty
          ? '自动硬解'
          : (hwdec == 'no' ? 'CPU 软解' : 'GPU 硬解 ($hwdec)');

  String toMultilineSummary() {
    return [
      if (sourceName.isNotEmpty)
        '信号源    $sourceName${lineName.isNotEmpty ? " · $lineName" : ""}',
      '分辨率    $resolutionLabel',
      '实时网速  $downloadSpeedLabel',
      '视频码率  $bitrateLabel',
      '前向缓冲  ${cacheDurationSec.toStringAsFixed(1)} 秒',
      '解码引擎  $decoderLabel',
      '净化代理  ${adFilteredProxy ? "已启用 (本地回环)" : "直连透传"}',
      '健康状态  卡顿 $stalls 次 · 自愈 $recoveries/3',
    ].join('\n');
  }
}

/// 专业流媒体播放引擎控制器（对标 IINA / Infuse 内核分层设计）：
/// 统一封装 libmpv 硬件解码自愈、流感知的极速 Seek、防误杀缓冲健康状态机、
/// 多源无感回滚与故障转移、长按倍速、画面比例、音量、锁屏及睡眠定时。
class PlayerEngineController extends ChangeNotifier {
  PlayerEngineController({
    required this.app,
    required this.isLive,
    VideoItem? initialItem,
    List<VideoItem> initialVariants = const [],
    Map<String, StreamProbeResult> initialProbes = const {},
    int initialLineIndex = 0,
    int initialEpisodeIndex = 0,
    int initialPositionMs = 0,
    bool manualChoice = false,
    bool replay = false,
    IptvChannel? initialChannel,
    String? initialLiveTitle,
    List<String> initialLiveRoutes = const [],
    this.channelCatalog = const [],
    this.onToast,
  }) : _activeItem = initialItem,
       _variants =
           initialVariants.isNotEmpty
               ? List<VideoItem>.from(initialVariants)
               : (initialItem != null ? [initialItem] : <VideoItem>[]),
       _probeResults = Map<String, StreamProbeResult>.from(initialProbes),
       _lineIndex = initialLineIndex,
       _episodeIndex = initialEpisodeIndex,
       _replaying = replay,
       _activeLiveChannel = initialChannel,
       _activeLiveTitle = initialLiveTitle {
    _baseSpeed = isLive ? 1.0 : app.settings.defaultSpeed;
    _session.pinned = manualChoice;

    final isWin = !kIsWeb && Platform.isWindows;
    player = Player(
      configuration: PlayerConfiguration(
        bufferSize:
            isLive
                ? (isWin ? 96 * 1024 * 1024 : 64 * 1024 * 1024)
                : (isWin ? 160 * 1024 * 1024 : 80 * 1024 * 1024),
      ),
    );
    videoController = VideoController(
      player,
      configuration: const VideoControllerConfiguration(
        enableHardwareAcceleration: true,
      ),
    );

    _bindPlayerStreams();

    if (isLive) {
      isLoadingMedia = false;
      if (_activeLiveChannel != null) {
        unawaited(
          app.recordRecentChannel(liveChannelIdentity(_activeLiveChannel!)),
        );
        _startLiveSession(_activeLiveChannel!, initialLiveRoutes);
      }
    } else {
      _lifecycle = AppLifecycleListener(
        onHide: () {
          if (currentMediaReady) unawaited(saveCurrentProgress(force: true));
        },
      );
      unawaited(findAlternateSources());
      _playerConfigReady = _configureBaseNativePlayer();
      _monitorTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _tickVodHealthAndTelemetry(),
      );
      _progressSaveTimer = Timer.periodic(
        const Duration(seconds: 8),
        (_) => saveCurrentProgress(notify: false),
      );
      unawaited(openCurrentMedia(resumeMs: initialPositionMs));
    }
  }

  static const List<double> speedOptions = [0.75, 1.0, 1.25, 1.5, 2.0, 3.0];

  final AppController app;
  final bool isLive;
  final List<MergedLiveChannel> channelCatalog;
  final void Function(String message)? onToast;

  late final Player player;
  late final VideoController videoController;

  // --- VOD State ---
  VideoItem? _activeItem;
  final List<VideoItem> _variants;
  final Map<String, StreamProbeResult> _probeResults;
  int _lineIndex;
  int _episodeIndex;
  bool _replaying;
  List<QualityOption> _qualityOptions = const [];
  QualityOption? _selectedQuality;
  bool _findingSources = false;

  // --- Live State ---
  LiveSession? _live;
  IptvChannel? _activeLiveChannel;
  String? _activeLiveTitle;

  // --- Playback & Interaction State ---
  late double _baseSpeed;
  bool _isSpeedBoosting = false;
  double _volume = 100.0;
  double _preMuteVolume = 100.0;
  bool _isMuted = false;
  bool _isLocked = false;
  bool _showStatsHud = false;
  VideoAspectMode _aspectMode = VideoAspectMode.contain;

  bool isLoadingMedia = true;
  bool isBuffering = false;
  bool showSlowSourceBanner = false;
  String? errorMessage;

  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  Duration buffered = Duration.zero;
  bool isPlaying = false;

  // --- Sleep Timer ---
  Timer? _sleepTimer;
  int? _sleepRemainingSeconds;
  bool _sleepAfterEpisode = false;

  // --- Internal Health & Engine ---
  final _session = VodSession();
  final _startup = VideoStartup();
  final ValueNotifier<PlayerTelemetry> telemetry = ValueNotifier(
    const PlayerTelemetry(),
  );
  Future<void>? _playerConfigReady;
  AppLifecycleListener? _lifecycle;
  Timer? _monitorTimer;
  Timer? _progressSaveTimer;
  Timer? _stallBannerTimer;

  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<Duration>? _bufSub;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _completedSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<VideoParams>? _videoParamsSub;
  StreamSubscription<bool>? _bufferingSub;

  String? _activeRawUrl;
  bool _activeUsingProxy = false;
  String? _failureReason;
  bool _opening = false;
  bool _checking = false;
  bool _failed = false;
  bool _preparedNext = false;
  bool _hasStartedPlayback = false;
  bool _didSkipIntroForEpisode = false;
  bool _triggeredOutroNext = false;
  int _resumeMs = 0;
  int? _pendingPostLoadSeekMs;
  int _aheadSecs = 0;
  DateTime? _seekCooldownUntil;
  double _lastDownloadBps = 0;
  int _telemetryTick = 0;

  int _lastSavedPosMs = -1;
  int _lastSavedLineIndex = -1;
  int _lastSavedEpisodeIndex = -1;
  bool _disposed = false;

  // --- Getters ---
  VideoItem? get activeItem => _activeItem;
  List<VideoItem> get variants => List.unmodifiable(_variants);
  Map<String, StreamProbeResult> get probeResults => _probeResults;
  int get lineIndex => _lineIndex;
  int get episodeIndex => _episodeIndex;
  bool get isReplayingMoment => _replaying;
  List<QualityOption> get qualityOptions => _qualityOptions;
  QualityOption? get selectedQuality => _selectedQuality;
  bool get isFindingSources => _findingSources;

  LiveSession? get liveSession => _live;
  IptvChannel? get activeLiveChannel => _activeLiveChannel;
  String? get activeLiveTitle => _activeLiveTitle;

  double get baseSpeed => _baseSpeed;
  bool get isSpeedBoosting => _isSpeedBoosting;
  double get effectiveSpeed =>
      _isSpeedBoosting ? (_baseSpeed >= 2.0 ? 3.0 : 2.0) : _baseSpeed;
  double get volume => _volume;
  bool get isMuted => _isMuted || _volume <= 0.5;
  bool get isLocked => _isLocked;
  bool get showStatsHud => _showStatsHud;
  VideoAspectMode get aspectMode => _aspectMode;

  bool get pinnedSource => _session.pinned;
  bool get hasActiveSleepTimer =>
      _sleepAfterEpisode || (_sleepRemainingSeconds ?? 0) > 0;
  bool get sleepAfterEpisode => _sleepAfterEpisode;
  int? get sleepRemainingSeconds => _sleepRemainingSeconds;

  String get sleepBadgeLabel {
    if (_sleepAfterEpisode) return '本集停';
    final sec = _sleepRemainingSeconds;
    if (sec == null || sec <= 0) return '';
    final m = (sec / 60).ceil();
    return '${m}m';
  }

  VideoPlayLine? get currentLine {
    final item = _activeItem;
    if (item == null || item.playLines.isEmpty) return null;
    if (_lineIndex < 0 || _lineIndex >= item.playLines.length) return null;
    return item.playLines[_lineIndex];
  }

  VideoEpisode? get currentEpisode {
    final line = currentLine;
    if (line == null || line.episodes.isEmpty) return null;
    if (_episodeIndex < 0 || _episodeIndex >= line.episodes.length) return null;
    return line.episodes[_episodeIndex];
  }

  bool get hasPreviousEpisode => !isLive && _episodeIndex > 0;
  bool get hasNextEpisode {
    final line = currentLine;
    return !isLive && line != null && _episodeIndex + 1 < line.episodes.length;
  }

  bool get hasMultipleQualities =>
      _qualityOptions.where((o) => !o.isAuto).length > 1;

  String get activeQualityLabel {
    if (_selectedQuality != null) {
      return _selectedQuality!.isAuto ? '自动画质' : _selectedQuality!.label;
    }
    final item = _activeItem;
    if (item != null) {
      final probe = _probeResults[item.uniqueKey];
      if (probe != null && probe.qualityLabel != '默认') {
        return probe.qualityLabel;
      }
    }
    return '画质';
  }

  String get headerTitle {
    if (isLive) return _activeLiveTitle ?? '电视直播';
    final ep = currentEpisode;
    final title = _activeItem?.title ?? '';
    return ep != null ? '$title · ${ep.title}' : title;
  }

  int get currentPositionMs =>
      _opening || position == Duration.zero
          ? _resumeMs
          : position.inMilliseconds;

  bool get currentMediaReady => !_disposed && !_opening && !_session.health.stopped;

  bool get _atEnd =>
      _hasStartedPlayback &&
      (duration == Duration.zero ||
          duration.inMilliseconds - _resumeMs <= 3500);

  bool get _inSeekCooldown =>
      _seekCooldownUntil != null && DateTime.now().isBefore(_seekCooldownUntil!);

  void _toast(String msg) => onToast?.call(msg);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _bindPlayerStreams() {
    _playingSub = player.stream.playing.listen((playing) {
      if (_disposed) return;
      isPlaying = playing;
      if (!isLive && currentMediaReady) {
        if (playing &&
            (_hasStartedPlayback ||
                player.state.position > Duration.zero ||
                (player.state.videoParams.h ?? 0) > 0)) {
          _markPlaybackActive();
        } else if (!playing && _hasStartedPlayback) {
          unawaited(saveCurrentProgress(force: true, notify: true));
        }
      }
      _notify();
    });

    _durSub = player.stream.duration.listen((dur) {
      if (_disposed) return;
      duration = dur;
      // 可靠断点续播补偿：部分 HLS 流在 open(start:) 时因总时长尚未解析而忽略起始偏移
      if (!isLive &&
          _pendingPostLoadSeekMs != null &&
          dur.inMilliseconds > _pendingPostLoadSeekMs! + 3000) {
        final target = _pendingPostLoadSeekMs!;
        _pendingPostLoadSeekMs = null;
        if (player.state.position.inMilliseconds < 2500 && target >= 4000) {
          _seekCooldownUntil = DateTime.now().add(const Duration(seconds: 4));
          unawaited(player.seek(Duration(milliseconds: target)));
        }
      }
      _notify();
    });

    _bufSub = player.stream.buffer.listen((buf) {
      if (_disposed) return;
      buffered = buf;
      _notify();
    });

    _posSub = player.stream.position.listen((pos) {
      if (_disposed) return;
      position = pos;
      if (!isLive && currentMediaReady) {
        if (pos > Duration.zero) {
          _resumeMs = pos.inMilliseconds;
          _failed = false;
          _markPlaybackActive();
        }
        _handlePositionUpdate(pos);
      }
      _notify();
    });

    _bufferingSub = player.stream.buffering.listen((buffering) {
      if (_disposed) return;
      if (buffering) {
        _stallBannerTimer ??= Timer(const Duration(seconds: 7), () {
          if (!_disposed && isBuffering && errorMessage == null) {
            showSlowSourceBanner = true;
            _notify();
          }
        });
      } else {
        _stallBannerTimer?.cancel();
        _stallBannerTimer = null;
        showSlowSourceBanner = false;
      }
      if (isBuffering != buffering) {
        isBuffering = buffering;
        _notify();
      }
    });

    _videoParamsSub = player.stream.videoParams.listen((params) {
      if (_disposed) return;
      final w = params.w ?? 0;
      final h = params.h ?? 0;
      if (!isLive && currentMediaReady) {
        if (h > 0 && player.state.playing) {
          _markPlaybackActive();
        }
        final rawUrl = _activeRawUrl;
        if (h > 0 && rawUrl != null) {
          app.probe.updateResolvedResolution(rawUrl, w, h);
          final updated = app.probe.getCached(rawUrl);
          if (updated != null && _activeItem != null) {
            _probeResults[_activeItem!.uniqueKey] = updated;
            _notify();
          }
        }
      }
      telemetry.value = PlayerTelemetry(
        sourceName:
            isLive
                ? (_activeLiveTitle ?? '')
                : (_activeItem?.sourceName ?? ''),
        lineName:
            isLive
                ? '线路 ${(_live?.index ?? 0) + 1}'
                : (currentLine?.name ?? ''),
        width: w,
        height: h,
        downloadBps: telemetry.value.downloadBps,
        videoBitrateBps: telemetry.value.videoBitrateBps,
        cacheDurationSec: telemetry.value.cacheDurationSec,
        hwdec: telemetry.value.hwdec,
        stalls: isLive ? (_live?.health.stalls ?? 0) : _session.health.stalls,
        recoveries:
            isLive ? (_live?.health.attempts ?? 0) : _session.health.failures,
        adFilteredProxy: _activeUsingProxy,
      );
    });

    _errorSub = player.stream.error.listen((e) {
      if (_disposed || isLive) return;
      final failure = playbackFailure(e);
      if (!_session.health.stopped && !_hasStartedPlayback && failure != null) {
        _failureReason = failure;
        _failed = true;
      }
    });

    if (!isLive) {
      _completedSub = player.stream.completed.listen((completed) {
        if (!currentMediaReady || !completed || !_atEnd) return;
        if (_sleepAfterEpisode) {
          _triggerSleepPause(afterEpisode: true);
          return;
        }
        if (!_replaying && app.settings.autoPlayNext) {
          playNextEpisode();
        }
      });
    }
  }

  Future<void> _configureBaseNativePlayer() async {
    final platform = player.platform;
    if (platform is! NativePlayer) return;

    final isWin = !kIsWeb && Platform.isWindows;
    final readaheadSecs = isWin ? '120' : '60';
    const streamLavfOpts =
        'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5,http_persistent=1';
    final props = <String, String>{
      'hwdec': 'auto-safe',
      'cache': 'yes',
      'cache-secs': readaheadSecs,
      'cache-pause': 'yes',
      'cache-pause-initial': 'no',
      'cache-pause-wait': '1',
      'demuxer-readahead-secs': readaheadSecs,
      'demuxer-max-back-bytes': '67108864', // 64MB 后向缓存：小幅回退秒开免重下
      'network-timeout': '10',
      'stream-lavf-o': streamLavfOpts,
      'vd-lavc-threads': '0',
    };

    for (final entry in props.entries) {
      try {
        await platform.setProperty(entry.key, entry.value);
      } catch (_) {}
    }
  }

  /// 按流协议智能调整 libmpv 解码与跳转策略：
  /// - 每次打开新媒体自动恢复 `hwdec=auto-safe`，彻底根治软解锁死；
  /// - 网络 HLS (.m3u8) 使用关键帧极速 Seek (`hr-seek=no`)，彻底消除拖动后 2~4 秒解码黑屏；
  /// - 直链 MP4/MKV 保留精确帧级 Seek (`hr-seek=yes`)。
  Future<void> _applyStreamSpecificMpvProfile(String rawUrl) async {
    final platform = player.platform;
    if (platform is! NativePlayer) return;
    final isHls = rawUrl.toLowerCase().contains('.m3u8');
    try {
      await platform.setProperty('hwdec', 'auto-safe');
      await platform.setProperty('hr-seek', isHls ? 'no' : 'yes');
      await platform.setProperty('cache-pause-wait', '1');
    } catch (_) {}
  }

  // --- Controls API ---
  Future<void> togglePlayPause() async {
    if (_isLocked) return;
    await player.playOrPause();
  }

  Future<void> seekTo(Duration target) async {
    if (isLive || _isLocked) return;
    final maxMs = duration.inMilliseconds;
    final clampedMs =
        maxMs > 0 ? target.inMilliseconds.clamp(0, maxMs) : target.inMilliseconds;
    _seekCooldownUntil = DateTime.now().add(const Duration(seconds: 4));
    _resumeMs = clampedMs;
    position = Duration(milliseconds: clampedMs);
    _notify();
    await player.seek(Duration(milliseconds: clampedMs));
  }

  Future<void> seekRelative(Duration delta) async {
    if (isLive || _isLocked) return;
    final targetMs = currentPositionMs + delta.inMilliseconds;
    await seekTo(Duration(milliseconds: targetMs < 0 ? 0 : targetMs));
  }

  Future<void> setSpeed(double nextSpeed) async {
    if (isLive) return;
    _baseSpeed = nextSpeed;
    if (!_isSpeedBoosting) {
      await player.setRate(nextSpeed);
    }
    _notify();
  }

  Future<void> beginSpeedBoost() async {
    if (isLive || _isLocked || _isSpeedBoosting) return;
    _isSpeedBoosting = true;
    await player.setRate(effectiveSpeed);
    _notify();
  }

  Future<void> endSpeedBoost() async {
    if (!_isSpeedBoosting) return;
    _isSpeedBoosting = false;
    if (!isLive) {
      await player.setRate(_baseSpeed);
    }
    _notify();
  }

  Future<void> setVolume(double nextVolume) async {
    final clamped = nextVolume.clamp(0.0, 100.0);
    _volume = clamped;
    if (clamped > 0.5) {
      _isMuted = false;
      _preMuteVolume = clamped;
    }
    await player.setVolume(clamped);
    _notify();
  }

  Future<void> adjustVolume(double delta) => setVolume(_volume + delta);

  Future<void> toggleMute() async {
    if (isMuted) {
      _isMuted = false;
      final restore = _preMuteVolume > 5.0 ? _preMuteVolume : 80.0;
      await setVolume(restore);
    } else {
      _preMuteVolume = _volume > 5.0 ? _volume : 80.0;
      _isMuted = true;
      _volume = 0;
      await player.setVolume(0);
      _notify();
    }
  }

  void toggleLock() {
    _isLocked = !_isLocked;
    _notify();
  }

  void toggleStatsHud() {
    _showStatsHud = !_showStatsHud;
    _notify();
  }

  void cycleAspectMode([VideoAspectMode? explicit]) {
    if (explicit != null) {
      _aspectMode = explicit;
    } else {
      final idx = VideoAspectMode.values.indexOf(_aspectMode);
      _aspectMode =
          VideoAspectMode.values[(idx + 1) % VideoAspectMode.values.length];
    }
    _notify();
  }

  void setAutoSwitchSource(bool autoSwitch) {
    _session.selection++;
    _session.confirm();
    _session.pinned = !autoSwitch;
    _notify();
    if (autoSwitch && _session.health.stopped) {
      unawaited(openCurrentMedia(resumeMs: currentPositionMs));
    }
  }

  // --- VOD Media Open & Failover ---
  Future<void> openCurrentMedia({
    int resumeMs = 0,
    String? overrideUrl,
    bool keepQualityOptions = false,
    bool recovery = false,
    bool direct = false,
  }) async {
    if (isLive) {
      retryLive();
      return;
    }
    final epoch = _session.begin(recovery: recovery);
    _opening = true;
    _failureReason = null;
    _startup.reset();
    _failed = false;
    _preparedNext = false;
    _resumeMs = resumeMs;
    _pendingPostLoadSeekMs = resumeMs > 0 ? resumeMs : null;
    _lastSavedPosMs = -1;
    _stallBannerTimer?.cancel();
    _stallBannerTimer = null;
    _hasStartedPlayback = false;
    app.adFilter.clearPrefetchCache();

    isLoadingMedia = true;
    isBuffering = false;
    showSlowSourceBanner = false;
    errorMessage = null;
    _didSkipIntroForEpisode = resumeMs > 0;
    _triggeredOutroNext = false;
    if (!keepQualityOptions) {
      _qualityOptions = const [];
      _selectedQuality = null;
    }
    _notify();

    final rawUrl = overrideUrl ?? (currentEpisode?.url ?? '');
    _activeRawUrl = rawUrl;
    _session.tried.add(rawUrl);
    if (rawUrl.isEmpty) {
      _opening = false;
      _session.health.stopped = true;
      isLoadingMedia = false;
      errorMessage = '未找到可播放地址';
      _notify();
      return;
    }

    await _playerConfigReady;
    if (_disposed || epoch != _session.epoch) return;

    await _applyStreamSpecificMpvProfile(rawUrl);
    if (_disposed || epoch != _session.epoch) return;

    final sourceObj =
        _activeItem != null ? app.findSourceById(_activeItem!.sourceId) : null;
    final customHeaders = sourceObj?.headers ?? const <String, String>{};
    final cachedProbe = app.probe.getCached(rawUrl);

    // 智能代理分流：若探针已确认该流干净无广告，则直连透传以获得最快首帧起播；
    // 否则通过本地回环代理实时剥离插播广告块。
    final useAdProxy =
        !direct &&
        app.settings.adFilterEnabled &&
        rawUrl.toLowerCase().contains('.m3u8') &&
        cachedProbe?.hasSuspectedAds != false;
    _activeUsingProxy = useAdProxy;

    final finalUrl =
        useAdProxy
            ? await app.adFilter.wrapUrlIfNeeded(
              rawUrl,
              enabled: true,
              prefetchSegments: false,
              headers: customHeaders,
            )
            : rawUrl;
    if (_disposed || epoch != _session.epoch) return;

    final startAt = resumeMs > 0 ? Duration(milliseconds: resumeMs) : null;
    if (resumeMs > 0) {
      _seekCooldownUntil = DateTime.now().add(const Duration(seconds: 5));
    }

    try {
      await _session.open(
        epoch,
        () => player.open(
          Media(
            finalUrl,
            start: startAt,
            httpHeaders: {
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
              ...customHeaders,
            },
          ),
        ),
      );
      if (_disposed || epoch != _session.epoch) return;
      await player.setRate(effectiveSpeed);
      if (_volume != 100.0 || _isMuted) {
        await player.setVolume(_isMuted ? 0 : _volume);
      }

      if (_disposed || epoch != _session.epoch) return;
      _opening = false;
      isLoadingMedia = false;
      _notify();

      if (!keepQualityOptions) {
        if (cachedProbe != null) {
          _applyProbeResult(cachedProbe);
        } else {
          unawaited(
            Future<void>.delayed(const Duration(seconds: 2)).then((_) async {
              if (_disposed || epoch != _session.epoch) return;
              final result = await app.probe.probeUrl(
                rawUrl,
                fallbackItem: _activeItem,
              );
              if (_disposed || epoch != _session.epoch) return;
              _applyProbeResult(result);
            }),
          );
        }
      }
    } catch (_) {
      if (!_disposed && epoch == _session.epoch) {
        isLoadingMedia = false;
        _opening = false;
        _failed = true;
        _notify();
      }
    }
  }

  void _applyProbeResult(StreamProbeResult result) {
    if (_disposed) return;
    final item = _activeItem;
    if (item != null) {
      _probeResults[item.uniqueKey] = result;
    }
    _qualityOptions = result.qualityOptions;
    if (_qualityOptions.isNotEmpty) {
      _selectedQuality = _qualityOptions.first;
    }
    _notify();
  }

  void _markPlaybackActive() {
    if ((player.state.videoParams.h ?? 0) > 0 &&
        player.state.position > Duration.zero) {
      _session.confirm();
    }
    _hasStartedPlayback = true;
    if (errorMessage != null || isLoadingMedia) {
      errorMessage = null;
      isLoadingMedia = false;
      _notify();
    }
  }

  void _handlePositionUpdate(Duration pos) {
    if (_replaying || _session.switching) return;
    final settings = app.settings;
    final skipIntro = app.skipIntroFor(_activeItem);
    final skipOutro = app.skipOutroFor(_activeItem);
    final dur = duration;

    if (!_didSkipIntroForEpisode &&
        skipIntro > 0 &&
        dur.inSeconds > skipIntro + 15 &&
        pos.inSeconds < skipIntro) {
      _didSkipIntroForEpisode = true;
      unawaited(seekTo(Duration(seconds: skipIntro)));
      _toast('已自动跳过片头 ${skipIntro}s');
      return;
    }

    if (!_triggeredOutroNext &&
        skipOutro > 0 &&
        dur.inSeconds > skipOutro + 30) {
      final remaining = dur.inSeconds - pos.inSeconds;
      if (remaining > 0 && remaining <= skipOutro) {
        _triggeredOutroNext = true;
        if (_sleepAfterEpisode) {
          _triggerSleepPause(afterEpisode: true);
        } else if (settings.autoPlayNext && hasNextEpisode) {
          _toast('已跳过片尾，即将播放下一集');
          playNextEpisode();
        }
      }
    }
  }

  Future<void> _tickVodHealthAndTelemetry() async {
    if (!currentMediaReady || _checking || currentEpisode == null) return;
    if ([
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.detached,
    ].contains(WidgetsBinding.instance.lifecycleState)) {
      return;
    }
    final epoch = _session.epoch;
    _checking = true;
    try {
      final state = player.state;
      if (state.completed && _atEnd) return;
      final platform = player.platform;

      Future<String> readProp(String key) async {
        if (_disposed || platform is! NativePlayer) return '';
        try {
          return await platform.getProperty(key);
        } catch (_) {
          return '';
        }
      }

      // 优先信任 media_kit 事件流，仅在必要时与每 2 秒周期采样底层遥测，降低 FFI 抖动
      final sampleFullTelemetry = (++_telemetryTick % 2 == 0) || isBuffering || !state.playing;
      final idle = !state.playing && await readProp('idle-active') == 'yes';
      final paused =
          !state.completed &&
          !_failed &&
          !idle &&
          !state.playing &&
          await readProp('pause') == 'yes';

      double? bytesPerSec;
      double? videoRate;
      double? cacheDur;
      String hw = telemetry.value.hwdec;

      if (sampleFullTelemetry) {
        bytesPerSec = double.tryParse(await readProp('cache-speed'));
        videoRate = double.tryParse(await readProp('video-bitrate'));
        cacheDur = double.tryParse(await readProp('demuxer-cache-duration'));
        hw = await readProp('hwdec-current');
        if (bytesPerSec != null) _lastDownloadBps = bytesPerSec * 8;
      }
      if (_disposed || epoch != _session.epoch) return;

      final downBps = bytesPerSec != null ? bytesPerSec * 8 : _lastDownloadBps;
      final poor =
          cacheDur != null &&
          cacheDur < 3.5 &&
          videoRate != null &&
          downBps < videoRate * effectiveSpeed;

      final noVideo = _startup.stalled(
        paused: paused,
        videoTrack: state.tracks.video.any(
          (t) => t.id != 'no' && t.id != 'auto',
        ),
        height: state.videoParams.h ?? 0,
        position: state.position,
      );
      if (noVideo) _failureReason = '视频解码未能启动';

      // 核心修复：若底层正在以 > 40KB/s 的速度积极下载缓冲数据，或处于用户拖动后的冷却期，绝不误判切源！
      final activelyFillingBuffer =
          isBuffering && (bytesPerSec ?? (_lastDownloadBps / 8)) > 40 * 1024;

      final recover = _session.health.sample(
        position: state.position,
        paused: paused,
        failed: noVideo || _failed || idle || state.completed,
        starving: poor,
        activelyDownloading: activelyFillingBuffer,
        seeking: _inSeekCooldown,
      );

      if (_session.health.stopped) {
        unawaited(saveCurrentProgress(force: true));
        errorMessage = '${_failureReason ?? "长时间没有播放进度"}，请重试或切换线路';
        isLoadingMedia = false;
        _notify();
        await player.stop();
        return;
      }

      if (recover) {
        // 仅对当前解码死锁的单条流临时切换软解；下次切集/切源会在 _applyStreamSpecificMpvProfile 自动恢复硬解
        if (noVideo && platform is NativePlayer) {
          try {
            await platform.setProperty('hwdec', 'no');
          } catch (_) {}
          if (_disposed || epoch != _session.epoch) return;
        }
        if (_activeItem != null) {
          app.probe.reportStall(_activeItem!.sourceId);
        }
        await _recoverVod(epoch);
        return;
      }

      if (_session.health.stable == 4 && platform is NativePlayer) {
        try {
          await platform.setProperty('cache-pause-wait', '2');
        } catch (_) {}
        if (_disposed || epoch != _session.epoch) return;
      }
      if (_session.health.stable == 30 && _activeRawUrl != null) {
        _session.tried
          ..clear()
          ..add(_activeRawUrl!);
      }

      if (!paused && platform is NativePlayer && _session.health.stable % 8 == 4) {
        final target =
            _session.health.slow >= 3
                ? 24
                : downBps > (videoRate ?? 0) * 1.5
                ? (!kIsWeb && Platform.isWindows ? 120 : 60)
                : 45;
        if (target != _aheadSecs) {
          _aheadSecs = target;
          try {
            await platform.setProperty('demuxer-readahead-secs', '$target');
            await platform.setProperty('cache-secs', '$target');
          } catch (_) {}
        }
      }

      if (_disposed || epoch != _session.epoch) return;
      final line = currentLine;
      final remaining = state.duration - state.position;
      if (!_preparedNext &&
          !paused &&
          app.settings.autoPlayNext &&
          line != null &&
          _episodeIndex + 1 < line.episodes.length &&
          remaining.inSeconds > 0 &&
          remaining.inSeconds < 60 + app.skipOutroFor(_activeItem) &&
          (cacheDur ?? 0) > 8) {
        _preparedNext = true;
        unawaited(
          app.probe.probeUrl(
            line.episodes[_episodeIndex + 1].url,
            fallbackItem: _activeItem,
          ),
        );
      }

      if (sampleFullTelemetry) {
        final v = state.videoParams;
        telemetry.value = PlayerTelemetry(
          sourceName: _activeItem?.sourceName ?? '',
          lineName: line?.name ?? '',
          width: v.w ?? telemetry.value.width,
          height: v.h ?? telemetry.value.height,
          downloadBps: downBps,
          videoBitrateBps: videoRate ?? telemetry.value.videoBitrateBps,
          cacheDurationSec: cacheDur ?? telemetry.value.cacheDurationSec,
          hwdec: hw,
          stalls: _session.health.stalls,
          recoveries: _session.health.failures,
          adFilteredProxy: _activeUsingProxy,
        );
      }
    } finally {
      _checking = false;
    }
  }

  int _matchEpisodeInLine(VideoPlayLine line) =>
      currentEpisode == null
          ? -1
          : matchingEpisode(
            currentEpisode!,
            line.episodes,
            singleton: currentLine?.episodes.length == 1,
          );

  void _stageManualChange() {
    if (_hasStartedPlayback && !_opening && _activeItem != null) {
      _session.stage((
        item: _activeItem!,
        line: _lineIndex,
        episode: _episodeIndex,
        position: currentPositionMs,
        raw: _activeRawUrl,
        options: _qualityOptions,
        quality: _selectedQuality,
        pinned: _session.pinned,
      ));
    }
  }

  Future<void> _restorePoint(PlaybackPoint old) async {
    _activeItem = old.item;
    _lineIndex = old.line;
    _episodeIndex = old.episode;
    _qualityOptions = old.options;
    _selectedQuality = old.quality;
    _notify();
    _toast('新线路连接异常，已无感切回原线路');
    await openCurrentMedia(
      resumeMs: old.position,
      overrideUrl: old.raw,
      keepQualityOptions: true,
    );
  }

  Future<void> _recoverVod(int epoch) async {
    final pos = currentPositionMs;
    final selection = _session.selection;
    final current = currentEpisode;
    if (current == null || _activeItem == null) return;

    final old = _session.rollback();
    if (old != null) {
      await _restorePoint(old);
      return;
    }
    if (_session.pinned ||
        (_session.health.failures == 1 &&
            _activeUsingProxy &&
            _failureReason != null)) {
      await openCurrentMedia(
        resumeMs: pos,
        overrideUrl: _activeRawUrl,
        keepQualityOptions: true,
        recovery: true,
        direct: true,
      );
      return;
    }

    final height = player.state.videoParams.h ?? 0;
    final lower = _qualityOptions.where(
      (q) =>
          !q.isAuto &&
          !_session.tried.contains(q.url) &&
          (height == 0 || q.height < height),
    );
    if (lower.isNotEmpty && (_selectedQuality?.isAuto ?? true)) {
      final q = lower.last;
      _selectedQuality = q;
      _toast('网络波动，已自动平稳降档至 ${q.label}');
      await openCurrentMedia(
        resumeMs: pos,
        overrideUrl: q.url,
        keepQualityOptions: true,
        recovery: true,
      );
      return;
    }

    var requests = 0;
    final wasPlaying = player.state.playing;
    for (var item in [
      _activeItem!,
      ..._variants.where((v) => v.uniqueKey != _activeItem!.uniqueKey),
    ]) {
      if (_disposed || epoch != _session.epoch || selection != _session.selection) {
        return;
      }
      if (!item.hasPlayableLines) {
        final src = app.findEnabledSourceById(item.sourceId);
        if (src == null || requests++ >= 2) continue;
        try {
          item = await app.cms
              .fetchDetail(src, item)
              .timeout(const Duration(seconds: 3));
        } catch (_) {
          continue;
        }
        if (_disposed ||
            epoch != _session.epoch ||
            selection != _session.selection ||
            (wasPlaying &&
                !player.state.playing &&
                !player.state.completed) ||
            player.state.position.inMilliseconds > pos + 500) {
          return;
        }
      }
      for (final (i, line) in item.playLines.indexed) {
        final ep = _matchEpisodeInLine(line);
        if (ep < 0 ||
            !line.episodes[ep].isDirectPlayable ||
            _session.tried.contains(line.episodes[ep].url) ||
            line.episodes[ep].url == current.url) {
          continue;
        }
        unawaited(saveCurrentProgress(force: true));
        final switchedSource = item.sourceId != _activeItem?.sourceId;
        _activeItem = item;
        _lineIndex = i;
        _episodeIndex = ep;
        _notify();
        if (switchedSource) {
          _toast('当前源较慢，已自动切换至「${item.sourceName}」');
        }
        await openCurrentMedia(resumeMs: pos, recovery: true);
        return;
      }
    }

    if (!_disposed &&
        epoch == _session.epoch &&
        selection == _session.selection &&
        (!wasPlaying || player.state.playing || player.state.completed) &&
        currentPositionMs <= pos + 500) {
      await openCurrentMedia(resumeMs: pos, recovery: true, direct: true);
    }
  }

  // --- VOD Episode / Line / Source / Quality Switching ---
  void playPreviousEpisode() {
    if (hasPreviousEpisode) switchEpisode(_episodeIndex - 1);
  }

  void playNextEpisode() {
    if (hasNextEpisode) switchEpisode(_episodeIndex + 1);
  }

  void switchEpisode(int newIndex) {
    final line = currentLine;
    if (line == null || newIndex < 0 || newIndex >= line.episodes.length) {
      return;
    }
    unawaited(saveCurrentProgress(force: true, notify: true));
    _session.confirm();
    _replaying = false;
    _episodeIndex = newIndex;
    _notify();
    unawaited(openCurrentMedia());
  }

  void switchLine(int newLineIndex) {
    final item = _activeItem;
    if (item == null ||
        newLineIndex < 0 ||
        newLineIndex >= item.playLines.length) {
      return;
    }
    final targetLine = item.playLines[newLineIndex];
    if (targetLine.episodes.isEmpty) {
      _toast('${targetLine.name} 暂无可播放剧集');
      return;
    }
    final posMs = currentPositionMs;
    unawaited(saveCurrentProgress(force: true, notify: true));
    final clampedEp = _matchEpisodeInLine(targetLine);
    if (clampedEp < 0) {
      _toast('该线路没有匹配的剧集，已保留当前播放');
      return;
    }
    _stageManualChange();
    _session.pinned = true;
    _lineIndex = newLineIndex;
    _episodeIndex = clampedEp;
    _notify();
    unawaited(openCurrentMedia(resumeMs: posMs));
  }

  Future<void> switchQualityOption(QualityOption option) async {
    final posMs = currentPositionMs;
    _stageManualChange();
    _session.pinned = true;
    _selectedQuality = option;
    _notify();
    await openCurrentMedia(
      resumeMs: posMs,
      overrideUrl: option.url,
      keepQualityOptions: true,
    );
  }

  Future<void> switchVariantSource(int variantIndex) async {
    if (variantIndex < 0 || variantIndex >= _variants.length) return;
    final ticket = ++_session.selection;
    var target = _variants[variantIndex];

    if (!target.hasPlayableLines) {
      final src = app.findSourceById(target.sourceId);
      if (src != null) {
        try {
          target = await app.cms.fetchDetail(src, target);
          if (_disposed || ticket != _session.selection) return;
          _variants[variantIndex] = target;
        } catch (_) {}
      }
    }
    if (_disposed || ticket != _session.selection) return;
    if (!target.hasPlayableLines) {
      _toast('${target.sourceName} 暂无可播放地址');
      return;
    }

    final validLineIndex = target.playLines.indexWhere(
      (l) => _matchEpisodeInLine(l) >= 0,
    );
    if (validLineIndex < 0) {
      _toast('该源没有匹配的剧集');
      return;
    }

    unawaited(saveCurrentProgress(force: true, notify: true));
    final posMs = currentPositionMs;
    final clampedEp = _matchEpisodeInLine(target.playLines[validLineIndex]);
    _stageManualChange();
    _activeItem = target;
    _session.pinned = true;
    _lineIndex = validLineIndex;
    _episodeIndex = clampedEp;
    _notify();
    await openCurrentMedia(resumeMs: posMs);
  }

  Future<void> findAlternateSources({bool forceRefresh = false}) async {
    if (_findingSources || _activeItem == null) return;
    if (forceRefresh) {
      app.cms.refreshTitle(_activeItem!.title);
    }
    _findingSources = true;
    _notify();
    try {
      await app.cms.discoverAlternates(_activeItem!, app.enabledSources, (
        found,
      ) {
        if (_disposed) return;
        final ids = _variants.map((v) => v.uniqueKey).toSet();
        final extra = found.where((v) => ids.add(v.uniqueKey)).toList();
        if (extra.isEmpty) return;
        for (final v in extra) {
          _probeResults.putIfAbsent(
            v.uniqueKey,
            () => StreamProbeService.estimateFromMetadata(v),
          );
        }
        _variants.addAll(extra);
        _notify();
      });
    } finally {
      _findingSources = false;
      _notify();
    }
  }

  // --- Moments, Progress & Per-Work Intro/Outro ---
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
    episodeTitle: currentEpisode!.title,
    playUrl: currentEpisode!.url,
    positionMs: posMs,
    durationMs: durMs,
    updatedAtMs: DateTime.now().millisecondsSinceEpoch,
  );

  Future<void> captureMoment() async {
    if (!currentMediaReady ||
        !_hasStartedPlayback ||
        currentEpisode == null ||
        _activeItem == null) {
      _toast('画面开始播放后就能记录');
      return;
    }
    final m = Moment(
      _snapshot(position.inMilliseconds, duration.inMilliseconds),
    );
    if (app.moments.any((v) => v.id == m.id)) {
      _toast('这一幕已经收藏在「瞬间」里了');
      return;
    }
    final ok = await app.updateMoment(m);
    _toast(ok ? '已留住 ${m.time} · 可在详情页或「瞬间」重温' : '未能保存，请重试');
  }

  Future<void> markIntroOrOutro({required bool isIntro}) async {
    final item = _activeItem;
    if (item == null || !_hasStartedPlayback) {
      _toast('画面起播后即可标记本剧片头/片尾');
      return;
    }
    final posSec = position.inSeconds;
    final durSec = duration.inSeconds;
    if (isIntro) {
      final sec = posSec.clamp(1, 300);
      await app.setWorkSkip(item, introSeconds: sec);
      _toast('已记住《${item.title}》跳过片头 $sec 秒');
    } else {
      if (durSec <= 0 || durSec <= posSec) {
        _toast('当前无法计算剩余片尾时长');
        return;
      }
      final remSec = (durSec - posSec).clamp(1, 300);
      await app.setWorkSkip(item, outroSeconds: remSec);
      _toast('已记住《${item.title}》跳过片尾 $remSec 秒');
    }
    _notify();
  }

  Future<void> clearWorkSkip() async {
    final item = _activeItem;
    if (item == null) return;
    await app.clearWorkSkip(item);
    _toast('已恢复跟随全局片头片尾设置');
    _notify();
  }

  Future<void> saveCurrentProgress({
    bool force = false,
    bool notify = true,
  }) async {
    if (_session.switching ||
        _replaying ||
        _opening ||
        !_hasStartedPlayback ||
        isLive ||
        _activeItem == null ||
        currentEpisode == null) {
      return;
    }
    final posMs = currentPositionMs;
    final durMs = duration.inMilliseconds;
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
    await app.saveWatchProgress(_snapshot(posMs, durMs), notify: notify);
  }

  // --- Live Session & Channel Switching ---
  void _startLiveSession(IptvChannel channel, List<String> initialRoutes) {
    _live?.removeListener(_onLiveChanged);
    _live?.dispose();
    _live = LiveSession(player, app, channel, initialRoutes, () {
      if (!_disposed) {
        errorMessage = _live?.failure ?? '直播长时间没有播放进度，请重试或切换线路';
        _notify();
      }
    });
    _live!.addListener(_onLiveChanged);
    unawaited(_live!.start());
  }

  void _onLiveChanged() {
    if (_disposed || _live == null) return;
    if (_live!.health.started && errorMessage != null) {
      errorMessage = null;
    }
    _notify();
  }

  void retryLive([int? routeIndex]) {
    if (_live == null || _live!.busy) return;
    errorMessage = null;
    _notify();
    unawaited(_live!.open(route: routeIndex));
  }

  void switchLiveChannel(MergedLiveChannel target) {
    final current = _activeLiveChannel;
    if (current != null && sameChannel(current, target.primary)) return;
    _activeLiveChannel = target.primary;
    _activeLiveTitle = target.displayName;
    errorMessage = null;
    _notify();
    unawaited(app.recordRecentChannel(target.identity));
    _startLiveSession(target.primary, target.routes);
  }

  void stepLiveChannel(int delta) {
    if (channelCatalog.length <= 1 || _activeLiveChannel == null) return;
    final currentIdx = channelCatalog.indexWhere(
      (c) => sameChannel(c.primary, _activeLiveChannel!),
    );
    final base = currentIdx < 0 ? 0 : currentIdx;
    final nextIdx = (base + delta) % channelCatalog.length;
    final wrapped = nextIdx < 0 ? nextIdx + channelCatalog.length : nextIdx;
    switchLiveChannel(channelCatalog[wrapped]);
  }

  // --- Sleep Timer ---
  void setSleepTimer({int? minutes, bool afterEpisode = false}) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepAfterEpisode = afterEpisode;
    _sleepRemainingSeconds = minutes != null ? minutes * 60 : null;
    _notify();
    if (minutes != null && minutes > 0) {
      _sleepTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (_disposed) {
          timer.cancel();
          return;
        }
        final next = (_sleepRemainingSeconds ?? 0) - 1;
        if (next <= 0) {
          timer.cancel();
          _triggerSleepPause(afterEpisode: false);
        } else {
          _sleepRemainingSeconds = next;
          _notify();
        }
      });
    }
  }

  void _triggerSleepPause({required bool afterEpisode}) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (!isLive) {
      unawaited(saveCurrentProgress(force: true, notify: true));
    }
    unawaited(player.pause());
    _sleepAfterEpisode = false;
    _sleepRemainingSeconds = null;
    _notify();
    _toast(
      afterEpisode
          ? '睡眠定时：本集已播完并自动暂停，晚安'
          : '睡眠定时已到，已自动为你暂停播放，晚安',
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _lifecycle?.dispose();
    _monitorTimer?.cancel();
    _progressSaveTimer?.cancel();
    _sleepTimer?.cancel();
    _stallBannerTimer?.cancel();
    _posSub?.cancel();
    _durSub?.cancel();
    _bufSub?.cancel();
    _playingSub?.cancel();
    _completedSub?.cancel();
    _errorSub?.cancel();
    _videoParamsSub?.cancel();
    _bufferingSub?.cancel();
    _live?.removeListener(_onLiveChanged);
    _live?.dispose();
    if (!isLive) {
      app.adFilter.clearPrefetchCache();
      unawaited(saveCurrentProgress(force: true, notify: true));
    }
    _session.invalidate();
    telemetry.dispose();
    unawaited(player.dispose());
    super.dispose();
  }
}
