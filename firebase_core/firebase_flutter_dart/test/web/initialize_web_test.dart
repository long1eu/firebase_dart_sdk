// The package in a browser: that it compiles there at all (firebase_database_dart_sqlite needs
// dart:ffi), and what initialize sets up. No server is reached.
@TestOn('browser')
library;

import 'package:firebase_flutter_dart/database.dart';
import 'package:firebase_flutter_dart/firebase_flutter_dart.dart';
import 'package:firebase_flutter_dart/firestore.dart';
import 'package:firebase_flutter_dart/src/auth_setup.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the session is kept in the storage of the browser', () async {
    expect(await authStorage(), isA<BestWebAuthStorage>());
  });

  test('initialize, firestore and database work in a browser', () async {
    final List<String> pluginCalls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (MethodCall call) async {
            pluginCalls.add(call.method);
            return null;
          },
        );

    final FirebaseFlutter firebase = await FirebaseFlutter.initialize(
      const FirebaseOptions(
        apiKey: 'key',
        appId: '1:1:web:1',
        projectId: 'demo-web',
      ),
      authEmulatorHost: '127.0.0.1:9',
    );
    expect(firebase.cacheDirectory, isNull);
    expect(firebase.auth.currentUser, isNull);
    expect(pluginCalls, isEmpty);

    final FirebaseFirestore firestore = firebase.firestore(
      settings: Settings().withEmulator('127.0.0.1', 9),
    );
    expect(firestore.app, same(firebase.app));
    final FirebaseDatabase database = firebase.database(
      emulatorHost: '127.0.0.1',
      emulatorPort: 9,
    );
    expect(database.app, same(firebase.app));

    await firebase.close();
    await firebase.app.delete();
  });
}
