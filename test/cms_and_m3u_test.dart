import 'dart:io';

import 'package:like_tv/models/iptv_channel.dart';
import 'package:like_tv/models/video_item.dart';
import 'package:like_tv/models/video_source.dart';
import 'package:like_tv/services/cms_service.dart';
import 'package:like_tv/services/m3u8_ad_filter_service.dart';
import 'package:like_tv/services/m3u_service.dart';
import 'package:like_tv/services/stream_probe_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('VideoSource.parseImportJson', () {
    test('supports array, LibreTV api_site, and TVBox sites formats', () {
      const arrayJson = '''
      [
        {"name": "源A", "apiUrl": "https://a.example.com/api.php/provide/vod/"}
      ]
      ''';
      final a = VideoSource.parseImportJson(arrayJson);
      expect(a, hasLength(1));
      expect(a.first.name, '源A');

      const libreTvJson = '''
      {
        "api_site": {
          "demo": {
            "name": "示例站",
            "api": "https://b.example.com/api.php/provide/vod/"
          }
        }
      }
      ''';
      final b = VideoSource.parseImportJson(libreTvJson);
      expect(b, hasLength(1));
      expect(b.first.id, 'demo');
      expect(b.first.apiUrl, 'https://b.example.com/api.php/provide/vod/');
    });
  });

  group('CmsService parsing & aggregation', () {
    test('parses play lines and prioritizes m3u8 direct streams', () {
      const playFrom = r'webplay$$$m3u8line';
      const playUrl =
          r'第1集$https://example.com/watch/1#第2集$https://example.com/watch/2$$$第1集$https://cdn.example.com/1.m3u8#第2集$https://cdn.example.com/2.m3u8';

      final lines = CmsService.parsePlayLines(playFrom, playUrl);
      expect(lines, hasLength(2));
      expect(lines.first.name, 'm3u8line');
      expect(lines.first.episodes, hasLength(2));
      expect(lines.first.episodes.first.url, 'https://cdn.example.com/1.m3u8');
    });

    test('aggregates videos with same normalized title across sources', () {
      const items = [
        VideoItem(
          vodId: '1',
          sourceId: 's1',
          sourceName: '源1',
          title: '流浪地球 2',
          posterUrl: 'https://img.example.com/1.jpg',
        ),
        VideoItem(
          vodId: '99',
          sourceId: 's2',
          sourceName: '源2',
          title: '流浪地球2',
        ),
      ];
      final grouped = CmsService.aggregateByTitle(items, keyword: '流浪地球2');
      expect(grouped, hasLength(1));
      expect(grouped.first.sourceCount, 2);
      expect(grouped.first.primary.sourceId, 's1');
    });
  });

  group('M3uService', () {
    test('parses M3U and TXT playlists', () {
      const m3u = '''
#EXTM3U
#EXTINF:-1 tvg-id="cctv1" tvg-logo="https://img/cctv1.png" group-title="央视",CCTV-1 综合
https://live.example.com/cctv1.m3u8
''';
      final channels = M3uService.parsePlaylist(m3u);
      expect(channels, hasLength(1));
      expect(channels.first.name, 'CCTV-1 综合');
      expect(channels.first.group, '央视');
      expect(channels.first.logoUrl, 'https://img/cctv1.png');

      const txt = '''
卫视,#genre#
湖南卫视,https://live.example.com/hunan.m3u8
''';
      final txtChannels = M3uService.parsePlaylist(txt);
      expect(txtChannels, hasLength(1));
      expect(txtChannels.first.group, '卫视');
      expect(txtChannels.first.name, '湖南卫视');
    });

    test('loads persisted local:// IPTV playlist content via loader', () async {
      final service = M3uService();
      addTearDown(service.dispose);
      const sub = IptvSubscription(
        id: 'iptv_local_1',
        name: '本地列表',
        url: 'local://iptv_local_1',
      );
      final channels = await service.fetchSubscription(
        sub,
        localContentLoader: (id) =>
            id == 'iptv_local_1' ? '央视,#genre#\nCCTV1,https://live.example.com/1.m3u8' : null,
      );
      expect(channels, hasLength(1));
      expect(channels.first.name, 'CCTV1');
      expect(channels.first.group, '央视');
    });
  });

  group('M3u8AdFilterService', () {
    test('strips short middle discontinuity ad block and resolves relative URLs', () {
      const raw = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:6
#EXTINF:5.0,
seg1.ts
#EXTINF:5.0,
seg2.ts
#EXT-X-DISCONTINUITY
#EXTINF:4.0,
ad_001.ts
#EXTINF:4.0,
ad_002.ts
#EXT-X-DISCONTINUITY
#EXTINF:5.0,
seg3.ts
#EXT-X-ENDLIST
''';
      final cleaned = M3u8AdFilterService.cleanM3u8Playlist(
        raw,
        baseUri: Uri.parse('https://cdn.example.com/hls/index.m3u8'),
      );
      expect(cleaned, contains('https://cdn.example.com/hls/seg1.ts'));
      expect(cleaned, contains('https://cdn.example.com/hls/seg3.ts'));
      expect(cleaned, isNot(contains('ad_001.ts')));
      expect(cleaned, isNot(contains('ad_002.ts')));
    });

    test('proxies VOD m3u8 segments and prefetches upcoming segments into cache', () async {
      final requested = <String>[];
      final mockClient = MockClient((req) async {
        final url = req.url.toString();
        requested.add(url);
        if (url.endsWith('index.m3u8')) {
          return http.Response(
            '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:6
#EXTINF:5.0,
seg0.ts
#EXTINF:5.0,
seg1.ts
#EXTINF:5.0,
seg2.ts
#EXT-X-ENDLIST
''',
            200,
          );
        }
        return http.Response(
          'DATA:$url',
          200,
          headers: {'content-type': 'video/mp2t'},
        );
      });

      final service = M3u8AdFilterService(client: mockClient);
      addTearDown(service.dispose);

      final wrapped = await service.wrapUrlIfNeeded(
        'https://cdn.example.com/vod/index.m3u8',
        enabled: true,
        prefetchSegments: true,
      );
      expect(wrapped, contains('/proxy.m3u8'));

      final ioClient = HttpClient();
      addTearDown(ioClient.close);

      final playlistReq = await ioClient.getUrl(Uri.parse(wrapped));
      final playlistResp = await playlistReq.close();
      final playlistBody = await playlistResp.transform(const SystemEncoding().decoder).join();
      expect(playlistResp.statusCode, HttpStatus.ok);
      expect(playlistBody, contains('/seg/'));
      expect(playlistBody, contains('.ts'));

      final segUrl = playlistBody
          .split('\n')
          .firstWhere((line) => line.contains('/seg/'));
      final segReq = await ioClient.getUrl(Uri.parse(segUrl));
      final segResp = await segReq.close();
      final segBody = await segResp.transform(const SystemEncoding().decoder).join();
      expect(segResp.statusCode, HttpStatus.ok);
      expect(segBody, 'DATA:https://cdn.example.com/vod/seg0.ts');

      // 等待后台预取完成，验证后续切片已进入缓存
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(service.cachedSegmentCount, greaterThanOrEqualTo(2));
      expect(requested, contains('https://cdn.example.com/vod/seg1.ts'));
    });

    test('proxies live m3u8 sliding window, reuses session, and prefetches tail segments', () async {
      var playlistFetchCount = 0;
      final requestedSegments = <String>[];
      final mockClient = MockClient((req) async {
        final url = req.url.toString();
        if (url.endsWith('live.m3u8')) {
          playlistFetchCount++;
          if (playlistFetchCount == 1) {
            return http.Response(
              '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:4
#EXT-X-MEDIA-SEQUENCE:100
#EXTINF:4.0,
chunk_0.ts
#EXTINF:4.0,
chunk_1.ts
#EXTINF:4.0,
chunk_2.ts
''',
              200,
            );
          }
          // 模拟滑动窗口刷新，且复用同名切片 chunk_0.ts（媒体序号 103）
          return http.Response(
            '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:4
#EXT-X-MEDIA-SEQUENCE:101
#EXTINF:4.0,
chunk_1.ts
#EXTINF:4.0,
chunk_2.ts
#EXTINF:4.0,
chunk_0.ts
''',
            200,
          );
        }
        requestedSegments.add(url);
        return http.Response(
          'LIVE:$playlistFetchCount:$url',
          200,
          headers: {'content-type': 'video/mp2t'},
        );
      });

      final service = M3u8AdFilterService(client: mockClient);
      addTearDown(service.dispose);

      final wrapped = await service.wrapUrlIfNeeded(
        'https://live.example.com/ch1/live.m3u8',
        enabled: false,
        prefetchSegments: true,
      );
      expect(wrapped, contains('/proxy.m3u8'));
      expect(wrapped, contains('ad=0'));
      expect(wrapped, contains('pf=1'));

      final ioClient = HttpClient();
      addTearDown(ioClient.close);

      // 第 1 次刷新直播 m3u8
      final req1 = await ioClient.getUrl(Uri.parse(wrapped));
      final resp1 = await req1.close();
      final body1 = await resp1.transform(const SystemEncoding().decoder).join();
      expect(resp1.statusCode, HttpStatus.ok);
      expect(resp1.headers.value(HttpHeaders.cacheControlHeader), contains('no-cache'));
      final segLines1 =
          body1.split('\n').where((l) => l.contains('/seg/')).toList();
      expect(segLines1, hasLength(3));

      // 等待后台预取完成
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(service.cachedSegmentCount, greaterThanOrEqualTo(3));

      // 第 2 次刷新直播 m3u8：chunk_1/chunk_2 复用同一代理索引，新出现的 chunk_0(seq=103) 分配新索引不撞缓存
      final req2 = await ioClient.getUrl(Uri.parse(wrapped));
      final resp2 = await req2.close();
      final body2 = await resp2.transform(const SystemEncoding().decoder).join();
      final segLines2 =
          body2.split('\n').where((l) => l.contains('/seg/')).toList();
      expect(segLines2, hasLength(3));
      expect(segLines2[0], segLines1[1]); // chunk_1 (seq 101)
      expect(segLines2[1], segLines1[2]); // chunk_2 (seq 102)
      expect(segLines2[2], isNot(segLines1[0])); // chunk_0 (seq 103 != seq 100)

      await Future<void>.delayed(const Duration(milliseconds: 120));
      final segReq = await ioClient.getUrl(Uri.parse(segLines2[2]));
      final segResp = await segReq.close();
      final segBody = await segResp.transform(const SystemEncoding().decoder).join();
      expect(segResp.statusCode, HttpStatus.ok);
      expect(segBody, 'LIVE:2:https://live.example.com/ch1/chunk_0.ts');
      expect(requestedSegments, contains('https://live.example.com/ch1/chunk_0.ts'));
    });
  });

  group('StreamProbeService quality & ad-free ranking', () {
    test('parses master m3u8 resolutions in descending quality order', () {
      const master = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=1200000,RESOLUTION=1280x720
720p/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=4500000,RESOLUTION=1920x1080
1080p/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=12000000,RESOLUTION=3840x2160
4k/index.m3u8
''';
      final res = StreamProbeService.parseM3u8Probe(
        master,
        baseUri: Uri.parse('https://cdn.example.com/master.m3u8'),
        latencyMs: 80,
        fallback: const StreamProbeResult(
          qualityLabel: '默认',
          qualityScore: 150,
          hasSuspectedAds: false,
          latencyMs: 9999,
        ),
      );

      expect(res.qualityLabel, '4K');
      expect(res.qualityScore, 400);
      expect(res.qualityOptions, hasLength(4)); // Auto + 4K + 1080P + 720P
      expect(res.qualityOptions[0].isAuto, isTrue);
      expect(res.qualityOptions[1].label, '4K');
      expect(res.qualityOptions[2].label, '1080P');
      expect(res.qualityOptions[3].label, '720P');
    });

    test('single-variant master m3u8 exposes no switchable quality options', () {
      const singleMaster = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=4500000,RESOLUTION=1920x1080
1080p/index.m3u8
''';
      final res = StreamProbeService.parseM3u8Probe(
        singleMaster,
        baseUri: Uri.parse('https://cdn.example.com/master.m3u8'),
        latencyMs: 60,
        fallback: const StreamProbeResult(
          qualityLabel: '默认',
          qualityScore: 150,
          hasSuspectedAds: false,
          latencyMs: 9999,
        ),
      );

      expect(res.qualityLabel, '1080P');
      expect(res.qualityOptions, isEmpty);
    });

    test('ranks ad-free sources ahead of ad-containing higher-res sources, then by resolution', () {
      const items = [
        VideoItem(
          vodId: '1',
          sourceId: 's_ad_4k',
          sourceName: '含广告4K源',
          title: '测试电影',
          remarks: '4K',
        ),
        VideoItem(
          vodId: '2',
          sourceId: 's_clean_720',
          sourceName: '无广告720P源',
          title: '测试电影',
          remarks: '720P',
        ),
        VideoItem(
          vodId: '3',
          sourceId: 's_clean_1080',
          sourceName: '无广告1080P源',
          title: '测试电影',
          remarks: '1080P',
        ),
      ];

      final probes = <String, StreamProbeResult>{
        's_ad_4k::1': const StreamProbeResult(
          qualityLabel: '4K',
          qualityScore: 400,
          hasSuspectedAds: true,
          latencyMs: 50,
          probed: true,
        ),
        's_clean_720::2': const StreamProbeResult(
          qualityLabel: '720P',
          qualityScore: 200,
          hasSuspectedAds: false,
          latencyMs: 60,
          probed: true,
        ),
        's_clean_1080::3': const StreamProbeResult(
          qualityLabel: '1080P',
          qualityScore: 300,
          hasSuspectedAds: false,
          latencyMs: 90,
          probed: true,
        ),
      };

      final ranked = List<VideoItem>.from(items)
        ..sort((a, b) => StreamProbeService.compareRankedVariants(
              a,
              probes[a.uniqueKey]!,
              b,
              probes[b.uniqueKey]!,
            ));

      expect(ranked.map((e) => e.sourceId).toList(), [
        's_clean_1080',
        's_clean_720',
        's_ad_4k',
      ]);
    });

    test('parses LibreTV liveSources JSON format with UTF-8 BOM', () {
      const json = '\uFEFF' '''
      {
        "name": "LibreTV 直播源配置",
        "liveSources": [
          { "name": "央视+卫视精选（自建 32 台）", "url": "http://127.0.0.1:8080/live/cctv.m3u", "epg": "" }
        ]
      }
      ''';
      final subs = IptvSubscription.parseImportJson(json);
      expect(subs, hasLength(1));
      expect(subs.first.name, '央视+卫视精选（自建 32 台）');
      expect(subs.first.url, 'http://127.0.0.1:8080/live/cctv.m3u');
    });
  });
}
