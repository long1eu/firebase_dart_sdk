// The calls of a FirebaseFunctions instance that is used while the delete of
// its app runs, and again by the apps created after it under the name: each
// app's calls carry the token of the provider made for that app (design note
// "wrong user after a delete-window use", 2026-11-29; ported from
// adoption_requests_test.dart of the Storage platform package, with a call
// held in its token fetch where Storage holds an upload between chunks).
// "n#k" is the k-th FlutterFire app of the name. The core is one that knows
// nothing of firebase_app_dart, with a delete that takes its time.

import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:cloud_functions_dart/cloud_functions_dart.dart' as fd;
import 'package:cloud_functions_dart_platform/cloud_functions_dart_platform.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:cloud_functions_dart_platform/src/app.dart' show dartOptionsOf;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// The copy of dartAppFor of another platform package of this repository.
// ignore: avoid_relative_lib_imports
import '../../../cloud_firestore/cloud_firestore_dart_platform/lib/src/app.dart'
    as other;

import 'fake_server.dart';
import 'harness.dart' show FixedToken, isFunctionsCode, options;
import 'window_core.dart';

class _AppCheck extends dart_app.AppCheckTokenProvider {
  _AppCheck(this.token);

  final String token;

  @override
  Future<dart_app.AppCheckTokenResult> getToken({
    required bool forceRefresh,
  }) async => dart_app.AppCheckTokenResult(token);

  @override
  Stream<dart_app.AppCheckTokenResult> get onTokenChanged =>
      const Stream<dart_app.AppCheckTokenResult>.empty();
}

/// A provider whose token waits for [gate]: a call holds in its token fetch,
/// before anything is sent, as an upload holds between its chunks.
class _GatedToken extends FixedToken {
  _GatedToken(super.token, this.gate);

  final Future<void> gate;

  /// Completes when the first fetch has started.
  final Completer<void> asked = Completer<void>();

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async {
    if (!asked.isCompleted) {
      asked.complete();
    }
    await gate;
    return dart_app.GetTokenResult(token);
  }
}

void main() {
  final WindowCore core = WindowCore();
  final FakeServer backend = FakeServer();

  // Which app of the name lives: the factory gives each its own token.
  int incarnation = 0;
  // The incarnation of each call of the token factory.
  final List<int> factoryAskedIn = <int>[];
  // While set, the factory hands out providers that wait for it.
  Completer<void>? tokenGate;
  final List<_GatedToken> gated = <_GatedToken>[];

  setUpAll(() {
    // useFunctionsEmulator maps 127.0.0.1 to 10.0.2.2 on Android, the default
    // target platform of flutter test.
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FirebaseFunctionsDart.use(
      httpClient: backend.client,
      useDartCore: false,
      tokenProviderFor: (FirebaseApp app) {
        factoryAskedIn.add(incarnation);
        final Completer<void>? gate = tokenGate;
        if (gate == null) {
          return FixedToken('token-n$incarnation');
        }
        final _GatedToken provider = _GatedToken(
          'token-n$incarnation',
          gate.future,
        );
        gated.add(provider);
        return provider;
      },
    );
    FirebasePlatform.instance = core;
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  setUp(() {
    backend.reset();
    incarnation = 0;
    factoryAskedIn.clear();
    tokenGate = null;
    gated.clear();
    core
      ..holdDelete = null
      ..failNextDelete = false
      ..removeFirst = false;
  });

  tearDown(() async {
    final Completer<void>? gate = tokenGate;
    if (gate != null && !gate.isCompleted) {
      gate.complete();
    }
    for (final FirebaseApp app in Firebase.apps.toList()) {
      await app.delete();
    }
    for (final dart_app.FirebaseApp app in dart_app.Firebase.apps.toList()) {
      await app.delete();
    }
  });

  Future<FirebaseApp> create(String name, {FirebaseOptions? other}) {
    incarnation++;
    return Firebase.initializeApp(name: name, options: other ?? options);
  }

  /// The bearer token of the call of `echo` through [functions], `none`
  /// without one, or what the call throws.
  Future<String> tokenSentBy(FirebaseFunctions functions) async {
    final int before = backend.requests.length;
    try {
      await functions.httpsCallable('echo').call();
    } on Object catch (e) {
      return 'threw ${e.runtimeType}';
    }
    return backend.requests
        .sublist(before)
        .map((Recorded r) => r.bearer ?? 'none')
        .join();
  }

  /// Starts a call through [functions] whose token fetch waits until
  /// `release`; returns once the fetch has started. `outcome` is how the call
  /// ended: `completed`, or the code of its exception.
  Future<({Future<String> outcome, void Function() release})> heldCall(
    FirebaseFunctions functions,
  ) async {
    final Completer<void> gate = tokenGate = Completer<void>();
    final Future<String> outcome = functions
        .httpsCallable('echo')
        .call()
        .then<String>(
          (_) => 'completed',
          onError: (Object e) =>
              e is FirebaseFunctionsException ? e.code : '$e',
        );
    await gated.last.asked.future;
    tokenGate = null;
    return (outcome: outcome, release: gate.complete);
  }

  test('one instance, first used while the delete of n#1 runs, then by n#2 '
      'and n#3: each call carries the token made for its app', () async {
    final FirebaseApp first = await create('three');
    final FirebaseFunctions functions = FirebaseFunctions.instanceFor(
      app: first,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final String inWindow = await tokenSentBy(functions);
    window.release();
    await window.deleting;

    final FirebaseApp second = await create('three');
    final String inSecond = await tokenSentBy(functions);
    await second.delete();

    await create('three');
    final String inThird = await tokenSentBy(functions);

    expect(inWindow, 'token-n1');
    expect(
      <String>[inSecond, inThird],
      <String>['token-n2', 'token-n3'],
      reason: 'the client made in the window of n#1 is still used',
    );
    expect(factoryAskedIn, <int>[1, 2, 3]);
  });

  test('not used by n#2: the call of n#3 carries the token made for '
      'n#3', () async {
    final FirebaseApp first = await create('skipped');
    final FirebaseFunctions functions = FirebaseFunctions.instanceFor(
      app: first,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    await tokenSentBy(functions);
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('skipped');
    await second.delete();

    await create('skipped');
    expect(await tokenSentBy(functions), 'token-n3');
    expect(factoryAskedIn, <int>[1, 3]);
  });

  test('a firebase_app_dart app set up from outside, found in the window of '
      'n#1: the call of n#3 carries the token made for n#3', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'finder',
    );
    final FirebaseApp first = await create('finder');
    final FirebaseFunctions functions = FirebaseFunctions.instanceFor(
      app: first,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    expect(await tokenSentBy(functions), 'token-n1');
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('finder');
    await second.delete();

    await create('finder');
    expect(await tokenSentBy(functions), 'token-n3');
    expect(dart_app.Firebase.apps, contains(same(outside)), reason: 'kept');
  });

  test('another package made the firebase_app_dart app in the window of '
      'n#1, this package finds it in n#3: the call carries the token made '
      'for n#3, not the one of the other package\'s provider', () async {
    final FirebaseApp first = await create('other-made');
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final dart_app.FirebaseApp orphan = other.dartAppFor(
      first,
      tokenProviderFor: (FirebaseApp app) => FixedToken('token-of-other-n1'),
    );
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('other-made');
    await second.delete();

    final FirebaseApp third = await create('other-made');
    expect(
      await tokenSentBy(FirebaseFunctions.instanceFor(app: third)),
      'token-n3',
    );
    expect(dart_app.Firebase.apps, isNot(contains(same(orphan))));
  });

  test('a call started in the window of n#1 and still in its token fetch '
      'when n#2 uses the instance: that use ends it with cancelled, and no '
      'later request carries the token of n#1', () async {
    final FirebaseApp first = await create('held');
    final FirebaseFunctions functions = FirebaseFunctions.instanceFor(
      app: first,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final ({Future<String> outcome, void Function() release}) call =
        await heldCall(functions);
    window.release();
    await window.deleting;

    await create('held');
    // The call that closes the client of n#1: the first use by n#2.
    expect(await tokenSentBy(functions), 'token-n2');
    final int sentBefore = backend.requests.length;
    call.release();

    expect(
      await call.outcome.timeout(const Duration(seconds: 10)),
      'cancelled',
      reason: 'the call of n#1 went on after n#2 used the instance',
    );
    expect(
      backend.requests.sublist(sentBefore).map((Recorded r) => r.bearer),
      isNot(contains('token-n1')),
    );
  });

  test('a firebase_app_dart app set up from outside: a call of n#1 still in '
      'its token fetch when another package installs its provider for n#2 on '
      'that app fails at its send, before this instance is used again, and '
      'sends nothing', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'held-on-found',
    );
    final FirebaseApp first = await create('held-on-found');
    final FirebaseFunctions functions = FirebaseFunctions.instanceFor(
      app: first,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final ({Future<String> outcome, void Function() release}) call =
        await heldCall(functions);
    window.release();
    await window.deleting;

    final FirebaseApp second = await create('held-on-found');
    // The app from outside is kept, and the client of the call reads its
    // token provider at each request: the copy of another package replaces
    // the provider of the window with one made for n#2.
    other.dartAppFor(
      second,
      tokenProviderFor: (FirebaseApp app) => FixedToken('token-of-other-n2'),
    );
    expect((outside.authProvider as FixedToken).token, 'token-of-other-n2');
    final int sentBefore = backend.requests.length;
    call.release();

    expect(
      await call.outcome.timeout(const Duration(seconds: 10)),
      // SlotGuardClient refuses the send; the client reports a request that
      // did not go out as unavailable.
      'unavailable',
      reason: 'the call of n#1 went out for n#2',
    );
    expect(
      backend.requests.sublist(sentBefore),
      isEmpty,
      reason: 'SlotGuardClient let the call of n#1 through',
    );
  });

  test('a firebase_app_dart app set up from outside with its own provider: '
      'a call of n#1 still in its token fetch when that provider is replaced '
      '(no host before or after) fails at its send', () async {
    // The app keeps its own provider, which holds the call.
    final Completer<void> gate = Completer<void>();
    final _GatedToken held = _GatedToken('token-of-outside-1', gate.future);
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'replaced-outside',
    )..authProvider = held;
    final FirebaseApp first = await create('replaced-outside');
    final FirebaseFunctions functions = FirebaseFunctions.instanceFor(
      app: first,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final Future<String> outcome = functions
        .httpsCallable('echo')
        .call()
        .then<String>(
          (_) => 'completed',
          onError: (Object e) =>
              e is FirebaseFunctionsException ? e.code : '$e',
        );
    await held.asked.future;
    window.release();
    await window.deleting;
    await create('replaced-outside');
    outside.authProvider = FixedToken('token-of-outside-2');
    final int sentBefore = backend.requests.length;
    gate.complete();

    expect(await outcome.timeout(const Duration(seconds: 10)), 'unavailable');
    expect(backend.requests.sublist(sentBefore), isEmpty);
  });

  test('a firebase_app_dart app set up from outside, used by n#1: a '
      'provider that another package installs on it for n#1 is used by the '
      'client made before (the FlutterFire app of the client is '
      'current)', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'installed-later',
    );
    final FirebaseApp first = await create('installed-later');
    final FirebaseFunctions functions = FirebaseFunctions.instanceFor(
      app: first,
    );
    expect(await tokenSentBy(functions), 'token-n1');
    // This package's factory has no App Check provider: the slot is empty
    // until the other package fills it.
    other.dartAppFor(
      first,
      appCheckProviderFor: (FirebaseApp app) => _AppCheck('app-check-n1'),
    );
    expect(outside.appCheckProviderHost, isNotNull);
    final int before = backend.requests.length;
    expect(await tokenSentBy(functions), 'token-n1');
    expect(
      backend.requests.sublist(before).single.header('x-firebase-appcheck'),
      'app-check-n1',
    );
  });

  test('a firebase_app_dart app set up from outside, used by n#1: the '
      'delete of n#1 closes the client, without a later use of the '
      'instance', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'closed-with-app',
    );
    final FirebaseApp first = await create('closed-with-app');
    final FirebaseFunctions functions = FirebaseFunctions.instanceFor(
      app: first,
    );
    expect(await tokenSentBy(functions), 'token-n1');
    final fd.FirebaseFunctions client = DartFirebaseFunctions.forApp(
      first,
      'us-central1',
    ).clientFor(null);
    expect(client.app, same(outside));

    await first.delete();

    expect(client.isClosed, isTrue);
    final int before = backend.requests.length;
    expect(() => client.httpsCallable('echo'), throwsStateError);
    expect(backend.requests, hasLength(before), reason: 'nothing is sent');
    expect(dart_app.Firebase.apps, contains(same(outside)), reason: 'kept');
  });

  test('two clients on one app (no emulator and the emulator): both serve '
      'n#1, both end with its delete, and n#2 gets two new clients with its '
      'own token', () async {
    final FirebaseApp first = await create('two-origins');
    final FirebaseFunctions functions = FirebaseFunctions.instanceFor(
      app: first,
    );
    final HttpsCallable production = functions.httpsCallable('echo');
    final HttpsCallable productionSlow = functions.httpsCallable('slow');
    functions.useFunctionsEmulator('127.0.0.1', 5001);
    final HttpsCallable emulated = functions.httpsCallable('echo');
    final HttpsCallable emulatedSlow = functions.httpsCallable('slow');
    final DartFirebaseFunctions platform = DartFirebaseFunctions.forApp(
      first,
      'us-central1',
    );

    await production.call();
    await emulated.call();
    expect(platform.debugClientCount, 2);
    expect(backend.requests.map((Recorded r) => r.bearer), <String?>[
      'token-n1',
      'token-n1',
    ]);
    expect(factoryAskedIn, <int>[1], reason: 'one app, one provider');

    // A call on each client, sent and unanswered when n#1 is deleted.
    backend.answers['slow'] = const Hangs();
    String codeOf(Object e) => e is FirebaseFunctionsException ? e.code : '$e';
    final Future<String> slowProduction = productionSlow.call().then<String>(
      (_) => 'completed',
      onError: codeOf,
    );
    final Future<String> slowEmulated = emulatedSlow.call().then<String>(
      (_) => 'completed',
      onError: codeOf,
    );
    await pumpEventQueue();
    expect(backend.requests, hasLength(4));
    await first.delete();
    expect(platform.debugClientCount, 0);
    expect(await slowProduction, 'cancelled');
    expect(await slowEmulated, 'cancelled');

    await create('two-origins');
    backend.reset();
    await production.call();
    await emulated.call();
    expect(platform.debugClientCount, 2);
    expect(backend.requests.map((Recorded r) => r.bearer), <String?>[
      'token-n2',
      'token-n2',
    ]);
    expect(backend.requests.last.url.host, '127.0.0.1');
  });

  test('n#2 with other options is refused for an instance that n#1 used '
      'only while its delete ran, and the token factory is not asked for '
      'n#2', () async {
    final FirebaseApp first = await create('other-options-window');
    final FirebaseFunctions functions = FirebaseFunctions.instanceFor(
      app: first,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    expect(await tokenSentBy(functions), 'token-n1');
    window.release();
    await window.deleting;

    await create(
      'other-options-window',
      other: FirebaseOptions(
        apiKey: options.apiKey,
        appId: '1:1:web:2',
        messagingSenderId: options.messagingSenderId,
        projectId: options.projectId,
      ),
    );
    final int before = backend.requests.length;
    await expectLater(
      functions.httpsCallable('echo').call(),
      throwsA(isFunctionsCode('internal')),
      reason: 'the client of n#1 serves an app with other options',
    );
    expect(backend.requests, hasLength(before), reason: 'nothing is sent');
    expect(factoryAskedIn, <int>[1]);
  });

  test('n#2 with other options is refused, also for an instance n#1 '
      'used', () async {
    final FirebaseApp first = await create('other-options');
    final FirebaseFunctions functions = FirebaseFunctions.instanceFor(
      app: first,
    );
    expect(await tokenSentBy(functions), 'token-n1');
    await first.delete();

    await create(
      'other-options',
      other: FirebaseOptions(
        apiKey: options.apiKey,
        appId: '1:1:web:2',
        messagingSenderId: options.messagingSenderId,
        projectId: options.projectId,
      ),
    );
    final int before = backend.requests.length;
    await expectLater(
      functions.httpsCallable('echo').call(),
      throwsA(isFunctionsCode('internal')),
    );
    expect(backend.requests, hasLength(before), reason: 'nothing is sent');
  });
}
