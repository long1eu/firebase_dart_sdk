// Child process of emulator_host_rule_test.dart: prints, as JSON, what
// FirebaseDatabase.emulatorFromEnvironment makes of FIREBASE_DATABASE_EMULATOR_HOST in this
// process: {"url": <databaseUrl, null without the variable>} or {"error": <name of the
// ArgumentError>, "echo": <whether its text repeats the value>}.
import 'dart:convert';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart';

void main() {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: 'test-key',
      appId: '1:1234567890:dart:test',
      projectId: 'demo-env',
    ),
  );
  Object? printed;
  try {
    final FirebaseDatabase? db = FirebaseDatabase.emulatorFromEnvironment(
      app,
      mockUserToken: mockUserTokenFor('ada', projectId: 'demo-env'),
    );
    printed = <String, Object?>{'url': db?.databaseUrl.toString()};
    db?.close();
  } on ArgumentError catch (e) {
    final String value =
        Platform.environment['FIREBASE_DATABASE_EMULATOR_HOST']!;
    printed = <String, Object?>{
      'error': e.name,
      'echo': '$e ${e.message} ${e.invalidValue}'.contains(value),
    };
  }
  print(jsonEncode(printed));
}
