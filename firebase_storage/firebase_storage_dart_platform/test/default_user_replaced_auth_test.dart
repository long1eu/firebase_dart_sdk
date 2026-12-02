// FirebaseAuthDart.use registered as the source of the signed-in user, and
// FirebaseAuthPlatform.instance replaced afterwards: there is no user this
// package could answer for, so the first use of Storage fails instead of
// starting a second auth client next to the one the application sees (design
// "the signed-in user by default", 2026-12-02, test TA8, last part).

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_storage_dart_platform/firebase_storage_dart_platform.dart';
import 'package:firebase_storage_dart_platform/src/app.dart' show dartAppFor;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'default_user_support.dart';
import 'harness.dart' show bucket;
import 'window_core.dart';

/// Another implementation of `firebase_auth`, registered after this one.
class _OtherAuth extends FirebaseAuthPlatform {}

void main() {
  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FirebaseAuthDart.use(
      httpClient: accounts.client,
      useDartCore: false,
      storageFor: storageFor,
    );
    FirebaseStorageDart.use(httpClient: backend.client, useDartCore: false);
    FirebasePlatform.instance = WindowCore();
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  setUp(() {
    backend.reset();
    backend.put(bucket, 'a.txt', <int>[1, 2, 3]);
  });

  tearDown(deleteApps);

  test('TA8 FirebaseAuthPlatform.instance replaced after '
      'FirebaseAuthDart.use: the first use of Storage throws, and nothing is '
      'sent', () async {
    FirebaseAuthPlatform.instance = _OtherAuth();
    expect(FirebaseAuthDart.isRegistered, isFalse);
    final FirebaseApp app = await create('replaced');

    expect(() => dartAppFor(app), throwsStateError);
    expect(await userSentFor(app), startsWith('threw'));
    expect(backend.requests, isEmpty);
    expect(
      dart_app.Firebase.apps.where(
        (dart_app.FirebaseApp candidate) => candidate.name == app.name,
      ),
      isEmpty,
      reason: 'the app of the failed call is left listed',
    );
    expect(accounts.requests, isEmpty, reason: 'an auth client was started');
  });
}
