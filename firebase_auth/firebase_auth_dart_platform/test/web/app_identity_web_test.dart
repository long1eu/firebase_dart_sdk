// #346 in Chrome: the cases of the design note A1 rev2 on the two cores an
// app can have on the web.
//
//   K3  the official firebase_core_web with the JavaScript SDK. Its `app()`
//       returns a new Dart object at each call, so the identity of an auth
//       instance is the JavaScript app (`getApp(name)`, compared with `===`).
//   K4  the pure-Dart core of this package (`useDartCore: true`): no
//       JavaScript app, the identity is the Dart object.
//
//   flutter test --platform chrome test/web/app_identity_web_test.dart
//
// firebase_core_web loads the JavaScript SDK of its pinned version from
// www.gstatic.com, as in an app: the run needs that host. Auth is this
// package in both; its requests go to the fake backend over package:http.

@TestOn('browser')
library;

import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_dart_platform/src/core.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_core_web/firebase_core_web.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_identity_cases.dart';
import '../support/app_identity_support.dart';
import '../support/unstable_core.dart';
import 'support/web_setup.dart';

final FirebaseCoreWeb _webCore = FirebaseCoreWeb();
final LinuxFirebaseCore _dartCore = LinuxFirebaseCore();
bool _holdRegistered = false;

/// The platform phase of a delete on K3: the JavaScript delete is held.
Future<EndWindow> _jsWindow(FirebaseApp app) async {
  final void Function() release = holdJsDelete();
  final Future<void> deleting = app.delete().catchError((Object _) {});
  Future<void> end() async {
    release();
    await deleting;
    await pump();
  }

  addTearDown(end);
  await pump();
  expect(
    () => Firebase.app(app.name),
    throwsNoApp,
    reason: 'the JavaScript app is gone at once',
  );
  return end;
}

final Kind k3Kind = Kind('K3 firebase_core_web', () async {
  useCore(_webCore);
  if (!_holdRegistered) {
    // The first app loads the JavaScript SDK.
    await Firebase.initializeApp(name: 'a1-load', options: k1);
    expect(hasJsSdk, isTrue);
    registerHoldComponent();
    _holdRegistered = true;
  }
}, platformWindow: _jsWindow);

final Kind k4Kind = Kind('K4 Dart core', () => useCore(_dartCore));

void main() {
  setUpAll(useAdapter);

  t0(k3Kind);
  t6(k3Kind);
  t7(k3Kind);
  t9(k3Kind);
  t10Live(k3Kind);
  t12(k3Kind);

  group('F1 [K5 UnstableCore in Chrome] a core that gives no identity of its '
      'apps', () {
    test('no JavaScript app of the name: refused', () async {
      await k3Kind.install();
      useCore(UnstableCore());
      final String name = fresh('w1');
      final FirebaseApp app = await make(name);
      expect(() => FirebaseAuthDart.userAuthFor(app), throwsUnsupportedCore);
      expect(
        storageForCalls.where((String c) => c.startsWith('$name:')),
        isEmpty,
      );
    });

    test('a JavaScript app of the name with other options is not its '
        'identity: refused, nothing made', () async {
      await k3Kind.install();
      final String name = fresh('w3');
      // The JavaScript app of the name: one object, with k2.
      final FirebaseAppPlatform js = await _webCore.initializeApp(
        name: name,
        options: k2,
      );
      addTearDown(() => js.delete().catchError((Object _) {}));
      useCore(UnstableCore());
      final FirebaseApp a1 = await make(name);
      expect(() => FirebaseAuthDart.userAuthFor(a1), throwsUnsupportedCore);
      expect(() => fa(a1).currentUser, throwsUnsupportedCore);
      await a1.delete();
      final FirebaseApp a3 = await make(name);
      expect(() => FirebaseAuthDart.userAuthFor(a3), throwsUnsupportedCore);
      expect(
        storageForCalls.where((String c) => c.startsWith('$name:')),
        isEmpty,
      );
    });
  });

  t0(k4Kind);
  t6(k4Kind);
  t7(k4Kind);
  t9(k4Kind);
  t11(k4Kind);
}
