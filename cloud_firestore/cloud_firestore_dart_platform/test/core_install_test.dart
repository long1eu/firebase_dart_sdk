// The rule by which every FlutterFire adapter of this repository installs its
// pure-Dart firebase_core: only in place of the default (method channel)
// implementation, also with useDartCore: true, so that in one app the first
// adapter's core is kept with its apps and every adapter sees the same apps.

import 'package:cloud_firestore_dart_platform/cloud_firestore_dart_platform.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show FirebasePlatform, MethodChannelFirebase;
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
    CloudFirestoreDart.use();
    final FirebasePlatform core = FirebasePlatform.instance;
    expect(core, isA<DartFirebaseCore>());

    CloudFirestoreDart.use(useDartCore: true);
    expect(FirebasePlatform.instance, same(core), reason: 'kept, with apps');
  });

  test('elsewhere only with true; never with false', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    CloudFirestoreDart.use();
    expect(FirebasePlatform.instance, isA<MethodChannelFirebase>());

    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    CloudFirestoreDart.use(useDartCore: false);
    expect(FirebasePlatform.instance, isA<MethodChannelFirebase>());

    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    CloudFirestoreDart.use(useDartCore: true);
    expect(FirebasePlatform.instance, isA<DartFirebaseCore>());
  });

  test('a core another package installed is kept, also with true', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final FirebasePlatform other = _OtherCore();
    FirebasePlatform.instance = other;

    CloudFirestoreDart.use();
    expect(FirebasePlatform.instance, same(other));
    CloudFirestoreDart.use(useDartCore: true);
    expect(FirebasePlatform.instance, same(other));
  });

  group('with the Auth adapter in the same app', () {
    test('Firestore first: Auth keeps its core and sees its apps', () async {
      CloudFirestoreDart.use(useDartCore: true);
      final FirebasePlatform core = FirebasePlatform.instance;
      expect(core, isA<DartFirebaseCore>());
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'firestore-first',
        options: _options,
      );

      FirebaseAuthDart.use(useDartCore: true);
      expect(FirebasePlatform.instance, same(core));
      expect(FirebasePlatform.instance.app(app.name).options, _options);
    });

    test('Auth first: Firestore keeps its core and sees its apps', () async {
      FirebaseAuthDart.use(useDartCore: true);
      final FirebasePlatform core = FirebasePlatform.instance;
      expect(core, isNot(isA<MethodChannelFirebase>()));
      expect(core, isNot(isA<DartFirebaseCore>()), reason: 'the core of Auth');
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'auth-first',
        options: _options,
      );

      CloudFirestoreDart.use(useDartCore: true);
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
