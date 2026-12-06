import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'analytics_page.dart';
import 'example_run.dart';
import 'recording_client.dart';
import 'settings.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final Settings settings = Settings.parse(args);
  final ExampleRun run = await ExampleRun.start(
    settings: settings,
    client: RecordingClient(http.Client()),
  );
  runApp(AnalyticsOnLinuxApp(run: run));
  await run.send();
  if (settings.exitWhenDone) {
    exit(await run.finish());
  }
}

class AnalyticsOnLinuxApp extends StatelessWidget {
  const AnalyticsOnLinuxApp({required this.run, super.key});

  final ExampleRun run;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Analytics on Linux',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.deepOrange),
      // Follows the system setting (themeMode defaults to ThemeMode.system).
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.deepOrange,
        brightness: Brightness.dark,
      ),
      home: AnalyticsPage(run: run),
    );
  }
}
