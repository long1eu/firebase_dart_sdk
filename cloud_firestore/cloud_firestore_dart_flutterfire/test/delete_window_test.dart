// #346 on the VM: a FirebaseAuth first used while FirebaseApp.delete() runs (its window), and what the providers
// and the bridge of this package do around it. firebase_core is a WindowCore (a delete can be held in its
// "dispose" phase, services being disposed, or its "platform" phase, the platform delete pending; a remove-first
// core removes the app at the start of the platform delete, as the web does), firebase_auth runs on the pure-Dart
// Auth of this repository against a fake backend.
//
// Each test reads the next apps of the name: n#2 and n#3. "Created" is checked without the lookup of the
// provider: a FirebaseAuth that nothing made in the window is the one n#2 registers for itself.
//
// Not covered here (firebase_auth_dart_platform, A1 of the design, not in this package): n#3's own FirebaseAuth
// after app code made one in the window still shows n#2's user.

@TestOn('vm')
library;

import 'dart:async';

import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart';
import 'package:cloud_firestore_dart_flutterfire/src/auth_token_provider.dart'
    show authIsOfItsApp;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/cores.dart';
import 'support/harness.dart';
import 'support/identity_toolkit.dart';
import 'support/window_core.dart';

enum Phase { dispose, platform }

class _Hold implements FirebaseService {}

final WindowCore core = WindowCore();
final NoIdentityCore noIdentityCore = NoIdentityCore();
final FakeIdentityToolkit backend = FakeIdentityToolkit();
int _names = 0;

String fresh(String tag) => '$tag-${++_names}';

/// Starts the delete of [app] and returns in its window; the result ends the window and waits for the delete.
///
/// [sameTurn] runs right after `app.delete()` is called, in the same turn of the event loop.
Future<Future<void> Function()> openWindow(
  FirebaseApp app,
  Phase phase, {
  void Function()? sameTurn,
}) async {
  final Completer<void> hold = Completer<void>();
  final WindowCore current = FirebasePlatform.instance as WindowCore;
  if (phase == Phase.dispose) {
    app.registerService<_Hold>(_Hold(), dispose: (_) => hold.future);
  } else {
    current.holdDelete = hold;
  }
  final Future<void> deleting = app.delete();
  sameTurn?.call();
  Future<void> close() async {
    if (!hold.isCompleted) {
      hold.complete();
    }
    if (identical(current.holdDelete, hold)) {
      current.holdDelete = null;
    }
    await deleting;
    await pump();
  }

  addTearDown(() => close().catchError((Object _) {}));
  await pump();
  return close;
}

/// n#2 and n#3 of [name], after the window of n#1 closed. n#2 has other options than n#1 and n#3, so that a client
/// made for n#1 shows in n#2.
///
/// [own]: whether n#2's FirebaseAuth is its own (nothing made one in the window); otherwise it is [kept].
/// [held]: providers made in n#1 or in its window, which must give nobody's token in n#2 and n#3.
Future<void> nextApps(
  String name, {
  required Rules rules,
  required bool u3,
  bool own = true,
  FirebaseAuth? kept,
  List<FlutterFireAuthTokenProvider> held =
      const <FlutterFireAuthTokenProvider>[],
}) async {
  if (own) {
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
    own,
    reason: own
        ? 'nothing made a FirebaseAuth in the window of n#1'
        : 'the FirebaseAuth made in the window of n#1 is the one of n#2',
  );
  if (kept != null) {
    expect(identical(fa2, kept), isTrue);
  }
  if (own) {
    expectClientOf(a2, reason: 'nothing made an Auth client in the window');
  }
  await signIn(fa2, 'u2');
  if (own) {
    expectClientsMade(name, 2, reason: 'n#2 has one Auth client');
  }
  final FlutterFireAuthTokenProvider p2 = providerFor(fa2, rules);
  await pump();
  await expectServes(p2, 'u2', reason: 'p2, made properly in n#2, in n#2');
  for (final FlutterFireAuthTokenProvider p in held) {
    await expectClosed(p, reason: 'a provider of n#1, in n#2');
  }
  await a2.delete();
  await pump();

  final FirebaseApp a3 = await make(name);
  final FirebaseAuth fa3 = FirebaseAuth.instanceFor(app: a3);
  if (u3) {
    if (own) {
      await signIn(fa3, 'u3');
    } else {
      // The kept FirebaseAuth followed the name to n#2 and serves that app only. That a provider closes when a
      // kept FirebaseAuth does show the next user (the official plugin) is tested with a fake FirebaseAuth in
      // provider_source_closed_test.dart ('deleted and created again with another user') and in Chrome with
      // AUTH=official; a forwarding FirebaseAuthPlatform here would need its own users and streams.
      expect(identical(fa3, kept), isTrue);
      await expectNoAuth(fa3, 'u3');
    }
  }
  await expectClosed(p2, reason: 'p2 in n#3');
  for (final FlutterFireAuthTokenProvider p in held) {
    await expectClosed(p, reason: 'a provider of n#1, in n#3');
  }
  if (own) {
    expect(isOwnAuthOf(a3, fa3), isTrue);
    expectClientOf(a3, reason: 'n#3 gets a client of its own');
    expect(fa3.currentUser?.uid, u3 ? uidFor('u3') : null);
    expectClientsMade(name, 3, reason: 'n#3 has one Auth client');
    final FlutterFireAuthTokenProvider p3 = providerFor(fa3, rules);
    await pump();
    if (u3) {
      await expectServes(p3, 'u3', reason: 'p3 in n#3');
    } else {
      expect(p3.isClosed, isFalse);
      expect(p3.uid, isNull);
      expect(await tokenOf(p3), 'nobody');
    }
    await p3.dispose();
  }
  await a3.delete();
  await pump();
}

/// A provider of [auth] built in the window of its app, or null where there is none to build: once the app is
/// gone from firebase_core ([appGone]: the platform phase of a remove-first core) the constructor throws `no-app`
/// and makes nothing (#485).
FlutterFireAuthTokenProvider? windowProvider(
  FirebaseAuth auth,
  Rules rules, {
  required bool appGone,
}) {
  if (!appGone) {
    return providerFor(auth, rules);
  }
  expect(
    () => providerFor(auth, rules),
    throwsA(
      isA<FirebaseException>().having(
        (FirebaseException e) => e.code,
        'code',
        'no-app',
      ),
    ),
  );
  return null;
}

/// n#1 of a new name with u1 signed in, and its FirebaseAuth.
Future<(String, FirebaseApp, FirebaseAuth)> firstApp(String tag) async {
  final String name = fresh(tag);
  final FirebaseApp a1 = await make(name);
  final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
  await signIn(fa1, 'u1');
  noteClientOf(a1);
  expectClientsMade(name, 1, reason: 'n#1 has one Auth client');
  return (name, a1, fa1);
}

void main() {
  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    useCore(core);
    FirebaseAuthDart.use(
      httpClient: backend.client,
      useDartCore: false,
      storageFor: countingStorageFor,
    );
  });
  tearDownAll(() => debugDefaultTargetPlatformOverride = null);
  tearDown(() {
    core.removeFirst = false;
    useCore(core);
    expect(backend.unhandled, isEmpty);
  });

  group('positive controls: an app without any delete signs in and serves its '
      'own user', () {
    for (final (String kind, WindowCore Function() coreOf, bool removeFirst)
        in <(String, WindowCore Function(), bool)>[
          ('remove-last core', () => core, false),
          ('remove-first core', () => core, true),
        ]) {
      for (final Rules rules in Rules.values) {
        test('$kind, ${rules.name} rules', () async {
          final WindowCore c = coreOf()..removeFirst = removeFirst;
          useCore(c);
          final (_, FirebaseApp a1, FirebaseAuth fa1) = await firstApp(
            'positive',
          );
          final FlutterFireAuthTokenProvider p = providerFor(fa1, rules);
          await pump();
          await expectServes(p, 'u1');
          await fa1.signOut();
          await pump();
          expect(p.uid, isNull);
          expect(await tokenOf(p), 'nobody');
          await signIn(fa1, 'u4');
          await expectServes(p, 'u4');
          await p.dispose();
          await a1.delete();
        });
      }
    }

    for (final Rules rules in Rules.values) {
      test('core without identity, ${rules.name} rules: the Auth of this '
          'repository makes no client, and the provider is refused by this '
          'package before the FirebaseAuth is asked (#485)', () async {
        useCore(noIdentityCore..removeFirst = false);
        final String name = fresh('positive');
        final FirebaseApp a1 = await make(name);
        final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
        final Matcher refused = throwsA(
          isA<FirebaseException>().having(
            (FirebaseException e) => e.code,
            'code',
            'unsupported-core',
          ),
        );
        await expectLater(() => signIn(fa1, 'u1'), refused);
        expect(() => fa1.currentUser, refused);
        expectClientsMade(name, 0, reason: 'refused before anything is made');
        // A provider of that FirebaseAuth is not made either: refused here, not by the Auth at currentUser.
        expect(
          () => providerFor(fa1, rules),
          throwsA(
            isA<FirebaseException>()
                .having(
                  (FirebaseException e) => e.code,
                  'code',
                  'unsupported-core',
                )
                .having(
                  (FirebaseException e) => e.plugin,
                  'plugin',
                  'cloud_firestore_dart_flutterfire',
                ),
          ),
        );
        await pump();
        expectClientsMade(name, 0, reason: 'the provider made none either');
        await a1.delete();
      });
    }
  });

  for (final bool removeFirst in <bool>[true, false]) {
    for (final Phase phase in Phase.values) {
      for (final Rules rules in Rules.values) {
        for (final bool u3 in <bool>[false, true]) {
          final String where =
              '${removeFirst ? 'remove-first' : 'remove-last'} core, '
              '${phase.name} phase, ${rules.name} rules, n#3 '
              '${u3 ? 'with u3' : 'with nobody'}:';
          group(where, () {
            setUp(() => core.removeFirst = removeFirst);

            test('control: nothing used in the window', () async {
              final (String name, FirebaseApp a1, FirebaseAuth fa1) =
                  await firstApp('control');
              final FlutterFireAuthTokenProvider p1 = providerFor(fa1, rules);
              await pump();
              await expectServes(p1, 'u1');
              final Future<void> Function() close = await openWindow(a1, phase);
              await close();
              await nextApps(
                name,
                rules: rules,
                u3: u3,
                held: <FlutterFireAuthTokenProvider>[p1],
              );
            });

            test('T1 the check in the window creates nothing', () async {
              final (String name, FirebaseApp a1, FirebaseAuth fa1) =
                  await firstApp('t1');
              final Future<void> Function() close = await openWindow(a1, phase);
              expect(authIsOfItsApp(fa1), isFalse);
              await close();
              await nextApps(name, rules: rules, u3: u3);
            });

            test('T2 provider.uid in the window creates nothing', () async {
              final (String name, FirebaseApp a1, FirebaseAuth fa1) =
                  await firstApp('t2');
              final FlutterFireAuthTokenProvider p1 = providerFor(fa1, rules);
              await pump();
              await expectServes(p1, 'u1');
              final Future<void> Function() close = await openWindow(a1, phase);
              expect(p1.uid, isNull);
              expect(p1.isClosed, isTrue);
              await close();
              await nextApps(
                name,
                rules: rules,
                u3: u3,
                held: <FlutterFireAuthTokenProvider>[p1],
              );
            });

            test(
              'T3 a provider built in the window creates nothing (no provider '
              'once the app is gone)',
              () async {
                final (String name, FirebaseApp a1, FirebaseAuth fa1) =
                    await firstApp('t3');
                final Future<void> Function() close = await openWindow(
                  a1,
                  phase,
                );
                final FlutterFireAuthTokenProvider? pw = windowProvider(
                  fa1,
                  rules,
                  appGone: removeFirst && phase == Phase.platform,
                );
                await pump();
                await close();
                await nextApps(
                  name,
                  rules: rules,
                  u3: u3,
                  held: <FlutterFireAuthTokenProvider>[?pw],
                );
              },
            );

            test('T4 an idle provider through the delete creates '
                'nothing', () async {
              final (String name, FirebaseApp a1, FirebaseAuth fa1) =
                  await firstApp('t4');
              final FlutterFireAuthTokenProvider p1 = providerFor(fa1, rules);
              await pump();
              final Future<void> Function() close = await openWindow(a1, phase);
              await close();
              await nextApps(
                name,
                rules: rules,
                u3: u3,
                held: <FlutterFireAuthTokenProvider>[p1],
              );
            });

            test('T5 app code makes a FirebaseAuth in the window: p2, made on '
                'it in n#2, is closed in n#3', () async {
              final (String name, FirebaseApp a1, FirebaseAuth _) =
                  await firstApp('t5');
              final Future<void> Function() close = await openWindow(a1, phase);
              final FirebaseAuth faW = FirebaseAuth.instanceFor(app: a1);
              await close();
              await nextApps(name, rules: rules, u3: u3, own: false, kept: faW);
            });

            test('T8 a provider made in the window gives no token in n#2 and '
                'n#3 (no provider once the app is gone)', () async {
              final (String name, FirebaseApp a1, FirebaseAuth fa1) =
                  await firstApp('t8');
              final Future<void> Function() close = await openWindow(a1, phase);
              final FlutterFireAuthTokenProvider? pw = windowProvider(
                fa1,
                rules,
                appGone: removeFirst && phase == Phase.platform,
              );
              await pump();
              await close();
              expectClientsMade(
                name,
                1,
                reason: 'nothing made an Auth client in the window',
              );
              final FirebaseApp a2 = await make(name);
              final FirebaseAuth fa2 = FirebaseAuth.instanceFor(app: a2);
              await signIn(fa2, 'u2');
              if (pw != null) {
                await expectClosed(pw, reason: 'n#2');
              }
              await a2.delete();
              await pump();
              final FirebaseApp a3 = await make(name);
              if (u3) {
                await signIn(FirebaseAuth.instanceFor(app: a3), 'u3');
              }
              if (pw != null) {
                await expectClosed(pw, reason: 'n#3');
              }
              await a3.delete();
            });

            // The provider is used in the turn that calls a1.delete(): its check runs before firebase_auth has
            // disposed the FirebaseAuth, the rest of the call in the window.
            test('T13 same turn as the delete: a provider built', () async {
              final (String name, FirebaseApp a1, FirebaseAuth fa1) =
                  await firstApp('t13');
              late final FlutterFireAuthTokenProvider pw;
              final Future<void> Function() close = await openWindow(
                a1,
                phase,
                sameTurn: () => pw = providerFor(fa1, rules),
              );
              expect(pw.isClosed, isTrue, reason: 'in the window');
              expect(pw.uid, isNull);
              await close();
              await nextApps(
                name,
                rules: rules,
                u3: u3,
                held: <FlutterFireAuthTokenProvider>[pw],
              );
            });

            test('T13 same turn as the delete: getAccessToken', () async {
              final (String name, FirebaseApp a1, FirebaseAuth fa1) =
                  await firstApp('t13');
              final FlutterFireAuthTokenProvider p1 = providerFor(fa1, rules);
              await pump();
              await expectServes(p1, 'u1');
              late final Future<String> token;
              final Future<void> Function() close = await openWindow(
                a1,
                phase,
                sameTurn: () => token = tokenOf(p1),
              );
              expect(await token, 'closed');
              await close();
              await nextApps(
                name,
                rules: rules,
                u3: u3,
                held: <FlutterFireAuthTokenProvider>[p1],
              );
            });

            test('T13 same turn as the delete: waitForCurrentUser', () async {
              final (String name, FirebaseApp a1, FirebaseAuth fa1) =
                  await firstApp('t13');
              final FlutterFireAuthTokenProvider p1 = providerFor(fa1, rules);
              await pump();
              await expectServes(p1, 'u1');
              late final Future<Object?> waited;
              final Future<void> Function() close = await openWindow(
                a1,
                phase,
                sameTurn: () => waited = p1.waitForCurrentUser().then(
                  (_) => null,
                  onError: (Object error) => error,
                ),
              );
              expect(await waited, isA<FlutterFireAuthProviderClosedError>());
              await close();
              await nextApps(
                name,
                rules: rules,
                u3: u3,
                held: <FlutterFireAuthTokenProvider>[p1],
              );
            });
          });
        }
      }
    }
  }

  group('T10 live stays open', () {
    for (final Rules rules in Rules.values) {
      test('other listeners cancel, the user switches, then the delete '
          '(${rules.name} rules)', () async {
        final (_, FirebaseApp a1, FirebaseAuth fa1) = await firstApp('t10');
        final FlutterFireAuthTokenProvider p = providerFor(fa1, rules);
        await pump();
        final StreamSubscription<User?> l1 = fa1.idTokenChanges().listen(
          (_) {},
        );
        final StreamSubscription<User?> l2 = fa1.userChanges().listen((_) {});
        await pump();
        await l1.cancel();
        await l2.cancel();
        await pump();
        await expectServes(p, 'u1', reason: 'open after the others cancel');
        await fa1.signOut();
        await pump();
        await signIn(fa1, 'u4');
        await expectServes(p, 'u4', reason: 'follows the switch');
        await a1.delete();
        await pump();
        await expectClosed(p, reason: 'closed after the delete');
      });

      for (final bool isDefault in <bool>[false, true]) {
        test('an app whose delete failed keeps working '
            '(${isDefault ? '[DEFAULT]' : 'named'}, ${rules.name} '
            'rules)', () async {
          // The [DEFAULT] app exists once per process: only the first rules.
          if (isDefault && rules != Rules.values.first) {
            return;
          }
          final FirebaseApp a1 = isDefault
              ? await Firebase.initializeApp(options: optionsA)
              : await make(fresh('failed'));
          final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
          await signIn(fa1, 'u1');
          final FlutterFireAuthTokenProvider p1 = providerFor(fa1, rules);
          await pump();
          core.failNextDelete = true;
          await expectLater(a1.delete(), throwsA(isA<FirebaseException>()));
          await pump();
          // The app is still there, its FirebaseAuth was disposed: a new one serves it.
          expect(Firebase.app(a1.name), a1);
          final FirebaseAuth again = FirebaseAuth.instanceFor(app: a1);
          await signIn(again, 'u2');
          final FlutterFireAuthTokenProvider p2 = providerFor(again, rules);
          await pump();
          await expectServes(
            p2,
            'u2',
            reason: 'the app after the failed delete',
          );
          await expectClosed(p1, reason: 'the provider of the disposed one');
          await p2.dispose();
          await a1.delete();
        });
      }
    }
  });

  group('T12 n#2 made while the platform delete of n#1 is pending '
      '(remove-first core)', () {
    for (final Rules rules in Rules.values) {
      for (final bool reject in <bool>[false, true]) {
        test('${reject ? 'rejecting' : 'slow'} delete, ${rules.name} '
            'rules', () async {
          core.removeFirst = true;
          final (String name, FirebaseApp a1, FirebaseAuth fa1) =
              await firstApp('t12');
          final FlutterFireAuthTokenProvider p1 = providerFor(fa1, rules);
          await pump();
          final Completer<void> hold = Completer<void>();
          core.holdDelete = hold;
          core.failNextDelete = reject;
          final Future<void> deleting = app1Delete(a1);
          await pump();
          final FirebaseApp a2 = await make(name);
          final FirebaseAuth fa2 = FirebaseAuth.instanceFor(app: a2);
          await signIn(fa2, 'u2');
          final FlutterFireAuthTokenProvider p2 = providerFor(fa2, rules);
          await pump();
          await expectClosed(p1, reason: 'p1 while n#1 is pending');
          await expectServes(p2, 'u2', reason: 'p2 while n#1 is pending');
          core.holdDelete = null;
          hold.complete();
          await deleting;
          await pump();
          await expectClosed(p1, reason: 'p1 after the delete of n#1 ended');
          await expectServes(
            p2,
            'u2',
            reason: 'p2 after the delete of n#1 ended',
          );
          await a2.delete();
          await pump();
          final FirebaseApp a3 = await make(name);
          final FirebaseAuth fa3 = FirebaseAuth.instanceFor(app: a3);
          if (reject) {
            await signIn(fa3, 'u3');
          } else {
            // The end of n#1's delete made firebase_core forget the disposer of fa2, so firebase_auth keeps fa2
            // for the name; its client serves n#2 only.
            expect(identical(fa3, fa2), isTrue);
            await expectNoAuth(fa3, 'u3');
          }
          await expectClosed(p2, reason: 'p2 in n#3');
          await expectClosed(p1, reason: 'p1 in n#3');
          await a3.delete();
        });
      }
    }
  });

  group('the bridge creates a FirebaseAuth only for the current app', () {
    test(
      'a deleted source is refused, and nothing is created for it',
      () async {
        final String name = fresh('bridge-gone');
        final FirebaseApp a1 = await make(name);
        await a1.delete();
        await expectLater(
          FlutterFireBridge.firestore(app: a1),
          throwsA(isA<StateError>()),
        );
        final FirebaseApp a2 = await make(name);
        expect(a2.getService<FirebaseAuth>(), isNull);
        final FirebaseAuth fa2 = FirebaseAuth.instanceFor(app: a2);
        expect(isOwnAuthOf(a2, fa2), isTrue);
        await a2.delete();
      },
    );

    test('a source whose options are not those of the current app is refused, '
        'and nothing is created', () async {
      final String name = fresh('bridge-options');
      final FirebaseApp a1 = await make(name);
      await a1.delete();
      final FirebaseApp a2 = await make(name, optionsB);
      await expectLater(
        FlutterFireBridge.firestore(app: a1),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('other options'),
          ),
        ),
      );
      expect(a2.getService<FirebaseAuth>(), isNull);
      final FirebaseAuth fa2 = FirebaseAuth.instanceFor(app: a2);
      expect(isOwnAuthOf(a2, fa2), isTrue);
      await a2.delete();
    });

    test('a source in the platform phase of its delete (remove-first) is '
        'refused, and nothing is created', () async {
      core.removeFirst = true;
      final String name = fresh('bridge-window');
      final FirebaseApp a1 = await make(name);
      final Future<void> Function() close = await openWindow(
        a1,
        Phase.platform,
      );
      await expectLater(
        FlutterFireBridge.firestore(app: a1),
        throwsA(isA<StateError>()),
      );
      await close();
      final FirebaseApp a2 = await make(name);
      final FirebaseAuth fa2 = FirebaseAuth.instanceFor(app: a2);
      expect(isOwnAuthOf(a2, fa2), isTrue);
      await a2.delete();
    });
  });
}

Future<void> app1Delete(FirebaseApp app) =>
    app.delete().catchError((Object _) {});
