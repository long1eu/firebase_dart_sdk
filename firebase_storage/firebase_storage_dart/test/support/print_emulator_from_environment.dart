// Child process of emulator_host_rule_test.dart: prints, as JSON, what a FirebaseStorage makes of
// FIREBASE_STORAGE_EMULATOR_HOST in this process: {"origin": ...} for an accepted value (the
// production origin when the variable is not set), or {"error": <name of the ArgumentError>,
// "echo": <whether its text repeats the value>} for a refused one.
import 'dart:convert';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_storage_dart/firebase_storage_dart.dart';

void main() {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: 'test-key',
      appId: '1:1234567890:dart:test',
      projectId: 'demo-env',
      storageBucket: 'b',
    ),
  );
  final String? value = FirebaseStorage.emulatorHostFromEnvironment;
  Object? printed;
  try {
    final FirebaseStorage storage = FirebaseStorage(app, emulatorHost: value);
    printed = <String, Object?>{'origin': storage.origin};
    storage.close();
  } on ArgumentError catch (e) {
    printed = <String, Object?>{
      'error': e.name,
      'echo': '$e ${e.message} ${e.invalidValue}'.contains(value!),
    };
  }
  print(jsonEncode(printed));
}
