// The cases of #346 that run on more than one kind of firebase_core (T0, T6,
// T7, T9, T10, T11, T12 of the design note A1 rev2). Each takes the kind it
// runs on; the VM file and the Chrome file call them for their kinds.
//
// The rule under test: an auth instance and its client serve only the app
// they were made for. A FirebaseAuth kept from an earlier app follows its
// name for one app (as upstream), then throws `no-app`.

import 'dart:async';

import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart'
    show FlutterFireAuthTokenProvider;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage, InMemoryAuthStorage;
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    as dart_auth
    show FirebaseAuth;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_identity_support.dart';
import 'identity_toolkit.dart';

/// T0's assertions for the live app [app]: the user signs in and is served
/// by the FirebaseAuth, the raw client and a Firestore token provider, and
/// keeps being served.
Future<void> servesItsUser(FirebaseApp app) async {
  final FirebaseAuth auth = fa(app);
  await signIn(auth, 'u1');
  expect(auth.currentUser?.uid, uidFor('u1'));
  expect(await tokenSubOf(auth), uidFor('u1'));
  final dart_auth.FirebaseAuth raw = FirebaseAuthDart.userAuthFor(app);
  expect(raw.uid, uidFor('u1'));
  expect(
    subOf((await raw.getAccessToken(forceRefresh: true)).token),
    uidFor('u1'),
  );
  expect(identical(FirebaseAuthDart.userAuthFor(app), raw), isTrue);
  final FlutterFireAuthTokenProvider provider = FlutterFireAuthTokenProvider(
    auth,
    userChangeTimeout: const Duration(seconds: 1),
  );
  addTearDown(provider.dispose);
  await pump();
  expect(provider.isClosed, isFalse);
  expect(provider.uid, uidFor('u1'));
  expect(
    subOf((await provider.getAccessToken(forceRefresh: false)).token),
    uidFor('u1'),
  );
  // Still the same instance after the reads above.
  expect(auth.currentUser?.uid, uidFor('u1'));
  expect(identical(FirebaseAuthDart.userAuthFor(app), raw), isTrue);
  await auth.signOut();
  await pump();
  expect(auth.currentUser, isNull);
  expect(raw.uid, isNull);
}

/// T0, the positive control of every kind: one app, no delete.
void t0(Kind kind) {
  test('T0 [${kind.label}] one app, no delete: its user is served', () async {
    await kind.install();
    await servesItsUser(await make(fresh('t0')));
    expect(backend.unhandled, isEmpty);
  });
}

/// T6: a FirebaseAuth made in the window of n#1's delete (FA_w) stays the
/// FirebaseAuth of the name. n#3 never shows u2.
void t6(Kind kind) {
  // What the app code does with FA_w in the window.
  for (final String use in <String>['resolved', 'only created']) {
    for (final String phase in <String>[
      'dispose',
      if (kind.platformWindow != null) 'platform',
    ]) {
      test('T6 [${kind.label}] FA_w $use in the $phase phase of n#1: '
          'never u2 in n#3', () async {
        await kind.install();
        final String name = fresh('t6');
        final FirebaseApp a1 = await make(name);
        final EndWindow end = phase == 'dispose'
            ? await disposeWindow(a1)
            : await kind.platformWindow!(a1);
        final FirebaseAuth faW = fa(a1);
        // In the dispose phase the app is there: a call gives FA_w the
        // instance of n#1. In the platform phase the app is gone: the call
        // throws and FA_w has no instance yet, as when it is only created.
        bool resolved = false;
        if (use == 'resolved') {
          if (phase == 'dispose') {
            expect(faW.currentUser, isNull);
            resolved = true;
          } else {
            expect(() => faW.currentUser, throwsNoApp);
          }
        }
        await end();

        final FirebaseApp a2 = await make(name);
        final FirebaseAuth fa2 = fa(a2);
        expect(identical(fa2, faW), isTrue, reason: 'firebase_auth kept FA_w');
        if (resolved) {
          // FA_w has the instance of n#1: no auth for the name (D-2). The
          // raw client of n#2 is a new one.
          await expectNoApp(fa2);
          await signInRaw(FirebaseAuthDart.userAuthFor(a2), 'u2');
          expect(FirebaseAuthDart.userAuthFor(a2).uid, uidFor('u2'));
        } else {
          await signIn(fa2, 'u2');
          expect(fa2.currentUser?.uid, uidFor('u2'));
          expect(await tokenSubOf(fa2), uidFor('u2'));
        }
        await a2.delete();

        final FirebaseApp a3 = await make(name);
        final FirebaseAuth fa3 = fa(a3);
        expect(identical(fa3, faW), isTrue);
        await expectNoApp(fa3);
        expect(FirebaseAuthDart.userAuthFor(a3).uid, isNull);
        await expectNoApp(fa3);
        expect(backend.unhandled, isEmpty);
      });
    }
  }

  test('T6 control [${kind.label}] no FirebaseAuth made in a window: '
      'n#3 signs in u3', () async {
    await kind.install();
    final String name = fresh('t6c');
    final FirebaseApp a1 = await make(name);
    await signIn(fa(a1), 'u1');
    await a1.delete();
    final FirebaseApp a2 = await make(name);
    await signIn(fa(a2), 'u2');
    expect(fa(a2).currentUser?.uid, uidFor('u2'));
    await a2.delete();
    final FirebaseApp a3 = await make(name);
    final FirebaseAuth fa3 = fa(a3);
    expect(fa3.currentUser, isNull);
    await signIn(fa3, 'u3');
    expect(fa3.currentUser?.uid, uidFor('u3'));
    expect(await tokenSubOf(fa3), uidFor('u3'));
    expect(backend.unhandled, isEmpty);
  });
}

/// T7: an app that only calls `userAuthFor`, never `FirebaseAuth`: nothing
/// disposes its client with the app.
void t7(Kind kind) {
  test('T7 [${kind.label}] userAuthFor only: each app gets its own client, '
      'the earlier one has no user', () async {
    await kind.install();
    final String name = fresh('t7');
    final FirebaseApp a1 = await make(name);
    final dart_auth.FirebaseAuth raw1 = FirebaseAuthDart.userAuthFor(a1);
    await signInRaw(raw1, 'u1');
    expect(raw1.uid, uidFor('u1'));
    await a1.delete();

    final FirebaseApp a2 = await make(name);
    // The first read after n#2 exists, with no userAuthFor call in between.
    await expectRetired(raw1);
    final dart_auth.FirebaseAuth raw2 = FirebaseAuthDart.userAuthFor(a2);
    expect(identical(raw2, raw1), isFalse);
    expect(raw2.uid, isNull);
    await signInRaw(raw2, 'u2');
    expect(raw2.uid, uidFor('u2'));
    await expectRetired(raw1);
    await a2.delete();

    final FirebaseApp a3 = await make(name);
    final dart_auth.FirebaseAuth raw3 = FirebaseAuthDart.userAuthFor(a3);
    expect(identical(raw3, raw2), isFalse);
    expect(raw3.uid, isNull);
    await expectRetired(raw2);
    await expectRetired(raw1);
    expect(raw3.uid, isNull);
    expect(backend.unhandled, isEmpty);
  });

  test('T7 control [${kind.label}] userAuthFor only, no delete: '
      'signs in and gives its token', () async {
    await kind.install();
    final FirebaseApp app = await make(fresh('t7c'));
    final dart_auth.FirebaseAuth raw = FirebaseAuthDart.userAuthFor(app);
    await signInRaw(raw, 'u1');
    expect(raw.uid, uidFor('u1'));
    expect(
      subOf((await raw.getAccessToken(forceRefresh: false)).token),
      uidFor('u1'),
    );
    expect(
      subOf((await raw.getAccessToken(forceRefresh: true)).token),
      uidFor('u1'),
    );
    expect(identical(FirebaseAuthDart.userAuthFor(app), raw), isTrue);
    expect(backend.unhandled, isEmpty);
  });
}

/// T9: a raw client W of n#1, made in the window of its delete or (the
/// control) before the delete starts.
void t9(Kind kind) {
  for (final bool inWindow in <bool>[true, false]) {
    test('T9 ${inWindow ? '' : 'control '}[${kind.label}] a raw client of '
        'n#1 made ${inWindow ? 'in the dispose phase' : 'before the delete'}'
        ' has no user in n#2 and n#3', () async {
      await kind.install();
      final String name = fresh('t9');
      final FirebaseApp a1 = await make(name);
      final dart_auth.FirebaseAuth w;
      if (inWindow) {
        final EndWindow end = await disposeWindow(a1);
        w = FirebaseAuthDart.userAuthFor(a1);
        await signInRaw(w, 'u1');
        expect(w.uid, uidFor('u1'), reason: 'n#1 is still there');
        await end();
      } else {
        w = FirebaseAuthDart.userAuthFor(a1);
        await signInRaw(w, 'u1');
        expect(w.uid, uidFor('u1'));
        await a1.delete();
      }

      final FirebaseApp a2 = await make(name);
      // Before any auth use in n#2.
      await expectRetired(w);
      final FirebaseAuth fa2 = fa(a2);
      await signIn(fa2, 'u2');
      expect(fa2.currentUser?.uid, uidFor('u2'));
      await expectRetired(w);
      final dart_auth.FirebaseAuth raw2 = FirebaseAuthDart.userAuthFor(a2);
      expect(identical(raw2, w), isFalse);
      expect(raw2.uid, uidFor('u2'));
      await a2.delete();

      final FirebaseApp a3 = await make(name);
      await expectRetired(w);
      expect(FirebaseAuthDart.userAuthFor(a3).uid, isNull);
      await expectRetired(w);
      expect(backend.unhandled, isEmpty);
    });
  }

  test('T9 [${kind.label}] userAuthFor of an app the core no longer has '
      'throws no-app and makes nothing', () async {
    await kind.install();
    final String name = fresh('t9p');
    final FirebaseApp a1 = await make(name);
    final Future<EndWindow> Function(FirebaseApp app)? window =
        kind.platformWindow;
    if (window != null) {
      // The platform phase of the delete.
      final EndWindow end = await window(a1);
      expect(() => FirebaseAuthDart.userAuthFor(a1), throwsNoApp);
      await end();
    } else {
      await a1.delete();
    }
    expect(() => FirebaseAuthDart.userAuthFor(a1), throwsNoApp);
    // Nothing was made for the name: the next app starts with its own.
    final FirebaseApp a2 = await make(name);
    final dart_auth.FirebaseAuth raw2 = FirebaseAuthDart.userAuthFor(a2);
    expect(raw2.uid, isNull);
    await signInRaw(raw2, 'u2');
    expect(raw2.uid, uidFor('u2'));
  });
}

/// A storage that records the keys it is asked for.
class _KeyRecorder implements AuthStorage {
  _KeyRecorder(this.keys);

  final List<String> keys;
  final InMemoryAuthStorage _values = InMemoryAuthStorage();

  @override
  FutureOr<String?> read(String key) {
    keys.add(key);
    return _values.read(key);
  }

  @override
  FutureOr<void> write(String key, String? value) {
    keys.add(key);
    _values.write(key, value);
  }
}

/// T11: n#1 and n#2 have other options. The client of n#2 is built from
/// n#2's, whatever touches the name first in n#2, also an object kept from
/// n#1.
void t11(Kind kind) {
  for (final String firstTouch in <String>['fa1', 'userAuthFor(a1)', 'none']) {
    for (final bool sameOptions in <bool>[false, true]) {
      final String second = sameOptions ? 'k1' : 'k2';
      test('T11 ${sameOptions ? 'control ' : ''}[${kind.label}] n#1 k1, '
          'n#2 $second, first touch in n#2 by $firstTouch: the client of '
          'n#2 is built from $second', () async {
        await kind.install();
        final String name = fresh('t11');
        final List<String> keys = <String>[];
        storageOf[name] = (FirebaseApp app) => _KeyRecorder(keys);
        addTearDown(() => storageOf.remove(name));
        List<String> of(List<String> calls) => <String>[
          for (final String call in calls)
            if (call.startsWith('$name:')) call,
        ];

        final FirebaseApp a1 = await make(name);
        final FirebaseAuth fa1 = fa(a1);
        expect(fa1.currentUser, isNull);
        await FirebaseAuthDart.userAuthFor(a1).authStateReady();
        expect(FirebaseAuthDart.userAuthFor(a1).apiKey, 'k1');
        expect(of(storageForCalls), <String>['$name:k1']);
        expect(of(oauthProvidersForCalls), <String>['$name:k1']);
        expect(keys.toSet(), <String>{'firebase_auth_providers_dart:k1:$name'});
        await a1.delete();
        keys.clear();
        storageForCalls.clear();
        oauthProvidersForCalls.clear();

        final FirebaseApp a2 = await make(name, sameOptions ? k1 : k2);
        switch (firstTouch) {
          case 'fa1':
            // The kept FirebaseAuth of n#1: its app object has n#1's options.
            expect(fa1.currentUser, isNull);
          case 'userAuthFor(a1)':
            expect(FirebaseAuthDart.userAuthFor(a1).apiKey, second);
        }
        final dart_auth.FirebaseAuth c2 = FirebaseAuthDart.userAuthFor(a2);
        await c2.authStateReady();
        expect(c2.apiKey, second);
        expect(of(storageForCalls), <String>['$name:$second']);
        expect(of(oauthProvidersForCalls), <String>['$name:$second']);
        expect(keys.toSet(), <String>{
          'firebase_auth_providers_dart:$second:$name',
        });
        // fa(a2) uses that client.
        await signIn(fa(a2), 'u2');
        expect(c2.uid, uidFor('u2'));
        expect(identical(FirebaseAuthDart.userAuthFor(a2), c2), isTrue);
        expect(of(storageForCalls), hasLength(1));
        expect(backend.unhandled, isEmpty);
      });
    }
  }
}

/// T12 (D-1): a FirebaseAuth kept from n#1 serves n#2, as upstream does, and
/// no app after it.
void t12(Kind kind) {
  test('T12 [${kind.label}] a FirebaseAuth kept from n#1 serves n#2 and '
      'throws no-app in n#3', () async {
    await kind.install();
    final String name = fresh('t12');
    final FirebaseApp a1 = await make(name);
    final FirebaseAuth fa1 = fa(a1);
    await signIn(fa1, 'u1');
    await a1.delete();

    final FirebaseApp a2 = await make(name);
    await signIn(fa(a2), 'u2');
    expect(identical(fa(a2), fa1), isFalse);
    expect(fa1.currentUser?.uid, uidFor('u2'), reason: 'one hop');
    await a2.delete();

    final FirebaseApp a3 = await make(name);
    await expectNoApp(fa1);
    await signIn(fa(a3), 'u3');
    expect(fa(a3).currentUser?.uid, uidFor('u3'));
    await expectNoApp(fa1);
    expect(backend.unhandled, isEmpty);
  });

  test('T12 control [${kind.label}] the FirebaseAuth asked from each app '
      'serves that app', () async {
    await kind.install();
    final String name = fresh('t12c');
    for (final String who in <String>['u1', 'u2', 'u3']) {
      final FirebaseApp app = await make(name);
      expect(fa(app).currentUser, isNull);
      await signIn(fa(app), who);
      expect(fa(app).currentUser?.uid, uidFor(who));
      await app.delete();
    }
  });
}

/// T10, the part every core has: the instance of a live app stays open
/// through the cancel of a listener and a switch of the user.
void t10Live(Kind kind) {
  test('T10 [${kind.label}] a live instance stays open: a listener '
      'cancelled, the user switched', () async {
    await kind.install();
    final FirebaseApp app = await make(fresh('t10'));
    final FirebaseAuth auth = fa(app);
    final dart_auth.FirebaseAuth raw = FirebaseAuthDart.userAuthFor(app);
    final List<String> kept = record(auth.idTokenChanges());
    final StreamSubscription<User?> other = auth.authStateChanges().listen(
      (_) {},
    );
    await signIn(auth, 'u1');
    await other.cancel();
    await pump();
    expect(auth.currentUser?.uid, uidFor('u1'));
    await signIn(auth, 'u2');
    expect(auth.currentUser?.uid, uidFor('u2'));
    expect(await tokenSubOf(auth), uidFor('u2'));
    expect(kept, containsAllInOrder(<String>[uidFor('u1'), uidFor('u2')]));
    expect(kept, isNot(contains('done')));
    expect(identical(FirebaseAuthDart.userAuthFor(app), raw), isTrue);
    expect(raw.uid, uidFor('u2'));
    await auth.signOut();
    await pump();
    expect(auth.currentUser, isNull);
    await signIn(auth, 'u1');
    expect(raw.uid, uidFor('u1'));
    expect(backend.unhandled, isEmpty);
  });
}
