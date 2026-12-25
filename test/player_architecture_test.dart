import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:like_tv/player/player_engine_controller.dart';
import 'package:like_tv/services/m3u8_ad_filter_service.dart';
import 'package:like_tv/services/stream_probe_service.dart';
import 'package:like_tv/services/vod_playback.dart';

void main() {
  group('第二代 HLS 结构特征去广告引擎 (Structural Ad-Filter v2)', () {
    test('精准剥离采集站异构目录与随机哈希命名的插播广告块（无需 ad 关键字）', () {
      final buf = StringBuffer()
        ..writeln('#EXTM3U')
        ..writeln('#EXT-X-VERSION:3')
        ..writeln('#EXT-X-TARGETDURATION:6');

      // 前半段正片：12 个连续命名的正片分片
      for (var i = 1; i <= 12; i++) {
        buf
          ..writeln('#EXTINF:5.000000,')
          ..writeln('/20261225/film_main/seg_${i.toString().padLeft(4, "0")}.ts');
      }

      // 插播广告块：被 DISCONTINUITY 包裹的异构目录 + 32位哈希分片（文件名完全不含 ad 字样）
      buf
        ..writeln('#EXT-X-DISCONTINUITY')
        ..writeln('#EXTINF:3.333333,')
        ..writeln('/bucket_99/e4d909c290d0fb1ca068ffaddf22cbd0.ts')
        ..writeln('#EXTINF:3.333333,')
        ..writeln('/bucket_99/9e107d9d372bb6826bd81d3542a419d6.ts')
        ..writeln('#EXTINF:3.200000,')
        ..writeln('/bucket_99/5ebe2294ecd0e0f08eab7690d2a6ee69.ts')
        ..writeln('#EXT-X-DISCONTINUITY');

      // 后半段正片：12 个连续命名的正片分片
      for (var i = 13; i <= 24; i++) {
        buf
          ..writeln('#EXTINF:5.000000,')
          ..writeln('/20261225/film_main/seg_${i.toString().padLeft(4, "0")}.ts');
      }
      buf.writeln('#EXT-X-ENDLIST');

      final rawM3u8 = buf.toString();
      final base = Uri.parse('https://cdn.vod.test/20261225/film_main/index.m3u8');

      expect(
        StreamProbeService.detectSuspectedAds(rawM3u8, baseUri: base),
        isTrue,
      );

      final cleaned = M3u8AdFilterService.cleanM3u8Playlist(
        rawM3u8,
        baseUri: base,
      );
      expect(cleaned, contains('seg_0001.ts'));
      expect(cleaned, contains('seg_0024.ts'));
      expect(cleaned, isNot(contains('e4d909c290d0fb1ca068ffaddf22cbd0.ts')));
      expect(cleaned, isNot(contains('bucket_99')));
    });

    test('同目录同命名规律的正片章节分段绝不误伤', () {
      final buf = StringBuffer()
        ..writeln('#EXTM3U')
        ..writeln('#EXT-X-TARGETDURATION:6');
      for (var i = 1; i <= 10; i++) {
        buf
          ..writeln('#EXTINF:5.0,')
          ..writeln('seg_${i.toString().padLeft(4, "0")}.ts');
      }
      buf.writeln('#EXT-X-DISCONTINUITY');
      for (var i = 11; i <= 13; i++) {
        buf
          ..writeln('#EXTINF:5.0,')
          ..writeln('seg_${i.toString().padLeft(4, "0")}.ts');
      }
      buf.writeln('#EXT-X-DISCONTINUITY');
      for (var i = 14; i <= 24; i++) {
        buf
          ..writeln('#EXTINF:5.0,')
          ..writeln('seg_${i.toString().padLeft(4, "0")}.ts');
      }
      buf.writeln('#EXT-X-ENDLIST');

      final raw = buf.toString();
      final base = Uri.parse('https://cdn.vod.test/drama/index.m3u8');
      expect(StreamProbeService.detectSuspectedAds(raw, baseUri: base), isFalse);

      final cleaned = M3u8AdFilterService.cleanM3u8Playlist(raw, baseUri: base);
      expect(cleaned, contains('seg_0012.ts'));
    });

    test('本地回环代理向上游透传源站自定义防盗链 Referer 请求头', () async {
      String? capturedReferer;
      final mockClient = MockClient((req) async {
        capturedReferer = req.headers['Referer'];
        return http.Response(
          '#EXTM3U\n#EXTINF:5.0,\nseg0.ts\n#EXT-X-ENDLIST',
          200,
        );
      });
      final proxy = M3u8AdFilterService(client: mockClient);
      addTearDown(proxy.dispose);

      final wrapped = await proxy.wrapUrlIfNeeded(
        'https://guard.vod.test/play/index.m3u8',
        enabled: true,
        prefetchSegments: false,
        headers: const {'Referer': 'https://guard.vod.test/'},
      );

      final client = HttpClient();
      addTearDown(client.close);
      final req = await client.getUrl(Uri.parse(wrapped));
      final resp = await req.close();
      await resp.drain<void>();

      expect(resp.statusCode, 200);
      expect(capturedReferer, 'https://guard.vod.test/');
    });
  });

  group('播放内核状态机防误杀与遥测模型', () {
    test('拖动冷却期与高速缓冲下载期间绝不误判为死链切源', () {
      final health = VodHealth();
      // 模拟用户拖动进度条后 8 秒寻址 + 25 秒大图块积极下载缓冲
      for (var i = 0; i < 8; i++) {
        expect(
          health.sample(
            position: const Duration(minutes: 25),
            paused: false,
            failed: false,
            starving: false,
            seeking: true,
          ),
          isFalse,
        );
      }
      for (var i = 0; i < 25; i++) {
        expect(
          health.sample(
            position: const Duration(minutes: 25),
            paused: false,
            failed: false,
            starving: false,
            activelyDownloading: true,
          ),
          isFalse,
        );
      }
      expect(health.failures, 0);
      expect(health.stopped, isFalse);

      // 一旦真正断流零速卡死满 10 秒，立即准确触发自愈恢复
      var triggered = false;
      for (var i = 0; i < 10; i++) {
        triggered = health.sample(
          position: const Duration(minutes: 25),
          paused: false,
          failed: false,
          starving: false,
          activelyDownloading: false,
        );
      }
      expect(triggered, isTrue);
      expect(health.failures, 1);
    });

    test('PlayerTelemetry 与画面比例枚举格式化输出正确', () {
      const t = PlayerTelemetry(
        sourceName: '光速资源',
        lineName: 'gsyun',
        width: 1920,
        height: 1080,
        downloadBps: 3.5 * 1024 * 1024 * 8,
        videoBitrateBps: 4200000,
        cacheDurationSec: 42.6,
        hwdec: 'd3d11va',
        stalls: 0,
        recoveries: 0,
        adFilteredProxy: true,
      );
      expect(t.resolutionLabel, '1920 × 1080');
      expect(t.downloadSpeedLabel, '3.50 MB/s');
      expect(t.bitrateLabel, '4.20 Mbps');
      expect(t.decoderLabel, 'GPU 硬解 (d3d11va)');
      expect(t.toMultilineSummary(), contains('已启用 (本地回环)'));
      expect(VideoAspectMode.values, hasLength(5));
    });
  });
}
