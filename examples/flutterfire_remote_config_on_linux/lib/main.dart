import 'package:flutter/material.dart';

import 'bootstrap.dart';
import 'config_page.dart';

Future<void> main() async {
  await bootstrap();
  runApp(const RemoteConfigOnLinuxApp());
}

class RemoteConfigOnLinuxApp extends StatelessWidget {
  const RemoteConfigOnLinuxApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Remote Config on Linux',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.indigo),
      // Follows the system setting (themeMode defaults to ThemeMode.system).
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.indigo,
        brightness: Brightness.dark,
      ),
      home: const ConfigPage(),
    );
  }
}
