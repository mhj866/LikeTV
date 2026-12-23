import 'package:path_provider/path_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'theme/app_theme.dart';
import 'package:media_kit/media_kit.dart';

import 'app.dart';
import 'services/app_controller.dart';
import 'services/cms_service.dart';
import 'services/m3u8_ad_filter_service.dart';
import 'services/m3u_service.dart';
import 'services/storage_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    try {
      AppTheme.television =
          await const MethodChannel(
            'libretv/device',
          ).invokeMethod<bool>('isTV') ??
          false;
    } on MissingPluginException {
      AppTheme.television = false;
    }
  }

  final storage = await StorageService.create();
  try {
    final directory = await getApplicationSupportDirectory();
    await directory.create(recursive: true);
    storage.migrate('${directory.path}/library.sqlite');
  } catch (e) {
    debugPrint('本地数据库暂不可用，使用旧存储：${e.runtimeType}');
  }
  final controller = AppController(
    storage: storage,
    cms: CmsService(),
    m3u: M3uService(),
    adFilter: M3u8AdFilterService(),
  );

  runApp(LikeTvApp(controller: controller));
}
