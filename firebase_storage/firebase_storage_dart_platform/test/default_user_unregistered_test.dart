// Storage with no tokenProviderFor and no auth implementation registered
// when it is first used: its requests carry no user, and a registration that
// comes after that first use is refused (design "the signed-in user by
// default", 2026-12-02, test TA3).

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_storage_dart_platform/firebase_storage_dart_platform.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'default_user_support.dart';
import 'harness.dart' show bucket;
import 'window_core.dart';

void main() {
  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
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

  test('TA3 nobody registered: no user is sent, FirebaseAuthDart.use after '
      'the first use throws, and the client still sends no user', () async {
    final FirebaseApp app = await create('ta3');
    expect(await userSentFor(app), 'none');
    final dart_app.FirebaseApp dartApp = dartAppOf(app);
    expect(dartApp.authProvider, same(dartApp), reason: 'an empty slot');

    expect(
      () => FirebaseAuthDart.use(
        httpClient: accounts.client,
        useDartCore: false,
        storageFor: storageFor,
      ),
      throwsStateError,
    );
    expect(FirebaseAuthDart.isRegistered, isFalse);
    expect(await userSentFor(app), 'none');
    expect(dartApp.authProvider, same(dartApp));
  });
}
