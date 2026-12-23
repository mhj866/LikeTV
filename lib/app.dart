import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'screens/home_shell.dart';
import 'services/app_controller.dart';
import 'theme/app_theme.dart';

class _AppScrollBehavior extends MaterialScrollBehavior {
  const _AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
  };
}

class LikeTvApp extends StatelessWidget {
  const LikeTvApp({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'LikeTV',
      debugShowCheckedModeBanner: false,
      scrollBehavior: const _AppScrollBehavior(),
      theme: AppTheme.dark(),
      builder: (context, child) {
        final data = MediaQuery.of(context);
        final tv = AppTheme.television;
        final body = Shortcuts(
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
          },
          child: child!,
        );
        if (!tv) return body;
        return MediaQuery(
          data: data.copyWith(
            navigationMode: NavigationMode.directional,
            textScaler: TextScaler.linear(
              data.size.width >= 1500 ? 1.32 : 1.12,
            ),
          ),
          child: body,
        );
      },
      home: HomeShell(controller: controller),
    );
  }
}
