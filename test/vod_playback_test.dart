import 'package:like_tv/services/playback_failure.dart';
import 'dart:async';
import 'dart:io';
import 'package:like_tv/services/vod_playback.dart';
import 'package:like_tv/services/m3u8_ad_filter_service.dart';
import 'package:like_tv/services/stream_probe_service.dart';
import 'package:like_tv/services/cms_service.dart';
import 'package:like_tv/models/video_item.dart';
import 'package:like_tv/models/video_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'detect failed demux and missing video without rejecting audio streams',
    () {
      expect(playbackFailure('Failed to recognize file format.'), isNotNull);
      final startup = VideoStartup();
      bool stalled(bool video, int h) => startup.stalled(
        paused: false,
        videoTrack: video,
        height: h,
        position: const Duration(seconds: 1),
      );
      for (int i = 0; i < 10; i++) {
        expect(stalled(false, 0), false);
      }
      for (int i = 0; i < 5; i++) {
        expect(stalled(true, 0), false);
      }
      expect(stalled(true, 0), true);
      expect(stalled(true, 1080), false);
    },
  );
  test(
    'exact match found on third page without downloading later pages',
    () async {
      final pages = <String>[];
      final cms = CmsService(
        client: MockClient((req) async {
          final page = req.url.queryParameters['pg']!;
          pages.add(page);
          return http.Response(
            '{"pagecount":6,"list":[{"vod_id":"$page","vod_name":"${page == "3" ? "show" : "show special"}"}]}',
            200,
          );
        }),
      );
      addTearDown(cms.dispose);
      final result = await cms.searchSingleSource(
        const VideoSource(
          id: 'test',
          name: 'test',
          apiUrl: 'https://test.local/api',
        ),
        'show',
      );
      expect(pages, ['1', '2', '3']);
      expect(result.first.title, 'show');
    },
  );
  test('skip HTML player pages and keep multiple real lines', () {
    final lines = CmsService.parsePlayLines(
      r'jlm3u8$$$jlplayer$$$backup',
      r'第 1 集$https://a/smart.m3u8$$$第 1 集$https://a/s/123$$$第01集$https://b/movie.mp4',
    );
    expect(lines.map((l) => l.name), ['jlm3u8', 'backup']);
    expect(matchingEpisode(lines.first.episodes.first, lines.last.episodes), 0);
  });
  test(
    'late results reach player and do not include other years or animation',
    () async {
      final gate = Completer<void>();
      var calls = 0;
      final cms = CmsService(
        client: MockClient((r) async {
          calls++;
          await gate.future;
          return http.Response(
            '{"list":[{"vod_id":1,"vod_name":"Show","vod_year":"2022","type_name":"国产剧"},{"vod_id":2,"vod_name":"Show","vod_year":"2022","type_name":"中国动漫"},{"vod_id":3,"vod_name":"Show","vod_year":"2024","type_name":"国产剧"}]}',
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      addTearDown(cms.dispose);
      const seed = VideoItem(
        vodId: '1',
        sourceId: 'a',
        sourceName: 'A',
        title: 'Show',
        year: '2022',
        typeName: '内地剧',
      );
      const src = VideoSource(id: 'b', name: 'B', apiUrl: 'https://b.test/api');
      final original = cms.searchAll([src], 'Show');
      final found = <String>{};
      final discover = cms.discoverAlternates(seed, [
        src,
      ], (items) => found.addAll(items.map((v) => v.uniqueKey)));
      gate.complete();
      await original;
      await discover;
      expect(calls, 1);
      expect(found, {'b::1'});
    },
  );
  test(
    'quality probes share one request and release it on completion',
    () async {
      int calls = 0;
      final probe = StreamProbeService(
        client: MockClient((req) async {
          calls++;
          return http.Response('#EXTM3U\n#EXT-X-ENDLIST', 200);
        }),
      );
      addTearDown(probe.dispose);
      const url = 'https://test.local/probe.m3u8';
      final results = await Future.wait([
        probe.probeUrl(url),
        probe.probeUrl(url),
      ]).timeout(const Duration(seconds: 2));
      expect(calls, 1);
      expect(results.first.probed, true);
      expect(probe.getCached(url), isNotNull);
    },
  );
  test('changing episode interrupts pending manifest download', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final service = M3u8AdFilterService();
    addTearDown(() async {
      await service.dispose();
      await server.close(force: true);
    });
    final started = Completer<void>();
    server.listen((req) {
      if (!started.isCompleted) started.complete();
    });
    final url = await service.wrapUrlIfNeeded(
      'http://127.0.0.1:${server.port}/pending.m3u8',
      enabled: true,
      prefetchSegments: false,
    );
    final response = http.get(Uri.parse(url));
    await started.future.timeout(const Duration(seconds: 2));
    service.clearPrefetchCache();
    expect(
      (await response.timeout(const Duration(seconds: 2))).statusCode,
      502,
    );
  });
  const ep = VideoEpisode(title: '第02集', url: 'old');
  test(
    'match reordered episodes without substituting an unrelated special',
    () {
      const targets = [
        VideoEpisode(title: 'EP2', url: 'new'),
        VideoEpisode(title: '特别篇', url: 'b'),
      ];
      expect(matchingEpisode(ep, targets), 0);
      expect(matchingEpisode(ep, targets.sublist(1)), -1);
      expect(matchingEpisode(ep, [targets.first, targets.first]), -1);
    },
  );
  test('pause does not retry, freeze recovers, bounded backoff resets', () {
    final h = VodHealth();
    bool tick(int pos, {bool pause = false, bool error = false}) => h.sample(
      position: Duration(seconds: pos),
      paused: pause,
      failed: error,
      starving: false,
    );
    for (var i = 0; i < 50; i++) {
      expect(tick(20, pause: true), false);
    }
    for (var i = 0; i < 9; i++) {
      expect(tick(20), false);
    }
    expect(tick(20), true);
    for (int j = 1; j <= 3; j++) {
      h.reset(manual: false);
      for (int k = 1; k < 2 + 2 * j; k++) {
        expect(tick(0, error: true), false);
      }
      expect(tick(0, error: true), j < 3);
    }
    expect(h.stopped, true);
    h.reset(manual: false);
    for (int i = 1; i <= 30; i++) {
      tick(i);
    }
    expect(h.failures, 0);
  });
  test(
    'partial results precede slow response and separate years and types',
    () async {
      final gate = Completer<void>();
      final ready = Completer<AggregatedSearchResult>();
      final cms = CmsService(
        client: MockClient((req) async {
          if (req.url.host == 'slow.test') await gate.future;
          return http.Response(
            '{"list":[{"vod_id":"11","vod_name":"Same","vod_year":"${req.url.host == "slow.test" ? 2020 : 2021}"}]}',
            200,
          );
        }),
      );
      addTearDown(cms.dispose);
      final task = cms.searchAll(
        [
          for (final key in ['slow', 'fast'])
            VideoSource(id: key, name: key, apiUrl: 'https://$key.test/api'),
        ],
        'Same',
        onPartial: ready.complete,
      );
      final first = await ready.future.timeout(const Duration(seconds: 2));
      expect(first.groups.single.primary.sourceId, 'fast');
      gate.complete();
      final all = await task;
      expect(all.groups.length, 2);
    },
  );
  test(
    'short content retained, master passes ad flag to child, segments go direct',
    () async {
      const media =
          '#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nintro.ts\n#EXT-X-DISCONTINUITY\n#EXTINF:6,\nchapter.ts\n#EXT-X-DISCONTINUITY\n#EXTINF:6,\nfinal.ts\n#EXT-X-ENDLIST';
      expect(StreamProbeService.detectSuspectedAds(media), false);
      final service = M3u8AdFilterService(
        client: MockClient(
          (r) async => http.Response(
            r.url.path == '/master.m3u8'
                ? '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000000\nchild.m3u8'
                : media,
            200,
          ),
        ),
      );
      addTearDown(service.dispose);
      final master = await http.read(
        Uri.parse(
          await service.wrapUrlIfNeeded(
            'https://test.local/master.m3u8',
            enabled: true,
            prefetchSegments: false,
          ),
        ),
      );
      final url = Uri.parse(master.split('\n').last);
      expect(url.queryParameters['ad'], '1');
      final body = await http.read(url);
      expect(body, contains('https://test.local/chapter.ts'));
      expect(body, isNot(contains('/seg/')));
    },
  );
  test('first bytes reach proxy client before upstream finishes', () async {
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final done = Completer<void>();
    final service = M3u8AdFilterService();
    addTearDown(() async {
      if (!done.isCompleted) done.complete();
      await service.dispose();
      await origin.close(force: true);
    });
    origin.listen((req) async {
      final r = req.response;
      if (req.uri.path.endsWith('.m3u8')) {
        r.write('#EXTM3U\n#EXTINF:6,\nmovie.ts\n#EXT-X-ENDLIST');
      } else {
        r.bufferOutput = false;
        r.add([1, 2]);
        await r.flush();
        await done.future;
        r.add([3]);
      }
      await r.close();
    });
    final url = await service.wrapUrlIfNeeded(
      'http://127.0.0.1:${origin.port}/a.m3u8',
      enabled: false,
    );
    final body = await http.read(Uri.parse(url));
    final seg = body.split('\n').firstWhere((s) => s.startsWith('http'));
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final r = await (await client.getUrl(
      Uri.parse(seg),
    )).close().timeout(const Duration(seconds: 3));
    final bytes = <int>[];
    await for (final chunk in r.timeout(const Duration(seconds: 3))) {
      bytes.addAll(chunk);
      if (!done.isCompleted) done.complete();
    }
    expect(bytes, [1, 2, 3]);
  });
}
