// Storage with the default wiring and FlutterFireBridge.useAuthForAdapters
// as the source of the signed-in user: the provider of the shared app is a
// FlutterFireAuthTokenProvider over the official FirebaseAuth of the app
// (design "the signed-in user by default", 2026-12-02, test TA8 as amended:
// one slot, the last registration before the first use wins). The official
// FirebaseAuth runs here on firebase_auth_dart_platform with a fake backend,
// which stands in for the native implementation: the bridge sees only the
// FirebaseAuth API.

import 'dart:async';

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
    );
    // After FirebaseAuthDart.use, which registered itself: the last
    // registration before the first use of a product is the one asked.
    FlutterFireBridge.useAuthForAdapters(
      shareUserWithAdapters: (FirebaseApp app) =>
          !app.name.startsWith('opt-out'),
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

  test('TA8 the request carries the user of FirebaseAuth, through a '
      'FlutterFireAuthTokenProvider', () async {
    final FirebaseApp app = await create('ta8');
    await signIn(app, 'ta8-u1');

    expect(await userSentFor(app), uidOf('ta8-u1'));
    expect(
      dartAppOf(app).authProvider,
      isA<FlutterFireAuthTokenProvider>(),
      reason: 'the registration of FirebaseAuthDart.use was asked',
    );
  });

  test(
    'TA8 shareUserWithAdapters false for the app: no user is sent',
    () async {
      final FirebaseApp app = await create('opt-out-ta8');
      await signIn(app, 'ta8b-u1');
      expect(await userSentFor(app), 'none');
    },
  );

  test('TA8 a request issued before FirebaseAuth reported its first user '
      'waits for it, and carries the user of the stored session', () async {
    final FirebaseApp first = await create('ta8-ready');
    await signIn(first, 'ta8c-u1');
    final HeldStorage storage = storages['ta8-ready']!;
    final Map<String, String> session = Map<String, String>.of(storage.values);
    expect(session, isNotEmpty, reason: 'the sign-in stored a session');
    await first.delete();
    storage.values
      ..clear()
      ..addAll(session);
    final Completer<void> gate = Completer<void>();
    storage.gate = gate;
    final FirebaseApp app = await create('ta8-ready');

    final int before = backend.requests.length;
    final Future<String> sent = userSentFor(app);
    await pumpEventQueue();
    expect(
      backend.requests,
      hasLength(before),
      reason: 'the request went out before FirebaseAuth had its user',
    );

    gate.complete();
    expect(await sent, uidOf('ta8c-u1'));
  });
}
