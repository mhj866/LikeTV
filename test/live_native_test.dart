import 'dart:io';
import 'dart:typed_data';
import 'package:like_tv/models/iptv_channel.dart';
import 'package:like_tv/services/app_controller.dart';
import 'package:like_tv/services/cms_service.dart';
import 'package:like_tv/services/live_session.dart';
import 'package:like_tv/services/m3u8_ad_filter_service.dart';
import 'package:like_tv/services/m3u_service.dart';
import 'package:like_tv/services/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final dll = File('build/windows/x64/runner/Release/libmpv-2.dll');
  testWidgets('native VOD resumes from saved offset and pauses', (
    tester,
  ) async {
    await tester.runAsync(() async {
      MediaKit.ensureInitialized(libmpv: dll.absolute.path);
      NativePlayer.test = true;
      final dir = await Directory.systemTemp.createTemp('vod_');
      final wave = File('${dir.path}/test.wav');
      final bytes = Uint8List(160044);
      final data = ByteData.sublistView(bytes);
      for (final e in {0: 'RIFF', 8: 'WAVEfmt ', 36: 'data'}.entries) {
        bytes.setAll(e.key, e.value.codeUnits);
      }
      for (final e
          in {
            4: 160036,
            16: 16,
            20: 65537,
            24: 8000,
            28: 8000,
            32: 524289,
            40: 160000,
          }.entries) {
        data.setUint32(e.key, e.value, Endian.little);
      }
      await wave.writeAsBytes(bytes);
      final player = Player();
      try {
        await player.open(
          Media(wave.uri.toString(), start: const Duration(seconds: 8)),
        );
        await player.stream.position
            .firstWhere((p) => p.inSeconds >= 8)
            .timeout(const Duration(seconds: 5));
        await player.pause();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        final at = player.state.position;
        expect(at.inSeconds, inInclusiveRange(8, 10));
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(player.state.position, at);
      } finally {
        await player.dispose();
        await wave.delete();
        await dir.delete();
      }
    });
  }, skip: !Platform.isWindows || !dll.existsSync());
  testWidgets(
    'native playback fails over from 404 to a playable local stream',
    (tester) async {
      await tester.runAsync(() async {
        MediaKit.ensureInitialized(libmpv: dll.absolute.path);
        NativePlayer.test = true;
        SharedPreferences.setMockInitialValues({});
        final storage = await StorageService.create();
        await storage.saveIptvSubscriptions([]);
        final app = AppController(
          storage: storage,
          cms: CmsService(),
          m3u: M3uService(),
          adFilter: M3u8AdFilterService(),
        );
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final base = 'http://127.0.0.1:${server.port}';
        final bytes = Uint8List(160044);
        final data = ByteData.sublistView(bytes);
        for (final e in {0: 'RIFF', 8: 'WAVEfmt ', 36: 'data'}.entries) {
          bytes.setAll(e.key, e.value.codeUnits);
        }
        for (final e
            in {
              4: 160036,
              16: 16,
              20: 65537,
              24: 8000,
              28: 8000,
              32: 524289,
              40: 160000,
            }.entries) {
          data.setUint32(e.key, e.value, Endian.little);
        }
        server.listen((req) {
          if (req.uri.path == '/ok.wav') {
            req.response.headers.contentType = ContentType('audio', 'wav');
            req.response.contentLength = bytes.length;
            req.response.add(bytes);
          } else {
            req.response.statusCode = 404;
          }
          req.response.close();
        });
        final player = Player();
        final session = LiveSession(
          player,
          app,
          IptvChannel(name: 'test', url: '$base/missing'),
          ['$base/ok.wav'],
          () => fail('exhausted'),
        );
        try {
          await session.start();
          for (int i = 0; i < 27 && !session.health.started; i++) {
            await Future<void>.delayed(const Duration(seconds: 1));
          }
          expect(session.index, 1, reason: session.status);
          expect(player.state.position, greaterThan(Duration.zero));
          expect(session.warnings, isEmpty);
        } finally {
          session.dispose();
          await player.dispose();
          app.dispose();
          await server.close(force: true);
        }
      });
    },
    skip: !Platform.isWindows || !dll.existsSync(),
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
