// recreated_user_cases.dart on the Dart core of this package (Linux), which
// deletes the firebase_app_dart app of the name itself. One core per file:
// firebase_core keeps the core it reads first.

import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_database_dart_platform/firebase_database_dart_platform.dart';
import 'package:firebase_database_dart_platform/src/core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'recreated_user_cases.dart';

void main() {
  // Android would map the server's address to 10.0.2.2.
  debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  FirebaseDatabaseDart.use(
    useDartCore: true,
    tokenProviderFor: userOf,
    appCheckProviderFor: checkOf,
  );

  test('the Dart core is in place', () {
    expect(FirebasePlatform.instance, isA<LinuxFirebaseCore>());
  });

  defineRecreatedUserTests(dartCore: true);
}
