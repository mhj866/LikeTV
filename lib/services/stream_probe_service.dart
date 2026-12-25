import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/video_item.dart';
import 'm3u8_ad_filter_service.dart';

class QualityOption {
  const QualityOption({
    required this.label,
    required this.url,
    required this.height,
    required this.bandwidth,
    this.isAuto = false,
  });

  final String label;
  final String url;
  final int height;
  final int bandwidth;
  final bool isAuto;
}

class StreamProbeResult {
  const StreamProbeResult({
    required this.qualityLabel,
    required this.qualityScore,
    required this.hasSuspectedAds,
    required this.latencyMs,
    this.resolutionText = '',
    this.bitrateKbps = 0,
    this.qualityOptions = const [],
    this.probed = false,
  });

  final String qualityLabel;
  final int qualityScore;
  final bool hasSuspectedAds;
  final int latencyMs;
  final String resolutionText;
  final int bitrateKbps;
  final List<QualityOption> qualityOptions;
  final bool probed;

  StreamProbeResult copyWith({
    String? qualityLabel,
    int? qualityScore,
    bool? hasSuspectedAds,
    int? latencyMs,
    String? resolutionText,
    int? bitrateKbps,
    List<QualityOption>? qualityOptions,
    bool? probed,
  }) {
    return StreamProbeResult(
      qualityLabel: qualityLabel ?? this.qualityLabel,
      qualityScore: qualityScore ?? this.qualityScore,
      hasSuspectedAds: hasSuspectedAds ?? this.hasSuspectedAds,
      latencyMs: latencyMs ?? this.latencyMs,
      resolutionText: resolutionText ?? this.resolutionText,
      bitrateKbps: bitrateKbps ?? this.bitrateKbps,
      qualityOptions: qualityOptions ?? this.qualityOptions,
      probed: probed ?? this.probed,
    );
  }
}

class StreamProbeService {
  StreamProbeService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  final Map<String, StreamProbeResult> _cache = {};

  static final _adKeywordRegex = RegExp(
    r'(^|[/_-])(ad|ads|advert|guanggao|promo)([/_.-]|$)',
    caseSensitive: false,
  );

  /// 静态即时评估（不发网络请求），用于搜索结果聚合时的初始排序
  static StreamProbeResult estimateFromMetadata(VideoItem item) {
    final text =
        '${item.remarks} ${item.title} ${item.playLines.map((e) => e.name).join(" ")}'
            .toLowerCase();

    final isCamOrLow =
        text.contains('枪版') ||
        text.contains('抢先') ||
        text.contains('tc') ||
        text.contains('cam') ||
        RegExp(r'(^|\s|[^a-z])ts($|\s|[^a-z])').hasMatch(text);

    final suspectedAds =
        isCamOrLow ||
        text.contains('广告') ||
        text.contains('试看') ||
        text.contains('水印');

    final guessed = _guessQualityFromText(text, isCamOrLow: isCamOrLow);

    return StreamProbeResult(
      qualityLabel: guessed.$1,
      qualityScore: guessed.$2,
      hasSuspectedAds: suspectedAds,
      latencyMs: 9999,
      probed: false,
    );
  }

  static (String, int) _guessQualityFromText(
    String rawText, {
    bool isCamOrLow = false,
  }) {
    final text = rawText.toLowerCase();
    if (text.contains('4k') || text.contains('2160')) {
      return ('4K', 400);
    }
    if (text.contains('蓝光') ||
        text.contains('1080') ||
        text.contains('fhd') ||
        text.contains('超清') ||
        text.contains('臻彩') ||
        text.contains('2000k') ||
        text.contains('2500k') ||
        text.contains('3000k')) {
      return ('1080P', 300);
    }
    if (text.contains('720') ||
        text.contains('hd') ||
        text.contains('高清') ||
        text.contains('1000k') ||
        text.contains('1200k') ||
        text.contains('1500k')) {
      return ('720P', 200);
    }
    if (text.contains('480') ||
        text.contains('标清') ||
        text.contains('800k') ||
        text.contains('500k')) {
      return ('480P', 100);
    }
    if (isCamOrLow) {
      return ('抢先/低清', 30);
    }
    return ('默认', 150);
  }

  /// 排序比较器：无广告优先 > 清晰度高优先 > 有直链优先 > 延迟低优先
  static int compareRankedVariants(
    VideoItem a,
    StreamProbeResult probeA,
    VideoItem b,
    StreamProbeResult probeB,
  ) {
    if (probeA.hasSuspectedAds != probeB.hasSuspectedAds) {
      return probeA.hasSuspectedAds ? 1 : -1;
    }
    if (probeA.probed != probeB.probed) return probeA.probed ? -1 : 1;
    if (probeA.probed && probeA.latencyMs ~/ 1000 != probeB.latencyMs ~/ 1000) {
      return probeA.latencyMs.compareTo(probeB.latencyMs);
    }
    if (probeA.qualityScore != probeB.qualityScore) {
      return probeB.qualityScore.compareTo(probeA.qualityScore);
    }
    final directA = a.hasPlayableLines ? 1 : 0;
    final directB = b.hasPlayableLines ? 1 : 0;
    if (directA != directB) {
      return directB.compareTo(directA);
    }
    return probeA.latencyMs.compareTo(probeB.latencyMs);
  }

  final _penalty = <String, DateTime>{};
  void reportStall(String sourceId) {
    _penalty[sourceId] = DateTime.now().add(const Duration(minutes: 5));
  }

  int penalty(String id) =>
      _penalty[id]?.isAfter(DateTime.now()) == true ? 1 : 0;
  final _expires = <String, DateTime>{};
  final _active = <String, Future<StreamProbeResult>>{};
  StreamProbeResult? getCached(String url) {
    if (_expires[url]?.isAfter(DateTime.now()) != true) {
      _expires.remove(url);
      _cache.remove(url);
      return null;
    }
    return _cache[url];
  }

  void _remember(String url, StreamProbeResult result) {
    if (_cache.length >= 128) {
      final first = _cache.keys.first;
      _cache.remove(first);
      _expires.remove(first);
    }
    _cache[url] = result;
    _expires[url] = DateTime.now().add(const Duration(minutes: 3));
  }

  Future<StreamProbeResult> probeUrl(String url, {VideoItem? fallbackItem}) =>
      _active.putIfAbsent(
        url,
        () => _probe(url, fallbackItem: fallbackItem).whenComplete(() {
          _active.remove(url);
        }),
      );

  void updateResolvedResolution(String url, int width, int height) {
    if (height <= 0) return;
    final existing = getCached(url);
    if (existing == null) return;
    final label = labelFromHeight(height);
    final score = scoreFromHeight(height);
    final resText = width > 0 ? '$width×$height' : '${height}P';
    _cache[url] = existing.copyWith(
      qualityLabel: label,
      qualityScore: score,
      resolutionText: resText,
      probed: true,
    );
  }

  Future<StreamProbeResult> _probe(
    String url, {
    VideoItem? fallbackItem,
  }) async {
    final cached = getCached(url);
    if (cached != null) return cached;

    final fallback =
        fallbackItem != null
            ? estimateFromMetadata(fallbackItem)
            : const StreamProbeResult(
              qualityLabel: '默认',
              qualityScore: 150,
              hasSuspectedAds: false,
              latencyMs: 9999,
            );

    if (!url.toLowerCase().contains('.m3u8')) {
      return fallback;
    }

    final watch = Stopwatch()..start();
    try {
      final uri = Uri.parse(url);
      final resp = await _client
          .get(
            uri,
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
            },
          )
          .timeout(const Duration(seconds: 6));
      watch.stop();

      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return fallback;
      }

      final text = utf8.decode(resp.bodyBytes, allowMalformed: true);
      if (!text.trimLeft().startsWith('#EXTM3U')) return fallback;
      var parsed = parseM3u8Probe(
        text,
        baseUri: uri,
        latencyMs: watch.elapsedMilliseconds,
        fallback: fallback,
      );

      // 如果是 Master Playlist，进一步探测最高清子流是否含插播广告，必要时通过首分片 HEAD 估算码率
      if (parsed.qualityOptions.length > 1) {
        final topVariant = parsed.qualityOptions.firstWhere(
          (o) => !o.isAuto,
          orElse: () => parsed.qualityOptions.first,
        );
        try {
          final subUri = Uri.parse(topVariant.url);
          final subResp = await _client
              .get(
                subUri,
                headers: const {
                  'User-Agent':
                      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
                },
              )
              .timeout(const Duration(seconds: 5));
          if (subResp.statusCode >= 200 && subResp.statusCode < 300) {
            final subText = utf8.decode(
              subResp.bodyBytes,
              allowMalformed: true,
            );
            final hasAds = detectSuspectedAds(subText);
            parsed = parsed.copyWith(hasSuspectedAds: hasAds, probed: true);
            if (parsed.qualityLabel == '默认') {
              parsed = await _enrichFromFirstSegmentHead(
                subText,
                subUri,
                parsed,
              );
            }
          }
        } catch (_) {}
      } else if (parsed.qualityLabel == '默认') {
        // 单码率媒体列表：用首个 .ts 分片的 HEAD 请求读取 Content-Length 计算真实码率来判定清晰度
        parsed = await _enrichFromFirstSegmentHead(text, uri, parsed);
      }

      _remember(url, parsed);
      return parsed;
    } catch (_) {
      watch.stop();
      return fallback;
    }
  }

  Future<StreamProbeResult> _enrichFromFirstSegmentHead(
    String mediaM3u8,
    Uri baseUri,
    StreamProbeResult current,
  ) async {
    final seg = _extractFirstNonAdSegment(mediaM3u8, baseUri);
    if (seg == null) return current;
    try {
      final headResp = await _client
          .head(
            Uri.parse(seg.$1),
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
            },
          )
          .timeout(const Duration(seconds: 4));
      final lengthStr = headResp.headers['content-length'];
      final bytes = int.tryParse(lengthStr ?? '') ?? 0;
      if (bytes > 0 && seg.$2 > 0.5) {
        final kbps = ((bytes * 8) / (seg.$2 * 1000)).round();
        final label = labelFromBitrateKbps(kbps);
        final score = scoreFromBitrateKbps(kbps);
        return current.copyWith(
          qualityLabel: label,
          qualityScore: score,
          bitrateKbps: kbps,
          probed: true,
        );
      }
    } catch (_) {}
    return current;
  }

  static (String, double)? _extractFirstNonAdSegment(
    String mediaM3u8,
    Uri baseUri,
  ) {
    final lines =
        mediaM3u8
            .split(RegExp(r'\r?\n'))
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();

    double? pendingDur;
    for (final line in lines) {
      if (line.startsWith('#EXTINF:')) {
        pendingDur = double.tryParse(
          line.substring('#EXTINF:'.length).split(',').first.trim(),
        );
      } else if (!line.startsWith('#') && pendingDur != null) {
        if (!_adKeywordRegex.hasMatch(line)) {
          return (baseUri.resolve(line).toString(), pendingDur);
        }
        pendingDur = null;
      }
    }
    return null;
  }

  static StreamProbeResult parseM3u8Probe(
    String rawM3u8, {
    required Uri baseUri,
    required int latencyMs,
    required StreamProbeResult fallback,
  }) {
    final lines =
        rawM3u8
            .split(RegExp(r'\r?\n'))
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();

    final isMaster = lines.any((l) => l.startsWith('#EXT-X-STREAM-INF'));
    if (isMaster) {
      final variants = <QualityOption>[];
      String bestResText = '';
      int bestHeight = 0;
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (!line.startsWith('#EXT-X-STREAM-INF')) continue;

        String? nextUrl;
        for (var j = i + 1; j < lines.length; j++) {
          if (!lines[j].startsWith('#')) {
            nextUrl = baseUri.resolve(lines[j]).toString();
            break;
          }
        }
        if (nextUrl == null) continue;

        final resMatch = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(line);
        final bwMatch = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line);
        final width =
            resMatch != null ? (int.tryParse(resMatch.group(1)!) ?? 0) : 0;
        final height =
            resMatch != null ? (int.tryParse(resMatch.group(2)!) ?? 0) : 0;
        final bandwidth =
            bwMatch != null ? (int.tryParse(bwMatch.group(1)!) ?? 0) : 0;

        String label;
        if (height > 0) {
          label = labelFromHeight(height);
          if (height > bestHeight) {
            bestHeight = height;
            bestResText = width > 0 ? '$width×$height' : '${height}P';
          }
        } else {
          final urlGuess = _guessQualityFromText(nextUrl);
          if (urlGuess.$1 != '默认') {
            label = urlGuess.$1;
          } else if (bandwidth > 0) {
            label = labelFromBitrateKbps((bandwidth / 1000).round());
          } else {
            label = fallback.qualityLabel;
          }
        }

        variants.add(
          QualityOption(
            label: label,
            url: nextUrl,
            height: height,
            bandwidth: bandwidth,
          ),
        );
      }

      variants.sort((a, b) {
        if (a.height != b.height) return b.height.compareTo(a.height);
        return b.bandwidth.compareTo(a.bandwidth);
      });

      final best = variants.isNotEmpty ? variants.first : null;
      int bestScore = fallback.qualityScore;
      String bestLabel = fallback.qualityLabel;
      int bestKbps = 0;
      if (best != null) {
        bestKbps = (best.bandwidth / 1000).round();
        if (best.height > 0) {
          bestScore = scoreFromHeight(
            best.height,
            fallbackScore: fallback.qualityScore,
          );
          bestLabel = best.label;
        } else if (best.label != '默认') {
          bestLabel = best.label;
          bestScore =
              best.bandwidth > 0
                  ? scoreFromBitrateKbps(bestKbps)
                  : _guessQualityFromText(best.label).$2;
        }
      }

      final options =
          variants.length > 1
              ? <QualityOption>[
                QualityOption(
                  label: '自动 ($bestLabel)',
                  url: baseUri.toString(),
                  height: best?.height ?? 0,
                  bandwidth: best?.bandwidth ?? 0,
                  isAuto: true,
                ),
                ...variants,
              ]
              : const <QualityOption>[];

      return StreamProbeResult(
        qualityLabel: bestLabel,
        qualityScore: bestScore,
        hasSuspectedAds: fallback.hasSuspectedAds,
        latencyMs: latencyMs,
        resolutionText: bestResText,
        bitrateKbps: bestKbps,
        qualityOptions: options,
        probed: true,
      );
    }

    final hasAds = detectSuspectedAds(rawM3u8);
    // 单码率媒体列表：优先尝试从 URL 路径中提取清晰度特征（如 1080p / 2000k）
    var label = fallback.qualityLabel;
    var score = fallback.qualityScore;
    if (label == '默认') {
      final urlGuess = _guessQualityFromText(baseUri.toString());
      if (urlGuess.$1 != '默认') {
        label = urlGuess.$1;
        score = urlGuess.$2;
      }
    }

    return StreamProbeResult(
      qualityLabel: label,
      qualityScore: score,
      hasSuspectedAds: hasAds,
      latencyMs: latencyMs,
      probed: true,
    );
  }

  static bool detectSuspectedAds(String rawM3u8, {Uri? baseUri}) {
    final lines =
        rawM3u8
            .split(RegExp(r'\r?\n'))
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();

    final blocks = <List<String>>[];
    List<String>? currentBlock;

    for (final line in lines) {
      if (line == '#EXT-X-DISCONTINUITY') {
        currentBlock = [];
        blocks.add(currentBlock);
        continue;
      }
      if (currentBlock == null) {
        if (line.startsWith('#EXTINF') || !line.startsWith('#')) {
          currentBlock = [line];
          blocks.add(currentBlock);
        }
      } else if (line != '#EXT-X-ENDLIST') {
        currentBlock.add(line);
      }
    }

    final adBlocks = M3u8AdFilterService.detectAdBlockIndices(
      blocks,
      baseUri: baseUri ?? Uri.parse('https://probe.local/hls/index.m3u8'),
      hasEncryptionOrMap: lines.any(
        (l) =>
            l.startsWith('#EXT-X-KEY') ||
            l.startsWith('#EXT-X-MAP') ||
            l.startsWith('#EXT-X-BYTERANGE'),
      ),
    );
    return adBlocks.isNotEmpty;
  }

  static String labelFromHeight(int height, {int bandwidth = 0}) {
    if (height >= 2000) return '4K';
    if (height >= 1000) return '1080P';
    if (height >= 700) return '720P';
    if (height >= 450) return '480P';
    if (height > 0) return '${height}P';
    if (bandwidth > 0) return labelFromBitrateKbps((bandwidth / 1000).round());
    return '标清';
  }

  static int scoreFromHeight(int height, {int fallbackScore = 150}) {
    if (height >= 2000) return 400;
    if (height >= 1000) return 300;
    if (height >= 700) return 200;
    if (height >= 450) return 100;
    if (height > 0) return 60;
    return fallbackScore;
  }

  static String labelFromBitrateKbps(int kbps) {
    if (kbps >= 5500) return '4K';
    if (kbps >= 2000) return '1080P';
    if (kbps >= 950) return '720P';
    if (kbps >= 450) return '480P';
    return '360P';
  }

  static int scoreFromBitrateKbps(int kbps) {
    if (kbps >= 5500) return 400;
    if (kbps >= 2000) return 300;
    if (kbps >= 950) return 200;
    if (kbps >= 450) return 100;
    return 60;
  }

  void dispose() {
    _client.close();
  }
}
