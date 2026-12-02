// What the default-user tests share: the user of a recorded request, a
// session storage whose reads can be held, and the fakes of both backends.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:http/http.dart' as http;

// The fake Identity Toolkit of the auth platform package.
import '../../../firebase_auth/firebase_auth_dart_platform/test/fake_backend.dart'
    as auth_backend;

import 'fake_backend.dart';
import 'harness.dart' show bucket, options;

final FakeBackend backend = FakeBackend();
final auth_backend.FakeBackend accounts = auth_backend.FakeBackend();

/// The session storage of each app name: an app created again under a name
/// reads what the earlier one wrote, as a restart does.
final Map<String, HeldStorage> storages = <String, HeldStorage>{};

AuthStorage storageFor(FirebaseApp app) =>
    storages.putIfAbsent(app.name, HeldStorage.new);

/// A session storage in memory whose reads wait while [gate] is set, as the
/// keychain of a device takes its time.
class HeldStorage implements AuthStorage {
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

/// The uid the fake Identity Toolkit gives the account of [who].
String uidOf(String who) => 'uid-of-$who@example.com';

Future<FirebaseApp> create(String name) =>
    Firebase.initializeApp(name: name, options: options);

/// Signs [who] in to [app] through the official `FirebaseAuth`.
Future<void> signIn(FirebaseApp app, String who) => FirebaseAuth.instanceFor(
  app: app,
).createUserWithEmailAndPassword(email: '$who@example.com', password: 'p');

/// The user of the request that reading the metadata of `a.txt` of [app]
/// sends, or what the call throws.
Future<String> userSentFor(FirebaseApp app) async {
  final int before = backend.requests.length;
  try {
    await FirebaseStorage.instanceFor(
      app: app,
      bucket: bucket,
    ).ref('a.txt').getMetadata();
  } on Object catch (e) {
    return 'threw ${e.runtimeType}';
  }
  return backend.requests.sublist(before).map(userOf).join(',');
}

/// The `firebase_app_dart` app named as [app].
dart_app.FirebaseApp dartAppOf(FirebaseApp app) =>
    dart_app.Firebase.apps.singleWhere(
      (dart_app.FirebaseApp candidate) => candidate.name == app.name,
    );

/// A provider with one token, which is not an ID token.
class FixedToken extends dart_app.AuthTokenProvider {
  FixedToken(this.token);

  final String token;

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.GetTokenResult(token);

  @override
  String? get uid => 'fixed';

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

/// Deletes every app of both kinds, and forgets the sessions.
Future<void> deleteApps() async {
  for (final FirebaseApp app in Firebase.apps.toList()) {
    await app.delete();
  }
  for (final dart_app.FirebaseApp app in dart_app.Firebase.apps.toList()) {
    await app.delete();
  }
  storages.clear();
}
