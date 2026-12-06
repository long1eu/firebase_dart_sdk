// Child process of emulator_host_rule_test.dart: prints, as JSON, what a FirebaseUserAuth makes of
// FIREBASE_AUTH_EMULATOR_HOST in this process: {"origin": ...} for an accepted value (null when
// the variable is not set), or {"error": <name of the ArgumentError>, "echo": <whether its text
// repeats the value>} for a refused one.
import 'dart:convert';

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';

void main() {
  final String? value = FirebaseUserAuth.emulatorHostFromEnvironment;
  Object? printed;
  try {
    final FirebaseUserAuth auth = FirebaseUserAuth(
      apiKey: 'test-api-key',
      emulatorHost: value,
      emulatorOptions: const AuthEmulatorOptions(disableWarnings: true),
    );
    final AuthEmulatorConfig? config = auth.emulatorConfig;
    printed = <String, Object?>{
      'origin': config == null
          ? null
          : '${config.protocol}://${config.host}:${config.port}',
    };
  } on ArgumentError catch (e) {
    printed = <String, Object?>{
      'error': e.name,
      'echo': '$e ${e.message} ${e.invalidValue}'.contains(value!),
    };
  }
  print(jsonEncode(printed));
}
