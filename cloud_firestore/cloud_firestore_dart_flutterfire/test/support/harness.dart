// Shared by the delete-window tests on the VM and in Chrome: sign-in, the rules a provider is made with, and how
// its answers are read.

import 'dart:async';

import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart';
import 'package:cloud_firestore_dart_flutterfire/src/app_binding.dart';
import 'package:cloud_firestore_dart_flutterfire/src/auth_token_provider.dart'
    show authIsOfItsApp, providerOfPlugin;
import 'package:firebase_app_dart/firebase_app_dart.dart'
    show FirebaseNoSignedInUserException, IdTokenResult;
import 'package:firebase_auth/firebase_auth.dart' hide IdTokenResult;
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart'
    show DartFirebaseAuth;
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage, InMemoryAuthStorage;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';

import 'identity_toolkit.dart';

const FirebaseOptions optionsA = FirebaseOptions(
  apiKey: 'key-a',
  appId: '1:1:web:a',
  messagingSenderId: '1',
  projectId: 'demo-a',
);

const FirebaseOptions optionsB = FirebaseOptions(
  apiKey: 'key-b',
  appId: '1:2:web:b',
  messagingSenderId: '2',
  projectId: 'demo-b',
);

/// The rules a provider is made with: those of the platform the test runs on ([FlutterFireAuthTokenProvider.new]),
/// or those of the web made on the VM (the lookup of the FirebaseAuth, a listen again at the end of the stream).
enum Rules { platform, web }

/// A provider of [auth] under [rules], as the constructor makes it.
FlutterFireAuthTokenProvider providerFor(FirebaseAuth auth, Rules rules) =>
    rules == Rules.platform || kIsWeb
    ? FlutterFireAuthTokenProvider(
        auth,
        userChangeTimeout: const Duration(seconds: 1),
      )
    : providerOfPlugin(
        auth,
        userChangeTimeout: const Duration(seconds: 1),
        web: true,
        isLive: () => authIsOfItsApp(auth),
        binding: AppBinding.of(auth),
      );

/// Lets the events, the requests of the fake backend and the deletes run.
Future<void> pump() => Future<void>.delayed(const Duration(milliseconds: 30));

Future<FirebaseApp> make(String name, [FirebaseOptions options = optionsA]) =>
    Firebase.initializeApp(name: name, options: options);

/// Signs [who] up on [auth]; its uid is `uid-of-$who@e.com`.
Future<void> signIn(FirebaseAuth auth, String who) async {
  await auth.createUserWithEmailAndPassword(
    email: '$who@e.com',
    password: 'password',
  );
  await pump();
}

String uidFor(String who) => uidOf('$who@e.com');

/// What the token of [provider] says: the uid it names, `closed`, `nobody`, `timeout`, or the error.
Future<String> tokenOf(FlutterFireAuthTokenProvider provider) async {
  try {
    final IdTokenResult result = await provider
        .getAccessToken(forceRefresh: false)
        .timeout(const Duration(seconds: 3));
    return subOf(result.token);
  } on FlutterFireAuthProviderClosedError {
    return 'closed';
  } on FirebaseNoSignedInUserException {
    return 'nobody';
  } on TimeoutException {
    return 'timeout';
  } on Object catch (error) {
    return 'threw ${error.runtimeType}';
  }
}

Matcher get _throwsNoApp => throwsA(
  isA<FirebaseException>().having(
    (FirebaseException e) => e.code,
    'code',
    'no-app',
  ),
);

/// Expects [auth] to give no user and to refuse a sign-in, both with `no-app`: [auth] is a FirebaseAuth that
/// firebase_auth kept for the name from an earlier app, and its Auth client serves only the app it was made for
/// (firebase_auth_dart_platform 0.3.0). Nobody can be signed in on it, so no provider can get a user from it.
Future<void> expectNoAuth(FirebaseAuth auth, String who) async {
  expect(() => auth.currentUser, _throwsNoApp);
  await expectLater(
    auth.createUserWithEmailAndPassword(
      email: '$who@e.com',
      password: 'password',
    ),
    _throwsNoApp,
  );
  await pump();
}

/// How many Auth instances the adapter made for each name.
final Map<String, int> _clientsMade = <String, int>{};

/// The `storageFor` of the suites: a new memory storage per instance. The adapter calls it once for each instance
/// it makes, so it counts the Auth clients made for a name, whatever becomes of them later.
AuthStorage countingStorageFor(FirebaseApp app) {
  _clientsMade[app.name] = (_clientsMade[app.name] ?? 0) + 1;
  return InMemoryAuthStorage();
}

/// Expects the adapter to have made [count] Auth clients for [name] so far: one for each app of the name whose
/// FirebaseAuth was used, and none in the window of a delete.
void expectClientsMade(String name, int count, {required String reason}) {
  expect(_clientsMade[name] ?? 0, count, reason: reason);
}

/// Expects [provider] to serve [who]: its uid and the `sub` of its token.
Future<void> expectServes(
  FlutterFireAuthTokenProvider provider,
  String who, {
  String? reason,
}) async {
  expect(provider.isClosed, isFalse, reason: reason);
  expect(provider.uid, uidFor(who), reason: reason);
  expect(await tokenOf(provider), uidFor(who), reason: reason);
}

/// Expects [provider] to be closed: no uid, no token of anybody.
Future<void> expectClosed(
  FlutterFireAuthTokenProvider provider, {
  String? reason,
}) async {
  expect(provider.isClosed, isTrue, reason: reason);
  expect(provider.uid, isNull, reason: reason);
  expect(await tokenOf(provider), anyOf('closed', 'nobody'), reason: reason);
}

/// Whether [auth] is the FirebaseAuth that [app] registered for itself: a FirebaseAuth made for [app] by
/// `FirebaseAuth.instanceFor`, not one kept from an earlier app of the name. Independent of the lookup that the
/// provider uses.
bool isOwnAuthOf(FirebaseApp app, FirebaseAuth auth) =>
    identical(app.getService<FirebaseAuth>(), auth);

/// The Auth instances seen for each name, each with the app object it was seen for.
final Map<String, Map<DartFirebaseAuth, FirebaseApp>> _clientsSeen =
    <String, Map<DartFirebaseAuth, FirebaseApp>>{};

/// Records the Auth instance of [app], an app that is current and whose FirebaseAuth was made, for a later
/// [expectClientOf] of another app of the name.
void noteClientOf(FirebaseApp app) {
  (_clientsSeen[app.name] ??=
          Map<
            DartFirebaseAuth,
            FirebaseApp
          >.identity())[DartFirebaseAuth.forApp(app)] =
      app;
}

/// Expects the pure-Dart Auth client behind [app]'s FirebaseAuth to be made for [app] (its options), not one made
/// for an earlier app of the name and inherited, as a FirebaseAuth asked in the window of n#1 makes it.
///
/// The adapter builds an instance from the app that firebase_core has under the name (`Firebase.app(name)`, a new
/// FirebaseApp object at each call), so the instance's app is equal to [app] (name and options), not the same
/// object. An inherited instance is told apart by being one that was seen for another app object of the name
/// ([noteClientOf] for n#1, this check for the later ones), and by its options where they differ.
///
/// This looks through `DartFirebaseAuth.forApp`, which itself retires an instance of an earlier app and makes a new
/// one, so it does not show a client that was made in the window: [expectClientsMade] does.
void expectClientOf(FirebaseApp app, {required String reason}) {
  final DartFirebaseAuth client = DartFirebaseAuth.forApp(app);
  expect(client.app, app, reason: reason);
  expect(client.app.options.apiKey, app.options.apiKey, reason: reason);
  final FirebaseApp? seenFor = _clientsSeen[app.name]?[client];
  expect(seenFor == null || identical(seenFor, app), isTrue, reason: reason);
  noteClientOf(app);
}
