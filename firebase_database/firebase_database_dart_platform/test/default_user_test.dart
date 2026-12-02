// Realtime Database with the default wiring: no tokenProviderFor, and
// FirebaseAuthDart.use registered as the source of the signed-in user. The
// connection authenticates as the user of its app (design "the signed-in
// user by default", 2026-12-02, tests TA1 and TA10 for this product, and the
// two throws of TA7, which here meet the TokenOnChangeProvider this copy of
// dartAppFor puts around the provider; the other cases run against Storage,
// whose copy is the same code). A fake server and a fake Identity Toolkit.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_database_dart/testing.dart';
import 'package:firebase_database_dart_platform/firebase_database_dart_platform.dart';
import 'package:firebase_database_dart_platform/src/app.dart'
    show TokenOnChangeProvider, dartAppFor;
import 'package:firebase_database_dart_platform/src/firebase_database.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// The fake Identity Toolkit of the auth platform package.
import '../../../firebase_auth/firebase_auth_dart_platform/test/fake_backend.dart'
    as auth_backend;

import 'harness.dart' show FixedToken, options, reconnectDelay, server, settle;

/// A session storage in memory, whose reads wait while [gate] is set, as the
/// keychain of a device takes its time.
class _Storage implements AuthStorage {
  final Map<String, String> values = <String, String>{};

  Completer<void>? gate;

  @override
  Future<String?> read(String key) async {
    await gate?.future;
    return values[key];
  }

  @override
  void write(String key, String? value) {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

/// The `sub` claim of the ID token [token], or `none` for null.
String _userOf(String? token) {
  if (token == null) {
    return 'none';
  }
  final Object? claims = jsonDecode(
    utf8.decode(base64Url.decode(base64Url.normalize(token.split('.')[1]))),
  );
  return (claims! as Map<String, Object?>)['sub']! as String;
}

void main() {
  final auth_backend.FakeBackend accounts = auth_backend.FakeBackend();
  final Map<String, _Storage> storages = <String, _Storage>{};

  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FirebaseAuthDart.use(
      httpClient: accounts.client,
      useDartCore: true,
      storageFor: (FirebaseApp app) =>
          storages.putIfAbsent(app.name, _Storage.new),
    );
    // No tokenProviderFor: the default.
    FirebaseDatabaseDart.use(useDartCore: true);
    DartFirebaseDatabase.clientFactory =
        (dart_app.FirebaseApp app, DatabaseClientSettings settings) =>
            databaseWithFakeServer(
              app,
              server,
              persistence: settings.persistence,
              logger: settings.logger,
              reconnectDelay: reconnectDelay,
            );
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
    DartFirebaseDatabase.clientFactory = createClient;
  });

  setUp(() {
    server = FakeDatabaseServer();
  });

  Future<FirebaseApp> create(String name) =>
      Firebase.initializeApp(name: name, options: options);

  /// The users the connection authenticated as, in order.
  List<String> users() => server.receivedAuthTokens.map(_userOf).toList();

  test('TA1 the connection authenticates as the signed-in user, and the '
      'provider of the shared app wraps the auth client of the app', () async {
    final FirebaseApp app = await create('ta1');
    await FirebaseAuth.instanceFor(app: app).createUserWithEmailAndPassword(
      email: 'ta1-u1@example.com',
      password: 'p',
    );

    await FirebaseDatabase.instanceFor(app: app).goOnline();
    await settle();

    expect(users(), <String>['uid-of-ta1-u1@example.com']);
    final dart_app.FirebaseApp dartApp = FirebaseDatabaseDart.clientFor(
      app,
    ).app;
    expect(
      (dartApp.authProvider as TokenOnChangeProvider).provider,
      same(FirebaseAuthDart.userAuthFor(app)),
    );
    expect(dart_app.HostAuth.isDefault(dartApp), isTrue);
    expect(accounts.unhandled, isEmpty);
  });

  test('TA7 a tokenProviderFor that returns null throws, and leaves no '
      'firebase_app_dart app behind', () async {
    final FirebaseApp app = await create('ta7-null');
    expect(
      () => dartAppFor(app, tokenProviderFor: (FirebaseApp app) => null),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          contains('tokenProviderFor returned null'),
        ),
      ),
    );
    expect(
      dart_app.Firebase.apps.where(
        (dart_app.FirebaseApp candidate) => candidate.name == app.name,
      ),
      isEmpty,
    );
  });

  test('TA7 an explicit tokenProviderFor that meets the default user of '
      'this package throws, and the default user stays', () async {
    final FirebaseApp app = await create('ta7-explicit-second');
    await FirebaseAuth.instanceFor(app: app).createUserWithEmailAndPassword(
      email: 'ta7-u1@example.com',
      password: 'p',
    );
    await FirebaseDatabase.instanceFor(app: app).goOnline();
    await settle();
    expect(users(), <String>['uid-of-ta7-u1@example.com']);
    final dart_app.FirebaseApp dartApp = FirebaseDatabaseDart.clientFor(
      app,
    ).app;
    final dart_app.AuthTokenProvider installed = dartApp.authProvider;
    // The mark is on the wrapper, which is what the slot holds.
    expect(installed, isA<TokenOnChangeProvider>());

    // As another platform package of the app, given a provider, would call.
    expect(
      () => dartAppFor(
        app,
        tokenProviderFor: (FirebaseApp app) => FixedToken('fixed-token'),
      ),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          contains('already uses the signed-in user'),
        ),
      ),
    );
    expect(dartApp.authProvider, same(installed));
    expect(dart_app.HostAuth.isDefault(dartApp), isTrue);
  });

  test('the control of TA10: an app without a session authenticates as '
      'nobody', () async {
    final FirebaseApp app = await create('ta10-control');
    await FirebaseDatabase.instanceFor(app: app).goOnline();
    await settle();
    expect(users(), <String>['none']);
  });

  test('TA10 a write issued while the stored session is still being read: '
      'the connection waits for it, and authenticates as its user', () async {
    final FirebaseApp earlier = await create('ta10-earlier');
    await FirebaseAuth.instanceFor(app: earlier).createUserWithEmailAndPassword(
      email: 'ta10-u1@example.com',
      password: 'p',
    );
    final Completer<void> gate = Completer<void>();
    // The session of that sign-in, as an earlier start of the app 'ta10'
    // would have left it.
    final String session = storages['ta10-earlier']!
        .values[DartFirebaseAuth.storageKeyOf(earlier)]!;
    storages['ta10'] = _Storage()
      ..values['firebase_auth_providers_dart:${options.apiKey}:ta10'] = session
      ..gate = gate;
    final FirebaseApp app = await create('ta10');
    expect(
      storages['ta10']!.values.keys.single,
      DartFirebaseAuth.storageKeyOf(app),
    );

    final Future<void> written = FirebaseDatabase.instanceFor(
      app: app,
    ).ref('a').set(1);
    await settle();
    expect(
      users(),
      isEmpty,
      reason: 'authenticated before the session was read',
    );
    expect(server.requests, isEmpty, reason: 'sent before it authenticated');

    gate.complete();
    await settle();
    expect(users(), isNotEmpty);
    expect(users(), everyElement('uid-of-ta10-u1@example.com'));
    // The write went out on that connection; the fake server answers a write
    // only when told to.
    expect(server.requests, <String>['p /a']);
    server.ackLastWrite();
    await written;
  });
}
