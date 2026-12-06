// The rule by which every FlutterFire adapter of this repository installs its
// pure-Dart firebase_core: only in place of the default (method channel)
// implementation, also with useDartCore: true, so that in one app the first
// adapter's core is kept with its apps and every adapter sees the same apps.

import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show FirebasePlatform, MethodChannelFirebase;
import 'package:firebase_database_dart_platform/firebase_database_dart_platform.dart';
import 'package:firebase_database_dart_platform/src/core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() {
    FirebasePlatform.instance = MethodChannelFirebase();
    // firebase_core keeps the implementation it used first.
    Firebase.delegatePackingProperty = null;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  test('on Linux by default the method-channel core is replaced, once', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    installCoreIfNeeded();
    final FirebasePlatform core = FirebasePlatform.instance;
    expect(core, isA<LinuxFirebaseCore>());

    installCoreIfNeeded(force: true);
    expect(FirebasePlatform.instance, same(core), reason: 'kept, with apps');
  });

  test('elsewhere only with true; never with false', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    installCoreIfNeeded();
    expect(FirebasePlatform.instance, isA<MethodChannelFirebase>());

    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    installCoreIfNeeded(force: false);
    expect(FirebasePlatform.instance, isA<MethodChannelFirebase>());

    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    installCoreIfNeeded(force: true);
    expect(FirebasePlatform.instance, isA<LinuxFirebaseCore>());
  });

  test('a core another package installed is kept, also with true', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final FirebasePlatform other = _OtherCore();
    FirebasePlatform.instance = other;

    installCoreIfNeeded();
    expect(FirebasePlatform.instance, same(other));
    installCoreIfNeeded(force: true);
    expect(FirebasePlatform.instance, same(other));
  });

  group('with the Auth adapter in the same app', () {
    test('Database first: Auth keeps its core and sees its apps', () async {
      FirebaseDatabaseDart.use(useDartCore: true);
      final FirebasePlatform core = FirebasePlatform.instance;
      expect(core, isA<LinuxFirebaseCore>());
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'database-first',
        options: _options,
      );

      FirebaseAuthDart.use(useDartCore: true);
      expect(FirebasePlatform.instance, same(core));
      expect(FirebasePlatform.instance.app(app.name).options, _options);
    });

    test('Auth first: Database keeps its core and sees its apps', () async {
      FirebaseAuthDart.use(useDartCore: true);
      final FirebasePlatform core = FirebasePlatform.instance;
      expect(core, isNot(isA<MethodChannelFirebase>()));
      expect(core, isNot(isA<LinuxFirebaseCore>()), reason: 'the core of Auth');
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'auth-first',
        options: _options,
      );

      FirebaseDatabaseDart.use(useDartCore: true);
      expect(FirebasePlatform.instance, same(core));
      expect(FirebasePlatform.instance.app(app.name).options, _options);
    });
  });
}

/// A `firebase_core` implementation of another package.
class _OtherCore extends FirebasePlatform {}

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'api-key',
  appId: '1:1234567890:web:abc',
  messagingSenderId: '1234567890',
  projectId: 'demo-test',
);
