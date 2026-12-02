// Storage with the default wiring: no tokenProviderFor, and
// FirebaseAuthDart.use registered as the source of the signed-in user. Each
// request carries the ID token of the user of its app (design "the signed-in
// user by default", 2026-12-02, tests TA1, TA2, TA4 to TA7, TA9 and TA10;
// TA0, the control with an explicit tokenProviderFor, is
// adoption_real_auth_test.dart). Fake backends; the core is one that knows
// nothing of firebase_app_dart.

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show FirebaseUserAuthDisposedError;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:firebase_storage_dart_platform/firebase_storage_dart_platform.dart';
import 'package:firebase_storage_dart_platform/src/app.dart'
    show dartAppFor, dartOptionsOf;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'default_user_support.dart';
import 'harness.dart' show bucket, options;
import 'window_core.dart';

void main() {
  final WindowCore core = WindowCore();

  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FirebaseAuthDart.use(
      httpClient: accounts.client,
      useDartCore: false,
      storageFor: storageFor,
      // The opt-out, for the apps of the opt-out test.
      shareUserWithAdapters: (FirebaseApp app) =>
          !app.name.startsWith('opt-out'),
    );
    // No tokenProviderFor: the default.
    FirebaseStorageDart.use(httpClient: backend.client, useDartCore: false);
    FirebasePlatform.instance = core;
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  setUp(() {
    backend.reset();
    backend.put(bucket, 'a.txt', <int>[1, 2, 3]);
  });

  tearDown(deleteApps);

  /// An app named [name] that is created again after a sign-in of [who]:
  /// the session is in its storage, and nothing of the new app was used.
  /// With [hold] the reads of the storage wait for the returned gate.
  Future<(FirebaseApp, Completer<void>?)> restarted(
    String name,
    String who, {
    bool hold = false,
  }) async {
    final FirebaseApp first = await create(name);
    await signIn(first, who);
    final HeldStorage storage = storages[name]!;
    final Map<String, String> session = Map<String, String>.of(storage.values);
    expect(session, isNotEmpty, reason: 'the sign-in stored a session');
    await first.delete();
    storage.values
      ..clear()
      ..addAll(session);
    final Completer<void>? gate = hold ? Completer<void>() : null;
    storage.gate = gate;
    return (await create(name), gate);
  }

  test('TA1 the request carries the signed-in user, and the provider of the '
      'shared app is the auth client of the app', () async {
    final FirebaseApp app = await create('ta1');
    expect(await userSentFor(app), 'none', reason: 'nobody is signed in yet');
    await signIn(app, 'ta1-u1');

    expect(await userSentFor(app), uidOf('ta1-u1'));
    final dart_app.FirebaseApp dartApp = dartAppOf(app);
    expect(dartApp.authProvider, same(FirebaseAuthDart.userAuthFor(app)));
    expect(dartApp.authProviderHost, isNotNull);
    expect(dart_app.HostAuth.isDefault(dartApp), isTrue);
    expect(accounts.unhandled, isEmpty);
  });

  test('TA2 Storage first, FirebaseAuth never used, a session in the storage: '
      'the request carries its user, and FirebaseAuth has the same '
      'user', () async {
    final (FirebaseApp app, _) = await restarted('ta2', 'ta2-u1');

    expect(await userSentFor(app), uidOf('ta2-u1'));
    expect(
      FirebaseAuth.instanceFor(app: app).currentUser?.uid,
      uidOf('ta2-u1'),
    );
    expect(
      dartAppOf(app).authProvider,
      same(FirebaseAuthDart.userAuthFor(app)),
    );
  });

  test('TA4 after a sign-out no user is sent, after the next sign-in the new '
      'user', () async {
    final FirebaseApp app = await create('ta4');
    await signIn(app, 'ta4-u1');
    expect(await userSentFor(app), uidOf('ta4-u1'), reason: 'the control');

    await FirebaseAuth.instanceFor(app: app).signOut();
    expect(await userSentFor(app), 'none');

    await signIn(app, 'ta4-u2');
    expect(await userSentFor(app), uidOf('ta4-u2'));
  });

  test('TA5 an app deleted and created again: the new app sends no user '
      'until its own sign-in, and a provider held from the first gives no '
      'token', () async {
    final FirebaseApp first = await create('ta5');
    await signIn(first, 'ta5-u1');
    expect(await userSentFor(first), uidOf('ta5-u1'), reason: 'the control');
    final dart_app.AuthTokenProvider held = dartAppOf(first).authProvider;
    await first.delete();
    // The second app starts without the session of the first.
    storages.remove('ta5');

    final FirebaseApp second = await create('ta5');
    expect(await userSentFor(second), 'none');
    await signIn(second, 'ta5-u2');
    expect(await userSentFor(second), uidOf('ta5-u2'));
    await expectLater(
      held.getAccessToken(forceRefresh: false),
      throwsA(isA<FirebaseUserAuthDisposedError>()),
      reason: 'the provider of the first app answers for the second',
    );
  });

  test('TA5 the same with FirebaseAuth never used by the first app', () async {
    final FirebaseApp first = await create('ta5-unused');
    expect(await userSentFor(first), 'none');
    await first.delete();

    final FirebaseApp second = await create('ta5-unused');
    expect(await userSentFor(second), 'none');
    await signIn(second, 'ta5b-u2');
    expect(await userSentFor(second), uidOf('ta5b-u2'));
  });

  test('TA6 two apps: each sends its own user, and a sign-out of one leaves '
      'the other', () async {
    final FirebaseApp one = await create('ta6-one');
    final FirebaseApp two = await create('ta6-two');
    await signIn(one, 'ta6-u1');
    await signIn(two, 'ta6-u2');
    expect(await userSentFor(one), uidOf('ta6-u1'));
    expect(await userSentFor(two), uidOf('ta6-u2'));

    await FirebaseAuth.instanceFor(app: two).signOut();
    expect(await userSentFor(one), uidOf('ta6-u1'));
    expect(await userSentFor(two), 'none');
  });

  test('TA7 shareUserWithAdapters false for the app: no user is sent while '
      'one is signed in', () async {
    final FirebaseApp app = await create('opt-out-ta7');
    await signIn(app, 'ta7-u1');
    expect(FirebaseAuth.instanceFor(app: app).currentUser, isNotNull);

    expect(await userSentFor(app), 'none');
    final dart_app.FirebaseApp dartApp = dartAppOf(app);
    expect(dartApp.authProvider, same(dartApp), reason: 'an empty slot');
  });

  test('TA7 a tokenProviderFor that returns null throws', () async {
    final FirebaseApp app = await create('ta7-null');
    expect(
      () => dartAppFor(app, tokenProviderFor: (FirebaseApp app) => null),
      throwsStateError,
    );
  });

  test('TA7 an explicit tokenProviderFor that meets the default user of '
      'another package throws', () async {
    final FirebaseApp app = await create('ta7-explicit-second');
    await signIn(app, 'ta7b-u1');
    expect(await userSentFor(app), uidOf('ta7b-u1'));

    // As another platform package of the app, given a provider, would call.
    expect(
      () => dartAppFor(
        app,
        tokenProviderFor: (FirebaseApp app) => FixedToken('fixed-token'),
      ),
      throwsStateError,
    );
    expect(
      dartAppOf(app).authProvider,
      same(FirebaseAuthDart.userAuthFor(app)),
    );
  });

  test('TA7 the other order: the explicit provider of the first package '
      'stays, and the default of the second does not replace it', () async {
    final FirebaseApp app = await create('ta7-explicit-first');
    await signIn(app, 'ta7c-u1');
    final FixedToken fixed = FixedToken('fixed-token');
    final dart_app.FirebaseApp dartApp = dartAppFor(
      app,
      tokenProviderFor: (FirebaseApp app) => fixed,
    );

    expect(dartAppFor(app), same(dartApp));
    expect(dartApp.authProvider, same(fixed));
    expect(dart_app.HostAuth.isDefault(dartApp), isFalse);
    final int before = backend.requests.length;
    await FirebaseStorage.instanceFor(
      app: app,
      bucket: bucket,
    ).ref('a.txt').getMetadata();
    expect(
      backend.requests.sublist(before).single.headers['authorization'],
      'Firebase fixed-token',
    );
  });

  test('TA9 a firebase_app_dart app with the application\'s own provider '
      'keeps it', () async {
    final FixedToken own = FixedToken('own-token');
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'ta9',
    )..authProvider = own;
    final FirebaseApp app = await create('ta9');
    await signIn(app, 'ta9-u1');

    final int before = backend.requests.length;
    await FirebaseStorage.instanceFor(
      app: app,
      bucket: bucket,
    ).ref('a.txt').getMetadata();
    expect(
      backend.requests.sublist(before).single.headers['authorization'],
      'Firebase own-token',
    );
    expect(outside.authProvider, same(own));
    expect(dart_app.HostAuth.isDefault(outside), isFalse);
  });

  test('TA10 a request issued while the stored session is still being read '
      'waits for it, and carries its user', () async {
    final (FirebaseApp app, Completer<void>? gate) = await restarted(
      'ta10',
      'ta10-u1',
      hold: true,
    );
    final int before = backend.requests.length;
    final Future<String> sent = userSentFor(app);
    await pumpEventQueue();
    expect(
      backend.requests,
      hasLength(before),
      reason: 'the request went out before the session was read',
    );

    gate!.complete();
    expect(await sent, uidOf('ta10-u1'));
  });
}
