import 'package:like_tv/models/watch_history.dart';
import 'package:like_tv/models/video_item.dart';
import 'package:like_tv/services/app_controller.dart';
import 'package:like_tv/services/cms_service.dart';
import 'package:like_tv/services/m3u8_ad_filter_service.dart';
import 'package:like_tv/services/m3u_service.dart';
import 'package:like_tv/services/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

WatchHistoryEntry record(
  String source,
  int time, {
  String year = '',
  String type = '',
  String episode = '第1集',
}) => WatchHistoryEntry(
  key: '$source::1',
  sourceId: source,
  sourceName: source,
  vodId: '1',
  title: '人世间',
  year: year,
  typeName: type,
  posterUrl: '',
  lineIndex: 0,
  episodeIndex: 0,
  episodeTitle: episode,
  playUrl: 'https://$source.test/1.m3u8',
  positionMs: time * 1000,
  durationMs: 100000,
  updatedAtMs: time,
);

void main() {
  late StorageService store;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = await StorageService.create();
  });
  AppController open() {
    final app = AppController(
      storage: store,
      cms: CmsService(),
      m3u: M3uService(),
      adFilter: M3u8AdFilterService(),
    );
    addTearDown(app.dispose);
    return app;
  }

  test(
    'merge old history and keep the newest source and progress after restart',
    () async {
      await store.saveHistory([
        record('jl', 3, episode: '第 1 集'),
        record('hn', 30),
      ]);
      final app = open();
      expect(app.history.single.sourceId, 'hn');
      expect(app.history.single.positionMs, 30000);
      await app.saveWatchProgress(record('jl', 41, year: '2022', type: '内地剧'));
      await app.saveWatchProgress(record('hn', 32, year: '2022', type: '国产剧'));
      final loaded = open();
      expect(loaded.history.single.positionMs, 41000);
      expect(loaded.history.single.sourceId, 'jl');
      expect(
        loaded
            .historyFor(
              const VideoItem(
                sourceId: 'other',
                sourceName: 'other',
                vodId: '4',
                title: '人世间',
                year: '2022',
                typeName: '国产剧',
              ),
            )
            ?.positionMs,
        41000,
      );
      await loaded.removeHistory(loaded.history.single.key);
      expect(open().history, isEmpty);
    },
  );
  test(
    'same title across sources merges, years and types stay separate',
    () async {
      final app = open();
      await app.saveWatchProgress(record('jl', 1, year: '2022', type: '内地剧'));
      await app.saveWatchProgress(record('hn', 2, year: '2022', type: '国产剧'));
      await app.saveWatchProgress(
        record('anime', 3, year: '2022', type: '中国动漫'),
      );
      await app.saveWatchProgress(
        record('film', 4, year: '2019', type: '剧情片', episode: '正片'),
      );
      await app.saveWatchProgress(
        record('other', 5, year: '2024', type: '国产剧'),
      );
      expect(open().history.map((e) => e.sourceId), [
        'other',
        'film',
        'anime',
        'hn',
      ]);
    },
  );
}
