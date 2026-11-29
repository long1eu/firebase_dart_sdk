import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:firebase_error_reporting_dart/io.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'home_page.dart';
import 'reporting.dart';

/// Where the reports go: your relay (examples/error_reporting_relay). The default is a relay on this machine.
const String _relayUrl = String.fromEnvironment(
  'RELAY_URL',
  defaultValue: 'http://127.0.0.1:8080/errors',
);

/// The release of the app.
const String _version = String.fromEnvironment(
  'APP_VERSION',
  defaultValue: '1.0.0',
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The relay holds the credentials, so the app needs no key of the project. The options name the app; App Check
  // tokens, when the app has a provider, are taken from it.
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: String.fromEnvironment(
        'FIREBASE_API_KEY',
        defaultValue: 'unused',
      ),
      appId: String.fromEnvironment(
        'FIREBASE_APP_ID',
        defaultValue: '1:0:linux:error-reporting-on-linux',
      ),
      projectId: String.fromEnvironment(
        'FIREBASE_PROJECT_ID',
        defaultValue: 'demo-project',
      ),
    ),
  );
  // Reports that could not be sent wait in this directory and go at the next start.
  final Directory support = await getApplicationSupportDirectory();
  final Directory directory = Directory('${support.path}/error_reporting');
  await directory.create(recursive: true);
  final ErrorReporter reporter = createReporter(
    app: app,
    relay: Uri.parse(_relayUrl),
    version: _version,
    store: FileErrorReportingStore(directory),
  );
  installErrorHooks(reporter);
  runApp(ErrorReportingApp(reporter: reporter));
}

class ErrorReportingApp extends StatelessWidget {
  const ErrorReportingApp({super.key, required this.reporter});

  final ErrorReporter reporter;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Error Reporting on Linux',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.deepOrange),
      // Follows the system setting (themeMode defaults to ThemeMode.system).
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.deepOrange,
        brightness: Brightness.dark,
      ),
      home: HomePage(reporter: reporter),
    );
  }
}
