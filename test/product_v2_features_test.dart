import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:like_tv/models/iptv_channel.dart';
import 'package:like_tv/models/moment.dart';
import 'package:like_tv/models/video_item.dart';
import 'package:like_tv/models/video_source.dart';
import 'package:like_tv/models/watch_history.dart';
import 'package:like_tv/screens/library_screen.dart';
import 'package:like_tv/screens/video_detail_screen.dart';
import 'package:like_tv/services/app_controller.dart';
import 'package:like_tv/services/cms_service.dart';
import 'package:like_tv/services/live_playback.dart';
import 'package:like_tv/services/m3u8_ad_filter_service.dart';
import 'package:like_tv/services/m3u_service.dart';
import 'package:like_tv/services/storage_service.dart';
import 'package:like_tv/widgets/movie_ticket.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RescueAndLongDramaCms extends CmsService {
  int updatedMaxEp = 14;

  List<VideoEpisode> _buildEpisodes(int count) => [
    for (var i = 1; i <= count; i++)
      VideoEpisode(
        title: '第${i.toString().padLeft(2, '0')}集',
        url: 'https://cdn.example.test/ep_$i.m3u8',
      ),
  ];

  @override
  Future<VideoItem> fetchDetail(VideoSource source, VideoItem item) async {
    if (source.id == 'dead_src') {
      throw Exception('HTTP 502 Bad Gateway');
    }
    return VideoItem(
      vodId: item.vodId,
      sourceId: source.id,
      sourceName: source.name,
      title: item.title,
      year: '2026',
      typeName: '国产剧',
      director: '辛爽',
      actor: '范伟, 秦昊',
      remarks: '更新至$updatedMaxEp集',
      description: '一部值得反复品味的漫长剧集。',
      playLines: [
        VideoPlayLine(name: '蓝光M3U8', episodes: _buildEpisodes(75)),
      ],
    );
  }

  @override
  Future<AggregatedSearchResult> searchAll(
    List<VideoSource> sources,
    String keyword, {
    void Function(AggregatedSearchResult)? onPartial,
  }) async {
    final healthy =
        sources.where((s) => s.isEnabled && s.id != 'dead_src').toList();
    if (healthy.isEmpty) {
      return const AggregatedSearchResult(groups: [], failures: []);
    }
    if (keyword == '秦昊') {
      final res = AggregatedSearchResult(
        groups: [
          AggregatedVideo(
            normalizedTitle: '漫长的季节',
            variants: [
              VideoItem(
                vodId: '101',
                sourceId: healthy.first.id,
                sourceName: healthy.first.name,
                title: '漫长的季节',
                year: '2023',
                typeName: '国产剧',
                remarks: '全12集',
              ),
            ],
          ),
        ],
        failures: const [],
      );
      onPartial?.call(res);
      return res;
    }
    final rescued = VideoItem(
      vodId: '888',
      sourceId: healthy.first.id,
      sourceName: healthy.first.name,
      title: keyword,
      year: '2026',
      typeName: '国产剧',
      director: '辛爽',
      actor: '范伟, 秦昊',
      remarks: '更新至$updatedMaxEp集',
      description: '跨源自动救援成功的详情',
      playLines: [
        VideoPlayLine(name: '极速线路', episodes: _buildEpisodes(75)),
      ],
    );
    final res = AggregatedSearchResult(
      groups: [
        AggregatedVideo(
          normalizedTitle: CmsService.normalizeTitle(keyword),
          variants: [rescued],
        ),
      ],
      failures: const [],
    );
    onPartial?.call(res);
    return res;
  }
}

void main() {
  group('v2.0 丝滑追剧闭环与核心产品升级验证', () {
    test('收藏追更引擎：集数推进时点亮有新集角标，进入详情消点', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.create();
      final cms = _RescueAndLongDramaCms()..updatedMaxEp = 16;
      final controller = AppController(
        storage: storage,
        cms: cms,
        m3u: M3uService(),
        adFilter: M3u8AdFilterService(),
      );
      addTearDown(controller.dispose);

      await storage.saveSources([
        const VideoSource(
          id: 'dead_src',
          name: '失效旧源',
          apiUrl: 'https://dead.test/vod',
        ),
        const VideoSource(
          id: 'good_src',
          name: '高速备用源',
          apiUrl: 'https://good.test/vod',
        ),
      ]);
      final app = AppController(
        storage: storage,
        cms: cms,
        m3u: M3uService(),
        adFilter: M3u8AdFilterService(),
      );
      addTearDown(app.dispose);

      const initialItem = VideoItem(
        vodId: '10',
        sourceId: 'dead_src',
        sourceName: '失效旧源',
        title: '夜色追剧',
        remarks: '更新至12集',
        year: '2026',
        typeName: '国产剧',
      );
      await app.toggleFavorite(initialItem);
      expect(app.favorites.single.hasUpdate, isFalse);

      // 原源失效时，checkFavoritesUpdates 自动跨源检索比对集数并点亮更新
      final updated = await app.checkFavoritesUpdates();
      expect(updated, 1);
      expect(app.updatedFavoritesCount, 1);
      expect(app.favorites.single.hasUpdate, isTrue);
      expect(app.favorites.single.displayRemarks, '更新至16集');

      // 用户进入详情页浏览后自动消点并同步最新备注
      await app.markFavoriteSeen(
        initialItem.copyWith(remarks: '更新至16集'),
      );
      expect(app.updatedFavoritesCount, 0);
      expect(app.favorites.single.hasUpdate, isFalse);
      expect(app.favorites.single.remarks, '更新至16集');
    });

    test('单剧独立片头片尾记忆与时光机全量备份恢复', () async {
      SharedPreferences.setMockInitialValues({});
      final s1 = await StorageService.create();
      final app1 = AppController(
        storage: s1,
        cms: CmsService(),
        m3u: M3uService(),
        adFilter: M3u8AdFilterService(),
      );
      addTearDown(app1.dispose);

      const drama = VideoItem(
        vodId: '42',
        sourceId: 'src_a',
        sourceName: '资源A',
        title: '凡人修仙传',
        year: '2025',
        typeName: '中国动漫',
        remarks: '更新至120集',
      );
      await app1.toggleFavorite(drama);
      await app1.setWorkSkip(drama, introSeconds: 95, outroSeconds: 110);
      expect(app1.skipIntroFor(drama), 95);
      expect(app1.skipOutroFor(drama), 110);

      await app1.updateMoment(
        const Moment(
          WatchHistoryEntry(
            key: 'src_a::42',
            sourceId: 'src_a',
            sourceName: '资源A',
            vodId: '42',
            title: '凡人修仙传',
            posterUrl: '',
            lineIndex: 0,
            episodeIndex: 5,
            episodeTitle: '第06集',
            playUrl: 'https://a.test/6.m3u8',
            positionMs: 125000,
            durationMs: 1200000,
            updatedAtMs: 99,
          ),
          '大道五十，天衍四九',
        ),
      );
      await app1.recordRecentChannel('CCTV1|');

      final backupJson = app1.exportFullBackupJson();

      // 模拟新设备空白恢复
      SharedPreferences.setMockInitialValues({'libretv_seeded_defaults_v4': true});
      final s2 = await StorageService.create();
      await s2.saveSources([]);
      await s2.saveIptvSubscriptions([]);
      final app2 = AppController(
        storage: s2,
        cms: CmsService(),
        m3u: M3uService(),
        adFilter: M3u8AdFilterService(),
      );
      addTearDown(app2.dispose);

      final summary = await app2.importFullBackupJson(backupJson);
      expect(summary.favoritesAdded, 1);
      expect(summary.momentsAdded, 1);
      expect(app2.skipIntroFor(drama), 95);
      expect(app2.skipOutroFor(drama), 110);
      expect(app2.momentsFor(drama).single.note, '大道五十，天衍四九');
      expect(app2.recentChannels, contains('CCTV1|'));
    });

    test('电视直播同名多线路频道自动合并去重并补齐台标', () {
      const raw = [
        IptvChannel(
          name: 'CCTV-1 综合 1080P',
          url: 'https://live1.test/cctv1.m3u8',
          group: '央视',
        ),
        IptvChannel(
          name: 'CCTV1 HD',
          url: 'https://live2.test/cctv1_backup.m3u8',
          group: '央视',
          logoUrl: 'https://img.test/cctv1.png',
        ),
        IptvChannel(
          name: '湖南卫视',
          url: 'https://live1.test/hunan.m3u8',
          group: '卫视',
        ),
      ];
      final merged = mergeLiveChannels(raw);
      expect(merged, hasLength(2));
      expect(merged.first.displayName, 'CCTV-1 综合');
      expect(merged.first.routeCount, 2);
      expect(merged.first.logoUrl, 'https://img.test/cctv1.png');
    });

    test('暮色放映券 2.0 心情场景过滤', () async {
      SharedPreferences.setMockInitialValues({});
      final app = AppController(
        storage: await StorageService.create(),
        cms: CmsService(),
        m3u: M3uService(),
        adFilter: M3u8AdFilterService(),
      );
      addTearDown(app.dispose);
      final src = app.enabledSources.first;
      final feed = [
        VideoItem(
          vodId: '1',
          sourceId: src.id,
          sourceName: src.name,
          title: '星际穿越',
          typeName: '科幻电影',
        ),
        VideoItem(
          vodId: '2',
          sourceId: src.id,
          sourceName: src.name,
          title: '老友记',
          typeName: '欧美剧',
        ),
      ];
      expect(
        ticketDeck(app, feed, mood: TicketMood.movie).single.title,
        '星际穿越',
      );
      expect(
        ticketDeck(app, feed, mood: TicketMood.series).single.title,
        '老友记',
      );
    });

    testWidgets('详情页 2.0：死链自动跨源救援、75 集分段定位在追、点击演员拉起作品集', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'libretv_seeded_defaults_v4': true});
      final storage = await StorageService.create();
      await storage.saveSources([
        const VideoSource(
          id: 'dead_src',
          name: '失效旧源',
          apiUrl: 'https://dead.test/vod',
        ),
        const VideoSource(
          id: 'good_src',
          name: '极速云源',
          apiUrl: 'https://good.test/vod',
        ),
      ]);
      final cms = _RescueAndLongDramaCms();
      final app = AppController(
        storage: storage,
        cms: cms,
        m3u: M3uService(),
        adFilter: M3u8AdFilterService(),
      );
      addTearDown(app.dispose);

      // 模拟用户之前在第 45 集留下观看记录，且原记录绑定的源已失效
      await app.saveWatchProgress(
        const WatchHistoryEntry(
          key: 'dead_src::10',
          sourceId: 'dead_src',
          sourceName: '失效旧源',
          vodId: '10',
          title: '长篇悬疑剧',
          year: '2026',
          typeName: '国产剧',
          posterUrl: '',
          lineIndex: 0,
          episodeIndex: 44,
          episodeTitle: '第45集',
          playUrl: 'https://dead.test/45.m3u8',
          positionMs: 300000,
          durationMs: 2400000,
          updatedAtMs: 100,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: VideoDetailScreen(
            controller: app,
            variants: const [
              VideoItem(
                vodId: '10',
                sourceId: 'dead_src',
                sourceName: '失效旧源',
                title: '长篇悬疑剧',
                year: '2026',
                typeName: '国产剧',
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. 验证死链自动跨源救援提示与续播按钮出现
      expect(find.textContaining('已自动无缝切换至「极速云源」'), findsOneWidget);
      expect(find.text('续播 第45集'), findsOneWidget);

      // 2. 验证 75 集剧集自动生成分段胶囊（1-30 / 31-60 / 61-75）且默认自动定位到第 45 集所在的 31-60 分段
      expect(find.widgetWithText(ChoiceChip, '1-30'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '31-60'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '61-75'), findsOneWidget);
      expect(find.text('第45集'), findsOneWidget);
      expect(find.text('第01集'), findsNothing);

      // 3. 验证点击主创胶囊「秦昊」直接拉起跨源影人作品集抽屉
      await tester.tap(find.text('秦昊'));
      await tester.pumpAndSettle();
      expect(find.textContaining('演员「秦昊」相关作品'), findsOneWidget);
      expect(find.text('漫长的季节'), findsWidgets);
    });

    testWidgets('收藏海报墙展示有新集角标与光影陪伴足迹', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.create();
      await storage.saveFavorites([
        const FavoriteItem(
          key: 's::1',
          sourceId: 's',
          sourceName: '光速资源',
          vodId: '1',
          title: '庆余年第二季',
          posterUrl: '',
          remarks: '更新至10集',
          latestRemarks: '更新至14集',
          hasUpdate: true,
          addedAtMs: 10,
        ),
      ]);
      final app = AppController(
        storage: storage,
        cms: CmsService(),
        m3u: M3uService(),
        adFilter: M3u8AdFilterService(),
      );
      addTearDown(app.dispose);

      await tester.pumpWidget(
        MaterialApp(home: LibraryScreen(controller: app)),
      );
      await tester.pumpAndSettle();

      expect(find.text('我的收藏 (1)'), findsOneWidget);
      await tester.tap(find.text('我的收藏 (1)'));
      await tester.pumpAndSettle();

      expect(find.text('庆余年第二季'), findsWidgets);
      expect(find.text('有新集'), findsOneWidget);
    });
  });
}
