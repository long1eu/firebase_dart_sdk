// Two registrations of the source of the signed-in user, the opt-out given
// to the first one only: FirebaseAuthDart.use(shareUserWithAdapters: ...),
// then FlutterFireBridge.useAuthForAdapters() without one, as a `main` for
// every platform has them. The resolver of the second wins; the opt-out of
// the first stays (review of 2026-12-03, MA1). The other order is in
// default_user_opt_out_kept_reversed_test.dart: one source per isolate.

import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart'
    show FlutterFireAuthTokenProvider, FlutterFireBridge;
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
    FirebaseAuthDart.use(
      httpClient: accounts.client,
      useDartCore: false,
      storageFor: storageFor,
      shareUserWithAdapters: (FirebaseApp app) =>
          !app.name.startsWith('opt-out'),
    );
    FlutterFireBridge.useAuthForAdapters();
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

  test('the app that the first registration opted out sends no user, though '
      'the second registration has no opt-out', () async {
    final FirebaseApp app = await create('opt-out-first');
    await signIn(app, 'kept-u1');

    expect(await userSentFor(app), 'none');
    expect(
      dartAppOf(app).authProvider,
      same(dartAppOf(app)),
      reason: 'a provider was installed for an app that opted out',
    );
  });

  test('the control: another app sends its user, through the resolver of '
      'the second registration', () async {
    final FirebaseApp app = await create('shared-first');
    await signIn(app, 'kept-u2');

    expect(await userSentFor(app), uidOf('kept-u2'));
    expect(dartAppOf(app).authProvider, isA<FlutterFireAuthTokenProvider>());
  });
}
