import 'package:like_tv/models/moment.dart';
import 'package:like_tv/widgets/movie_ticket.dart';
import 'package:like_tv/models/watch_history.dart';
import 'package:like_tv/models/iptv_channel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:like_tv/theme/app_theme.dart';
import 'package:like_tv/models/video_item.dart';
import 'package:like_tv/models/video_source.dart';
import 'package:like_tv/screens/video_detail_screen.dart';
import 'package:like_tv/app.dart';
import 'package:like_tv/services/app_controller.dart';
import 'package:like_tv/services/cms_service.dart';
import 'package:like_tv/services/m3u8_ad_filter_service.dart';
import 'package:like_tv/services/m3u_service.dart';
import 'package:like_tv/services/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('upgrade adds Guangsu once and preserves existing choices', () async {
    SharedPreferences.setMockInitialValues({
      'libretv_seeded_defaults_v4': true,
      'libretv_video_sources_v1':
          '[{"id":"custom","apiUrl":"https://example.test/vod","name":"old","isEnabled":false}]',
    });
    final storage = await StorageService.create();
    final list = storage.loadSources();
    expect(list.map((s) => s.id), ['custom', 'guangsu_vod']);
    expect(list.first.isEnabled, false);
    expect((await StorageService.create()).loadSources().length, 2);
    await storage.saveSources([list.first]);
    expect((await StorageService.create()).loadSources().single.id, 'custom');
  });
  testWidgets('LikeTvApp seeds 19 default VOD sources and renders tabs', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final storage = await StorageService.create();
    final controller = AppController(
      storage: storage,
      cms: CmsService(),
      m3u: M3uService(),
      adFilter: M3u8AdFilterService(),
    );

    expect(controller.sources.length, 19);
    expect(controller.iptvSubscriptions.length, 2);
    expect(controller.iptvSubscriptions.first.name, 'LikeTV 高清直播源（内置 57 台）');

    await tester.pumpWidget(LikeTvApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('尚未配置影视点播源'), findsNothing);
    expect(find.textContaining('光速资源'), findsWidgets);

    await tester.tap(find.text('源管理'));
    await tester.pumpAndSettle();
    expect(find.text('源管理与设置'), findsOneWidget);
    expect(find.text('点播源（19）'), findsOneWidget);

    await tester.tap(find.text('收藏'));
    await tester.pumpAndSettle();
    expect(find.text('收藏与历史'), findsOneWidget);

    controller.dispose();
  });

  testWidgets('ticket priorities and resume time', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(
      storage: await StorageService.create(),
      cms: _Sample(),
      m3u: _Channels(),
      adFilter: M3u8AdFilterService(),
    );
    final source = c.enabledSources.first;
    final saved = VideoItem(
      vodId: '9',
      title: '收藏影片',
      sourceName: source.name,
      sourceId: source.id,
    );
    await c.toggleFavorite(saved);
    final feed = [saved, ...await c.cms.fetchLatest(source)];
    expect(ticketDeck(c, feed), hasLength(3));
    expect(ticketDeck(c, feed).first.title, saved.title);
    await c.saveWatchProgress(
      WatchHistoryEntry(
        key: saved.uniqueKey,
        sourceId: source.id,
        sourceName: source.name,
        vodId: '9',
        title: saved.title,
        posterUrl: '',
        lineIndex: 0,
        episodeIndex: 0,
        episodeTitle: '第1集',
        playUrl: '',
        positionMs: 60000,
        durationMs: 179000,
        updatedAtMs: 1,
      ),
    );
    expect(ticketDeck(c, feed).last.title, saved.title);
    await tester.pumpWidget(LikeTvApp(controller: c));
    await tester.pumpAndSettle();
    expect(find.textContaining('还剩 2 分钟'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });
  testWidgets(
    'moments persist across history clears, support notes and deletion',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final c = AppController(
        storage: await StorageService.create(),
        cms: _Sample(),
        m3u: _Channels(),
        adFilter: M3u8AdFilterService(),
      );
      const m = Moment(
        WatchHistoryEntry(
          key: 'test::1',
          sourceId: 'test',
          sourceName: '示例',
          vodId: '1',
          title: '人世间',
          posterUrl: '',
          lineIndex: 3,
          episodeIndex: 4,
          episodeTitle: '第01集',
          playUrl: 'old',
          positionMs: 90000,
          durationMs: 150000,
          updatedAtMs: 1,
        ),
      );
      expect(m.startMs, 85000);
      final feed = await c.cms.fetchLatest(c.enabledSources.first);
      expect(m.locate(feed.first), (0, 0));
      expect(m.locate(feed.last), isNull);
      await c.updateMoment(m);
      await c.clearHistory();
      expect(
        (await StorageService.create()).loadMoments().single.time,
        '01:30',
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(LikeTvApp(controller: c));
      await tester.pumpAndSettle();
      await tester.tap(find.text('收藏'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('瞬间'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('管理瞬间'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑短评'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '想再看一遍');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(c.storage.loadMoments().single.note, '想再看一遍');
      await tester.tap(find.byTooltip('管理瞬间'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除瞬间'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(c.storage.loadMoments(), isEmpty);
      await tester.pumpWidget(const SizedBox());
      c.dispose();
    },
  );
  for (final size in [
    const Size(320, 640),
    const Size(390, 844),
    const Size(1360, 820),
    const Size(1280, 720),
    const Size(1920, 1080),
  ]) {
    testWidgets('adaptive navigation $size', (tester) async {
      final tv = size.width == 1280 || size.width == 1920;
      AppTheme.television = tv;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(() async {
        AppTheme.television = false;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      SharedPreferences.setMockInitialValues({});
      final controller = AppController(
        storage: await StorageService.create(),
        cms: _Sample(),
        m3u: _Channels(),
        adFilter: M3u8AdFilterService(),
      );
      await tester.pumpWidget(LikeTvApp(controller: controller));
      await tester.pumpAndSettle();
      expect(find.text('最近更新'), findsOneWidget);
      if (tv) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(find.text('找影片'));
        await tester.pumpAndSettle();
        expect(find.text('最近搜索'), findsNothing);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('看直播'));
      }
      await tester.pumpAndSettle();
      expect(find.text('电视直播'), findsOneWidget);
      await tester.tap(find.byTooltip('添加星标').first);
      await tester.pumpAndSettle();
      expect((await StorageService.create()).starredChannels, hasLength(1));
      await tester.tap(find.widgetWithText(ChoiceChip, '星标'));
      await tester.pumpAndSettle();
      expect(find.text('CCTV-1 综合'), findsOneWidget);
      expect(find.text('湖南卫视'), findsNothing);
      await tester.tap(find.byTooltip('取消星标'));
      await tester.pumpAndSettle();
      expect((await StorageService.create()).starredChannels, isEmpty);
      expect(find.textContaining('点频道右侧'), findsOneWidget);
      await tester.tap(find.text('首页'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('抽张放映券'));
      await tester.pumpAndSettle();
      expect(find.text('暮色放映券'), findsOneWidget);
      await tester.tap(find.text('换一张'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('人世间').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('人世间').first);
      await tester.pumpAndSettle();
      expect(find.byType(VideoDetailScreen), findsOneWidget);
      expect(find.text('立即播放'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    });
  }
}

class _Sample extends CmsService {
  @override
  Future<List<VideoItem>> fetchLatest(
    VideoSource source, {
    int page = 1,
  }) async => [
    const VideoItem(
      vodId: '1',
      sourceId: 'test',
      sourceName: '示例',
      title: '人世间',
      description: '剧情介绍',
      typeName: '国产剧',
      year: '2022',
      playLines: [
        VideoPlayLine(
          name: '线路1',
          episodes: [
            VideoEpisode(title: '第1集', url: 'https://example.test/video.mp4'),
          ],
        ),
      ],
    ),
    const VideoItem(
      vodId: '2',
      sourceId: 'test',
      sourceName: '示例',
      title: '一部影片',
    ),
  ];
}

class _Channels extends M3uService {
  @override
  Future<List<IptvChannel>> fetchSubscription(
    IptvSubscription sub, {
    String? Function(String id)? localContentLoader,
  }) async => [
    const IptvChannel(name: 'CCTV-1 综合', url: 'https://example.test/live'),
    const IptvChannel(name: '湖南卫视', url: 'https://example.test/2'),
  ];
}
