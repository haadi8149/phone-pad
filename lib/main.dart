import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import 'desktop/desktop_app.dart';
import 'phone/phone_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
    await windowManager.ensureInitialized();
    const size = Size(1140, 760);
    const options = WindowOptions(
      size: size,
      minimumSize: size,
      maximumSize: size,
      title: 'Phone Pad',
      backgroundColor: Color(0xFFF5F5F7),
      titleBarStyle: TitleBarStyle.normal,
    );
    windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.setResizable(false);
      await windowManager.setMaximizable(false);
      await windowManager.show();
      await windowManager.focus();
    });
    runApp(const DesktopApp());
  } else {
    runApp(const PhoneApp());
  }
}
