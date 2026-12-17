// #485, case B12 of the design note of 2026-12-17: Firestore with the default
// wiring and the official firebase_auth as the source of the user
// (`FlutterFireBridge.useAuthForAdapters()`), on a firebase_core that gives
// no identity of its apps. The provider of the bridge is not made there, and
// "no provider" must not become "requests without a user": the first use of
// Firestore throws, and no firebase_app_dart app is left behind.
//
// Real firebase_core, firebase_auth, cloud_firestore, the bridge and this
// package. The fakes are at the platform edge: the core, and a firebase_auth
// platform that keeps its user by app name, as the native plugins do.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart';
import 'package:cloud_firestore_dart_platform/cloud_firestore_dart_platform.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart'
    show FirebaseAuthPlatform;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

// The firebase_auth platform of the tests of the bridge.
import '../../cloud_firestore_dart_flutterfire/test/support/named_auth.dart';
import 'window_core.dart';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-unit',
);

/// A core whose `app(name)` returns a new object at each call.
class _NoIdentityCore extends WindowCore {
  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) =>
      _Wrapper(super.app(name));
}

class _Wrapper extends FirebaseAppPlatform {
  _Wrapper(this._inner) : super(_inner.name, _inner.options);

  final FirebaseAppPlatform _inner;

  @override
  Future<void> delete() => _inner.delete();
}

void _useCore(FirebasePlatform core) {
  FirebasePlatform.instance = core;
  Firebase.delegatePackingProperty = core;
}

List<dart_app.FirebaseApp> _dartAppsOf(String name) => <dart_app.FirebaseApp>[
  for (final dart_app.FirebaseApp app in dart_app.Firebase.apps)
    if (app.name == name) app,
];

/// The first use of the Firestore of [app]: the instance, and a read of the
/// cache, which starts the client. Returns what it threw, or null.
Future<Object?> _firstUse(FirebaseApp app) async {
  try {
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app)
      ..settings = const Settings(
        persistenceEnabled: false,
        host: '127.0.0.1:9',
        sslEnabled: false,
      );
    addTearDown(() => firestore.terminate().catchError((Object _) {}));
    await firestore
        .doc('default-user/b12')
        .get(const GetOptions(source: Source.cache));
    return null;
  } on FirebaseException catch (error) {
    // The document is not in the cache: the client started.
    return error.plugin == 'cloud_firestore' && error.code == 'unavailable'
        ? null
        : error;
  } on Object catch (error) {
    return error;
  }
}

void main() {
  setUpAll(() {
    FirebaseAuthPlatform.instance = NamedAuth();
    // The official firebase_auth is the source of the user; no
    // tokenProviderFor: the default.
    FlutterFireBridge.useAuthForAdapters();
    CloudFirestoreDart.use(useDartCore: false);
  });

  test('B12 a core without identity: the first use of Firestore throws '
      'unsupported-core, nothing was asked of the FirebaseAuth, and no '
      'firebase_app_dart app of the name is left', () async {
    _useCore(_NoIdentityCore());
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'b12',
      options: _options,
    );
    FirebaseAuth.instanceFor(app: app);
    NamedAuth.signIn('b12', 'u1');
    final int askedBefore = NamedAuth.asked;

    final Object? first = await _firstUse(app);
    await Future<void>.delayed(Duration.zero);
    for (final dart_app.FirebaseApp dartApp in _dartAppsOf('b12')) {
      expect(
        dartApp.authProvider.uid,
        isNot('u1'),
        reason: 'a firebase_app_dart app serves the user without identity',
      );
    }
    final Matcher refusal = isA<FirebaseException>()
        .having((FirebaseException e) => e.code, 'code', 'unsupported-core')
        .having(
          (FirebaseException e) => e.plugin,
          'plugin',
          'cloud_firestore_dart_flutterfire',
        );
    expect(first, refusal);
    expect(_dartAppsOf('b12'), isEmpty);
    expect(NamedAuth.asked, askedBefore);

    // Again: the refusal is not a state that a second call gets past.
    expect(await _firstUse(app), refusal);
    await Future<void>.delayed(Duration.zero);
    expect(_dartAppsOf('b12'), isEmpty);
  });

  // #485: firebase_app_dart keeps a name without surrounding white space, so
  // " x" would run on the firebase_app_dart app of "x", whose provider is the
  // one of the FirebaseAuth of "x".
  test('names that differ only in white space: the Firestore of " x" does '
      'not start as the user of "x"; neither app is served while both '
      'exist', () async {
    _useCore(WindowCore());
    final FirebaseApp x = await Firebase.initializeApp(
      name: 'b12-twin',
      options: _options,
    );
    FirebaseAuth.instanceFor(app: x);
    NamedAuth.signIn('b12-twin', 'user-of-x');
    expect(await _firstUse(x), isNull);
    final dart_app.FirebaseApp dartApp = _dartAppsOf('b12-twin').single;
    await Future<void>.delayed(Duration.zero);
    expect(dartApp.authProvider.uid, 'user-of-x');

    final FirebaseApp spaced = await Firebase.initializeApp(
      name: ' b12-twin',
      options: _options,
    );
    FirebaseAuth.instanceFor(app: spaced);
    NamedAuth.signIn(' b12-twin', 'user-of-spaced');
    final int askedBefore = NamedAuth.asked;
    final Object? first = await _firstUse(spaced);
    expect(
      first,
      isA<StateError>().having(
        (StateError e) => e.message,
        'message',
        allOf(contains('"b12-twin"'), contains('" b12-twin"')),
      ),
    );
    expect(NamedAuth.asked, askedBefore, reason: 'no provider for " x"');
    expect(_dartAppsOf('b12-twin').single, same(dartApp));
    expect(dartApp.authProvider.uid, 'user-of-x');
  });

  test('control: on a core with identity the default user is the user of '
      'the FirebaseAuth of the app', () async {
    _useCore(WindowCore());
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'b12-control',
      options: _options,
    );
    FirebaseAuth.instanceFor(app: app);
    NamedAuth.signIn('b12-control', 'u1');
    expect(await _firstUse(app), isNull);
    final dart_app.FirebaseApp dartApp = _dartAppsOf('b12-control').single;
    await Future<void>.delayed(Duration.zero);
    expect(dartApp.authProvider.uid, 'u1');
    expect(dart_app.HostAuth.isDefault(dartApp), isTrue);
  });
}
