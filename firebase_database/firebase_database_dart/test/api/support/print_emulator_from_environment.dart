// Child process of idiomatic_api_test.dart: prints, as JSON, the databaseUrl of
// FirebaseDatabase.emulatorFromEnvironment in this process, null when it returns null, or
// "ArgumentError(<name>)" when it throws one.
import 'dart:convert';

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
    final FirebaseDatabase? db = FirebaseDatabase.emulatorFromEnvironment(app);
    printed = db?.databaseUrl.toString();
    db?.close();
  } on ArgumentError catch (e) {
    printed = 'ArgumentError(${e.name})';
  }
  print(jsonEncode(printed));
}
