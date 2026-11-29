// The cloud_firestore_dart instance behind a FirebaseFirestore that is used
// while the delete of its app runs, and again by the apps created after it
// under the name: each app gets an instance whose token provider was made
// for that app (design note "wrong user after a delete-window use",
// 2026-11-29). "n#k" is the k-th FlutterFire app of the name. The core is one
// that knows nothing of firebase_app_dart, with a delete that takes its time.
// No request reaches a backend (the token of a request needs the emulator;
// see auth_test.dart): the host is a closed local port, and the tests read
// which provider the running instance listens to. An instance copies its
// provider when it is made, so the provider of its app says nothing.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_firestore_dart/cloud_firestore_dart.dart' as fs;
import 'package:cloud_firestore_dart_platform/cloud_firestore_dart_platform.dart';
import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart'
    show FirebaseFirestorePlatform;
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

// The copy of dartAppFor of another platform package of this repository.
// ignore: avoid_relative_lib_imports
import '../../../firebase_storage/firebase_storage_dart_platform/lib/src/app.dart'
    as other;

import 'window_core.dart';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-unit',
);

/// A provider that counts who listens to it: a running cloud_firestore_dart
/// instance listens to the provider it was made with, from its first use
/// until it is terminated.
class _Token extends dart_app.AuthTokenProvider {
  _Token(this.token);

  final String token;

  /// The subscriptions to [onTokenChanged] that are not cancelled.
  int listeners = 0;

  /// The calls of [getAccessToken].
  int asked = 0;

  late final StreamController<dart_app.AuthTokenChange> _changes =
      StreamController<dart_app.AuthTokenChange>.broadcast(
        onListen: () => listeners++,
        onCancel: () => listeners--,
      );

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async {
    asked++;
    return dart_app.GetTokenResult(token);
  }

  @override
  String? get uid => token;

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged => _changes.stream;
}

void main() {
  final WindowCore core = WindowCore();

  // Which app of the name lives: the factory gives each its own token.
  int incarnation = 0;
  // The incarnation of each call of the token factory.
  final List<int> factoryAskedIn = <int>[];
  // Every provider a factory of this file made.
  final List<_Token> providers = <_Token>[];

  _Token provider(String token) {
    final _Token made = _Token(token);
    providers.add(made);
    return made;
  }

  setUpAll(() {
    CloudFirestoreDart.use(
      useDartCore: false,
      tokenProviderFor: (FirebaseApp app) {
        factoryAskedIn.add(incarnation);
        return provider('token-n$incarnation');
      },
    );
    FirebasePlatform.instance = core;
  });

  setUp(() {
    incarnation = 0;
    factoryAskedIn.clear();
    providers.clear();
    core
      ..holdDelete = null
      ..failNextDelete = false
      ..removeFirst = false;
  });

  tearDown(() async {
    for (final FirebaseApp app in Firebase.apps.toList()) {
      await app.delete();
    }
    for (final dart_app.FirebaseApp app in dart_app.Firebase.apps.toList()) {
      await app.delete();
    }
  });

  Future<FirebaseApp> create(String name, {String appId = '1:1:web:1'}) {
    incarnation++;
    return Firebase.initializeApp(
      name: name,
      options: FirebaseOptions(
        apiKey: _options.apiKey,
        appId: appId,
        messagingSenderId: _options.messagingSenderId,
        projectId: _options.projectId,
      ),
    );
  }

  /// The FirebaseFirestore of [app], with a memory cache and a host nothing
  /// listens on.
  FirebaseFirestore firestoreOf(FirebaseApp app) =>
      FirebaseFirestore.instanceFor(app: app)
        ..settings = const Settings(
          host: '127.0.0.1:9',
          sslEnabled: false,
          persistenceEnabled: false,
        );

  /// The cloud_firestore_dart instance that an operation on [firestore] runs
  /// on now (`delegate` is what every operation of the platform instance
  /// calls first).
  fs.FirebaseFirestore instanceOf(FirebaseFirestore firestore) =>
      (FirebaseFirestorePlatform.instanceFor(
                app: firestore.app,
                databaseId: firestore.databaseId,
              )
              as DartFirebaseFirestore)
          .delegate;

  /// Whether [instance] was terminated: every operation of a terminated
  /// instance fails.
  Future<bool> isTerminated(fs.FirebaseFirestore instance) => instance
      .waitForPendingWrites()
      .then((_) => false, onError: (Object _) => true);

  /// Uses [firestore] (which starts its instance) and returns the tokens of
  /// the providers that a running instance listens to now, or what the use
  /// throws.
  Future<String> providerOf(FirebaseFirestore firestore) async {
    try {
      await instanceOf(firestore).waitForPendingWrites();
    } on Object catch (e) {
      return 'threw ${e.runtimeType}';
    }
    return providers
        .where((_Token provider) => provider.listeners > 0)
        .map((_Token provider) => provider.token)
        .join(',');
  }

  test('one FirebaseFirestore, first used while the delete of n#1 runs, then '
      'by n#2 and n#3: each gets an instance with the provider made for its '
      'app, and the instance of the window is terminated', () async {
    final FirebaseApp first = await create('three');
    final FirebaseFirestore firestore = firestoreOf(first);
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final String inWindow = await providerOf(firestore);
    final fs.FirebaseFirestore ofWindow = instanceOf(firestore);
    window.release();
    await window.deleting;

    final FirebaseApp second = await create('three');
    final String inSecond = await providerOf(firestore);
    final fs.FirebaseFirestore ofSecond = instanceOf(firestore);
    await second.delete();

    await create('three');
    final String inThird = await providerOf(firestore);

    expect(inWindow, 'token-n1');
    expect(
      <String>[inSecond, inThird],
      <String>['token-n2', 'token-n3'],
      reason: 'the instance made in the window of n#1 is still used',
    );
    expect(factoryAskedIn, <int>[1, 2, 3]);
    expect(ofSecond, isNot(same(ofWindow)));
    // The first operation of n#2 is the call that terminates the instance of
    // the window, which ends its listeners.
    expect(await isTerminated(ofWindow), isTrue);
  });

  test('not used by n#2 (whose user the provider of n#1 may have seen): n#3 '
      'gets an instance with the provider made for n#3', () async {
    final FirebaseApp first = await create('skipped');
    final FirebaseFirestore firestore = firestoreOf(first);
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    await providerOf(firestore);
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('skipped');
    await second.delete();

    await create('skipped');
    expect(await providerOf(firestore), 'token-n3');
    expect(factoryAskedIn, <int>[1, 3]);
  });

  test('a firebase_app_dart app set up from outside, found in the window of '
      'n#1: n#3 gets another instance, which listens to the provider made '
      'for n#3, and the instance of n#1 is terminated', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(_options),
      name: 'finder',
    );
    final FirebaseApp first = await create('finder');
    final FirebaseFirestore firestore = firestoreOf(first);
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    expect(await providerOf(firestore), 'token-n1');
    final fs.FirebaseFirestore ofWindow = instanceOf(firestore);
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('finder');
    await second.delete();

    await create('finder');
    // The app from outside is kept, so cloud_firestore_dart hands the same
    // instance back for it until that instance is terminated: an instance
    // that is only set aside keeps the provider of n#1.
    expect(
      await providerOf(firestore),
      'token-n3',
      reason: 'the running instance listens to the provider of n#1',
    );
    expect(instanceOf(firestore), isNot(same(ofWindow)));
    expect(await isTerminated(ofWindow), isTrue);
    expect(factoryAskedIn, <int>[1, 3]);
    expect(dart_app.Firebase.apps, contains(same(outside)), reason: 'kept');
  });

  test('another package made the firebase_app_dart app in the window of '
      'n#1, this package finds it in n#3: the instance listens to the '
      'provider made for n#3, not to the one of the other package', () async {
    final FirebaseApp first = await create('other-made');
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final dart_app.FirebaseApp orphan = other.dartAppFor(
      first,
      tokenProviderFor: (FirebaseApp app) => provider('token-of-other-n1'),
    );
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('other-made');
    await second.delete();

    final FirebaseApp third = await create('other-made');
    expect(await providerOf(firestoreOf(third)), 'token-n3');
    expect(dart_app.Firebase.apps, isNot(contains(same(orphan))));
  });

  test('a firebase_app_dart app set up from outside, used by n#1: the '
      'delete of n#1 terminates the instance, without a later use', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(_options),
      name: 'closed-with-app',
    );
    final FirebaseApp first = await create('closed-with-app');
    final FirebaseFirestore firestore = firestoreOf(first);
    expect(await providerOf(firestore), 'token-n1');
    final fs.FirebaseFirestore instance = instanceOf(firestore);
    expect(instance.app, same(outside));

    await first.delete();
    // The termination is not awaited by the delete.
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(
      await isTerminated(instance),
      isTrue,
      reason: 'no service terminates the instance with its FlutterFire app',
    );
    expect(providers.single.listeners, 0);
    expect(dart_app.Firebase.apps, contains(same(outside)), reason: 'kept');
  });

  group('held across the delete, on a firebase_app_dart app set up from '
      'outside (which is kept, so only the adapter can end them); the call '
      'that ends them is the first use of the FirebaseFirestore by n#3', () {
    late FirebaseFirestore firestore;
    late _Token ofFirst;

    /// n#1 with the app from outside, in the window of its delete.
    /// [inWindow] starts what is held; afterwards n#3 exists and has used
    /// [firestore] once.
    Future<void> across(String name, void Function() inWindow) async {
      dart_app.FirebaseApp.withOptions(dartOptionsOf(_options), name: name);
      final FirebaseApp first = await create(name);
      firestore = firestoreOf(first);
      final ({Future<void> deleting, void Function() release}) window =
          await core.startDelete(first);
      expect(await providerOf(firestore), 'token-n1');
      ofFirst = providers.single;
      inWindow();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      window.release();
      await window.deleting;
      final FirebaseApp second = await create(name);
      await second.delete();
      await create(name);
      // The triggering call.
      await providerOf(firestore);
    }

    test('a snapshot listener ends', () async {
      final Completer<String> ended = Completer<String>();
      late StreamSubscription<QuerySnapshot<Map<String, dynamic>>> listening;
      addTearDown(() => listening.cancel());
      await across('held-listener', () {
        listening = firestore
            .collection('c')
            .snapshots()
            .listen(
              (_) {},
              onError: (Object e) {
                if (!ended.isCompleted) {
                  ended.complete('error');
                }
              },
              onDone: () {
                if (!ended.isCompleted) {
                  ended.complete('done');
                }
              },
            );
      });

      expect(
        await ended.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () => 'still listening',
        ),
        anyOf('error', 'done'),
        reason: 'the listener of n#1 goes on for n#3',
      );
      expect(ofFirst.listeners, 0, reason: 'the instance of n#1 still runs');
    });

    test('a WriteBatch made by n#1 fails when it is committed', () async {
      late WriteBatch batch;
      await across('held-batch', () {
        batch = firestore.batch()
          ..set(firestore.doc('c/batch'), <String, Object?>{'a': 1});
      });
      final int askedBefore = ofFirst.asked;

      final String outcome = await batch
          .commit()
          .then((_) => 'committed', onError: (Object e) => 'failed')
          .timeout(const Duration(seconds: 2), onTimeout: () => 'pending');

      expect(outcome, 'failed', reason: 'the write of n#1 is sent for n#3');
      expect(ofFirst.asked, askedBefore, reason: 'with the provider of n#1');
    });

    test('a Transaction started by n#1 fails when it goes on', () async {
      final Completer<void> gate = Completer<void>();
      late Future<String> outcome;
      await across('held-transaction', () {
        outcome = firestore
            .runTransaction<void>((Transaction transaction) async {
              await gate.future;
              transaction.set(firestore.doc('c/transaction'), <String, Object?>{
                'a': 1,
              });
            }, maxAttempts: 1)
            .then(
              (_) => 'committed',
              onError: (Object e) =>
                  'failed with ${e is FirebaseException ? e.code : e}',
            );
      });
      gate.complete();

      // A terminated instance refuses the transaction; one that still runs
      // sends its commit, which fails as unavailable here (nothing listens
      // on the host) and would be written as n#1's user on a real backend.
      expect(
        await outcome.timeout(
          const Duration(seconds: 5),
          onTimeout: () => 'pending',
        ),
        allOf(startsWith('failed with '), isNot('failed with unavailable')),
        reason: 'the transaction of n#1 is sent for n#3',
      );
    });
  });

  test('n#2 with other options is refused for a FirebaseFirestore that n#1 '
      'used only while its delete ran, and the token factory is not asked '
      'for n#2', () async {
    final FirebaseApp first = await create('other-options-window');
    final FirebaseFirestore firestore = firestoreOf(first);
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    expect(await providerOf(firestore), 'token-n1');
    window.release();
    await window.deleting;

    await create('other-options-window', appId: '1:1:web:2');
    expect(
      await providerOf(firestore),
      'threw StateError',
      reason: 'the instance of n#1 serves an app with other options',
    );
    expect(factoryAskedIn, <int>[1]);
  });

  test('n#2 with other options is refused, also for a FirebaseFirestore n#1 '
      'used (passes on main: it pins the refusal)', () async {
    final FirebaseApp first = await create('other-options');
    final FirebaseFirestore firestore = firestoreOf(first);
    expect(await providerOf(firestore), 'token-n1');
    await first.delete();

    await create('other-options', appId: '1:1:web:2');
    expect(await providerOf(firestore), 'threw StateError');
  });
}
