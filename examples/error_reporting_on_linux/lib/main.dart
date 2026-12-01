import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:firebase_error_reporting_dart/io.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'home_page.dart';
import 'reporting.dart';

/// The release of the app.
const String _version = String.fromEnvironment(
  'APP_VERSION',
  defaultValue: '1.0.0',
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The options of your Firebase app. Reports go to the project of `projectId` with `apiKey`, which must allow the
  // Error Reporting API; with the placeholders they are refused and dropped.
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
      title: appTitle,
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
