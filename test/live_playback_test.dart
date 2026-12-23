import 'dart:io';
import 'package:like_tv/models/iptv_channel.dart';
import 'package:like_tv/services/live_playback.dart';
import 'package:like_tv/services/live_probe.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('match alternate resolutions while separating CCTV-5 and CCTV-5+', () {
    const c = IptvChannel(name: 'CCTV-1 综合 1080P 高码率', url: 'a');
    for (final name in ['CCTV-1 HD (1080p)', 'CCTV-1 (720p)', 'CCTV1']) {
      expect(sameChannel(c, IptvChannel(name: name, url: 'b')), isTrue);
    }
    expect(channelKey('CCTV-5 体育'), isNot(channelKey('CCTV-5+ 赛事 1080P')));
    expect(channelKey('CCTV-10 科教'), isNot(channelKey('CCTV-1')));
    expect(
      sameChannel(
        const IptvChannel(name: '新闻', url: '1', tvgId: 'a'),
        const IptvChannel(name: '新闻', url: '2', tvgId: 'b'),
      ),
      isFalse,
    );
  });
  late LiveHealth h;
  setUp(() {
    h = LiveHealth();
  });
  Recovery tick(
    int pos, {
    bool pause = false,
    bool ended = false,
    bool alternate = true,
  }) => h.tick(
    position: Duration(seconds: pos),
    paused: pause,
    ended: ended,
    target: 7,
    canSwitch: alternate,
  );
  test('paused time does not spend retries', () {
    tick(1);
    for (int i = 0; i < 100; i++) {
      expect(tick(1, pause: true), Recovery.wait);
    }
    expect(h.stalls, 0);
    expect(tick(2), Recovery.wait);
  });
  test('short interruption recovers, second stall switches early', () {
    tick(1);
    for (int i = 0; i < 8; i++) {
      expect(tick(1), Recovery.wait);
    }
    tick(2);
    for (int i = 0; i < 3; i++) {
      expect(tick(2), Recovery.wait);
    }
    expect(tick(2), Recovery.retry);
    expect(h.stalls, 2);
  });
  test('no alternate gives native cache time to recover', () {
    tick(1);
    for (int i = 0; i < 14; i++) {
      expect(tick(1, alternate: false), Recovery.wait);
    }
    expect(tick(1, alternate: false), Recovery.retry);
  });
  test('startup hang, EOF retries, stop and manual retry', () {
    for (int i = 0; i < 4; i++) {
      expect(tick(0), Recovery.wait);
    }
    expect(tick(0), Recovery.retry);
    for (int a = 1; a <= 3; a++) {
      h.opened();
      for (int i = 1; i < 2; i++) {
        expect(tick(0, ended: true), Recovery.wait);
      }
      expect(tick(0, ended: true), a == 3 ? Recovery.stop : Recovery.retry);
    }
    h.opened(manual: true);
    expect(h.attempts, 0);
  });
  test('stable playback restores retry budget after 30 seconds', () {
    tick(0, ended: true);
    tick(0, ended: true);
    h.opened();
    for (int i = 1; i < 30; i++) {
      tick(i);
    }
    expect(h.attempts, 1);
    tick(30);
    expect(h.attempts, 0);
  });
  test('local HTTP probes reject error and HTML responses', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) {
      if (req.uri.path == '/gone') req.response.statusCode = 404;
      if (req.uri.path == '/t.ts') {
        req.response.add(List.filled(188, 71));
        req.response.close();
        return;
      }
      if (req.uri.path == '/broken.m3u8') {
        req.response.write('#EXTM3U\n#EXTINF:6,\ngone');
        req.response.close();
        return;
      }
      req.response.write(
        req.uri.path == '/bad.m3u8' ? '<html>' : '#EXTM3U\n#EXTINF:6,\nt.ts',
      );
      req.response.close();
    });
    final base = 'http://127.0.0.1:${server.port}';
    expect(await liveLatency('$base/gone'), -1);
    expect(await liveLatency('$base/broken.m3u8'), -1);
    expect(await liveLatency('$base/bad.m3u8'), -1);
    expect(await liveLatency('$base/live.m3u8'), greaterThanOrEqualTo(0));
    expect(await liveLatency('rtsp://localhost/a'), isNull);
  });
}
