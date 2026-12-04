// Functions with the default wiring: no tokenProviderFor, and
// FirebaseAuthDart.use registered as the source of the signed-in user. Each
// call carries the ID token of the user of its app, as in the default-user
// tests of the Storage platform package (TA1, TA4 to TA7). Fake backends; the
// core is one that knows nothing of firebase_app_dart.

import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:cloud_functions_dart_platform/cloud_functions_dart_platform.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// The fake Identity Toolkit of the auth platform package.
import '../../../firebase_auth/firebase_auth_dart_platform/test/fake_backend.dart'
    as auth_backend;

import 'fake_server.dart';
import 'harness.dart' show options;
import 'window_core.dart';

final FakeServer server = FakeServer();
final auth_backend.FakeBackend accounts = auth_backend.FakeBackend();

/// A session storage in memory.
class _MemoryStorage implements AuthStorage {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  void write(String key, String? value) {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

final Map<String, _MemoryStorage> _storages = <String, _MemoryStorage>{};

/// The `sub` claim of the ID token of [request], or `none` without one.
String _userOf(Recorded request) {
  final String? token = request.bearer;
  if (token == null) {
    return 'none';
  }
  final Object? claims = jsonDecode(
    utf8.decode(base64Url.decode(base64Url.normalize(token.split('.')[1]))),
  );
  return (claims! as Map<String, Object?>)['sub']! as String;
}

String _uidOf(String who) => 'uid-of-$who@example.com';

Future<FirebaseApp> _create(String name) =>
    Firebase.initializeApp(name: name, options: options);

Future<void> _signIn(FirebaseApp app, String who) => FirebaseAuth.instanceFor(
  app: app,
).createUserWithEmailAndPassword(email: '$who@example.com', password: 'p');

/// The user that a call of `echo` on [app] carries.
Future<String> _userSentFor(FirebaseApp app) async {
  final int before = server.requests.length;
  await FirebaseFunctions.instanceFor(app: app).httpsCallable('echo').call();
  return server.requests.sublist(before).map(_userOf).join(',');
}

dart_app.FirebaseApp _dartAppOf(FirebaseApp app) =>
    dart_app.Firebase.apps.singleWhere(
      (dart_app.FirebaseApp candidate) => candidate.name == app.name,
    );

void main() {
  final WindowCore core = WindowCore();

  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FirebaseAuthDart.use(
      httpClient: accounts.client,
      useDartCore: false,
      storageFor: (FirebaseApp app) =>
          _storages.putIfAbsent(app.name, _MemoryStorage.new),
      // The opt-out, for the apps of the opt-out test.
      shareUserWithAdapters: (FirebaseApp app) =>
          !app.name.startsWith('opt-out'),
    );
    // No tokenProviderFor: the default.
    FirebaseFunctionsDart.use(httpClient: server.client, useDartCore: false);
    FirebasePlatform.instance = core;
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  setUp(server.reset);

  tearDown(() async {
    for (final FirebaseApp app in Firebase.apps.toList()) {
      await app.delete();
    }
    for (final dart_app.FirebaseApp app in dart_app.Firebase.apps.toList()) {
      await app.delete();
    }
    _storages.clear();
  });

  test('TA1 the call carries the signed-in user, and the provider of the '
      'app is the auth client of the app', () async {
    final FirebaseApp app = await _create('ta1');
    expect(await _userSentFor(app), 'none', reason: 'nobody is signed in yet');
    await _signIn(app, 'ta1-u1');

    expect(await _userSentFor(app), _uidOf('ta1-u1'));
    final dart_app.FirebaseApp dartApp = _dartAppOf(app);
    expect(dartApp.authProvider, same(FirebaseAuthDart.userAuthFor(app)));
    expect(dart_app.HostAuth.isDefault(dartApp), isTrue);
  });

  test('TA4 after a sign-out no user is sent, after the next sign-in the new '
      'user', () async {
    final FirebaseApp app = await _create('ta4');
    await _signIn(app, 'ta4-u1');
    expect(await _userSentFor(app), _uidOf('ta4-u1'), reason: 'the control');

    await FirebaseAuth.instanceFor(app: app).signOut();
    expect(await _userSentFor(app), 'none');

    await _signIn(app, 'ta4-u2');
    expect(await _userSentFor(app), _uidOf('ta4-u2'));
  });

  test('TA5 an app deleted and created again: the cached FirebaseFunctions '
      'sends no user until the new app signs in', () async {
    final FirebaseApp first = await _create('ta5');
    await _signIn(first, 'ta5-u1');
    expect(await _userSentFor(first), _uidOf('ta5-u1'), reason: 'the control');
    await first.delete();
    _storages.remove('ta5');

    final FirebaseApp second = await _create('ta5');
    expect(await _userSentFor(second), 'none');
    await _signIn(second, 'ta5-u2');
    expect(await _userSentFor(second), _uidOf('ta5-u2'));
  });

  test('TA6 two apps: each sends its own user', () async {
    final FirebaseApp one = await _create('ta6-one');
    final FirebaseApp two = await _create('ta6-two');
    await _signIn(one, 'ta6-u1');
    await _signIn(two, 'ta6-u2');
    expect(await _userSentFor(one), _uidOf('ta6-u1'));
    expect(await _userSentFor(two), _uidOf('ta6-u2'));
  });

  test('TA7 shareUserWithAdapters false for the app: no user is sent while '
      'one is signed in', () async {
    final FirebaseApp app = await _create('opt-out-ta7');
    await _signIn(app, 'ta7-u1');
    expect(FirebaseAuth.instanceFor(app: app).currentUser, isNotNull);

    expect(await _userSentFor(app), 'none');
    final dart_app.FirebaseApp dartApp = _dartAppOf(app);
    expect(dartApp.authProvider, same(dartApp), reason: 'an empty slot');
  });
}
