// #485: a FlutterFireAuthTokenProvider made for a FirebaseAuth has the identity of its app, or it is not made;
// and FlutterFireBridge.firestore reuses a provider only for the app it was made for, with the options it was
// made with. The cases are B1 to B11 of the design note of 2026-12-17 (B5 also runs in Chrome, B12 is in
// cloud_firestore_dart_platform).
//
// Real firebase_core (Firebase.initializeApp, FirebaseApp.delete), real firebase_auth (FirebaseAuth.instanceFor,
// currentUser, idTokenChanges, User.getIdToken), the real provider and bridge. The fakes are at the platform
// edge: the cores of support/ and NamedAuth, a FirebaseAuthPlatform that keeps its user by app name as the
// native plugins do. On such a platform a FirebaseAuth kept from an earlier app of a name shows the user of the
// next one, which is what a provider without the identity of its app handed to Firestore.

@TestOn('vm')
library;

import 'dart:async';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart'
    show FirebaseFirestore;
import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart';
import 'package:cloud_firestore_dart_flutterfire/src/options.dart'
    show existingDartApp;
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart'
    show FirebaseAuthPlatform;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/cores.dart';
import 'support/harness.dart';
import 'support/named_auth.dart';
import 'support/window_core.dart';

const FirebaseOptions optionsC = FirebaseOptions(
  apiKey: 'key-c',
  appId: '1:3:web:c',
  messagingSenderId: '3',
  projectId: 'demo-c',
);

const Duration _ready = Duration(milliseconds: 200);

class _Hold implements FirebaseService {}

/// A WindowCore whose lookup of an app throws [broken] while it is set.
class _BrokenCore extends WindowCore {
  Error? broken;

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) {
    final Error? error = broken;
    if (error != null) {
      throw error;
    }
    return super.app(name);
  }
}

/// A FirebaseAuth whose `app` cannot be read, and which counts what it is asked.
class _NoAppAuth extends Fake implements FirebaseAuth {
  final StateError error = StateError('this fake has no app');
  int asked = 0;

  @override
  FirebaseApp get app => throw error;

  @override
  User? get currentUser {
    asked++;
    return null;
  }

  @override
  Stream<User?> idTokenChanges() {
    asked++;
    return const Stream<User?>.empty();
  }
}

class _User implements IdTokenUser {
  _User(this.uid);

  @override
  final String uid;

  @override
  Future<String?> getIdToken({required bool forceRefresh}) async =>
      'token-of-$uid';
}

final WindowCore windowCore = WindowCore();
final NoIdentityCore noIdentityCore = NoIdentityCore();
int _names = 0;

String fresh(String tag) => '$tag-${++_names}';

Matcher _refusal(String code, {bool ofBridge = true}) {
  TypeMatcher<FirebaseException> matcher = isA<FirebaseException>().having(
    (FirebaseException e) => e.code,
    'code',
    code,
  );
  if (ofBridge) {
    matcher = matcher.having(
      (FirebaseException e) => e.plugin,
      'plugin',
      'cloud_firestore_dart_flutterfire',
    );
  }
  return matcher;
}

/// The refusal of the bridge for a core that gives no identity of the app, or the identity of another app.
final Matcher isUnsupportedCore = _refusal('unsupported-core');

/// `no-app`, from whichever package found the app missing.
final Matcher isNoApp = _refusal('no-app', ofBridge: false);

Matcher isStateErrorWith(String text) => isA<StateError>().having(
  (StateError e) => e.message,
  'message',
  contains(text),
);

/// Runs [action] and returns what it threw, or null.
Future<Object?> attempt(FutureOr<Object?> Function() action) async {
  try {
    await action();
    return null;
  } on Object catch (error) {
    return error;
  }
}

/// Starts the delete of [app] held in its dispose phase (firebase_auth has dropped the FirebaseAuth of the app,
/// the app is still there) and returns in that window; the result ends the window and waits for the delete.
Future<Future<void> Function()> openDisposeWindow(FirebaseApp app) async {
  final Completer<void> hold = Completer<void>();
  app.registerService<_Hold>(_Hold(), dispose: (_) => hold.future);
  final Future<void> deleting = app.delete();
  Future<void> close() async {
    if (!hold.isCompleted) {
      hold.complete();
    }
    await deleting;
    await pump();
  }

  addTearDown(() => close().catchError((Object _) {}));
  await pump();
  return close;
}

/// The property of #485: [provider] is closed and has neither the uid nor a token of [uid], the user of a later
/// app of its name.
Future<void> expectNeverServes(
  dart.AuthTokenProvider provider,
  String uid, {
  required String reason,
}) async {
  expect(provider.uid, isNot(uid), reason: '$reason: the uid');
  if (provider is FlutterFireAuthTokenProvider) {
    expect(await tokenOf(provider), isNot(uid), reason: '$reason: the token');
    expect(provider.isClosed, isTrue, reason: '$reason: closed');
  }
}

/// Expects [provider] to be open and to serve [uid]: its uid and the `sub` of its token.
Future<void> expectUser(
  dart.AuthTokenProvider provider,
  String uid, {
  String? reason,
}) async {
  expect(provider, isA<FlutterFireAuthTokenProvider>(), reason: reason);
  final FlutterFireAuthTokenProvider own =
      provider as FlutterFireAuthTokenProvider;
  expect(own.isClosed, isFalse, reason: reason);
  expect(own.uid, uid, reason: reason);
  expect(await tokenOf(own), uid, reason: reason);
}

/// The firebase_app_dart apps a FlutterFire app called [name] maps to.
List<dart.FirebaseApp> dartAppsOf(String name) => <dart.FirebaseApp>[
  for (final dart.FirebaseApp app in dart.Firebase.apps)
    if (app.name == name.trim()) app,
];

/// Deletes the firebase_app_dart app of [name] when the test ends.
void deleteDartAppAtEnd(String name) {
  addTearDown(() async {
    for (final dart.FirebaseApp app in dartAppsOf(name)) {
      await app.delete().catchError((Object _) {});
    }
  });
}

/// Deletes the FlutterFire app of [name] when the test ends, when it is still there.
void deleteAppAtEnd(String name) {
  addTearDown(() async {
    try {
      await Firebase.app(name).delete();
    } on Object {
      // Gone already.
    }
  });
}

void main() {
  setUpAll(() {
    useCore(windowCore);
    FirebaseAuthPlatform.instance = NamedAuth();
    // B3. The resolver is fixed for the process by the first HostAuth.resolve.
    FlutterFireBridge.useAuthForAdapters();
  });
  tearDown(() => useCore(windowCore));

  group('B1 a provider on a core without identity', () {
    for (final Rules rules in Rules.values) {
      test('made in the dispose window of n#1 (${rules.name} rules): '
          'refused, the FirebaseAuth not asked; nothing has the uid or a '
          'token of u2 in n#2 or of u3 in n#3', () async {
        useCore(noIdentityCore);
        final String name = fresh('b1');
        deleteAppAtEnd(name);
        final FirebaseApp a1 = await make(name);
        final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
        NamedAuth.signIn(name, 'u1');
        expect(fa1.currentUser?.uid, 'u1');

        final Future<void> Function() close = await openDisposeWindow(a1);
        final FirebaseAuth faW = FirebaseAuth.instanceFor(app: a1);
        expect(identical(faW, fa1), isFalse, reason: 'made in the window');
        final int askedBefore = NamedAuth.asked;
        FlutterFireAuthTokenProvider? made;
        final Object? refused = await attempt(
          () => made = providerFor(faW, rules),
        );
        final int askedAfter = NamedAuth.asked;
        await pump();
        await close();
        if (rules == Rules.platform) {
          // The native plugin forgets the user of a deleted app.
          NamedAuth.signIn(name, null);
          await pump();
        }
        // Under the web rules nothing touches the provider between n#1 and n#2: a use while no app of the name
        // exists closed an unbound provider through the lookup, and hid the hole.

        final FirebaseApp a2 = await make(name, optionsB);
        expect(
          identical(FirebaseAuth.instanceFor(app: a2), faW),
          isTrue,
          reason: 'firebase_auth keeps the FirebaseAuth of the window for n#2',
        );
        NamedAuth.signIn(name, 'u2');
        await pump();
        final FlutterFireAuthTokenProvider? provider = made;
        if (provider != null) {
          await expectNeverServes(provider, 'u2', reason: 'n#2');
        }
        await a2.delete();
        await pump();

        await make(name);
        NamedAuth.signIn(name, 'u3');
        await pump();
        if (provider != null) {
          await expectNeverServes(provider, 'u3', reason: 'n#3');
        }

        expect(refused, isUnsupportedCore);
        expect(made, isNull);
        expect(
          askedAfter,
          askedBefore,
          reason: 'refused before the FirebaseAuth was asked',
        );
      });

      test('made for a live app (${rules.name} rules): refused, the '
          'FirebaseAuth not asked', () async {
        useCore(noIdentityCore);
        final String name = fresh('b1-live');
        deleteAppAtEnd(name);
        final FirebaseApp a1 = await make(name);
        final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
        final int askedBefore = NamedAuth.asked;
        expect(() => providerFor(fa1, rules), throwsA(isUnsupportedCore));
        expect(NamedAuth.asked, askedBefore);
      });
    }
  });

  group('B2 FlutterFireBridge.firestore on a core without identity', () {
    test('in the dispose window of n#1: refused twice, no firebase_app_dart '
        'app; nothing of the name has the uid or a token of u2 in '
        'n#2', () async {
      useCore(noIdentityCore);
      final String name = fresh('b2');
      deleteAppAtEnd(name);
      deleteDartAppAtEnd(name);
      final FirebaseApp a1 = await make(name);
      FirebaseAuth.instanceFor(app: a1);
      NamedAuth.signIn(name, 'u1');
      final Future<void> Function() close = await openDisposeWindow(a1);
      final Object? refused = await attempt(
        () => FlutterFireBridge.firestore(app: a1, readyTimeout: _ready),
      );
      final dart.FirebaseApp? afterFirst = existingDartApp(name);
      final Object? again = await attempt(
        () => FlutterFireBridge.firestore(app: a1, readyTimeout: _ready),
      );
      await close();
      NamedAuth.signIn(name, null);
      await pump();

      final FirebaseApp a2 = await make(name, optionsB);
      FirebaseAuth.instanceFor(app: a2);
      NamedAuth.signIn(name, 'u2');
      await pump();
      for (final dart.FirebaseApp dartApp in dartAppsOf(name)) {
        await expectNeverServes(
          dartApp.authProvider,
          'u2',
          reason:
              'the firebase_app_dart app of project '
              '${dartApp.options.projectId}, in n#2',
        );
      }

      expect(refused, isUnsupportedCore);
      expect(afterFirst, isNull, reason: 'nothing was made');
      expect(again, isUnsupportedCore);
      expect(existingDartApp(name), isNull);
    });

    test('for a live app: refused twice, no firebase_app_dart app', () async {
      useCore(noIdentityCore);
      final String name = fresh('b2-live');
      deleteAppAtEnd(name);
      deleteDartAppAtEnd(name);
      final FirebaseApp a1 = await make(name);
      NamedAuth.signIn(name, 'u1');
      final int askedBefore = NamedAuth.asked;
      await expectLater(
        FlutterFireBridge.firestore(app: a1, readyTimeout: _ready),
        throwsA(isUnsupportedCore),
      );
      expect(existingDartApp(name), isNull);
      await expectLater(
        FlutterFireBridge.firestore(app: a1, readyTimeout: _ready),
        throwsA(isUnsupportedCore),
      );
      expect(existingDartApp(name), isNull);
      expect(NamedAuth.asked, askedBefore);
    });

    test('a firebase_app_dart app that exists without a provider is left '
        'untouched: no token provider, no App Check provider', () async {
      useCore(noIdentityCore);
      final String name = fresh('b2-existing');
      deleteAppAtEnd(name);
      deleteDartAppAtEnd(name);
      final FirebaseApp a1 = await make(name);
      NamedAuth.signIn(name, 'u1');
      final dart.FirebaseApp dartApp = FlutterFireBridge.app(app: a1);
      expect(identical(dartApp.authProvider, dartApp), isTrue);
      final FlutterFireAppCheckProvider appCheck = FlutterFireAppCheckProvider(
        getToken: (bool forceRefresh) async => 'app-check',
        onTokenChange: const Stream<String?>.empty(),
      );
      await expectLater(
        FlutterFireBridge.firestore(
          app: a1,
          appCheckProvider: appCheck,
          readyTimeout: _ready,
        ),
        throwsA(isUnsupportedCore),
      );
      expect(
        identical(dartApp.authProvider, dartApp),
        isTrue,
        reason: 'no token provider was set',
      );
      expect(dartApp.appCheckProvider, isNull);
    });
  });

  test('B3 the default user of useAuthForAdapters on a core without '
      'identity: HostAuth.resolve throws unsupported-core, it does not '
      'answer "no user"', () async {
    useCore(noIdentityCore);
    final String name = fresh('b3');
    deleteAppAtEnd(name);
    final FirebaseApp a1 = await make(name);
    NamedAuth.signIn(name, 'u1');
    final int askedBefore = NamedAuth.asked;
    expect(() => dart.HostAuth.resolve(a1), throwsA(isUnsupportedCore));
    expect(NamedAuth.asked, askedBefore);
  });

  group('B4 an error of the app lookup goes on as it is', () {
    test('a FirebaseAuth whose app throws: its error, nothing asked', () {
      final _NoAppAuth auth = _NoAppAuth();
      expect(
        () => FlutterFireAuthTokenProvider(auth),
        throwsA(same(auth.error)),
      );
      expect(auth.asked, 0);
    });

    for (final Rules rules in Rules.values) {
      test('a core whose Firebase.app throws a StateError (${rules.name} '
          'rules): that error, nothing asked', () async {
        final _BrokenCore broken = _BrokenCore();
        useCore(broken);
        final String name = fresh('b4');
        final FirebaseApp a1 = await make(name);
        final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
        NamedAuth.signIn(name, 'u1');
        final StateError error = StateError('the core cannot say');
        broken.broken = error;
        addTearDown(() => broken.broken = null);
        final int askedBefore = NamedAuth.asked;
        expect(() => providerFor(fa1, rules), throwsA(same(error)));
        expect(NamedAuth.asked, askedBefore);
        broken.broken = null;
        await a1.delete();
      });
    }
  });

  group('B5 the identity is of another app', () {
    for (final Rules rules in Rules.values) {
      test('Firebase holds one core, FirebasePlatform.instance is another, '
          'both have the name with other options (${rules.name} rules): '
          'unsupported-core, nothing asked', () async {
        final WindowCore x = WindowCore();
        final WindowCore y = WindowCore();
        Firebase.delegatePackingProperty = x;
        FirebasePlatform.instance = y;
        final String name = fresh('b5');
        final FirebaseApp a1 = await make(name);
        await y.initializeApp(name: name, options: optionsB);
        final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
        NamedAuth.signIn(name, 'u1');
        final int askedBefore = NamedAuth.asked;
        expect(() => providerFor(fa1, rules), throwsA(isUnsupportedCore));
        expect(NamedAuth.asked, askedBefore);
        await a1.delete();
      });

      test('the same, and the core that is asked has no app of the name '
          '(${rules.name} rules): no-app, nothing asked', () async {
        final WindowCore x = WindowCore();
        Firebase.delegatePackingProperty = x;
        FirebasePlatform.instance = WindowCore();
        final String name = fresh('b5-none');
        final FirebaseApp a1 = await make(name);
        final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
        NamedAuth.signIn(name, 'u1');
        final int askedBefore = NamedAuth.asked;
        expect(() => providerFor(fa1, rules), throwsA(isNoApp));
        expect(NamedAuth.asked, askedBefore);
        await a1.delete();
      });
    }

    test('control: both cores have the name with equal options: a '
        'provider', () async {
      // Not closed by #485, as in #484: equal twins cannot be told apart.
      final WindowCore x = WindowCore();
      final WindowCore y = WindowCore();
      Firebase.delegatePackingProperty = x;
      FirebasePlatform.instance = y;
      final String name = fresh('b5-twin');
      final FirebaseApp a1 = await make(name);
      await y.initializeApp(name: name, options: optionsA);
      NamedAuth.signIn(name, 'u1');
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(FirebaseAuth.instanceFor(app: a1));
      await pump();
      await expectUser(provider, 'u1');
      await provider.dispose();
      await a1.delete();
    });
  });

  group('B6 options at reuse', () {
    test('a core with one object per name: the app is removed without '
        'FirebaseApp.delete and made again with other options; '
        'firestore(app: a2) closes the provider of n#1 and throws', () async {
      final OneObjectCore core = OneObjectCore();
      useCore(core);
      final String name = fresh('b6');
      deleteDartAppAtEnd(name);
      final FirebaseApp a1 = await make(name);
      final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
      NamedAuth.signIn(name, 'u1');
      await FlutterFireBridge.firestore(app: a1, readyTimeout: _ready);
      final dart.FirebaseApp dartApp = existingDartApp(name)!;
      final dart.AuthTokenProvider held = dartApp.authProvider;
      await expectUser(held, 'u1', reason: 'control: n#1 serves u1');

      // n#2 under the same object, without a delete: firebase_auth keeps fa1 for the name.
      core.replace(name, optionsB);
      final FirebaseApp a2 = Firebase.app(name);
      expect(a2.options, optionsB);
      expect(identical(FirebaseAuth.instanceFor(app: a2), fa1), isTrue);
      NamedAuth.signIn(name, 'u2');
      await pump();

      await expectLater(
        FlutterFireBridge.firestore(app: a2, readyTimeout: _ready),
        throwsA(isStateErrorWith('is closed')),
      );
      expect(dartApp.options.projectId, 'demo-a');
      await expectNeverServes(
        held,
        'u2',
        reason: 'the provider of the firebase_app_dart app of project A',
      );
      await expectClosed(held as FlutterFireAuthTokenProvider);
    });

    test('the app of the provider is gone at reuse (removed without '
        'FirebaseApp.delete): closed, firestore throws', () async {
      final OneObjectCore core = OneObjectCore();
      useCore(core);
      final String nameA = fresh('b6-a');
      final String nameB = fresh('b6-b');
      deleteDartAppAtEnd(nameA);
      final FirebaseApp a = await make(nameA);
      final FirebaseApp b = await make(nameB);
      final FirebaseAuth authOfB = FirebaseAuth.instanceFor(app: b);
      NamedAuth.signIn(nameB, 'user-of-b');
      await FlutterFireBridge.firestore(
        app: a,
        auth: authOfB,
        readyTimeout: _ready,
      );
      final dart.AuthTokenProvider held = existingDartApp(nameA)!.authProvider;
      await expectUser(held, 'user-of-b');
      core.remove(nameB);
      await expectLater(
        FlutterFireBridge.firestore(
          app: a,
          auth: authOfB,
          readyTimeout: _ready,
        ),
        throwsA(isStateErrorWith('is closed')),
      );
      await expectClosed(held as FlutterFireAuthTokenProvider);
    });
  });

  group('B8 firestore(app: A, auth: authOfB)', () {
    test('control, on a WindowCore: twice the same instance, the provider '
        'open with the user of B', () async {
      final String nameA = fresh('b8-a');
      final String nameB = fresh('b8-b');
      deleteAppAtEnd(nameA);
      deleteAppAtEnd(nameB);
      deleteDartAppAtEnd(nameA);
      final FirebaseApp a = await make(nameA);
      final FirebaseApp b = await make(nameB, optionsB);
      final FirebaseAuth authOfB = FirebaseAuth.instanceFor(app: b);
      NamedAuth.signIn(nameA, 'user-of-a');
      NamedAuth.signIn(nameB, 'user-of-b');
      final FirebaseFirestore first = await FlutterFireBridge.firestore(
        app: a,
        auth: authOfB,
        readyTimeout: _ready,
      );
      final FirebaseFirestore second = await FlutterFireBridge.firestore(
        app: a,
        auth: authOfB,
        readyTimeout: _ready,
      );
      expect(identical(first, second), isTrue);
      await expectUser(existingDartApp(nameA)!.authProvider, 'user-of-b');
    });

    /// A and B on a core with one object per name, and the Firestore of A with the user of B.
    Future<
      (
        OneObjectCore,
        String nameA,
        String nameB,
        FirebaseAuth authOfB,
        dart.AuthTokenProvider held,
      )
    >
    setUpPair() async {
      final OneObjectCore core = OneObjectCore();
      useCore(core);
      final String nameA = fresh('b8-a');
      final String nameB = fresh('b8-b');
      deleteDartAppAtEnd(nameA);
      final FirebaseApp a = await make(nameA);
      final FirebaseApp b = await make(nameB, optionsB);
      final FirebaseAuth authOfB = FirebaseAuth.instanceFor(app: b);
      NamedAuth.signIn(nameA, 'user-of-a');
      NamedAuth.signIn(nameB, 'user-of-b');
      await FlutterFireBridge.firestore(
        app: a,
        auth: authOfB,
        readyTimeout: _ready,
      );
      final dart.AuthTokenProvider held = existingDartApp(nameA)!.authProvider;
      await expectUser(held, 'user-of-b');
      return (core, nameA, nameB, authOfB, held);
    }

    test('the options of B change: the provider, which is of B, is '
        'closed', () async {
      final (
        OneObjectCore core,
        String nameA,
        String nameB,
        FirebaseAuth authOfB,
        dart.AuthTokenProvider held,
      ) = await setUpPair();
      core.replace(nameB, optionsC);
      NamedAuth.signIn(nameB, 'next-user-of-b');
      await pump();
      await expectLater(
        FlutterFireBridge.firestore(
          app: Firebase.app(nameA),
          auth: authOfB,
          readyTimeout: _ready,
        ),
        throwsA(isStateErrorWith('is closed')),
      );
      await expectNeverServes(held, 'next-user-of-b', reason: 'B changed');
      await expectClosed(held as FlutterFireAuthTokenProvider);
    });

    test('the options of A change: the error of the firebase_app_dart app, '
        'and the provider, which is of B, is untouched', () async {
      final (
        OneObjectCore core,
        String nameA,
        String _,
        FirebaseAuth authOfB,
        dart.AuthTokenProvider held,
      ) = await setUpPair();
      core.replace(nameA, optionsC);
      await expectLater(
        FlutterFireBridge.firestore(
          app: Firebase.app(nameA),
          auth: authOfB,
          readyTimeout: _ready,
        ),
        throwsA(isStateErrorWith('other options')),
      );
      await expectUser(held, 'user-of-b', reason: 'B did not change');
    });
  });

  group('B9 a provider is reused only for the app it was made for', () {
    test('apps "x" and " x" with equal options map to one firebase_app_dart '
        'app: the second is refused, the provider of "x" stays open with '
        'its own user', () async {
      final String name = fresh('b9');
      final String spacedName = ' $name';
      deleteAppAtEnd(name);
      deleteAppAtEnd(spacedName);
      deleteDartAppAtEnd(name);
      final FirebaseApp x = await make(name);
      final FirebaseApp spaced = await make(spacedName);
      FirebaseAuth.instanceFor(app: x);
      FirebaseAuth.instanceFor(app: spaced);
      NamedAuth.signIn(name, 'user-of-x');
      NamedAuth.signIn(spacedName, 'user-of-spaced');
      await FlutterFireBridge.firestore(app: x, readyTimeout: _ready);
      final dart.FirebaseApp dartApp = existingDartApp(name)!;
      expect(identical(existingDartApp(spacedName), dartApp), isTrue);
      await expectLater(
        FlutterFireBridge.firestore(app: spaced, readyTimeout: _ready),
        throwsA(isA<StateError>()),
      );
      await expectUser(dartApp.authProvider, 'user-of-x');
      // The app the provider was made for is still served.
      await FlutterFireBridge.firestore(app: x, readyTimeout: _ready);
      await expectUser(dartApp.authProvider, 'user-of-x');
    });

    /// "x" and " x" with equal options, each with its user.
    Future<(FirebaseApp x, FirebaseApp spaced, String name, String spacedName)>
    setUpTwins() async {
      final String name = fresh('b9-twin');
      final String spacedName = ' $name';
      deleteAppAtEnd(name);
      deleteAppAtEnd(spacedName);
      deleteDartAppAtEnd(name);
      final FirebaseApp x = await make(name);
      final FirebaseApp spaced = await make(spacedName);
      FirebaseAuth.instanceFor(app: x);
      FirebaseAuth.instanceFor(app: spaced);
      NamedAuth.signIn(name, 'user-of-x');
      NamedAuth.signIn(spacedName, 'user-of-spaced');
      return (x, spaced, name, spacedName);
    }

    test('the other order: firestore(app: " x"), then firestore(app: "x") is '
        'refused, and the provider serves the user of " x" (the provider '
        'keeps its name untrimmed)', () async {
      final (FirebaseApp x, FirebaseApp spaced, String name, _) =
          await setUpTwins();
      await FlutterFireBridge.firestore(app: spaced, readyTimeout: _ready);
      final dart.FirebaseApp dartApp = existingDartApp(name)!;
      expect(dartApp.name, name, reason: 'firebase_app_dart trims');
      await expectLater(
        FlutterFireBridge.firestore(app: x, readyTimeout: _ready),
        throwsA(isA<StateError>()),
      );
      await expectUser(dartApp.authProvider, 'user-of-spaced');
      await FlutterFireBridge.firestore(app: spaced, readyTimeout: _ready);
      await expectUser(dartApp.authProvider, 'user-of-spaced');
    });

    test('outside firestore(): after firestore(app: "x"), '
        'FlutterFireBridge.app(app: " x"), dartAppFor(" x", ...) and '
        'waitForCurrentUser(app: " x") are refused, so " x" gets neither the '
        'firebase_app_dart app nor the provider of "x"', () async {
      final (
        FirebaseApp x,
        FirebaseApp spaced,
        String name,
        String spacedName,
      ) = await setUpTwins();
      await FlutterFireBridge.firestore(app: x, readyTimeout: _ready);
      final dart.FirebaseApp dartApp = existingDartApp(name)!;
      final Matcher refused = throwsA(
        allOf(isStateErrorWith('"$name"'), isStateErrorWith('"$spacedName"')),
      );
      expect(() => FlutterFireBridge.app(app: spaced), refused);
      expect(() => dartAppFor(spacedName, spaced.options), refused);
      expect(() => FlutterFireBridge.waitForCurrentUser(app: spaced), refused);
      // Also with the auth of "x": the firebase_app_dart app is the one of "x".
      await expectLater(
        FlutterFireBridge.firestore(
          app: spaced,
          auth: FirebaseAuth.instanceFor(app: x),
          readyTimeout: _ready,
        ),
        refused,
      );
      // "x" is served as before.
      expect(identical(FlutterFireBridge.app(app: x), dartApp), isTrue);
      await FlutterFireBridge.waitForCurrentUser(app: x);
      await expectUser(dartApp.authProvider, 'user-of-x');
    });

    test('the same in the other order: after firestore(app: " x"), "x" is '
        'refused by app(), dartAppFor and waitForCurrentUser', () async {
      final (
        FirebaseApp x,
        FirebaseApp spaced,
        String name,
        String spacedName,
      ) = await setUpTwins();
      await FlutterFireBridge.firestore(app: spaced, readyTimeout: _ready);
      final dart.FirebaseApp dartApp = existingDartApp(name)!;
      final Matcher refused = throwsA(
        allOf(isStateErrorWith('"$name"'), isStateErrorWith('"$spacedName"')),
      );
      expect(() => FlutterFireBridge.app(app: x), refused);
      expect(() => dartAppFor(name, x.options), refused);
      expect(() => FlutterFireBridge.waitForCurrentUser(app: x), refused);
      expect(identical(FlutterFireBridge.app(app: spaced), dartApp), isTrue);
      await FlutterFireBridge.waitForCurrentUser(app: spaced);
      await expectUser(dartApp.authProvider, 'user-of-spaced');
    });

    test(
      'an empty slot: FlutterFireBridge.app(app: " x") first makes the '
      'firebase_app_dart app the one of " x"; firestore(app: "x") is '
      'refused and makes no provider, firestore(app: " x") is served',
      () async {
        final (FirebaseApp x, FirebaseApp spaced, String name, _) =
            await setUpTwins();
        final dart.FirebaseApp dartApp = FlutterFireBridge.app(app: spaced);
        final int asked = NamedAuth.asked;
        await expectLater(
          FlutterFireBridge.firestore(app: x, readyTimeout: _ready),
          throwsA(isA<StateError>()),
        );
        expect(identical(dartApp.authProvider, dartApp), isTrue);
        expect(NamedAuth.asked, asked, reason: 'no provider was made for "x"');
        await FlutterFireBridge.firestore(app: spaced, readyTimeout: _ready);
        expect(identical(existingDartApp(name), dartApp), isTrue);
        await expectUser(dartApp.authProvider, 'user-of-spaced');
      },
    );

    test('a firebase_app_dart app that this package did not make, with both '
        '"x" and " x" there: refused for both, since nothing says whose it '
        'is; with one of them alone it is used', () async {
      final (
        FirebaseApp x,
        FirebaseApp spaced,
        String name,
        String spacedName,
      ) = await setUpTwins();
      final dart.FirebaseApp foreign = dart.FirebaseApp.withOptions(
        firebaseOptionsFromFlutterFire(x.options),
        name: name,
      );
      final Matcher refused = throwsA(
        allOf(isStateErrorWith('"$name"'), isStateErrorWith('"$spacedName"')),
      );
      for (final FirebaseApp app in <FirebaseApp>[x, spaced]) {
        expect(() => FlutterFireBridge.app(app: app), refused);
        await expectLater(
          FlutterFireBridge.firestore(app: app, readyTimeout: _ready),
          refused,
        );
        expect(() => FlutterFireBridge.waitForCurrentUser(app: app), refused);
      }
      expect(identical(foreign.authProvider, foreign), isTrue);
      await spaced.delete();
      await pump();
      await FlutterFireBridge.firestore(app: x, readyTimeout: _ready);
      await expectUser(foreign.authProvider, 'user-of-x');
    });

    /// A and B on the WindowCore, each with its user.
    Future<(FirebaseApp a, FirebaseAuth authOfB, String nameA, String nameB)>
    setUpPair() async {
      final String nameA = fresh('b9-a');
      final String nameB = fresh('b9-b');
      deleteAppAtEnd(nameA);
      deleteAppAtEnd(nameB);
      deleteDartAppAtEnd(nameA);
      final FirebaseApp a = await make(nameA);
      final FirebaseApp b = await make(nameB, optionsB);
      FirebaseAuth.instanceFor(app: a);
      final FirebaseAuth authOfB = FirebaseAuth.instanceFor(app: b);
      NamedAuth.signIn(nameA, 'user-of-a');
      NamedAuth.signIn(nameB, 'user-of-b');
      return (a, authOfB, nameA, nameB);
    }

    test('firestore(app: A), then firestore(app: A, auth: authOfB): refused, '
        'the provider of A stays open with its own user', () async {
      final (FirebaseApp a, FirebaseAuth authOfB, String nameA, String nameB) =
          await setUpPair();
      await FlutterFireBridge.firestore(app: a, readyTimeout: _ready);
      final dart.AuthTokenProvider held = existingDartApp(nameA)!.authProvider;
      await expectLater(
        FlutterFireBridge.firestore(
          app: a,
          auth: authOfB,
          readyTimeout: _ready,
        ),
        throwsA(
          allOf(
            isStateErrorWith('"$nameA"'),
            isStateErrorWith('"$nameB"'),
            isStateErrorWith('auth:'),
          ),
        ),
      );
      expect(identical(existingDartApp(nameA)!.authProvider, held), isTrue);
      await expectUser(held, 'user-of-a');
    });

    test('firestore(app: A, auth: authOfB), then firestore(app: A): refused '
        'with a text that names both apps and says to pass the same auth, '
        'the provider of B stays open with its own user', () async {
      final (FirebaseApp a, FirebaseAuth authOfB, String nameA, String nameB) =
          await setUpPair();
      await FlutterFireBridge.firestore(
        app: a,
        auth: authOfB,
        readyTimeout: _ready,
      );
      final dart.AuthTokenProvider held = existingDartApp(nameA)!.authProvider;
      await expectLater(
        FlutterFireBridge.firestore(app: a, readyTimeout: _ready),
        throwsA(
          allOf(
            isStateErrorWith('"$nameA"'),
            isStateErrorWith('"$nameB"'),
            isStateErrorWith('the same auth:'),
          ),
        ),
      );
      expect(identical(existingDartApp(nameA)!.authProvider, held), isTrue);
      await expectUser(held, 'user-of-b');
    });
  });

  test(
    'a firebase_app_dart app that cannot be made (no appId): the provider '
    'made for it is closed and no longer listens to the FirebaseAuth',
    () async {
      final String name = fresh('no-app-id');
      deleteAppAtEnd(name);
      final FirebaseApp a1 = await make(
        name,
        const FirebaseOptions(
          apiKey: 'key',
          appId: '',
          messagingSenderId: '1',
          projectId: 'demo-a',
        ),
      );
      FirebaseAuth.instanceFor(app: a1);
      NamedAuth.signIn(name, 'u1');
      final int listens = NamedAuth.listens;
      final int listening = NamedAuth.listening;
      await expectLater(
        FlutterFireBridge.firestore(app: a1, readyTimeout: _ready),
        // An assert of firebase_app_dart in a debug build, an ArgumentError in a release build.
        throwsA(anything),
      );
      await pump();
      expect(NamedAuth.listens, listens + 1, reason: 'the provider was made');
      expect(NamedAuth.listening, listening, reason: 'and listens no longer');
      expect(existingDartApp(name), isNull);
    },
  );

  test('B10 a fromSource provider in the slot is not checked: firestore '
      'returns the same instance twice, also with the auth of another app, '
      'and the provider stays open', () async {
    final String name = fresh('b10');
    final String other = fresh('b10-other');
    deleteAppAtEnd(name);
    deleteAppAtEnd(other);
    deleteDartAppAtEnd(name);
    final FirebaseApp a1 = await make(name);
    final FirebaseApp b = await make(other, optionsB);
    final StreamController<IdTokenUser?> changes =
        StreamController<IdTokenUser?>.broadcast();
    addTearDown(changes.close);
    final _User alice = _User('alice');
    final FlutterFireAuthTokenProvider provider =
        FlutterFireAuthTokenProvider.fromSource(
          currentUser: () => alice,
          idTokenChanges: changes.stream,
        );
    dartAppFor(name, a1.options, authProvider: provider);
    final FirebaseFirestore first = await FlutterFireBridge.firestore(
      app: a1,
      readyTimeout: _ready,
    );
    final FirebaseFirestore second = await FlutterFireBridge.firestore(
      app: a1,
      readyTimeout: _ready,
    );
    final FirebaseFirestore third = await FlutterFireBridge.firestore(
      app: a1,
      auth: FirebaseAuth.instanceFor(app: b),
      readyTimeout: _ready,
    );
    expect(identical(first, second), isTrue);
    expect(identical(first, third), isTrue);
    expect(identical(existingDartApp(name)!.authProvider, provider), isTrue);
    expect(provider.isClosed, isFalse);
    expect(provider.uid, 'alice');
  });

  group('B11 a FirebaseAuth whose app is gone', () {
    for (final Rules rules in Rules.values) {
      test('the constructor throws no-app, and the FirebaseAuth is not asked '
          '(${rules.name} rules)', () async {
        final String name = fresh('b11');
        final FirebaseApp a1 = await make(name);
        final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
        NamedAuth.signIn(name, 'u1');
        await a1.delete();
        await pump();
        final int askedBefore = NamedAuth.asked;
        expect(() => providerFor(fa1, rules), throwsA(isNoApp));
        expect(NamedAuth.asked, askedBefore);
      });
    }
  });
}
