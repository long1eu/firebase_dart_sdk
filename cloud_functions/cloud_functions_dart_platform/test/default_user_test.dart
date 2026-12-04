// Functions with the default wiring: no tokenProviderFor, and
// FirebaseAuthDart.use registered as the source of the signed-in user. Each
// call carries the ID token of the user of its app, as in the default-user
// tests of the Storage platform package (TA1, TA4 to TA7). Fake backends; the
// core is one that knows nothing of firebase_app_dart.

import 'package:cloud_functions_dart_platform/cloud_functions_dart_platform.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'default_user_support.dart';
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
    FirebaseFunctionsDart.use(httpClient: backend.client, useDartCore: false);
    FirebasePlatform.instance = core;
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  setUp(backend.reset);

  tearDown(deleteApps);

  test('TA1 the call carries the signed-in user, and the provider of the '
      'app is the auth client of the app', () async {
    final FirebaseApp app = await create('ta1');
    expect(await userSentFor(app), 'none', reason: 'nobody is signed in yet');
    await signIn(app, 'ta1-u1');

    expect(await userSentFor(app), uidOf('ta1-u1'));
    final dart_app.FirebaseApp dartApp = dartAppOf(app);
    expect(dartApp.authProvider, same(FirebaseAuthDart.userAuthFor(app)));
    expect(dart_app.HostAuth.isDefault(dartApp), isTrue);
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

  test('TA5 an app deleted and created again: the cached FirebaseFunctions '
      'sends no user until the new app signs in', () async {
    final FirebaseApp first = await create('ta5');
    await signIn(first, 'ta5-u1');
    expect(await userSentFor(first), uidOf('ta5-u1'), reason: 'the control');
    await first.delete();
    storages.remove('ta5');

    final FirebaseApp second = await create('ta5');
    expect(await userSentFor(second), 'none');
    await signIn(second, 'ta5-u2');
    expect(await userSentFor(second), uidOf('ta5-u2'));
  });

  test('TA6 two apps: each sends its own user', () async {
    final FirebaseApp one = await create('ta6-one');
    final FirebaseApp two = await create('ta6-two');
    await signIn(one, 'ta6-u1');
    await signIn(two, 'ta6-u2');
    expect(await userSentFor(one), uidOf('ta6-u1'));
    expect(await userSentFor(two), uidOf('ta6-u2'));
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
}
