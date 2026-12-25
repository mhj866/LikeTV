import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

class _CachedSegment {
  const _CachedSegment({required this.bytes, required this.contentType});

  final Uint8List bytes;
  final String contentType;
}

class _SegmentEntry {
  const _SegmentEntry({required this.url, required this.cacheKey});

  final String url;
  final String cacheKey;
}

class _PlaylistSession {
  _PlaylistSession({required this.isLive});

  final bool isLive;
  final List<_SegmentEntry> segments = [];
  final Map<String, int> _indexByCacheKey = {};

  int registerSegment(String url, String cacheKey) {
    final existing = _indexByCacheKey[cacheKey];
    if (existing != null) return existing;
    final idx = segments.length;
    segments.add(_SegmentEntry(url: url, cacheKey: cacheKey));
    _indexByCacheKey[cacheKey] = idx;
    return idx;
  }
}

/// 本地轻量 HLS (.m3u8) 代理服务：
/// 1. 将 m3u8 中的相对路径统一重写为绝对地址；
/// 2. 仅过滤独立且有明确广告标识的中间分段；
/// 3. 对点播 HLS 切片启用多线程并发预取与内存 LRU 缓存，缓解单连接 CDN 限速导致的播放卡顿；
/// 4. 完全在设备本地回环地址 127.0.0.1 运行，无需任何外部服务器。
class M3u8AdFilterService {
  M3u8AdFilterService({http.Client? client})
    : _client = client ?? _createDefaultClient();

  static http.Client _createDefaultClient() {
    final ioHttp =
        HttpClient()
          ..maxConnectionsPerHost = 6
          ..idleTimeout = const Duration(seconds: 30)
          ..connectionTimeout = const Duration(seconds: 8)
          ..autoUncompress = false;
    return IOClient(ioHttp);
  }

  static const String _defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36';

  static const int _prefetchAheadCount = 6;
  static const int _livePrefetchTailCount = 4;
  static const int _maxConcurrentPrefetch = 3;
  static const int _maxCacheBytes = 64 * 1024 * 1024; // 64 MiB
  static const int _maxCacheEntries = 32;
  static const int _maxSessions = 6;

  final http.Client _client;
  HttpServer? _server;

  int _sessionSeq = 0;
  int _cacheGeneration = 0;
  Completer<void> _abort = Completer<void>();
  final LinkedHashMap<int, _PlaylistSession> _sessions = LinkedHashMap();
  final Map<String, int> _liveSessionByUrl = {};
  final Map<int, int> _lastRequestedIndexBySession = {};
  final LinkedHashMap<String, _CachedSegment> _segmentCache = LinkedHashMap();
  final Map<String, Map<String, String>> _headersByHost = {};
  int _cachedBytes = 0;

  final Map<String, Future<_CachedSegment?>> _inFlight = {};
  final Queue<_SegmentEntry> _prefetchQueue = Queue();
  final Set<String> _queuedKeys = {};
  int _activePrefetches = 0;

  bool get isRunning => _server != null;
  int? get port => _server?.port;
  int get cachedSegmentCount => _segmentCache.length;

  Future<void>? _binding;
  Future<void> ensureStarted() =>
      _binding ??= _bind().whenComplete(() {
        _binding = null;
      });
  Future<void> _bind() async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handleRequest);
  }

  /// 清空切片预取缓存（切集、换台、换源或退出播放页时调用，避免内存占用）
  void clearPrefetchCache() {
    _cacheGeneration++;
    _abort.complete();
    _abort = Completer<void>();
    _sessions.clear();
    _inFlight.clear();
    _prefetchQueue.clear();
    _queuedKeys.clear();
    _segmentCache.clear();
    _liveSessionByUrl.clear();
    _lastRequestedIndexBySession.clear();
    _cachedBytes = 0;
  }

  Future<String> wrapUrlIfNeeded(
    String originalUrl, {
    required bool enabled,
    bool prefetchSegments = true,
    Map<String, String> headers = const {},
  }) async {
    if (!enabled && !prefetchSegments) return originalUrl;
    final lower = originalUrl.toLowerCase();
    if (!lower.contains('.m3u8')) return originalUrl;
    try {
      final host = Uri.tryParse(originalUrl)?.host ?? '';
      if (host.isNotEmpty && headers.isNotEmpty) {
        _headersByHost[host] = Map<String, String>.from(headers);
      }
      await ensureStarted();
      final encoded = Uri.encodeQueryComponent(originalUrl);
      final adFlag = enabled ? '1' : '0';
      final pfFlag = prefetchSegments ? '1' : '0';
      return 'http://127.0.0.1:${_server!.port}/proxy.m3u8?url=$encoded&ad=$adFlag&pf=$pfFlag';
    } catch (_) {
      return originalUrl;
    }
  }

  Map<String, String> _requestHeadersFor(Uri uri) {
    final custom = _headersByHost[uri.host];
    if (custom == null || custom.isEmpty) {
      return const {'User-Agent': _defaultUserAgent};
    }
    return {'User-Agent': _defaultUserAgent, ...custom};
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (path == '/seg' || path.startsWith('/seg/')) {
        await _handleSegmentRequest(request);
        return;
      }
      await _handlePlaylistRequest(request);
    } catch (e) {
      try {
        request.response
          ..statusCode = HttpStatus.badGateway
          ..write('Proxy error: $e');
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _handlePlaylistRequest(HttpRequest request) async {
    final target = request.uri.queryParameters['url'];
    if (target == null || target.isEmpty) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..write('Missing url parameter');
      await request.response.close();
      return;
    }

    final filterAds = request.uri.queryParameters['ad'] != '0';
    final prefetchEnabled = request.uri.queryParameters['pf'] != '0';

    final targetUri = Uri.parse(target);
    final (upstream, effectiveBaseUri) = await _fetchPlaylistWithRetry(
      targetUri,
    );

    if (upstream.statusCode < 200 || upstream.statusCode >= 300) {
      request.response.statusCode = upstream.statusCode;
      await request.response.close();
      return;
    }

    final rawText = utf8.decode(upstream.bodyBytes, allowMalformed: true);
    final lines = rawText.split(RegExp(r'\r?\n'));
    final isMaster = lines.any((l) => l.trim().startsWith('#EXT-X-STREAM-INF'));
    final isVod = lines.any((l) => l.trim() == '#EXT-X-ENDLIST');
    final hasByteRange = lines.any(
      (l) => l.trim().startsWith('#EXT-X-BYTERANGE'),
    );
    final mediaSequence = _parseMediaSequence(lines);

    final shouldProxySegments =
        prefetchEnabled && !isMaster && !hasByteRange && _server != null;

    int? sessionId;
    _PlaylistSession? session;
    final currentWindowIndices = <int>[];
    if (shouldProxySegments) {
      if (!isVod) {
        final existingSid = _liveSessionByUrl[target];
        if (existingSid != null && _sessions.containsKey(existingSid)) {
          sessionId = existingSid;
          session = _sessions.remove(existingSid)!;
          _sessions[existingSid] = session; // 刷新 LRU 位置
        }
      }
      if (sessionId == null || session == null) {
        sessionId = ++_sessionSeq;
        session = _PlaylistSession(isLive: !isVod);
        _sessions[sessionId] = session;
        if (!isVod) {
          _liveSessionByUrl[target] = sessionId;
        }
        while (_sessions.length > _maxSessions) {
          final evictedKey = _sessions.keys.first;
          _sessions.remove(evictedKey);
          _lastRequestedIndexBySession.remove(evictedKey);
          _liveSessionByUrl.removeWhere((_, sid) => sid == evictedKey);
        }
      }
    }

    final cleaned = cleanM3u8Playlist(
      rawText,
      baseUri: effectiveBaseUri,
      proxyPort: _server?.port,
      filterAds: filterAds && (isMaster || isVod),
      prefetchSegments: prefetchEnabled,
      segmentUrlRewriter:
          shouldProxySegments
              ? (resolvedUrl, localIndex) {
                final cacheKey =
                    (!isVod && mediaSequence != null)
                        ? 'live::${mediaSequence + localIndex}::$resolvedUrl'
                        : resolvedUrl;
                final idx = session!.registerSegment(resolvedUrl, cacheKey);
                currentWindowIndices.add(idx);
                final ext = _extractSegmentExtension(resolvedUrl);
                return 'http://127.0.0.1:${_server!.port}/seg/$sessionId/$idx$ext';
              }
              : null,
    );

    if (shouldProxySegments &&
        sessionId != null &&
        currentWindowIndices.isNotEmpty) {
      if (!isVod) {
        // 直播每次刷新播放列表时，立即并发预取窗口末尾最新 3-4 个切片，
        // 避免 mpv 单连接串行拉片在跨网/高延迟源上反复“看几秒卡几秒”。
        final tailStart =
            currentWindowIndices.length > _livePrefetchTailCount
                ? currentWindowIndices.length - _livePrefetchTailCount
                : 0;
        _schedulePrefetchIndices(
          sessionId,
          currentWindowIndices.sublist(tailStart),
        );
      }
    }

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType(
        'application',
        'vnd.apple.mpegurl',
        charset: 'utf-8',
      );
    if (!isVod) {
      request.response.headers.set(
        HttpHeaders.cacheControlHeader,
        'no-cache, no-store',
      );
    }
    request.response.write(cleaned);
    await request.response.close();
  }

  Future<(http.Response, Uri)> _fetchPlaylistWithRetry(Uri targetUri) async {
    final abort = _abort;
    Object? lastError;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        if (abort.isCompleted) throw const HttpException('Playback changed');
        final request = http.AbortableRequest(
          'GET',
          targetUri,
          abortTrigger: abort.future,
        )..headers.addAll(_requestHeadersFor(targetUri));
        final stream = await _client
            .send(request)
            .timeout(const Duration(seconds: 8));
        final resolved =
            stream is http.BaseResponseWithUrl
                ? (stream as http.BaseResponseWithUrl).url
                : targetUri;
        final resp = await http.Response.fromStream(
          stream,
        ).timeout(const Duration(seconds: 8));
        if (resp.statusCode >= 500 && attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          continue;
        }
        return (resp, resolved);
      } catch (e) {
        if (abort.isCompleted) rethrow;
        lastError = e;
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    }
    throw lastError ?? Exception('Failed to fetch playlist');
  }

  static int? _parseMediaSequence(List<String> lines) {
    for (final raw in lines) {
      final line = raw.trim();
      if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        final value = line.substring('#EXT-X-MEDIA-SEQUENCE:'.length).trim();
        return int.tryParse(value);
      }
    }
    return null;
  }

  static String _extractSegmentExtension(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    for (final ext in const ['.ts', '.m4s', '.mp4', '.aac', '.m4a']) {
      if (path.endsWith(ext)) return ext;
    }
    return '.ts';
  }

  Future<void> _handleSegmentRequest(HttpRequest request) async {
    int? sid = int.tryParse(request.uri.queryParameters['sid'] ?? '');
    int? idx = int.tryParse(request.uri.queryParameters['i'] ?? '');
    if (sid == null || idx == null) {
      final segs = request.uri.pathSegments;
      if (segs.length >= 3 && segs[0] == 'seg') {
        sid = int.tryParse(segs[1]);
        final idxPart = segs[2].split('.').first;
        idx = int.tryParse(idxPart);
      }
    }
    final session = sid != null ? _sessions[sid] : null;
    if (session == null ||
        idx == null ||
        idx < 0 ||
        idx >= session.segments.length) {
      request.response
        ..statusCode = HttpStatus.notFound
        ..write('Segment not found');
      await request.response.close();
      return;
    }

    final entry = session.segments[idx];
    final prevIdx = _lastRequestedIndexBySession[sid!];
    _lastRequestedIndexBySession[sid] = idx;

    // 检测到用户拖动进度条或跳片头（非连续跳转）时，清空过期的预取队列，立刻聚焦当前位置后续切片
    if (!session.isLive &&
        prevIdx != null &&
        (idx < prevIdx || idx > prevIdx + 3)) {
      _prefetchQueue.clear();
      _queuedKeys.clear();
    }

    // 播放器正在读第 idx 片时，后台温和并发预取后续切片
    _schedulePrefetchForSession(
      sid,
      startIndex: idx + 1,
      count: session.isLive ? _livePrefetchTailCount : _prefetchAheadCount,
    );

    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);

    // 若既不在缓存也不在预取中，且非 Range 请求：直接边下边推流给播放器，消除整片等待造成的缓冲卡顿
    if (rangeHeader == null &&
        !_segmentCache.containsKey(entry.cacheKey) &&
        !_inFlight.containsKey(entry.cacheKey)) {
      final streamed = await _streamSegmentDirect(request, entry);
      if (streamed) return;
      // 直连流式拉取失败（未发送任何字节），302 回退让 mpv 直连上游切片
      request.response
        ..statusCode = HttpStatus.found
        ..headers.set(HttpHeaders.locationHeader, entry.url);
      await request.response.close();
      return;
    }

    final segment = await _getOrFetchSegment(entry, highPriority: true);
    if (segment == null) {
      // 如果本地预取拉取失败（如证书/代理差异），直接 302 回退让 mpv 直连上游切片，避免卡死或报错
      request.response
        ..statusCode = HttpStatus.found
        ..headers.set(HttpHeaders.locationHeader, entry.url);
      await request.response.close();
      return;
    }

    final data = segment.bytes;
    if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
      final rangeSpec = rangeHeader.substring('bytes='.length).split(',').first;
      final parts = rangeSpec.split('-');
      final start = int.tryParse(parts[0].trim()) ?? 0;
      final end =
          (parts.length > 1 && parts[1].trim().isNotEmpty)
              ? (int.tryParse(parts[1].trim()) ?? (data.length - 1))
              : (data.length - 1);
      if (start >= 0 && start <= end && end < data.length) {
        final slice = Uint8List.sublistView(data, start, end + 1);
        request.response
          ..statusCode = HttpStatus.partialContent
          ..headers.set(HttpHeaders.contentTypeHeader, segment.contentType)
          ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
          ..headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${data.length}',
          )
          ..headers.contentLength = slice.length
          ..add(slice);
        await request.response.close();
        return;
      }
    }

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.set(HttpHeaders.contentTypeHeader, segment.contentType)
      ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..headers.contentLength = data.length
      ..add(data);
    await request.response.close();
  }

  void _schedulePrefetchForSession(
    int sessionId, {
    required int startIndex,
    required int count,
  }) {
    final session = _sessions[sessionId];
    if (session == null) return;
    final end = (startIndex + count).clamp(0, session.segments.length);
    for (var i = startIndex; i < end; i++) {
      _enqueuePrefetch(session.segments[i]);
    }
    _pumpPrefetchQueue();
  }

  void _schedulePrefetchIndices(int sessionId, List<int> indices) {
    final session = _sessions[sessionId];
    if (session == null) return;
    for (final idx in indices) {
      if (idx < 0 || idx >= session.segments.length) continue;
      _enqueuePrefetch(session.segments[idx]);
    }
    _pumpPrefetchQueue();
  }

  void _enqueuePrefetch(_SegmentEntry entry) {
    if (_segmentCache.containsKey(entry.cacheKey) ||
        _inFlight.containsKey(entry.cacheKey) ||
        _queuedKeys.contains(entry.cacheKey)) {
      return;
    }
    _queuedKeys.add(entry.cacheKey);
    _prefetchQueue.addLast(entry);
  }

  void _pumpPrefetchQueue() {
    while (_activePrefetches < _maxConcurrentPrefetch &&
        _prefetchQueue.isNotEmpty) {
      final entry = _prefetchQueue.removeFirst();
      _queuedKeys.remove(entry.cacheKey);
      if (_segmentCache.containsKey(entry.cacheKey) ||
          _inFlight.containsKey(entry.cacheKey)) {
        continue;
      }
      _activePrefetches++;
      _getOrFetchSegment(entry, highPriority: false).whenComplete(() {
        _activePrefetches--;
        _pumpPrefetchQueue();
      });
    }
  }

  Future<_CachedSegment?> _getOrFetchSegment(
    _SegmentEntry entry, {
    required bool highPriority,
  }) {
    final cached = _segmentCache.remove(entry.cacheKey);
    if (cached != null) {
      // 刷新 LRU 位置
      _segmentCache[entry.cacheKey] = cached;
      return Future.value(cached);
    }

    final existing = _inFlight[entry.cacheKey];
    if (existing != null) return existing;

    final gen = _cacheGeneration;
    final future = _fetchSegmentWithRetry(
          entry.url,
          maxAttempts: highPriority ? 1 : 2,
        )
        .then((seg) {
          if (seg != null && gen == _cacheGeneration) {
            _putInCache(entry.cacheKey, seg);
          }
          return seg;
        })
        .whenComplete(() {
          if (gen == _cacheGeneration) _inFlight.remove(entry.cacheKey);
        });

    _inFlight[entry.cacheKey] = future;
    return future;
  }

  Future<bool> _streamSegmentDirect(
    HttpRequest request,
    _SegmentEntry entry,
  ) async {
    final gen = _cacheGeneration;
    bool headersSent = false;
    try {
      final req = http.Request('GET', Uri.parse(entry.url))
        ..headers.addAll(_requestHeadersFor(Uri.parse(entry.url)));
      final upstream = await _client
          .send(req)
          .timeout(const Duration(seconds: 12));
      if (upstream.statusCode < 200 || upstream.statusCode >= 300) {
        await upstream.stream.drain<void>();
        return false;
      }

      final ct = upstream.headers['content-type'] ?? 'video/mp2t';
      final contentLength = upstream.contentLength;
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.set(HttpHeaders.contentTypeHeader, ct)
        ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (contentLength != null && contentLength >= 0) {
        request.response.headers.contentLength = contentLength;
      }
      request.response.bufferOutput = false;
      headersSent = true;

      final maxCacheable = _maxCacheBytes ~/ 2;
      final builder = BytesBuilder(copy: false);
      var totalBytes = 0;
      var cacheable = true;

      await for (final chunk in upstream.stream.timeout(
        const Duration(seconds: 20),
      )) {
        request.response.add(chunk);
        totalBytes += chunk.length;
        if (cacheable) {
          if (totalBytes <= maxCacheable) {
            builder.add(chunk);
          } else {
            cacheable = false;
            builder.clear();
          }
        }
      }

      await request.response.close();
      if (cacheable && totalBytes > 0 && gen == _cacheGeneration) {
        _putInCache(
          entry.cacheKey,
          _CachedSegment(bytes: builder.takeBytes(), contentType: ct),
        );
      }
      return true;
    } catch (_) {
      if (headersSent) {
        try {
          await request.response.close();
        } catch (_) {}
        return true;
      }
      return false;
    }
  }

  Future<_CachedSegment?> _fetchSegmentWithRetry(
    String url, {
    required int maxAttempts,
  }) async {
    final uri = Uri.parse(url);
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        final resp = await _client
            .get(uri, headers: _requestHeadersFor(uri))
            .timeout(const Duration(seconds: 20));
        if (resp.statusCode >= 200 && resp.statusCode < 300) {
          final ct = resp.headers['content-type'] ?? 'video/mp2t';
          return _CachedSegment(bytes: resp.bodyBytes, contentType: ct);
        }
      } catch (_) {
        if (attempt + 1 < maxAttempts) {
          await Future<void>.delayed(
            Duration(milliseconds: 250 * (attempt + 1)),
          );
        }
      }
    }
    return null;
  }

  void _putInCache(String url, _CachedSegment seg) {
    final existing = _segmentCache.remove(url);
    if (existing != null) {
      _cachedBytes -= existing.bytes.length;
    }

    // 单个切片超过总预算一半时不缓存，避免撑爆内存
    if (seg.bytes.length > _maxCacheBytes ~/ 2) return;

    _segmentCache[url] = seg;
    _cachedBytes += seg.bytes.length;

    while (_segmentCache.length > _maxCacheEntries ||
        _cachedBytes > _maxCacheBytes) {
      final oldestKey = _segmentCache.keys.first;
      final removed = _segmentCache.remove(oldestKey);
      if (removed != null) {
        _cachedBytes -= removed.bytes.length;
      }
    }
  }

  static String cleanM3u8Playlist(
    String rawM3u8, {
    required Uri baseUri,
    int? proxyPort,
    bool filterAds = true,
    bool prefetchSegments = true,
    String Function(String segmentUrl, int index)? segmentUrlRewriter,
  }) {
    final lines = rawM3u8.split(RegExp(r'\r?\n'));
    final isMasterPlaylist = lines.any(
      (l) => l.trim().startsWith('#EXT-X-STREAM-INF'),
    );

    if (isMasterPlaylist) {
      final out = <String>[];
      final adFlag = filterAds ? '1' : '0';
      final pfFlag = prefetchSegments ? '1' : '0';
      for (final rawLine in lines) {
        final line = rawLine.trim();
        if (line.isEmpty) continue;
        if (line.startsWith('#')) {
          out.add(_rewriteUriAttribute(line, baseUri));
        } else {
          final resolved = baseUri.resolve(line).toString();
          if (proxyPort != null && resolved.toLowerCase().contains('.m3u8')) {
            out.add(
              'http://127.0.0.1:$proxyPort/proxy.m3u8?url=${Uri.encodeQueryComponent(resolved)}&ad=$adFlag&pf=$pfFlag',
            );
          } else {
            out.add(resolved);
          }
        }
      }
      return out.join('\n');
    }

    // Media playlist: 将切片按 #EXT-X-DISCONTINUITY 分段分析
    final header = <String>[];
    final blocks = <List<String>>[];
    List<String>? currentBlock;

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      if (line == '#EXT-X-DISCONTINUITY') {
        currentBlock = [];
        blocks.add(currentBlock);
        continue;
      }

      if (currentBlock == null) {
        if (line.startsWith('#EXTINF') || !line.startsWith('#')) {
          currentBlock = [line];
          blocks.add(currentBlock);
        } else {
          header.add(_rewriteUriAttribute(line, baseUri));
        }
      } else {
        if (line == '#EXT-X-ENDLIST') {
          continue;
        }
        currentBlock.add(line);
      }
    }

    final output = <String>[...header];
    final structuralAdBlocks = detectAdBlockIndices(
      blocks,
      baseUri: baseUri,
      hasEncryptionOrMap: lines.any(
        (l) =>
            l.startsWith('#EXT-X-KEY') ||
            l.startsWith('#EXT-X-MAP') ||
            l.startsWith('#EXT-X-BYTERANGE'),
      ),
    );

    var segmentIndex = 0;

    for (var i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      if (filterAds && structuralAdBlocks.contains(i)) {
        continue;
      }

      if (i > 0 && output.isNotEmpty && output.last != '#EXT-X-DISCONTINUITY') {
        output.add('#EXT-X-DISCONTINUITY');
      }

      for (final line in block) {
        if (line.startsWith('#')) {
          output.add(_rewriteUriAttribute(line, baseUri));
        } else {
          final resolved = baseUri.resolve(line).toString();
          if (segmentUrlRewriter != null) {
            output.add(segmentUrlRewriter(resolved, segmentIndex++));
          } else {
            output.add(resolved);
          }
        }
      }
    }

    if (lines.any((l) => l.trim() == '#EXT-X-ENDLIST')) {
      output.add('#EXT-X-ENDLIST');
    }
    return output.join('\n');
  }

  static final RegExp _adKeywordRegex = RegExp(
    r'(^|[/_-])(ad|ads|advert|guanggao|promo|adjump|commercial)([/_.-]|$)',
    caseSensitive: false,
  );

  /// 第二代 HLS 结构特征去广告识别引擎：
  /// 1. 显式广告路径识别（兼容所有长度列表）；
  /// 2. 针对长正片（>=18 个分片且总时长 >=90s）：识别被 #EXT-X-DISCONTINUITY 隔离的短时异构插播块
  ///    （总时长 <=45s 且分片数 <=12，同时 CDN 目录前缀或文件名哈希长度与正片主基线显著偏离）。
  static Set<int> detectAdBlockIndices(
    List<List<String>> blocks, {
    required Uri baseUri,
    required bool hasEncryptionOrMap,
  }) {
    if (blocks.length < 3 || hasEncryptionOrMap) return const {};

    final blockSegments = <List<Uri>>[];
    final blockDurations = <double>[];
    final dirCounts = <String, int>{};
    final nameLengths = <int>[];
    var totalSegments = 0;
    var totalDuration = 0.0;

    for (final block in blocks) {
      final uris = <Uri>[];
      var dur = 0.0;
      for (final raw in block) {
        if (raw.startsWith('#EXTINF:')) {
          final val = double.tryParse(
            raw.substring('#EXTINF:'.length).split(',').first.trim(),
          );
          if (val != null && val > 0) dur += val;
        } else if (!raw.startsWith('#')) {
          final u = baseUri.resolve(raw);
          uris.add(u);
          final dir = _parentDirKey(u);
          dirCounts[dir] = (dirCounts[dir] ?? 0) + 1;
          final segName = u.pathSegments.isNotEmpty ? u.pathSegments.last : '';
          if (segName.isNotEmpty) nameLengths.add(segName.length);
        }
      }
      blockSegments.add(uris);
      blockDurations.add(dur);
      totalSegments += uris.length;
      totalDuration += dur;
    }

    String? majorityDir;
    var majorityDirCount = 0;
    for (final e in dirCounts.entries) {
      if (e.value > majorityDirCount) {
        majorityDirCount = e.value;
        majorityDir = e.key;
      }
    }
    final hasStrongDirBaseline =
        totalSegments >= 18 &&
        majorityDir != null &&
        majorityDirCount >= (totalSegments * 0.65);

    int? medianNameLen;
    if (nameLengths.length >= 18) {
      final sorted = [...nameLengths]..sort();
      medianNameLen = sorted[sorted.length ~/ 2];
    }

    final detected = <int>{};
    for (var i = 1; i < blocks.length - 1; i++) {
      final segs = blockSegments[i];
      if (segs.isEmpty) continue;

      final explicitAd = segs.every((u) => _adKeywordRegex.hasMatch(u.path));
      if (explicitAd) {
        detected.add(i);
        continue;
      }

      // 结构异构插播广告判定：仅在正片规模充足时启用，杜绝误伤短片或同源章节
      final blockDur = blockDurations[i];
      if (totalSegments >= 18 &&
          totalDuration >= 90.0 &&
          segs.length <= 12 &&
          blockDur > 0 &&
          blockDur <= 45.0) {
        final dirDiverged =
            hasStrongDirBaseline &&
            segs.every((u) => _parentDirKey(u) != majorityDir);
        final namePatternDiverged =
            medianNameLen != null &&
            segs.every((u) {
              final name = u.pathSegments.isNotEmpty ? u.pathSegments.last : '';
              return (name.length - medianNameLen!).abs() >= 8;
            });
        if (dirDiverged || namePatternDiverged) {
          detected.add(i);
        }
      }
    }
    return detected;
  }

  static String _parentDirKey(Uri u) {
    final segs = u.pathSegments;
    final dirPath =
        segs.length <= 1 ? '/' : '/${segs.sublist(0, segs.length - 1).join("/")}';
    return '${u.host}:$dirPath';
  }

  static String _rewriteUriAttribute(String tagLine, Uri baseUri) {
    return tagLine.replaceAllMapped(RegExp(r'URI="([^"]+)"'), (match) {
      final raw = match.group(1) ?? '';
      if (raw.isEmpty) return match.group(0)!;
      final resolved = baseUri.resolve(raw).toString();
      return 'URI="$resolved"';
    });
  }

  Future<void> dispose() async {
    clearPrefetchCache();
    _sessions.clear();
    await _binding;
    await _server?.close(force: true);
    _server = null;
    _client.close();
  }
}
