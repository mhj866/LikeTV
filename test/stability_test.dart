import 'package:like_tv/models/watch_history.dart';
import 'dart:async';
import 'dart:io';
import 'dart:ffi';
import 'package:sqlite3/open.dart';
import 'package:like_tv/services/vod_session.dart';
import 'package:like_tv/models/moment.dart';
import 'watch_history_test.dart' show record;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:like_tv/models/video_item.dart';
import 'package:like_tv/models/iptv_channel.dart';
import 'package:like_tv/services/app_controller.dart';
import 'package:like_tv/services/storage_service.dart';
import 'package:like_tv/services/cms_service.dart';
import 'package:like_tv/services/m3u_service.dart';
import 'package:like_tv/services/m3u8_ad_filter_service.dart';
import 'package:like_tv/services/vod_playback.dart';
import 'package:like_tv/services/live_playback.dart';
import 'package:like_tv/screens/iptv_screen.dart';

class Stub extends M3uService {
  @override
  Future<List<IptvChannel>> fetchSubscription(
    IptvSubscription sub, {
    String? Function(String)? localContentLoader,
  }) async => [
    IptvChannel(name: sub.url.endsWith('new') ? '新频道' : '旧频道', url: sub.url),
  ];
}

void main() {
  test(
    '100 rapid opens drop stale requests including after disposal',
    () async {
      final session = VodSession();
      final gate = Completer<void>();
      final seen = <int>[];
      final first = session.open(session.begin(recovery: false), () async {
        seen.add(0);
        await gate.future;
      });
      await Future<void>.delayed(Duration.zero);
      final queued = [
        for (int i = 1; i <= 100; i++)
          session.open(session.begin(recovery: false), () async {
            seen.add(i);
          }),
      ];
      gate.complete();
      await Future.wait([first, ...queued]);
      expect(seen, [0, 100]);
      final last = session.open(session.begin(recovery: false), () async {
        seen.add(101);
      });
      session.invalidate();
      await last;
      expect(seen, [0, 100]);
    },
  );
  test('restore last working choice only until confirmed', () {
    final s = VodSession();
    const v = VideoItem(
      vodId: '1',
      sourceName: 'A',
      sourceId: 'a',
      title: 'show',
    );
    const PlaybackPoint old = (
      item: v,
      line: 0,
      episode: 11,
      position: 68000,
      raw: 'a',
      options: [],
      quality: null,
      pinned: false,
    );
    s.stage(old);
    expect(s.pinned, true);
    expect(s.rollback(), old);
    expect(s.pinned, false);
    s.stage(old);
    s.confirm();
    expect(s.rollback(), isNull);
    expect(s.pinned, true);
  });
  test('one day of simulated playback plus 100 channel changes', () {
    final h = LiveHealth();
    for (int i = 0; i < 100; i++) {
      h.opened(manual: true);
    }
    for (int i = 1; i <= 86400; i++) {
      final a = h.tick(
        position: Duration(seconds: i),
        paused: false,
        ended: false,
        target: 7,
        canSwitch: true,
      );
      if (a != Recovery.wait) fail('unexpected recovery at $i');
    }
    expect(h.stalls, 0);
    expect(h.stable, 86400);
  });
  test('concurrent filter startup shares a single server', () async {
    final filter = M3u8AdFilterService();
    addTearDown(filter.dispose);
    final ports = await Future.wait(
      List.generate(30, (_) async {
        await filter.ensureStarted();
        return filter.port;
      }),
    );
    expect(ports.toSet(), hasLength(1));
  });
  test(
    'migrate once, persist deletes, route cooldown and cross-source updates',
    () async {
      if (Platform.isWindows) {
        final dll = File('build/windows/x64/runner/Release/sqlite3.dll');
        open.overrideFor(
          OperatingSystem.windows,
          () => DynamicLibrary.open(
            dll.existsSync() ? dll.absolute.path : 'winsqlite3.dll',
          ),
        );
      }
      final dir = Directory.systemTemp.createTempSync('libre_db_');
      final path = '${dir.path}/lib.sqlite';
      SharedPreferences.setMockInitialValues({});
      final store = await StorageService.create();
      addTearDown(() {
        store.close();
        dir.deleteSync(recursive: true);
      });
      final m = Moment(record('a', 1), '短评');
      await store.saveMoments([m]);
      await store.saveHistory([m.entry]);
      await store.saveFavorites([
        const FavoriteItem(
          key: 'a::1',
          sourceId: 'a',
          sourceName: 'a',
          vodId: '1',
          title: '人世间',
          posterUrl: '',
          remarks: '',
          addedAtMs: 1,
        ),
      ]);
      store.migrate(path);
      expect(store.loadFavorites().single.title, '人世间');
      expect(store.loadMoments().single.note, '短评');
      expect(store.loadHistory().single.key, 'a::1');
      await store.saveMoments([], changed: m, remove: true);
      await store.saveProgress([record('b', 2)], ['a::1']);
      store.database!.report('a', false, 1);
      store.close();
      final next = await StorageService.create();
      next.migrate(path);
      try {
        expect(next.database!.score('a', 2), lessThan(-100));
        expect(next.database!.score('a', 91000), -25);
        expect(next.loadHistory().single.key, 'b::1');
        expect(next.loadMoments(), isEmpty);
      } finally {
        next.close();
      }
    },
  );

  test('matching', () {
    const target = VideoEpisode(
      title: '第12集',
      url: 'https://example.org/shared',
    );
    const list = [
      VideoEpisode(title: '第1集', url: 'https://example.org/shared'),
      VideoEpisode(title: '第12集', url: 'https://example.org/new'),
    ];
    expect(matchingEpisode(target, list), 1);
    expect(matchingEpisode(target, list.take(1).toList()), -1);
    expect(
      matchingEpisode(const VideoEpisode(title: "正片", url: "a"), const [
        VideoEpisode(title: "HD", url: "b"),
      ], singleton: true),
      0,
    );
  });
  test('startup', () {
    final h = LiveHealth()..opened(manual: true);
    final times = <int>[];
    for (int t = 1; t <= 110; t++) {
      final a = h.tick(
        position: Duration.zero,
        paused: false,
        ended: false,
        target: 7,
        canSwitch: true,
      );
      if (a == Recovery.wait) continue;
      times.add(t);
      if (a == Recovery.stop) break;
      h.opened();
    }
    expect(times, [5, 10, 15, 20]);
  });
  testWidgets('edit subscription', (t) async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(
      storage: await StorageService.create(),
      cms: CmsService(),
      m3u: Stub(),
      adFilter: M3u8AdFilterService(),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: IptvScreen(controller: c, onGoToSettings: () {})),
      ),
    );
    await t.pumpAndSettle();
    final s = c.iptvSubscriptions.first;
    await c.addOrUpdateIptv(
      s.copyWith(url: 'https://example.org/new', name: '新订阅'),
    );
    await t.pumpAndSettle();
    expect(find.text('旧频道'), findsNothing);
    expect(find.text('新频道'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });
}
