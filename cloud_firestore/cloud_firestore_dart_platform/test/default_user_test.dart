// Firestore with the default wiring: no tokenProviderFor, and
// FirebaseAuthDart.use registered as the source of the signed-in user (design
// "the signed-in user by default", 2026-12-02, test TA1 for this product and
// TA10b of its review). No server: the host is a closed local port, and the
// tests look at the shared app and at the local view of the documents, which
// Firestore keeps for each user.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_firestore_dart_platform/cloud_firestore_dart_platform.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// The fake Identity Toolkit of the auth platform package.
import '../../../firebase_auth/firebase_auth_dart_platform/test/fake_backend.dart'
    as auth_backend;

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-unit',
);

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
    CloudFirestoreDart.use(useDartCore: true);
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  /// The Firestore of [app], with the cache in memory and a server that
  /// nothing reaches.
  FirebaseFirestore firestoreOf(FirebaseApp app) {
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app)
      ..settings = const Settings(
        persistenceEnabled: false,
        host: '127.0.0.1:9',
        sslEnabled: false,
      );
    addTearDown(() => firestore.terminate().catchError((Object _) {}));
    return firestore;
  }

  /// Whether the local view of the current user has [document], which is
  /// only ever written locally here: a write waiting to be sent.
  Future<bool> inLocalView(
    DocumentReference<Map<String, dynamic>> document,
  ) async {
    try {
      final DocumentSnapshot<Map<String, dynamic>> snapshot = await document
          .get(const GetOptions(source: Source.cache));
      return snapshot.exists;
    } on FirebaseException {
      // Not in the cache.
      return false;
    }
  }

  /// Waits until [inLocalView] of [document] is [expected]; false when it
  /// is not after two seconds.
  Future<bool> localViewBecomes(
    DocumentReference<Map<String, dynamic>> document, {
    required bool expected,
  }) async {
    final Stopwatch waited = Stopwatch()..start();
    while (await inLocalView(document) != expected) {
      if (waited.elapsed > const Duration(seconds: 2)) {
        return false;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return true;
  }

  dart_app.FirebaseApp dartAppOf(FirebaseApp app) =>
      dart_app.Firebase.apps.singleWhere(
        (dart_app.FirebaseApp candidate) => candidate.name == app.name,
      );

  test('TA1 the provider of the shared app is the auth client of the '
      'app', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'ta1',
      options: _options,
    );
    await FirebaseAuth.instanceFor(app: app).createUserWithEmailAndPassword(
      email: 'ta1-u1@example.com',
      password: 'p',
    );
    final FirebaseFirestore firestore = firestoreOf(app);
    // The first operation starts the client.
    await inLocalView(firestore.doc('default-user/ta1'));

    final dart_app.FirebaseApp dartApp = dartAppOf(app);
    expect(dartApp.authProvider, same(FirebaseAuthDart.userAuthFor(app)));
    expect(dart_app.HostAuth.isDefault(dartApp), isTrue);
    expect(accounts.unhandled, isEmpty);
  });

  test('TA10b a write issued while the stored session is still being read '
      'is a write of nobody: the restored user does not have it, and it is '
      'there again after the sign-out', () async {
    final FirebaseApp earlier = await Firebase.initializeApp(
      name: 'ta10b-earlier',
      options: _options,
    );
    await FirebaseAuth.instanceFor(app: earlier).createUserWithEmailAndPassword(
      email: 'ta10b-u1@example.com',
      password: 'p',
    );
    // The session of that sign-in, as an earlier start of the app 'ta10b'
    // would have left it, in a storage that is slow to read.
    final Completer<void> gate = Completer<void>();
    storages['ta10b'] = _Storage()
      ..values['firebase_auth_providers_dart:${_options.apiKey}:ta10b'] =
          storages['ta10b-earlier']!.values[DartFirebaseAuth.storageKeyOf(
            earlier,
          )]!
      ..gate = gate;
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'ta10b',
      options: _options,
    );
    expect(
      storages['ta10b']!.values.keys.single,
      DartFirebaseAuth.storageKeyOf(app),
    );
    final FirebaseFirestore firestore = firestoreOf(app);
    final DocumentReference<Map<String, dynamic>> document = firestore.doc(
      'default-user/ta10b',
    );

    // Never acknowledged: there is no server.
    unawaited(
      document.set(<String, dynamic>{'v': 1}).catchError((Object _) {}),
    );
    expect(
      await localViewBecomes(document, expected: true),
      isTrue,
      reason: 'the control: the write is in the local view of nobody',
    );

    gate.complete();
    final FirebaseAuth auth = FirebaseAuth.instanceFor(app: app);
    await auth
        .authStateChanges()
        .firstWhere((User? user) => user != null)
        .timeout(const Duration(seconds: 5));
    expect(auth.currentUser!.uid, 'uid-of-ta10b-u1@example.com');
    expect(
      await localViewBecomes(document, expected: false),
      isTrue,
      reason: 'the write issued before the restore became one of the user',
    );

    await auth.signOut();
    expect(
      await localViewBecomes(document, expected: true),
      isTrue,
      reason: 'the write is no longer in the queue of nobody',
    );
  });
}
