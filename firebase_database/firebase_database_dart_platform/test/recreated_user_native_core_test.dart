// recreated_user_cases.dart on a core like MethodChannelFirebase (macOS,
// Windows, Android, iOS), which knows nothing of the firebase_app_dart app.
// One core per file: firebase_core keeps the core it reads first.

import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_database_dart_platform/firebase_database_dart_platform.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'recreated_app_pinned_support.dart';
import 'recreated_user_cases.dart';

void main() {
  // Android would map the server's address to 10.0.2.2.
  debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
  FirebasePlatform.instance = NativeLikeCore();
  FirebaseDatabaseDart.use(
    useDartCore: false,
    tokenProviderFor: userOf,
    appCheckProviderFor: checkOf,
  );

  test('the native-like core is in place', () {
    expect(FirebasePlatform.instance, isA<NativeLikeCore>());
  });

  defineRecreatedUserTests(dartCore: false);
}
