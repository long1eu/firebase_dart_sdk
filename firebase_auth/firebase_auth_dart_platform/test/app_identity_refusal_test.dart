// #346, the rest of it: every auth instance has an identity of its app, or it
// is not made (tests N1 to N4 of the review of the design note of
// 2026-12-17). On the VM, with firebase_auth 7.x over a fake backend, on:
//
//   K5  UnstableCore: `app()` returns a new object at each call and there is
//       no JavaScript app, so no identity can be taken. Refused.
//   FaultyCore: a core with stable apps whose `app()` can be made to throw,
//       always or once.
//
// And two cases of the code review of the fix, on two FaultyCores, one that
// `Firebase` uses and one that is `FirebasePlatform.instance`: the identity
// must be of the app `Firebase.app` returned (F1), and an instance whose own
// lookup still answers is kept when `Firebase.app` throws (F2).
//
// No instance outlives a test here, so `DartFirebaseAuth.anyStarted` says
// exactly whether the test made one.

@TestOn('vm')
library;

import 'package:firebase_app_dart/firebase_app_dart.dart'
    as dart_app
    show HostAuth;
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    as dart_auth
    show FirebaseAuth;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_identity_support.dart';
import 'support/identity_toolkit.dart';
import 'support/unstable_core.dart';

class _App extends FirebaseAppPlatform {
  _App(this._remove, super.name, super.options);

  final void Function(String name) _remove;

  @override
  Future<void> delete() async => _remove(name);
}

/// A core with one object per app, whose `app()` can be made to throw.
class FaultyCore extends FirebasePlatform {
  final Map<String, _App> _apps = <String, _App>{};

  /// While set, every `app()` throws it.
  Object? failApp;

  int? _failAt;
  int _calls = 0;

  /// The [call]-th `app()` from now (1 is the next) throws a [StateError],
  /// once.
  void failOnceAt(int call) {
    _calls = 0;
    _failAt = call;
  }

  @override
  List<FirebaseAppPlatform> get apps => _apps.values.toList();

  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async {
    final String appName = name ?? defaultFirebaseAppName;
    return _apps[appName] ??= _App(_apps.remove, appName, options!);
  }

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) {
    final Object? fail = failApp;
    if (fail != null) {
      Error.throwWithStackTrace(fail, StackTrace.current);
    }
    if (_failAt != null && ++_calls == _failAt) {
      _failAt = null;
      throw StateError('app() failed once');
    }
    return _apps[name] ?? (throw noAppExists(name));
  }
}

class _ChangingApp extends FirebaseAppPlatform {
  _ChangingApp(super.name, super.options);

  FirebaseOptions? now;
  bool live = true;

  @override
  FirebaseOptions get options => now ?? super.options;

  @override
  Future<void> delete() async => live = false;
}

/// A core that keeps one app object per name for good and changes its
/// options when the next app of the name is made: its apps cannot be told
/// apart by the object.
class ChangingCore extends FirebasePlatform {
  final Map<String, _ChangingApp> _apps = <String, _ChangingApp>{};

  @override
  List<FirebaseAppPlatform> get apps =>
      _apps.values.where((_ChangingApp app) => app.live).toList();

  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async {
    final String appName = name ?? defaultFirebaseAppName;
    return (_apps[appName] ??= _ChangingApp(appName, options!))
      ..now = options
      ..live = true;
  }

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) {
    final _ChangingApp? app = _apps[name];
    return app != null && app.live ? app : (throw noAppExists(name));
  }
}

/// Makes the app of [name]. After the test the app is deleted and the
/// instance the test made for it, if any, is retired, so that it is out of
/// `anyStarted`.
Future<FirebaseApp> _make(String name, [FirebaseOptions options = k1]) async {
  final FirebaseApp app = await make(name, options);
  addTearDown(() async {
    try {
      await Firebase.app(name).delete();
    } on Object {
      // Deleted by the test, or the core throws.
    }
    try {
      DartFirebaseAuth.forApp(app);
    } on Object {
      // The call retired what there was.
    }
  });
  return app;
}

/// Expects that nothing was made for [name]: no instance, no storage and no
/// providers asked for, no request sent.
void _expectNothingMade(String name, int requestsBefore) {
  expect(DartFirebaseAuth.anyStarted, isFalse);
  expect(storageForCalls.where((String c) => c.startsWith('$name:')), isEmpty);
  expect(
    oauthProvidersForCalls.where((String c) => c.startsWith('$name:')),
    isEmpty,
  );
  expect(backend.requests, requestsBefore);
}

void main() {
  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    useAdapter();
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  setUp(() {
    expect(
      DartFirebaseAuth.anyStarted,
      isFalse,
      reason: 'no instance is left from an earlier test',
    );
  });

  group('N1 [K5 UnstableCore] a core that gives no identity of its apps is '
      'refused', () {
    final Map<String, Future<Object?> Function(FirebaseApp app)> entries =
        <String, Future<Object?> Function(FirebaseApp app)>{
          'userAuthFor': (FirebaseApp app) async =>
              FirebaseAuthDart.userAuthFor(app),
          'FirebaseAuth.currentUser': (FirebaseApp app) async =>
              fa(app).currentUser,
          'validatePassword': (FirebaseApp app) =>
              FirebaseAuthDart.validatePassword(app, 'password'),
          'HostAuth.resolve': (FirebaseApp app) async =>
              dart_app.HostAuth.resolve(app),
          'DartFirebaseAuth.forApp': (FirebaseApp app) async =>
              DartFirebaseAuth.forApp(app),
        };
    for (final MapEntry<String, Future<Object?> Function(FirebaseApp app)> entry
        in entries.entries) {
      test('${entry.key} throws unsupported-core and makes nothing, at each '
          'call', () async {
        useCore(UnstableCore());
        final String name = fresh('n1');
        final FirebaseApp app = await _make(name);
        final int requests = backend.requests;

        await expectLater(() => entry.value(app), throwsUnsupportedCore);
        _expectNothingMade(name, requests);
        // Nothing was cached: the answer is the same.
        await expectLater(() => entry.value(app), throwsUnsupportedCore);
        await pump();
        _expectNothingMade(name, requests);
      });
    }

    test('the message names the app and says why, and is not no-app', () async {
      useCore(UnstableCore());
      final String name = fresh('n1m');
      final FirebaseApp app = await _make(name);
      Object? thrown;
      try {
        FirebaseAuthDart.userAuthFor(app);
      } on Object catch (error) {
        thrown = error;
      }
      expect(thrown, isUnsupportedCore);
      final FirebaseException error = thrown! as FirebaseException;
      expect(error.plugin, 'firebase_auth');
      expect(error.message, contains("'$name'"));
      expect(error.message, contains('refuses'));
    });

    test('three apps of one name, with and without a use in the delete '
        'window: no client for any of them', () async {
      useCore(UnstableCore());
      final String name = fresh('n1w');
      final int requests = backend.requests;
      final FirebaseApp a1 = await _make(name);
      expect(() => FirebaseAuthDart.userAuthFor(a1), throwsUnsupportedCore);
      final EndWindow end = await disposeWindow(a1);
      expect(() => FirebaseAuthDart.userAuthFor(a1), throwsUnsupportedCore);
      expect(() => fa(a1).currentUser, throwsUnsupportedCore);
      await end();
      // The app is gone: the usual answer.
      expect(() => FirebaseAuthDart.userAuthFor(a1), throwsNoApp);

      final FirebaseApp a2 = await _make(name, k2);
      expect(() => FirebaseAuthDart.userAuthFor(a2), throwsUnsupportedCore);
      expect(() => fa(a2).currentUser, throwsUnsupportedCore);
      await a2.delete();
      final FirebaseApp a3 = await _make(name);
      expect(() => FirebaseAuthDart.userAuthFor(a3), throwsUnsupportedCore);
      expect(() => fa(a3).currentUser, throwsUnsupportedCore);
      _expectNothingMade(name, requests);
    });
  });

  group('N2 [FaultyCore] Firebase.app throws something other than no-app, no '
      'instance yet', () {
    final Map<String, Object> errors = <String, Object>{
      'a StateError': StateError('the core is broken'),
      'a FirebaseException with another code': FirebaseException(
        plugin: 'core',
        code: 'unknown',
      ),
    };
    for (final MapEntry<String, Object> entry in errors.entries) {
      test('${entry.key}: forApp rethrows it and makes nothing', () async {
        final FaultyCore core = FaultyCore();
        useCore(core);
        final String name = fresh('n2');
        final FirebaseApp app = await _make(name);
        final int requests = backend.requests;
        core.failApp = entry.value;

        for (int call = 0; call < 2; call++) {
          expect(
            () => FirebaseAuthDart.userAuthFor(app),
            throwsA(same(entry.value)),
          );
          expect(() => fa(app).currentUser, throwsA(same(entry.value)));
          expect(
            () => DartFirebaseAuth.forApp(app),
            throwsA(same(entry.value)),
          );
          _expectNothingMade(name, requests);
        }

        // Control: the core answers again, and the app gets its client.
        core.failApp = null;
        final dart_auth.FirebaseAuth raw = FirebaseAuthDart.userAuthFor(app);
        await signInRaw(raw, 'u1');
        expect(raw.uid, uidFor('u1'));
        expect(storageForCalls, contains('$name:k1'));
      });
    }
  });

  group('N3 [FaultyCore] Firebase.app starts to throw under a live '
      'instance', () {
    test('forApp rethrows, the held client is retired, and nothing is made '
        'in its place', () async {
      final FaultyCore core = FaultyCore();
      useCore(core);
      final String name = fresh('n3');
      final FirebaseApp app = await _make(name);
      final dart_auth.FirebaseAuth raw = FirebaseAuthDart.userAuthFor(app);
      await signInRaw(raw, 'u1');
      expect(raw.uid, uidFor('u1'));
      expect(identical(FirebaseAuthDart.userAuthFor(app), raw), isTrue);
      final int made = storageForCalls.length;

      final StateError broken = StateError('the core is broken');
      core.failApp = broken;
      expect(() => FirebaseAuthDart.userAuthFor(app), throwsA(same(broken)));
      expect(DartFirebaseAuth.anyStarted, isFalse, reason: 'retired');
      expect(storageForCalls, hasLength(made), reason: 'nothing made');
      await expectRetired(raw);
      expect(() => FirebaseAuthDart.userAuthFor(app), throwsA(same(broken)));
      expect(storageForCalls, hasLength(made));

      // The core answers again: a new client, signed out.
      core.failApp = null;
      final dart_auth.FirebaseAuth next = FirebaseAuthDart.userAuthFor(app);
      expect(identical(next, raw), isFalse);
      expect(next.uid, isNull);
      await expectRetired(raw);
      expect(backend.unhandled, isEmpty);
    });

    test('the read of the held client comes first: it is retired by that '
        'read', () async {
      final FaultyCore core = FaultyCore();
      useCore(core);
      final String name = fresh('n3r');
      final FirebaseApp app = await _make(name);
      final dart_auth.FirebaseAuth raw = FirebaseAuthDart.userAuthFor(app);
      await signInRaw(raw, 'u1');
      core.failApp = StateError('the core is broken');
      await expectRetired(raw);
      expect(DartFirebaseAuth.anyStarted, isFalse);
      core.failApp = null;
    });
  });

  group('F2 [two FaultyCores] Firebase.app throws, the lookup of the '
      'instance still answers', () {
    test('forApp rethrows, the instance is kept with its user, and it is the '
        'instance again once Firebase.app answers', () async {
      final FaultyCore healthy = FaultyCore();
      final FaultyCore broken = FaultyCore()
        ..failApp = StateError('the core of Firebase is broken');
      useCore(healthy);
      addTearDown(() => useCore(healthy));
      final String name = fresh('f2');
      final FirebaseApp app = await _make(name);
      final dart_auth.FirebaseAuth raw = FirebaseAuthDart.userAuthFor(app);
      await signInRaw(raw, 'u1');
      final int made = storageForCalls.length;

      // Firebase asks the broken core; FirebasePlatform.instance, which the
      // identity asks, still has the app.
      Firebase.delegatePackingProperty = broken;
      for (int call = 0; call < 2; call++) {
        expect(
          () => FirebaseAuthDart.userAuthFor(app),
          throwsA(same(broken.failApp)),
        );
        expect(
          () => DartFirebaseAuth.forApp(app),
          throwsA(same(broken.failApp)),
        );
        expect(DartFirebaseAuth.anyStarted, isTrue, reason: 'not retired');
        expect(raw.uid, uidFor('u1'));
        expect(
          subOf((await raw.getAccessToken(forceRefresh: true)).token),
          uidFor('u1'),
        );
      }
      expect(storageForCalls, hasLength(made), reason: 'nothing made');

      Firebase.delegatePackingProperty = healthy;
      expect(identical(FirebaseAuthDart.userAuthFor(app), raw), isTrue);
      expect(raw.uid, uidFor('u1'));
      expect(storageForCalls, hasLength(made));
      expect(backend.unhandled, isEmpty);
    });
  });

  group('F1 [two FaultyCores] FirebasePlatform.instance was replaced after '
      'Firebase used another core, and both have the name', () {
    test('other options: refused, nothing made, for each app of the '
        'name', () async {
      final FaultyCore used = FaultyCore();
      final FaultyCore replaced = FaultyCore();
      useCore(used);
      addTearDown(() => useCore(used));
      final String name = fresh('f1');
      final int requests = backend.requests;
      FirebasePlatform.instance = replaced;
      await replaced.initializeApp(name: name, options: k2);

      // n#1 of Firebase has k1; the app that would be the identity has k2.
      final FirebaseApp a1 = await _make(name);
      expect(a1.options.apiKey, 'k1');
      expect(() => FirebaseAuthDart.userAuthFor(a1), throwsUnsupportedCore);
      expect(() => fa(a1).currentUser, throwsUnsupportedCore);
      _expectNothingMade(name, requests);
      await a1.delete();

      // Control: with the options of the app of Firebase the identity is
      // taken, which is the case that cannot be told apart.
      final FirebaseApp a2 = await _make(name, k2);
      final DartFirebaseAuth instance2 = DartFirebaseAuth.forApp(a2);
      final dart_auth.FirebaseAuth raw2 = FirebaseAuthDart.userAuthFor(a2);
      expect(instance2.client, same(raw2));
      expect(storageForCalls.last, '$name:k2');
      await a2.delete();

      // n#3 has k1 again: not served by the client of n#2, which ends.
      final FirebaseApp a3 = await _make(name);
      final int made = storageForCalls.length;
      expect(() => FirebaseAuthDart.userAuthFor(a3), throwsUnsupportedCore);
      expect(storageForCalls, hasLength(made), reason: 'nothing made');
      expect(DartFirebaseAuth.anyStarted, isFalse);
      await expectRetired(raw2);
      // Retired while the app of its identity lives: no-app, like an
      // instance whose app is gone.
      expect(() => instance2.client, throwsNoApp);
      await replaced.app(name).delete();
    });

    test('the message says which apps differ', () async {
      final FaultyCore used = FaultyCore();
      final FaultyCore replaced = FaultyCore();
      useCore(used);
      addTearDown(() => useCore(used));
      final String name = fresh('f1m');
      FirebasePlatform.instance = replaced;
      await replaced.initializeApp(name: name, options: k2);
      final FirebaseApp a1 = await _make(name);
      Object? thrown;
      try {
        FirebaseAuthDart.userAuthFor(a1);
      } on Object catch (error) {
        thrown = error;
      }
      expect(thrown, isUnsupportedCore);
      expect(
        (thrown! as FirebaseException).message,
        allOf(contains("'$name'"), contains('is not the app Firebase.app')),
      );
    });
  });

  group('G3 [ChangingCore] a core changes the options of the one app object '
      'it keeps for a name', () {
    test('the next app of the name, with other options, is not served by '
        'the instance of the earlier one', () async {
      useCore(ChangingCore());
      final String name = fresh('g3');
      final FirebaseApp a1 = await _make(name);
      final DartFirebaseAuth instance1 = DartFirebaseAuth.forApp(a1);
      final dart_auth.FirebaseAuth raw1 = instance1.client;
      await signInRaw(raw1, 'u1');
      expect(FirebaseAuthDart.userAuthFor(a1), same(raw1));

      // No call between the delete and the next app: the object is the
      // same, so the identity of the instance stays current.
      await a1.delete();
      final FirebaseApp a2 = await _make(name, k2);
      final dart_auth.FirebaseAuth raw2 = FirebaseAuthDart.userAuthFor(a2);
      expect(raw2, isNot(same(raw1)));
      expect(raw2.uid, isNull);
      expect(storageForCalls.last, '$name:k2');
      await expectRetired(raw1);
      expect(() => instance1.client, throwsNoApp);
    });
  });

  group('N4 [FaultyCore] a lookup of the app throws once, while the instance '
      'is being made', () {
    // The calls of `app()` in one forApp, in order: Firebase.app, the check
    // that the core has the app, and the two lookups of the identity.
    final Map<int, Matcher> thrown = <int, Matcher>{
      1: throwsStateError,
      2: throwsNoApp,
      3: throwsUnsupportedCore,
      4: throwsUnsupportedCore,
    };
    for (final MapEntry<int, Matcher> entry in thrown.entries) {
      test('call ${entry.key}: that forApp throws and makes nothing; the '
          'next one makes an instance that ends with its app', () async {
        final FaultyCore core = FaultyCore();
        useCore(core);
        final String name = fresh('n4');
        final FirebaseApp a1 = await _make(name);
        final int requests = backend.requests;

        core.failOnceAt(entry.key);
        expect(() => FirebaseAuthDart.userAuthFor(a1), entry.value);
        _expectNothingMade(name, requests);

        final dart_auth.FirebaseAuth raw = FirebaseAuthDart.userAuthFor(a1);
        await signInRaw(raw, 'u1');
        expect(raw.uid, uidFor('u1'));
        expect(identical(FirebaseAuthDart.userAuthFor(a1), raw), isTrue);
        await a1.delete();

        // n#2, with other options: its own client, built from them.
        final FirebaseApp a2 = await _make(name, k2);
        await expectRetired(raw);
        final dart_auth.FirebaseAuth raw2 = FirebaseAuthDart.userAuthFor(a2);
        expect(identical(raw2, raw), isFalse);
        expect(raw2.uid, isNull);
        expect(storageForCalls.last, '$name:k2');
        await expectRetired(raw);
        expect(backend.unhandled, isEmpty);
      });
    }
  });
}
