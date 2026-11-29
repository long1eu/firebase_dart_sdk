// The check that closes a provider on the web, against firebase_core and firebase_auth themselves: a FirebaseAuth
// is the one of its app until the app is deleted, also when an app of the same name is created again.

import 'package:cloud_firestore_dart_flutterfire/src/auth_token_provider.dart'
    show authIsOfItsApp;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
// A dependency of firebase_core, for its test setup.
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'key',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-unit',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  // The mocks of firebase_core have no native side for FirebaseApp.delete(): it succeeds.
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler(
        'dev.flutter.pigeon.firebase_core_platform_interface.FirebaseAppHostApi.delete',
        (ByteData? message) async =>
            const StandardMessageCodec().encodeMessage(<Object?>[null]),
      );

  test('true for the FirebaseAuth of a live app, asked any number of '
      'times', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'live',
      options: _options,
    );
    final FirebaseAuth auth = FirebaseAuth.instanceFor(app: app);
    expect(authIsOfItsApp(auth), isTrue);
    expect(authIsOfItsApp(auth), isTrue);
    expect(identical(FirebaseAuth.instanceFor(app: app), auth), isTrue);
  });

  test('false once the app is deleted, and still false when an app of the '
      'same name exists again', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'again',
      options: _options,
    );
    final FirebaseAuth old = FirebaseAuth.instanceFor(app: app);
    expect(authIsOfItsApp(old), isTrue);

    await app.delete();
    expect(
      Firebase.apps.any((FirebaseApp app) => app.name == 'again'),
      isFalse,
    );
    expect(authIsOfItsApp(old), isFalse);

    final FirebaseApp next = await Firebase.initializeApp(
      name: 'again',
      options: _options,
    );
    // The name exists again: only the identity tells.
    expect(Firebase.apps.any((FirebaseApp app) => app.name == 'again'), isTrue);
    expect(authIsOfItsApp(old), isFalse);
    // And the check did not make the old object the one of the new app.
    final FirebaseAuth current = FirebaseAuth.instanceFor(app: next);
    expect(identical(current, old), isFalse);
    expect(authIsOfItsApp(current), isTrue);
    expect(authIsOfItsApp(old), isFalse);
  });
}
