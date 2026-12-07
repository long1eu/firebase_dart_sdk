// #346, T0 and T7 on K6: the method channel core of firebase_core (Android, iOS,
// macOS, Windows) with the core mocks. Its `app()` returns the same object at
// each call, so the identity of an auth instance is that object; a repeated
// `Firebase.initializeApp` of a name returns the app there is and must not
// turn its instance stale. Its delete removes the app after the call to the
// host, not before.

@TestOn('vm')
library;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    as dart_auth
    show FirebaseAuth;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_identity_cases.dart';
import 'support/app_identity_support.dart';

/// The options the mock of the host answers with, whatever is passed.
const FirebaseOptions _mockOptions = FirebaseOptions(
  apiKey: '123',
  appId: '123',
  messagingSenderId: '123',
  projectId: '123',
);

/// The host side of an app: the core mocks have none, and `delete` calls it.
class _AppHost implements TestFirebaseAppHostApi {
  @override
  Future<void> delete(String appName) async {}

  @override
  Future<void> setAutomaticDataCollectionEnabled(
    String appName,
    bool enabled,
  ) async {}

  @override
  Future<void> setAutomaticResourceManagementEnabled(
    String appName,
    bool enabled,
  ) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  TestFirebaseAppHostApi.setUp(_AppHost());

  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    useAdapter();
    expect(FirebasePlatform.instance, isA<MethodChannelFirebase>());
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  test('T0 [K6 MethodChannelFirebase] one app, no delete: its user is '
      'served', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'a1-k6',
      options: _mockOptions,
    );
    await servesItsUser(app);
    expect(backend.unhandled, isEmpty);
  });

  test('T0 [K6 MethodChannelFirebase] initializeApp of the name again keeps '
      'the instance and its user', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'a1-k6-again',
      options: _mockOptions,
    );
    final FirebaseAuth auth = fa(app);
    await signIn(auth, 'u1');
    final dart_auth.FirebaseAuth raw = FirebaseAuthDart.userAuthFor(app);
    expect(raw.uid, uidFor('u1'));

    final FirebaseApp again = await Firebase.initializeApp(
      name: 'a1-k6-again',
      options: _mockOptions,
    );
    expect(auth.currentUser?.uid, uidFor('u1'));
    expect(fa(again).currentUser?.uid, uidFor('u1'));
    expect(identical(FirebaseAuthDart.userAuthFor(again), raw), isTrue);
    expect(raw.uid, uidFor('u1'));
    expect(await tokenSubOf(auth), uidFor('u1'));
    await servesItsUser(again);
    expect(identical(FirebaseAuthDart.userAuthFor(app), raw), isTrue);
    expect(backend.unhandled, isEmpty);
  });

  t7(Kind('K6 MethodChannelFirebase', () {}));
}
