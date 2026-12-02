// #346 in Chrome: T2, T3 (dispose phase), T5, T10 and T12 of the design, with firebase_core_web and either the official firebase_auth_web
// or the pure-Dart Auth of this repository ("ours").
//
//   flutter test --platform chrome test/web/delete_window_web_test.dart                          # ours
//   flutter test --platform chrome --dart-define=AUTH=official test/web/delete_window_web_test.dart
//
// firebase_core_web loads the JS SDK of its pinned version from www.gstatic.com, as in an app: the run needs
// that host. With the official Auth the Identity Toolkit and Secure Token requests of the JS SDK are answered by
// a stub of fetch(); the test fails when one was not. With ours they go to the fake backend over package:http.
//
// The provider runs under the rules of the web here (the factory with kIsWeb): bound to the JavaScript app of
// its name, the lookup that creates nothing, a listen again when the stream ends with the app alive.

@TestOn('browser')
library;

import 'dart:async';

import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart';
import 'package:cloud_firestore_dart_flutterfire/src/app_binding.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/harness.dart';
import '../support/identity_toolkit.dart';
import 'support/web_setup_vm.dart'
    if (dart.library.js_interop) 'support/web_setup_web.dart';

const bool official = String.fromEnvironment('AUTH') == 'official';
final FakeIdentityToolkit backend = FakeIdentityToolkit();
int _names = 0;

String fresh(String tag) => 'web-$tag-${++_names}';

class _Hold implements FirebaseService {}

/// Sign-in on the web: no persistence, so that no session is kept in the browser between the tests.
Future<void> signInWeb(FirebaseAuth auth, String who) async {
  await auth.setPersistence(Persistence.NONE);
  await signIn(auth, who);
}

/// Starts the delete of [app] held in its dispose phase (its services being disposed, the app still there) and
/// returns in that window; the result ends the window and waits for the delete.
Future<Future<void> Function()> openDisposeWindow(FirebaseApp app) async {
  final Completer<void> hold = Completer<void>();
  app.registerService<_Hold>(_Hold(), dispose: (_) => hold.future);
  bool deleted = false;
  final Future<void> deleting = app
      .delete()
      .catchError((Object _) {})
      .whenComplete(() => deleted = true);
  Future<void> close() async {
    if (!hold.isCompleted) {
      hold.complete();
    }
    await deleting;
    await pump();
  }

  addTearDown(close);
  await pump();
  expect(deleted, isFalse, reason: 'the delete is held in its window');
  return close;
}

/// n#2 (other options) and n#3 of [name] after the window of n#1: n#2 gets a FirebaseAuth and, with ours, an Auth
/// client of its own and serves u2; [held], providers of n#1 or of its window, give nobody's token in n#2 and n#3.
Future<void> nextAppsWeb(
  String name, {
  required List<FlutterFireAuthTokenProvider> held,
}) async {
  if (!official) {
    expectClientsMade(
      name,
      1,
      reason: 'nothing made an Auth client in the window',
    );
  }
  final FirebaseApp a2 = await make(name, optionsB);
  final FirebaseAuth fa2 = FirebaseAuth.instanceFor(app: a2);
  expect(
    isOwnAuthOf(a2, fa2),
    isTrue,
    reason: 'nothing made a FirebaseAuth in the window of n#1',
  );
  if (!official) {
    expectClientOf(a2, reason: 'nothing made an Auth client in the window');
  }
  await signInWeb(fa2, 'u2');
  if (!official) {
    expectClientsMade(name, 2, reason: 'n#2 has one Auth client');
  }
  final FlutterFireAuthTokenProvider p2 = providerFor(fa2, Rules.platform);
  await pump();
  await expectServes(p2, 'u2', reason: 'p2, made properly in n#2, in n#2');
  for (final FlutterFireAuthTokenProvider p in held) {
    await expectClosed(p, reason: 'a provider of n#1, in n#2');
  }
  await a2.delete();
  await pump();
  final FirebaseApp a3 = await make(name);
  final FirebaseAuth fa3 = FirebaseAuth.instanceFor(app: a3);
  expect(isOwnAuthOf(a3, fa3), isTrue);
  if (!official) {
    expectClientOf(a3, reason: 'n#3 gets a client of its own');
  }
  await signInWeb(fa3, 'u3');
  if (!official) {
    expectClientsMade(name, 3, reason: 'n#3 has one Auth client');
  }
  await expectClosed(p2, reason: 'p2 in n#3');
  for (final FlutterFireAuthTokenProvider p in held) {
    await expectClosed(p, reason: 'a provider of n#1, in n#3');
  }
  await a3.delete();
  await pump();
}

/// Runs [action] and returns what it threw, or null.
Future<Object?> attempt(Future<void> Function() action) async {
  try {
    await action().timeout(const Duration(seconds: 5));
    return null;
  } on Object catch (error) {
    return error;
  }
}

void main() {
  setUpAll(() async {
    await setUpWebAuth(official: official, client: backend.client);
    // Loads the JS SDK, then the component whose delete can be held.
    final FirebaseApp warmUp = await make('web-warm-up');
    registerHoldComponent();
    await warmUp.delete();
  });
  tearDown(() {
    expect(backend.unhandled, isEmpty);
    if (official) {
      expect(externalRequests(), '[]');
    }
  });

  test(
    'positive control (${official ? 'official' : 'ours'}): an app without '
    'any delete signs in and serves its own user, bound to its JS app',
    () async {
      final FirebaseApp a1 = await make(fresh('positive'));
      final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
      await signInWeb(fa1, 'u1');
      expect(AppBinding.of(fa1).isBound, isTrue);
      final FlutterFireAuthTokenProvider p = providerFor(fa1, Rules.platform);
      await pump();
      await expectServes(p, 'u1');
      await fa1.signOut();
      await pump();
      expect(p.uid, isNull);
      await signInWeb(fa1, 'u4');
      await expectServes(p, 'u4');
      await p.dispose();
      await a1.delete();
    },
  );

  test('the lookup that creates nothing works in the browser '
      '(${official ? 'official' : 'ours'})', () {
    expect(AuthLookup.plugin.works, isTrue);
  });

  test('T2 (${official ? 'official' : 'ours'}, dispose phase): provider.uid '
      'in the window creates nothing', () async {
    final String name = fresh('t2');
    final FirebaseApp a1 = await make(name);
    final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
    await signInWeb(fa1, 'u1');
    if (!official) {
      noteClientOf(a1);
      expectClientsMade(name, 1, reason: 'n#1 has one Auth client');
    }
    final FlutterFireAuthTokenProvider p1 = providerFor(fa1, Rules.platform);
    await pump();
    await expectServes(p1, 'u1');
    final Future<void> Function() close = await openDisposeWindow(a1);
    expect(p1.uid, isNull);
    expect(p1.isClosed, isTrue);
    await close();
    await nextAppsWeb(name, held: <FlutterFireAuthTokenProvider>[p1]);
  });

  test('T3 (${official ? 'official' : 'ours'}, dispose phase): a provider '
      'built in the window creates nothing', () async {
    final String name = fresh('t3');
    final FirebaseApp a1 = await make(name);
    final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
    await signInWeb(fa1, 'u1');
    if (!official) {
      noteClientOf(a1);
      expectClientsMade(name, 1, reason: 'n#1 has one Auth client');
    }
    final Future<void> Function() close = await openDisposeWindow(a1);
    final FlutterFireAuthTokenProvider pw = providerFor(fa1, Rules.platform);
    await pump();
    expect(pw.isClosed, isTrue, reason: 'in the window');
    expect(pw.uid, isNull);
    await close();
    await nextAppsWeb(name, held: <FlutterFireAuthTokenProvider>[pw]);
  });

  for (final String phase in <String>['dispose', 'platform']) {
    test('T5 (${official ? 'official' : 'ours'}, $phase phase): app code makes '
        'a FirebaseAuth in the window; p2, made on it in n#2, serves u2 there '
        'and gives no token in n#3', () async {
      final String name = fresh('t5-$phase');
      final FirebaseApp a1 = await make(name);
      await signInWeb(FirebaseAuth.instanceFor(app: a1), 'u1');
      final Completer<void> hold = Completer<void>();
      void Function() releaseJs = () {};
      if (phase == 'dispose') {
        a1.registerService<_Hold>(_Hold(), dispose: (_) => hold.future);
      } else {
        releaseJs = holdJsDelete();
      }
      void release() {
        if (!hold.isCompleted) {
          hold.complete();
        }
        releaseJs();
      }

      addTearDown(release);
      bool deleted = false;
      final Future<void> deleting = a1
          .delete()
          .catchError((Object _) {})
          .whenComplete(() => deleted = true);
      await pump();
      expect(deleted, isFalse, reason: 'the delete is held in its window');
      FirebaseAuth.instanceFor(app: a1);
      release();
      await deleting;
      await pump();

      final FirebaseApp a2 = await make(name);
      final FirebaseAuth fa2 = FirebaseAuth.instanceFor(app: a2);
      await signInWeb(fa2, 'u2');
      final FlutterFireAuthTokenProvider p2 = providerFor(fa2, Rules.platform);
      await pump();
      await expectServes(p2, 'u2', reason: 'p2 in n#2');
      await a2.delete();
      await pump();
      for (final bool u3 in <bool>[false, true]) {
        final FirebaseApp a3 = await make(name);
        if (u3) {
          await attempt(
            () => signInWeb(FirebaseAuth.instanceFor(app: a3), 'u3'),
          );
        }
        await expectClosed(p2, reason: 'p2 in n#3, ${u3 ? 'u3' : 'nobody'}');
        await a3.delete();
        await pump();
      }
    });
  }

  test('T10 (${official ? 'official' : 'ours'}): live stays open: other '
      'listeners cancel, the user switches, then the delete', () async {
    final FirebaseApp a1 = await make(fresh('t10'));
    final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
    await signInWeb(fa1, 'u1');
    final FlutterFireAuthTokenProvider p = providerFor(fa1, Rules.platform);
    await pump();
    final StreamSubscription<User?> l1 = fa1.idTokenChanges().listen((_) {});
    final StreamSubscription<User?> l2 = fa1.userChanges().listen((_) {});
    await pump();
    await l1.cancel();
    await l2.cancel();
    await pump();
    await expectServes(p, 'u1', reason: 'open after the others cancel');
    await fa1.signOut();
    await pump();
    await signInWeb(fa1, 'u4');
    await pump();
    await expectServes(p, 'u4', reason: 'follows the switch');
    await a1.delete();
    await pump();
    await expectClosed(p, reason: 'closed after the delete');
  });

  for (final bool reject in <bool>[false, true]) {
    test('T12 (${official ? 'official' : 'ours'}): the JS delete of n#1 is '
        '${reject ? 'rejected' : 'slow'}, n#2 is made meanwhile', () async {
      final String name = fresh('t12-$reject');
      final FirebaseApp a1 = await make(name);
      final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
      await signInWeb(fa1, 'u1');
      final FlutterFireAuthTokenProvider p1 = providerFor(fa1, Rules.platform);
      await pump();
      await expectServes(p1, 'u1', reason: 'p1 before the delete');
      final void Function() release = holdJsDelete(reject: reject);
      addTearDown(release);
      bool deleted = false;
      final Future<void> deleting = a1
          .delete()
          .catchError((Object _) {})
          .whenComplete(() => deleted = true);
      await pump();
      expect(deleted, isFalse, reason: 'the JS delete is held');

      final FirebaseApp a2 = await make(name);
      final FirebaseAuth fa2 = FirebaseAuth.instanceFor(app: a2);
      expect(isOwnAuthOf(a2, fa2), isTrue);
      await signInWeb(fa2, 'u2');
      final FlutterFireAuthTokenProvider p2 = providerFor(fa2, Rules.platform);
      await pump();
      await expectClosed(p1, reason: 'p1 while the delete of n#1 is pending');
      await expectServes(p2, 'u2', reason: 'p2 while n#1 is pending');

      expect(deleted, isFalse, reason: 'the JS delete is still held');
      release();
      await deleting;
      await pump();
      await expectClosed(p1, reason: 'p1 after the delete of n#1 ended');
      await expectServes(p2, 'u2', reason: 'p2 after the delete of n#1 ended');

      await a2.delete();
      await pump();
      final FirebaseApp a3 = await make(name);
      await attempt(() => signInWeb(FirebaseAuth.instanceFor(app: a3), 'u3'));
      await expectClosed(p2, reason: 'p2 in n#3');
      await expectClosed(p1, reason: 'p1 in n#3');
      await a3.delete();
    });
  }
}
