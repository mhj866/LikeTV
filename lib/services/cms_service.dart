import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/video_item.dart';
import '../models/video_source.dart';
import 'demo_catalog.dart';
import 'stream_probe_service.dart';

class SourceSearchFailure {
  const SourceSearchFailure({required this.sourceName, required this.message});

  final String sourceName;
  final String message;
}

class AggregatedSearchResult {
  const AggregatedSearchResult({required this.groups, required this.failures});

  final List<AggregatedVideo> groups;
  final List<SourceSearchFailure> failures;
}

class SourcePingResult {
  const SourcePingResult({
    required this.ok,
    required this.latencyMs,
    this.error,
  });

  final bool ok;
  final int latencyMs;
  final String? error;
}

class CmsService {
  CmsService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const _defaultTimeout = Duration(seconds: 12);

  static const _defaultHeaders = <String, String>{
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36',
    'Accept': 'application/json, text/plain, */*',
  };

  Uri _buildUri(String baseUrl, Map<String, String> params) {
    final trimmed = baseUrl.trim();
    final parsed = Uri.parse(trimmed);
    final mergedQuery = Map<String, String>.from(parsed.queryParameters)
      ..addAll(params);
    return parsed.replace(queryParameters: mergedQuery);
  }

  Map<String, String> _headersFor(VideoSource source) {
    return {..._defaultHeaders, ...source.headers};
  }

  Future<Map<String, dynamic>> _getJson(
    Uri uri,
    Map<String, String> headers,
  ) async {
    final response = await _client
        .get(uri, headers: headers)
        .timeout(_defaultTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('HTTP ${response.statusCode}');
    }
    final body = utf8.decode(response.bodyBytes, allowMalformed: true).trim();
    final decoded = jsonDecode(body);
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
    throw const FormatException('返回数据不是合法 JSON 对象');
  }

  Future<SourcePingResult> pingSource(VideoSource source) async {
    if (DemoCatalog.isDemoSource(source)) {
      return const SourcePingResult(ok: true, latencyMs: 1);
    }
    final watch = Stopwatch()..start();
    try {
      final uri = _buildUri(source.apiUrl, {'ac': 'videolist', 'pg': '1'});
      final data = await _getJson(uri, _headersFor(source));
      watch.stop();
      final list = data['list'];
      if (list is List) {
        return SourcePingResult(ok: true, latencyMs: watch.elapsedMilliseconds);
      }
      return SourcePingResult(
        ok: false,
        latencyMs: watch.elapsedMilliseconds,
        error: '缺少 list 字段',
      );
    } catch (e) {
      watch.stop();
      return SourcePingResult(
        ok: false,
        latencyMs: watch.elapsedMilliseconds,
        error: e.toString(),
      );
    }
  }

  Future<List<VideoItem>> fetchLatest(
    VideoSource source, {
    int page = 1,
  }) async {
    if (DemoCatalog.isDemoSource(source)) {
      return DemoCatalog.itemsFor(source);
    }
    final uri = _buildUri(source.apiUrl, {
      'ac': 'videolist',
      'pg': page.toString(),
    });
    final data = await _getJson(uri, _headersFor(source));
    return _parseVideoList(data, source);
  }

  Future<List<VideoItem>> searchSingleSource(
    VideoSource source,
    String keyword, {
    int page = 1,
  }) async {
    if (DemoCatalog.isDemoSource(source)) {
      return DemoCatalog.search(source, keyword);
    }
    final uri = _buildUri(source.apiUrl, {
      'ac': 'videolist',
      'wd': keyword.trim(),
      'pg': page.toString(),
    });
    final data = await _getJson(uri, _headersFor(source));
    final items = _parseVideoList(data, source);
    if (items.isNotEmpty) {
      final pages = int.tryParse(data['pagecount'].toString()) ?? 1;
      final exact = normalizeTitle(keyword);
      if (page == 1 &&
          pages > 1 &&
          !items.any((v) => normalizeTitle(v.title) == exact)) {
        for (int n = 2; n <= pages && n <= 4; n++) {
          try {
            final more = await searchSingleSource(
              source,
              keyword,
              page: n,
            ).timeout(const Duration(seconds: 2));
            final matches =
                more.where((v) => normalizeTitle(v.title) == exact).toList();
            if (matches.isNotEmpty) {
              return [...matches, ...items];
            }
          } catch (_) {
            break;
          }
        }
      }
      return items;
    }

    // 部分采集站只支持 ac=list 搜索，再通过 ac=detail 拉取详情
    final fallbackUri = _buildUri(source.apiUrl, {
      'ac': 'list',
      'wd': keyword.trim(),
      'pg': page.toString(),
    });
    final fallbackData = await _getJson(fallbackUri, _headersFor(source));
    return _parseVideoList(fallbackData, source);
  }

  // Reuse ongoing requests when the user opens a result before all sites reply.
  final _queries =
      <(VideoSource, String), (DateTime, Future<List<VideoItem>>)>{};
  Future<List<VideoItem>> _query(VideoSource source, String title) {
    final key = (source, title.trim());
    final now = DateTime.now();
    _queries.removeWhere((_, entry) => entry.$1.isBefore(now));
    final cached = _queries[key];
    if (cached != null) return cached.$2;
    final result = searchSingleSource(
      source,
      title,
    ).timeout(const Duration(seconds: 10));
    if (_queries.length >= 128) _queries.remove(_queries.keys.first);
    _queries[key] = (now.add(const Duration(seconds: 45)), result);
    result.then<void>(
      (_) {},
      onError: (Object e) {
        if (_queries[key]?.$2 == result) _queries.remove(key);
      },
    );
    return result;
  }

  void refreshTitle(String title) {
    _queries.removeWhere((key, _) => key.$2 == title.trim());
  }

  Future<void> discoverAlternates(
    VideoItem seed,
    List<VideoSource> sources,
    void Function(List<VideoItem>) add,
  ) async {
    void receive(AggregatedSearchResult result) {
      final same = aggregateByTitle([
        seed,
        ...result.groups.expand((g) => g.variants),
      ]);
      final group = same.firstWhere(
        (g) => g.variants.any((v) => v.uniqueKey == seed.uniqueKey),
        orElse: () => const AggregatedVideo(normalizedTitle: '', variants: []),
      );
      add(group.variants.where((v) => v.sourceId != seed.sourceId).toList());
    }

    receive(
      await searchAll(
        sources.where((src) => src.id != seed.sourceId).toList(),
        seed.title,
        onPartial: receive,
      ),
    );
  }

  final _errors = <String, int>{};
  final _until = <String, DateTime>{};
  Future<AggregatedSearchResult> searchAll(
    List<VideoSource> sources,
    String keyword, {
    void Function(AggregatedSearchResult)? onPartial,
  }) async {
    final enabled = sources.where((s) => s.isEnabled).toList();
    if (enabled.isEmpty || keyword.trim().isEmpty) {
      return const AggregatedSearchResult(groups: [], failures: []);
    }

    final allItems = <VideoItem>[];
    final failures = <SourceSearchFailure>[];

    AggregatedSearchResult snapshot() => AggregatedSearchResult(
      groups: aggregateByTitle(allItems, keyword: keyword),
      failures: List.unmodifiable(failures),
    );
    Timer? pending;
    bool sent = false;
    await Future.wait(
      enabled.map((source) async {
        final key = source.apiUrl;
        if (_until[key]?.isAfter(DateTime.now()) == true) {
          failures.add(
            SourceSearchFailure(
              sourceName: source.name,
              message: '连续失败，暂缓请求 2 分钟',
            ),
          );
          return;
        }
        try {
          final items = await _query(source, keyword);
          _errors.remove(key);
          _until.remove(key);
          allItems.addAll(items);
          if (items.isNotEmpty && onPartial != null) {
            if (!sent) {
              sent = true;
              onPartial(snapshot());
            } else {
              pending ??= Timer(const Duration(milliseconds: 160), () {
                pending = null;
                onPartial(snapshot());
              });
            }
          }
        } catch (e) {
          if (_errors.update(key, (n) => n + 1, ifAbsent: () => 1) >= 3) {
            _until[key] = DateTime.now().add(const Duration(minutes: 2));
          }
          failures.add(
            SourceSearchFailure(sourceName: source.name, message: e.toString()),
          );
        }
      }),
    );

    pending?.cancel();
    return snapshot();
  }

  Future<VideoItem> fetchDetail(VideoSource source, VideoItem item) async {
    if (DemoCatalog.isDemoSource(source)) {
      final list = DemoCatalog.itemsFor(source);
      for (final candidate in list) {
        if (candidate.vodId == item.vodId) return candidate;
      }
      return item;
    }
    final detailBase =
        (source.detailUrl != null && source.detailUrl!.isNotEmpty)
            ? source.detailUrl!
            : source.apiUrl;
    final uri = _buildUri(detailBase, {'ac': 'detail', 'ids': item.vodId});
    final data = await _getJson(uri, _headersFor(source));
    final parsed = _parseVideoList(data, source);
    if (parsed.isEmpty) return item;
    return parsed.first;
  }

  static String workKey(String title, String releaseYear, String typeName) {
    final norm = normalizeTitle(title);
    final genre = typeName.trim();
    final kind =
        RegExp('动漫|动画').hasMatch(genre)
            ? '动画'
            : RegExp('电影|动作片|喜剧片|剧情片|爱情片|恐怖片|科幻片').hasMatch(genre)
            ? '电影'
            : RegExp('剧|连续').hasMatch(genre)
            ? '剧集'
            : genre;
    final year =
        RegExp(r'(?:19|20)\d{2}').firstMatch(releaseYear)?.group(0) ??
        releaseYear.trim();

    return '$norm|$year|$kind';
  }

  static List<AggregatedVideo> aggregateByTitle(
    List<VideoItem> items, {
    String keyword = '',
  }) {
    final grouped = <String, List<VideoItem>>{};
    for (final item in items) {
      final norm = normalizeTitle(item.title);
      if (norm.isEmpty) continue;
      final bucket = grouped.putIfAbsent(
        workKey(item.title, item.year, item.typeName),
        () => [],
      );
      final alreadyExists = bucket.any((e) => e.uniqueKey == item.uniqueKey);
      if (!alreadyExists) {
        bucket.add(item);
      }
    }

    final lowerKeyword = normalizeTitle(keyword);
    final result =
        grouped.entries.map((entry) {
          final variants = List<VideoItem>.from(entry.value)..sort((a, b) {
            final probeA = StreamProbeService.estimateFromMetadata(a);
            final probeB = StreamProbeService.estimateFromMetadata(b);
            final rank = StreamProbeService.compareRankedVariants(
              a,
              probeA,
              b,
              probeB,
            );
            if (rank != 0) return rank;
            final posterA = a.posterUrl.isNotEmpty ? 1 : 0;
            final posterB = b.posterUrl.isNotEmpty ? 1 : 0;
            return posterB.compareTo(posterA);
          });
          return AggregatedVideo(
            normalizedTitle: normalizeTitle(variants.first.title),
            variants: variants,
          );
        }).toList();

    result.sort((a, b) {
      if (lowerKeyword.isNotEmpty) {
        final exactA = a.normalizedTitle == lowerKeyword ? 1 : 0;
        final exactB = b.normalizedTitle == lowerKeyword ? 1 : 0;
        if (exactA != exactB) return exactB.compareTo(exactA);

        final startsA = a.normalizedTitle.startsWith(lowerKeyword) ? 1 : 0;
        final startsB = b.normalizedTitle.startsWith(lowerKeyword) ? 1 : 0;
        if (startsA != startsB) return startsB.compareTo(startsA);
      }
      return b.sourceCount.compareTo(a.sourceCount);
    });

    return result;
  }

  static String normalizeTitle(String title) {
    return title
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\-_:：·,，.。!！?？()（）【】\[\]《》]+'), '')
        .trim();
  }

  static List<VideoItem> _parseVideoList(
    Map<String, dynamic> data,
    VideoSource source,
  ) {
    final rawList = data['list'];
    if (rawList is! List) return [];

    final items = <VideoItem>[];
    for (final entry in rawList) {
      if (entry is! Map<String, dynamic>) continue;
      final vodId = (entry['vod_id'] ?? '').toString().trim();
      final title = (entry['vod_name'] ?? '').toString().trim();
      if (vodId.isEmpty || title.isEmpty) continue;

      final playFrom = (entry['vod_play_from'] ?? '').toString();
      final playUrl = (entry['vod_play_url'] ?? '').toString();
      final playLines = parsePlayLines(playFrom, playUrl);

      items.add(
        VideoItem(
          vodId: vodId,
          sourceId: source.id,
          sourceName: source.name,
          title: title,
          posterUrl: (entry['vod_pic'] ?? '').toString().trim(),
          remarks: (entry['vod_remarks'] ?? '').toString().trim(),
          typeName: (entry['type_name'] ?? '').toString().trim(),
          year: (entry['vod_year'] ?? '').toString().trim(),
          area: (entry['vod_area'] ?? '').toString().trim(),
          actor: (entry['vod_actor'] ?? '').toString().trim(),
          director: (entry['vod_director'] ?? '').toString().trim(),
          description: stripHtml(
            (entry['vod_content'] ?? entry['vod_blurb'] ?? '').toString(),
          ),
          updatedAt: (entry['vod_time'] ?? '').toString().trim(),
          playLines: playLines,
        ),
      );
    }
    return items;
  }

  static List<VideoPlayLine> parsePlayLines(String playFrom, String playUrl) {
    if (playUrl.trim().isEmpty) return [];

    final lineNames =
        playFrom.trim().isEmpty
            ? <String>[]
            : playFrom.split(r'$$$').map((e) => e.trim()).toList();
    final urlGroups = playUrl.split(r'$$$');

    final lines = <VideoPlayLine>[];
    for (var i = 0; i < urlGroups.length; i++) {
      final rawGroup = urlGroups[i].trim();
      if (rawGroup.isEmpty) continue;

      final lineName =
          (i < lineNames.length && lineNames[i].isNotEmpty)
              ? lineNames[i]
              : '线路 ${i + 1}';

      final episodes = <VideoEpisode>[];
      final rawEpisodes = rawGroup.split('#');
      for (var epIndex = 0; epIndex < rawEpisodes.length; epIndex++) {
        final segment = rawEpisodes[epIndex].trim();
        if (segment.isEmpty) continue;

        final dollarIdx = segment.indexOf(r'$');
        String epTitle;
        String epUrl;
        if (dollarIdx >= 0) {
          epTitle = segment.substring(0, dollarIdx).trim();
          epUrl = segment.substring(dollarIdx + 1).trim();
        } else {
          epTitle = '第${epIndex + 1}集';
          epUrl = segment;
        }
        if (epUrl.startsWith('http://') || epUrl.startsWith('https://')) {
          episodes.add(
            VideoEpisode(
              title: epTitle.isEmpty ? '第${epIndex + 1}集' : epTitle,
              url: epUrl,
            ),
          );
        }
      }

      if (episodes.isNotEmpty) {
        lines.add(VideoPlayLine(name: lineName, episodes: episodes));
      }
    }

    // 优先把包含 .m3u8 直链的线路排在前面
    lines.sort((a, b) {
      final aM3u8 =
          a.episodes.any((e) => e.url.toLowerCase().contains('.m3u8')) ? 1 : 0;
      final bM3u8 =
          b.episodes.any((e) => e.url.toLowerCase().contains('.m3u8')) ? 1 : 0;
      return bM3u8.compareTo(aM3u8);
    });

    // Some CMSs return an HTML player page alongside the actual media.
    if (lines.any((l) => l.episodes.any((e) => e.isDirectPlayable))) {
      lines.removeWhere(
        (l) =>
            RegExp(
              r'(player|yun|^feifan$)',
              caseSensitive: false,
            ).hasMatch(l.name) &&
            !l.episodes.any((e) => e.isDirectPlayable),
      );
    }
    return lines;
  }

  static String stripHtml(String input) {
    return input
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  void dispose() {
    _client.close();
  }
}
