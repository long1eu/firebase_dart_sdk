// Storage with the real auth client as its token provider
// (FirebaseAuthDart.userAuthFor, the dart_auth.FirebaseAuth behind
// DartFirebaseAuth.forApp), against fake backends, across three apps of one
// name: n#1 is used while its delete runs, a user signs in to n#2, another to
// n#3. Each request carries the ID token of the user of its app (design note
// "wrong user after a delete-window use", 2026-11-29, tests item 6). The core
// is one that knows nothing of firebase_app_dart, with a delete that takes
// its time.

import 'dart:convert';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show InMemoryAuthStorage;
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    as dart_auth
    show FirebaseAuth;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:firebase_storage_dart_platform/firebase_storage_dart_platform.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

// The fake Identity Toolkit of the auth platform package.
import '../../../firebase_auth/firebase_auth_dart_platform/test/fake_backend.dart'
    as auth_backend;

import 'fake_backend.dart';
import 'harness.dart' show bucket, options;
import 'window_core.dart';

/// The `sub` claim of the ID token in the `Authorization` header of
/// [request], or `none` without the header.
String userOf(http.Request request) {
  final String? header = request.headers['authorization'];
  if (header == null) {
    return 'none';
  }
  final String payload = header.split(' ').last.split('.')[1];
  final Object? claims = jsonDecode(
    utf8.decode(base64Url.decode(base64Url.normalize(payload))),
  );
  return (claims! as Map<String, Object?>)['sub']! as String;
}

void main() {
  final WindowCore core = WindowCore();
  final FakeBackend backend = FakeBackend();
  final auth_backend.FakeBackend accounts = auth_backend.FakeBackend();

  // The clients the token factory handed to Storage, in order.
  final List<dart_auth.FirebaseAuth> handed = <dart_auth.FirebaseAuth>[];

  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FirebaseAuthDart.use(
      httpClient: accounts.client,
      useDartCore: false,
      // A storage for each app: n#3 does not restore the user of n#2.
      storageFor: (FirebaseApp app) => InMemoryAuthStorage(),
    );
    FirebaseStorageDart.use(
      httpClient: backend.client,
      useDartCore: false,
      // As the README wires the signed-in user.
      tokenProviderFor: (FirebaseApp app) {
        final dart_auth.FirebaseAuth client = FirebaseAuthDart.userAuthFor(app);
        handed.add(client);
        return client;
      },
    );
    FirebasePlatform.instance = core;
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  setUp(() {
    backend.reset();
    backend.put(bucket, 'a.txt', <int>[1, 2, 3]);
    handed.clear();
  });

  tearDown(() async {
    for (final FirebaseApp app in Firebase.apps.toList()) {
      await app.delete();
    }
    for (final dart_app.FirebaseApp app in dart_app.Firebase.apps.toList()) {
      await app.delete();
    }
  });

  /// The user of the request that reading the metadata of `a.txt` through
  /// [storage] sends, or what the call throws.
  Future<String> userSentBy(FirebaseStorage storage) async {
    final int before = backend.requests.length;
    try {
      await storage.ref('a.txt').getMetadata();
    } on Object catch (e) {
      return 'threw ${e.runtimeType}';
    }
    return backend.requests.sublist(before).map(userOf).join(',');
  }

  test('one Storage instance, first used while the delete of n#1 runs: the '
      'request of n#2 carries the token of the user signed in to n#2, and the '
      'request of n#3 the token of the user signed in to n#3', () async {
    final FirebaseApp first = await Firebase.initializeApp(
      name: 'real-auth',
      options: options,
    );
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: first,
      bucket: bucket,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    // Nobody is signed in: the request goes out without a user.
    final String inWindow = await userSentBy(storage);
    window.release();
    await window.deleting;

    final FirebaseApp second = await Firebase.initializeApp(
      name: 'real-auth',
      options: options,
    );
    await FirebaseAuth.instanceFor(
      app: second,
    ).createUserWithEmailAndPassword(email: 'u2@example.com', password: 'p');
    final String inSecond = await userSentBy(storage);
    await second.delete();

    final FirebaseApp third = await Firebase.initializeApp(
      name: 'real-auth',
      options: options,
    );
    final FirebaseAuth thirdAuth = FirebaseAuth.instanceFor(app: third);
    // Before the sign-in of n#3: the user of n#2 is not sent.
    final String inThirdSignedOut = await userSentBy(storage);
    await thirdAuth.createUserWithEmailAndPassword(
      email: 'u3@example.com',
      password: 'p',
    );
    final String inThird = await userSentBy(storage);

    expect(inWindow, 'none');
    expect(inSecond, 'uid-of-u2@example.com');
    expect(
      <String>[inThirdSignedOut, inThird],
      <String>['none', 'uid-of-u3@example.com'],
      reason: 'the client of n#3 is not the token provider of its requests',
    );
    expect(
      handed.last,
      same(FirebaseAuthDart.userAuthFor(third)),
      reason: 'the token factory was not asked for n#3',
    );
    expect(accounts.unhandled, isEmpty);
  });
}
