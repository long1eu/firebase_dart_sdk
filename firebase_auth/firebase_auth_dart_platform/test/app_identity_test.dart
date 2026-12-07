// #346: an auth instance serves only the app it was made for (design note A1
// rev2, tests T0 and T5 to T15), on the VM. firebase_auth 7.x drives the
// package as an app would, against a fake backend, on these kinds of
// firebase_core:
//
//   K1  WindowCore: knows nothing of firebase_app_dart, a delete can be held.
//   K2  WindowCore with removeFirst: a delete removes the app before it
//       waits, the order of the web.
//   K5  UnstableCore: `app()` returns a new object at each call and there is
//       no JavaScript app, so no identity can be taken (a fake core).
//
// K6 (the method channel core) is in app_identity_method_channel_test.dart,
// K3 and K4 (Chrome) in web/app_identity_web_test.dart.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage, FileAuthStorage, FirebaseAuthDisposedError;
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    as dart_auth
    show FirebaseAuth, User;
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart'
    show FirebaseAuthPlatform;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_identity_cases.dart';
import 'support/app_identity_support.dart';
import 'support/window_core.dart';

/// An app of [UnstableCore].
class _UnstableApp extends FirebaseAppPlatform {
  _UnstableApp(this._core, super.name, super.options);

  final UnstableCore _core;

  @override
  Future<void> delete() async => _core._options.remove(name);
}

/// A core whose `app()` returns a new object at each call.
class UnstableCore extends FirebasePlatform {
  final Map<String, FirebaseOptions> _options = <String, FirebaseOptions>{};

  @override
  List<FirebaseAppPlatform> get apps => <FirebaseAppPlatform>[
    for (final MapEntry<String, FirebaseOptions> entry in _options.entries)
      _UnstableApp(this, entry.key, entry.value),
  ];

  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async {
    final String appName = name ?? defaultFirebaseAppName;
    _options[appName] = options!;
    return _UnstableApp(this, appName, options);
  }

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) {
    final FirebaseOptions? options = _options[name];
    return options == null
        ? (throw noAppExists(name))
        : _UnstableApp(this, name, options);
  }
}

final WindowCore _core = WindowCore();

Future<EndWindow> _platformWindow(FirebaseApp app) async {
  final ({Future<void> deleting, void Function() release}) window = await _core
      .startDelete(app);
  // The services of the app are disposed before the core is asked.
  await pump();
  expect(
    () => Firebase.app(app.name),
    throwsNoApp,
    reason: 'the core removed the app first',
  );
  return () async {
    window.release();
    await window.deleting;
    await pump();
  };
}

final Kind k1Kind = Kind('K1 WindowCore', () {
  _core
    ..removeFirst = false
    ..failNextDelete = false;
  useCore(_core);
});

final Kind k2Kind = Kind('K2 WindowCore, removes first', () {
  _core
    ..removeFirst = true
    ..failNextDelete = false;
  useCore(_core);
}, platformWindow: _platformWindow);

final Kind k5Kind = Kind('K5 UnstableCore', () => useCore(UnstableCore()));

/// The stored session of a file, behind a gate: the next write can be held
/// before it reaches the file, so the file's own order of writes does not
/// order it.
class _GatedFile implements AuthStorage {
  _GatedFile(String path) : _file = FileAuthStorage(path);

  final FileAuthStorage _file;
  Completer<void>? _hold;
  Completer<void>? _entered;

  /// Holds the next write until the result is completed.
  Completer<void> holdNextWrite() {
    _entered = Completer<void>();
    return _hold = Completer<void>();
  }

  /// Completes when the held write has arrived.
  Future<void> get entered => _entered!.future;

  @override
  FutureOr<String?> read(String key) => _file.read(key);

  @override
  Future<void> write(String key, String? value) async {
    final Completer<void>? hold = _hold;
    if (hold != null) {
      _hold = null;
      _entered!.complete();
      await hold.future;
    }
    await _file.write(key, value);
  }
}

void main() {
  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    useAdapter();
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  for (final Kind kind in <Kind>[k1Kind, k2Kind, k5Kind]) {
    t0(kind);
  }
  for (final Kind kind in <Kind>[k1Kind, k2Kind]) {
    t6(kind);
    t7(kind);
  }
  t9(k1Kind);
  // The platform phase of T9.
  t9(k2Kind);
  t10Live(k1Kind);
  t11(k1Kind);
  t12(k1Kind);

  // What the fix must not rely on: without an identity (K5) the earlier
  // behaviour stays, one instance per name until dispose().
  test('K5: a core without an identity keeps one instance per name', () async {
    await k5Kind.install();
    final String name = fresh('k5');
    final FirebaseApp a1 = await make(name);
    final dart_auth.FirebaseAuth raw = FirebaseAuthDart.userAuthFor(a1);
    await signInRaw(raw, 'u1');
    expect(identical(FirebaseAuthDart.userAuthFor(a1), raw), isTrue);
    expect(raw.uid, uidFor('u1'));
    await a1.delete();
    expect(() => FirebaseAuthDart.userAuthFor(a1), throwsNoApp);
  });

  group('T5 [${k2Kind.label}] n#2 made while the delete of n#1 is pending', () {
    test('n#2 serves u2; in n#3 FirebaseAuth throws no-app and userAuthFor '
        'gives a new client', () async {
      await k2Kind.install();
      final String name = fresh('t5');
      final FirebaseApp a1 = await make(name);
      await signIn(fa(a1), 'u1');
      final EndWindow end = await k2Kind.platformWindow!(a1);

      // n#2, during the overlap.
      final FirebaseApp a2 = await make(name);
      final FirebaseAuth fa2 = fa(a2);
      final List<String> events = record(fa2.idTokenChanges());
      await signIn(fa2, 'u2');
      expect(fa2.currentUser?.uid, uidFor('u2'));
      final dart_auth.FirebaseAuth raw2 = FirebaseAuthDart.userAuthFor(a2);
      expect(raw2.uid, uidFor('u2'));
      // The delete of n#1 ends: firebase_core forgets the services of the
      // name, FA2's disposer among them.
      await end();
      expect(fa2.currentUser?.uid, uidFor('u2'));
      expect(await tokenSubOf(fa2), uidFor('u2'));
      expect(raw2.uid, uidFor('u2'));
      expect(events, contains(uidFor('u2')), reason: 'the listener is live');
      await a2.delete();

      final FirebaseApp a3 = await make(name);
      final int before = events.length;
      // An event of n#2's client would reach the listener now.
      await expectLater(
        raw2.getAccessToken(forceRefresh: true),
        throwsDisposed,
      );
      await pump();
      expect(events.sublist(before), isNot(contains(uidFor('u2'))));
      expect(events.sublist(before), everyElement(anyOf('null', 'done')));
      await expectRetired(raw2);
      final FirebaseAuth fa3 = fa(a3);
      expect(identical(fa3, fa2), isTrue, reason: 'nothing disposed FA2');
      await expectNoApp(fa3);
      // No latch on the name: the raw client of n#3 is a new one, and never
      // shows u2.
      final dart_auth.FirebaseAuth raw3 = FirebaseAuthDart.userAuthFor(a3);
      expect(identical(raw3, raw2), isFalse);
      expect(raw3.uid, isNull);
      await signInRaw(raw3, 'u3');
      expect(raw3.uid, uidFor('u3'));
      await expectNoApp(fa3);
      await pump();
      expect(events.sublist(before), isNot(contains(uidFor('u2'))));
      expect(events.sublist(before), isNot(contains(uidFor('u3'))));
      expect(backend.unhandled, isEmpty);
    });

    test('control: the delete of n#1 awaited before n#2: n#3 signs in '
        'u3', () async {
      await k2Kind.install();
      final String name = fresh('t5c');
      final FirebaseApp a1 = await make(name);
      await signIn(fa(a1), 'u1');
      await a1.delete();
      final FirebaseApp a2 = await make(name);
      await signIn(fa(a2), 'u2');
      expect(fa(a2).currentUser?.uid, uidFor('u2'));
      await a2.delete();
      final FirebaseApp a3 = await make(name);
      expect(fa(a3).currentUser, isNull);
      await signIn(fa(a3), 'u3');
      expect(fa(a3).currentUser?.uid, uidFor('u3'));
      expect(await tokenSubOf(fa(a3)), uidFor('u3'));
    });
  });

  group('T8 [${k1Kind.label}] the raw client and a listener of n#2, with no '
      'FirebaseAuth call in n#3', () {
    for (final bool window in <bool>[true, false]) {
      test(
        window
            ? 'FA_w only created in the window of n#1: raw2 has no user, the '
                  'listener hears no u2, FirebaseAuth throws no-app'
            : 'control, no window use: raw2 has no user, n#3 signs in '
                  'u3',
        () async {
          await k1Kind.install();
          final String name = fresh('t8');
          final FirebaseApp a1 = await make(name);
          if (window) {
            final EndWindow end = await disposeWindow(a1);
            fa(a1);
            await end();
          } else {
            await a1.delete();
          }

          final FirebaseApp a2 = await make(name);
          final FirebaseAuth fa2 = fa(a2);
          final List<String> events = record(fa2.idTokenChanges());
          await signIn(fa2, 'u2');
          final dart_auth.FirebaseAuth raw2 = FirebaseAuthDart.userAuthFor(a2);
          expect(raw2.uid, uidFor('u2'));
          expect(
            events,
            contains(uidFor('u2')),
            reason: 'the listener is live',
          );
          await a2.delete();
          await pump();

          final FirebaseApp a3 = await make(name);
          final int before = events.length;
          // No facade call. A refresh would emit u2 to the listener.
          await expectLater(
            raw2.getAccessToken(forceRefresh: true),
            throwsDisposed,
          );
          await pump();
          expect(raw2.uid, isNull);
          await expectRetired(raw2);
          expect(events.sublist(before), isNot(contains(uidFor('u2'))));
          if (window) {
            expect(identical(fa(a3), fa2), isTrue);
            await expectNoApp(fa(a3));
          } else {
            await signIn(fa(a3), 'u3');
            expect(fa(a3).currentUser?.uid, uidFor('u3'));
          }
          expect(events.sublist(before), isNot(contains(uidFor('u2'))));
          expect(events.sublist(before), isNot(contains(uidFor('u3'))));
          expect(backend.unhandled, isEmpty);
        },
      );
    }

    for (final String stream in <String>[
      'idTokenChanges',
      'authStateChanges',
    ]) {
      test('T8b: a new $stream() listener is the first touch of the stale '
          'raw client: it gets null', () async {
        await k1Kind.install();
        final String name = fresh('t8b');
        final FirebaseApp a2 = await make(name);
        final dart_auth.FirebaseAuth raw2 = FirebaseAuthDart.userAuthFor(a2);
        await signInRaw(raw2, 'u2');
        // Control: the listener of a live client starts with its user.
        expect(
          (await (stream == 'idTokenChanges'
                      ? raw2.idTokenChanges()
                      : raw2.authStateChanges())
                  .first)
              ?.uid,
          uidFor('u2'),
        );
        await a2.delete();
        await make(name);

        final List<String?> heard = <String?>[];
        final StreamSubscription<dart_auth.User?> subscription =
            (stream == 'idTokenChanges'
                    ? raw2.idTokenChanges()
                    : raw2.authStateChanges())
                .listen((dart_auth.User? user) => heard.add(user?.uid));
        addTearDown(subscription.cancel);
        await pump();
        expect(heard, isNotEmpty);
        expect(heard, everyElement(isNull));
        expect(raw2.uid, isNull);
      });
    }
  });

  group('T13 [${k1Kind.label}] tenantId', () {
    test('a stale instance throws no-app, not the tenant of n#2', () async {
      await k1Kind.install();
      final String name = fresh('t13');
      final FirebaseApp a1 = await make(name);
      final EndWindow end = await disposeWindow(a1);
      final FirebaseAuth faW = fa(a1);
      faW.tenantId = 'tenant-1';
      expect(faW.tenantId, 'tenant-1');
      await end();

      final FirebaseApp a2 = await make(name);
      FirebaseAuthDart.userAuthFor(a2).tenantId = 'tenant-2';
      expect(identical(fa(a2), faW), isTrue);
      expect(() => faW.tenantId, throwsNoApp);
      expect(() => faW.tenantId = 'tenant-3', throwsNoApp);
      expect(FirebaseAuthDart.userAuthFor(a2).tenantId, 'tenant-2');
    });

    test('control: a live instance returns its tenant, the instance without '
        'an app null', () async {
      await k1Kind.install();
      final FirebaseApp app = await make(fresh('t13c'));
      expect(fa(app).tenantId, isNull);
      fa(app).tenantId = 'tenant-1';
      expect(fa(app).tenantId, 'tenant-1');
      expect(FirebaseAuthDart.userAuthFor(app).tenantId, 'tenant-1');
      expect(FirebaseAuthPlatform.instance.tenantId, isNull);
    });
  });

  group('T10 [${k1Kind.label}] a delete that fails', () {
    for (final String? name in <String?>[null, 'named']) {
      test('${name == null ? '[DEFAULT]' : 'a named app'}: the app signs in '
          'and out afterwards', () async {
        await k1Kind.install();
        final String appName = name == null
            ? defaultFirebaseAppName
            : fresh('t10f');
        final FirebaseApp app = await make(appName);
        final FirebaseAuth auth = fa(app);
        await signIn(auth, 'u1');
        expect(auth.currentUser?.uid, uidFor('u1'));

        _core.failNextDelete = true;
        await expectLater(app.delete(), throwsA(isA<FirebaseException>()));
        expect(Firebase.app(appName).name, appName, reason: 'not deleted');

        // The same platform app: the identity holds for the next instance.
        final FirebaseAuth again = fa(app);
        expect(again.currentUser, isNull, reason: 'no persistence');
        await signIn(again, 'u2');
        expect(again.currentUser?.uid, uidFor('u2'));
        expect(await tokenSubOf(again), uidFor('u2'));
        expect(FirebaseAuthDart.userAuthFor(app).uid, uidFor('u2'));
        await again.signOut();
        await pump();
        expect(again.currentUser, isNull);
        await signIn(again, 'u1');
        expect(again.currentUser?.uid, uidFor('u1'));
        expect(backend.unhandled, isEmpty);
      });
    }
  });

  group('T14 [${k1Kind.label}] a storage write in flight when the client is '
      'retired', () {
    late Directory directory;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('a1_t14_');
    });

    tearDown(() {
      directory.deleteSync(recursive: true);
    });

    for (final bool held in <bool>[true, false]) {
      test(
        held
            ? 'the write of u2 held: n#3 keeps u3, in memory and in the file'
            : 'control, nothing held: the same',
        () async {
          await k1Kind.install();
          final String name = fresh('t14');
          final String path = '${directory.path}/session.json';
          // Every instance of the name gets the one gate over the one file,
          // behind its own FallbackStorage.
          final _GatedFile gate = _GatedFile(path);
          storageOf[name] = (FirebaseApp app) => gate;
          addTearDown(() => storageOf.remove(name));
          String stored() =>
              File(path).existsSync() ? File(path).readAsStringSync() : '';

          // n#2: the session write of u2 is in flight.
          final FirebaseApp a2 = await make(name);
          final dart_auth.FirebaseAuth raw2 = FirebaseAuthDart.userAuthFor(a2);
          await raw2.authStateReady();
          final Completer<void>? release = held ? gate.holdNextWrite() : null;
          final Future<Object?> signIn2 = raw2.createUserWithEmailAndPassword(
            email: 'u2@e.com',
            password: 'password',
          )..ignore();
          if (held) {
            await gate.entered;
          } else {
            await signIn2;
            expect(stored(), contains(uidFor('u2')));
          }
          await a2.delete();

          // n#3: its userAuthFor retires raw2 and makes the next client.
          final FirebaseApp a3 = await make(name);
          final dart_auth.FirebaseAuth raw3 = FirebaseAuthDart.userAuthFor(a3);
          expect(identical(raw3, raw2), isFalse);
          final Future<Object?> signIn3 = raw3.createUserWithEmailAndPassword(
            email: 'u3@e.com',
            password: 'password',
          )..ignore();
          // u3's write is waiting behind u2's when u2's is released.
          await pump();
          release?.complete();
          await signIn2.then((_) {}, onError: (Object _) {});
          await signIn3;
          await pump();
          expect(raw3.uid, uidFor('u3'));
          expect(stored(), contains(uidFor('u3')));
          expect(stored(), isNot(contains(uidFor('u2'))));
          await expectRetired(raw2);
          await a3.delete();

          // The next app restores what the file has: u3.
          final FirebaseApp a4 = await make(name);
          final dart_auth.FirebaseAuth raw4 = FirebaseAuthDart.userAuthFor(a4);
          await raw4.authStateReady();
          expect(raw4.uid, uidFor('u3'));
          expect(stored(), isNot(contains(uidFor('u2'))));
          expect(backend.unhandled, isEmpty);
        },
      );
    }
  });

  group('T15 [${k1Kind.label}] re-entry', () {
    test('a synchronous onTokenChanged listener that reads the client while '
        'it is being retired gets no user and only the disposed '
        'error', () async {
      await k1Kind.install();
      final String name = fresh('t15');
      final FirebaseApp a2 = await make(name);
      final dart_auth.FirebaseAuth raw2 = FirebaseAuthDart.userAuthFor(a2);
      final List<String?> uids = <String?>[];
      final List<Object> errors = <Object>[];
      final List<String> tokens = <String>[];
      void reenter() {
        uids.add(raw2.uid);
        uids.add(raw2.currentUser?.uid);
        raw2
            .getAccessToken(forceRefresh: false)
            .then(
              (Object? result) => tokens.add('$result'),
              onError: (Object error) {
                errors.add(error);
              },
            );
      }

      final StreamSubscription<Object?> subscription = raw2.onTokenChanged
          .listen((_) => reenter(), onDone: reenter);
      addTearDown(subscription.cancel);
      await signInRaw(raw2, 'u2');
      await raw2.getAccessToken(forceRefresh: true);
      await pump();
      expect(uids, contains(uidFor('u2')), reason: 'the listener is live');
      await a2.delete();
      await make(name);
      uids.clear();
      errors.clear();
      tokens.clear();

      // The read that finds the client stale retires it; the retire emits
      // to the listener, which reads the client again.
      Object? escaped;
      String? uid = 'not read';
      try {
        uid = raw2.uid;
        await raw2.getAccessToken(forceRefresh: true);
      } on Object catch (error) {
        escaped = error;
      }
      await pump();
      expect(uid, isNull);
      expect(escaped, isA<FirebaseAuthDisposedError>());
      expect(uids, everyElement(isNull));
      expect(tokens, isEmpty);
      expect(errors, everyElement(isA<FirebaseAuthDisposedError>()));
      await expectRetired(raw2);
    });
  });
}
