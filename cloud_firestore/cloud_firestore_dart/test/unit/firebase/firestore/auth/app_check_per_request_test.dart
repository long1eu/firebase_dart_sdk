// App Check on Firestore requests, read per request from the app (design_firestore_app_check_2026-12-05, section 4).
//
// The instances are created through the public FirebaseFirestore.instanceFor (an explicit provider through
// FirestoreInternal.newInstance, test 3), with the real FirebaseApp, against an in-process gRPC server that records
// the metadata of each call (test/util/app_check_test_server.dart). The cases that need fake time or a window no
// request can reach (a hanging provider, a token call after close, a deleted app before its instance terminates) use
// the real wrapper with a real FirebaseApp. Each test name starts with the number or name of the design's test.

import 'dart:async';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/app_check_token_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/emulator_credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore.dart'
    show FirestoreInternal;
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/channel_options_provider.dart';
import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/internal.dart';
import 'package:grpc/grpc.dart' show GrpcError, MetadataProvider;
import 'package:test/test.dart';

import '../../../../util/app_check_test_server.dart';
import '../../../../util/test_hygiene.dart';

const String appCheckHeader = 'x-firebase-appcheck';

/// A token that looks like a real one: a JWT.
const String realLookingToken =
    'eyJhbGciOiJSUzI1NiIsImtpZCI6IjEifQ.eyJzdWIiOiIxOmFwcCIsImV4cCI6MX0.c2lnbmF0dXJlLXNpZ25hdHVyZS1zaWduYXR1cmU';

/// Error text that quotes a token; it must never reach the log.
const String secretErrorText = 'the exchange refused $realLookingToken';

/// An App Check provider under the control of the test.
class TestProvider implements AppCheckTokenProvider {
  TestProvider(this.token);

  String token;

  /// When set, the result instead of [token].
  AppCheckTokenResult? result;

  /// When set, thrown by [getToken].
  Object? throwError;

  /// When set, [getToken] waits for it.
  Completer<void>? gate;

  /// The forceRefresh of each call, in order.
  final List<bool> calls = <bool>[];

  final StreamController<AppCheckTokenResult> changes =
      StreamController<AppCheckTokenResult>.broadcast();

  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async {
    calls.add(forceRefresh);
    final Completer<void>? gate = this.gate;
    if (gate != null) {
      await gate.future;
    }
    final Object? error = throwError;
    if (error != null) {
      // ignore: only_throw_errors
      throw error;
    }
    return result ?? AppCheckTokenResult(token);
  }

  @override
  Stream<AppCheckTokenResult> get onTokenChanged => changes.stream;
}

class _Host implements FirebaseAppHost {
  _Host({required this.isCurrent});

  @override
  bool isCurrent;
}

int _apps = 0;

FirebaseApp newApp({String? name}) {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: 'key',
      appId: '1:1234567890:web:0123456789abcdef',
      projectId: 'app-check-project',
    ),
    dependencies: null,
    name: name ?? 'app-check-${_apps++}',
  );
  addTearDown(() async {
    try {
      await app.delete();
    } on StateError {
      // Deleted by the test.
    }
  });
  return app;
}

/// Runs [body] and returns what it printed (the SDK logs with `print`).
Future<List<String>> capturePrints(Future<void> Function() body) async {
  final List<String> printed = <String>[];
  await runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      print: (Zone self, ZoneDelegate parent, Zone zone, String line) =>
          printed.add(line),
    ),
  );
  return printed;
}

Future<void> eventually(bool Function() condition, String what) async {
  final Stopwatch watch = Stopwatch()..start();
  while (!condition()) {
    if (watch.elapsed > const Duration(seconds: 20)) {
      fail('Timed out waiting for $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  checkTestsLeaveNothingBehind();

  late AppCheckTestServer server;

  setUp(() async {
    server = await AppCheckTestServer.start();
    addTearDown(server.shutdown);
  });

  Settings settings({Object? mockUserToken}) => Settings()
      .withEmulator('127.0.0.1', server.port, mockUserToken: mockUserToken)
      .copyWith(cacheSettings: const MemoryCacheSettings());

  FirebaseFirestore open(FirebaseApp app, {Object? mockUserToken}) {
    final FirebaseFirestore db = FirebaseFirestore.instanceFor(
      app: app,
      settings: settings(mockUserToken: mockUserToken),
    );
    addTearDown(db.terminate);
    return db;
  }

  /// One unary request (an aggregation); returns the call the server saw.
  Future<ServerCall> request(FirebaseFirestore db) async {
    final int before = server.callsOf('RunAggregationQuery').length;
    await db.collection('c').count().get();
    final List<ServerCall> calls = server.callsOf('RunAggregationQuery');
    expect(calls, hasLength(before + 1));
    return calls.last;
  }

  test(
    '1. late provider: set after the instance, used from the next request',
    () async {
      final FirebaseApp app = newApp();
      final FirebaseFirestore db = open(app);
      expect((await request(db)).metadata.containsKey(appCheckHeader), isFalse);

      final TestProvider provider = TestProvider('late-token');
      app.appCheckProvider = provider;
      expect((await request(db)).appCheck, 'late-token');
      expect(provider.calls, <bool>[false]);
    },
  );

  test(
    '2. provider replaced: requests after the swap carry B, A is not asked again',
    () async {
      final FirebaseApp app = newApp();
      final TestProvider a = TestProvider('token-a');
      final TestProvider b = TestProvider('token-b');
      app.appCheckProvider = a;
      final FirebaseFirestore db = open(app);
      expect((await request(db)).appCheck, 'token-a');

      app.appCheckProvider = b;
      expect((await request(db)).appCheck, 'token-b');
      expect((await request(db)).appCheck, 'token-b');
      expect(a.calls, <bool>[false]);
      expect(b.calls, <bool>[false, false]);
    },
  );

  test(
    '3. explicit parameter wins, also after the app slot changes or empties',
    () async {
      final FirebaseApp app = newApp();
      final TestProvider p = TestProvider('explicit');
      final TestProvider q = TestProvider('slot');
      app.appCheckProvider = q;
      final FirebaseFirestore db = FirestoreInternal.newInstance(
        app,
        DatabaseId.defaultDatabaseId,
        appCheckProvider: p,
        settings: settings(),
      );
      addTearDown(db.terminate);

      expect((await request(db)).appCheck, 'explicit');
      app.appCheckProvider = TestProvider('slot-2');
      expect((await request(db)).appCheck, 'explicit');
      app.appCheckProvider = null;
      expect((await request(db)).appCheck, 'explicit');
      expect(p.calls, hasLength(3));
      expect(q.calls, isEmpty);
    },
  );

  test('4. forced refresh follows the source: UNAUTHENTICATED before healthy, '
      'a swap, then only the new source is forced, once', () async {
    final FirebaseApp app = newApp();
    final TestProvider a = TestProvider('token-a');
    final TestProvider b = TestProvider('token-b');
    app.appCheckProvider = a;
    bool refused = false;
    server.refuse = (ServerCall call) {
      if (call.method == 'Listen' && !refused) {
        refused = true;
        // The swap happens before the client sees the error.
        app.appCheckProvider = b;
        return const GrpcError.unauthenticated('token refused');
      }
      return null;
    };
    final FirebaseFirestore db = open(app);
    final StreamSubscription<DocumentSnapshot<Map<String, Object?>>> sub = db
        .doc('c/d')
        .snapshots()
        .listen((_) {});
    addTearDown(sub.cancel);

    await eventually(
      () => server.callsOf('Listen').length >= 2,
      'the listen stream to reconnect',
    );
    expect(server.callsOf('Listen').first.appCheck, 'token-a');
    expect(server.callsOf('Listen')[1].appCheck, 'token-b');
    expect((await request(db)).appCheck, 'token-b');
    expect(a.calls, <bool>[false]);
    expect(b.calls.first, isTrue);
    expect(b.calls.where((bool force) => force), hasLength(1));
  });

  group('5. S6 logs name the runtime type, never the error text', () {
    test('result path and throw path, through instanceFor', () async {
      final FirebaseApp app = newApp();
      final TestProvider provider = TestProvider('unused')
        ..result = AppCheckTokenResult.failure(StateError(secretErrorText));
      app.appCheckProvider = provider;
      final FirebaseFirestore db = open(app);
      final List<String> printed = await capturePrints(() async {
        expect(
          (await request(db)).appCheck,
          AppCheckTokenResult.placeholderToken,
        );
        provider
          ..result = null
          ..throwError = ArgumentError(secretErrorText);
        expect(
          (await request(db)).metadata.containsKey(appCheckHeader),
          isFalse,
        );
      });
      expect(printed, contains(contains('StateError')));
      expect(printed, contains(contains('ArgumentError')));
      expect(printed.join('\n'), isNot(contains('exchange refused')));
      expect(printed.join('\n'), isNot(contains(realLookingToken)));
      // The wrapper does not listen to onTokenChanged.
      expect(provider.changes.hasListener, isFalse);
    });

    test('timeout path: a late failure with token text is not logged', () {
      final FirebaseApp app = newApp();
      final TestProvider provider = TestProvider('unused')
        ..gate = Completer<void>()
        ..throwError = StateError(secretErrorText);
      app.appCheckProvider = provider;
      final List<String> printed = <String>[];
      runZoned(
        () => fakeAsync((FakeAsync async) {
          final FirebaseAppCheckTokenProvider wrapper =
              FirebaseAppCheckTokenProvider(null, app: app);
          String? answer = 'pending';
          unawaited(wrapper.token.then((String? t) => answer = t));
          async.elapse(FirebaseAppCheckTokenProvider.providerWait);
          expect(answer, isNull);
          provider.gate!.complete();
          async.flushMicrotasks();
          expect(provider.changes.hasListener, isFalse);
        }),
        zoneSpecification: ZoneSpecification(
          print: (Zone self, ZoneDelegate parent, Zone zone, String line) =>
              printed.add(line),
        ),
      );
      expect(printed, hasLength(1));
      expect(printed.single, contains('did not answer within 10 s'));
      expect(printed.join('\n'), isNot(contains('exchange refused')));
    });
  });

  test('6. S7: the seam after FirebaseAppCheck.close() sends no header, the '
      'request succeeds, no warning', () async {
    final FirebaseApp app = newApp();
    final FirebaseFirestore db = open(app);
    final FirebaseAppCheck appCheck = FirebaseAppCheck(
      app,
      provider: CustomAppCheckProvider(
        getToken: (AppCheckTokenRequest request) async => AppCheckToken(
          token: 'custom-token',
          expireTime: DateTime.now().add(const Duration(hours: 1)),
        ),
      ),
    );
    expect((await request(db)).appCheck, 'custom-token');

    await appCheck.close();
    late ServerCall call;
    final List<String> printed = await capturePrints(() async {
      call = await request(db);
    });
    expect(call.metadata.containsKey(appCheckHeader), isFalse);
    expect(printed, isEmpty);
  });

  test('7. placeholder: a failure result from the per-request source sends the '
      'placeholder; a real token with an error is sent too', () async {
    final FirebaseApp app = newApp();
    final FirebaseFirestore db = open(app);
    final TestProvider provider = TestProvider('unused')
      ..result = AppCheckTokenResult.failure(StateError('attestation down'));
    final List<String> printed = await capturePrints(() async {
      app.appCheckProvider = provider;
      expect(
        (await request(db)).appCheck,
        AppCheckTokenResult.placeholderToken,
      );
      provider.result = AppCheckTokenResult(
        'still-valid',
        error: StateError('refresh failed'),
      );
      expect((await request(db)).appCheck, 'still-valid');
    });
    expect(
      printed,
      contains(allOf(contains('placeholder'), contains('StateError'))),
    );
    expect(printed, hasLength(2));
  });

  test('8. no provider: the slot is read at each request, no getToken, no '
      'header key', () async {
    final FirebaseApp app = newApp();
    final FirebaseFirestore db = open(app);
    late ServerCall first;
    late ServerCall second;
    // No log line at all for an app without App Check (the host is loopback, so no clear-text warning either).
    final List<String> printed = await capturePrints(() async {
      first = await request(db);
      second = await request(db);
    });
    expect(printed, isEmpty);
    expect(first.metadata.keys, isNot(contains(appCheckHeader)));
    expect(second.metadata.keys, isNot(contains(appCheckHeader)));
    // Read at each request: a provider set now is asked by the next one, and only then.
    final TestProvider provider = TestProvider('now');
    app.appCheckProvider = provider;
    expect(provider.calls, isEmpty);
    expect((await request(db)).appCheck, 'now');
  });

  group('12. T-A1', () {
    test('two live apps: each instance only ever asks its own provider; a '
        'deleted and re-created app is never mixed up', () async {
      final FirebaseApp app1 = newApp(name: 'a1-first');
      final FirebaseApp app2 = newApp(name: 'a1-second');
      final TestProvider p1 = TestProvider('token-1');
      final TestProvider other = TestProvider('token-other');
      app1.appCheckProvider = p1;
      app2.appCheckProvider = other;
      final FirebaseFirestore db1 = open(app1);
      final FirebaseFirestore db2 = open(app2);
      expect((await request(db1)).appCheck, 'token-1');
      expect((await request(db2)).appCheck, 'token-other');
      expect((await request(db1)).appCheck, 'token-1');
      expect(p1.calls, hasLength(2));
      expect(other.calls, hasLength(1));

      await app1.delete();
      final FirebaseApp again = newApp(name: 'a1-first');
      final TestProvider p2 = TestProvider('token-2');
      again.appCheckProvider = p2;
      final FirebaseFirestore newDb = open(again);
      expect(identical(newDb, db1), isFalse);
      expect((await request(newDb)).appCheck, 'token-2');
      // The old instance never asked P2, the new one never asked P1.
      expect(p1.calls, hasLength(2));
      expect(p2.calls, hasLength(1));
    });

    test('the old instance sends no header after the delete, also before its '
        'terminate completes', () async {
      final FirebaseApp app = newApp();
      final TestProvider p1 = TestProvider('token-1');
      app.appCheckProvider = p1;
      final FirebaseAppCheckTokenProvider wrapper =
          FirebaseAppCheckTokenProvider(null, app: app);
      expect(await wrapper.token, 'token-1');

      // A call pending when the app is deleted is dropped.
      p1.gate = Completer<void>();
      final Future<String?> pending = wrapper.token;
      await app.delete();
      p1.gate!.complete();
      expect(await pending, isNull);

      // A call after the delete asks nobody, even before anything terminated the instance.
      final int calls = p1.calls.length;
      expect(await wrapper.token, isNull);
      expect(p1.calls, hasLength(calls));
    });
  });

  test(
    '13. T-null: provider removed, the next request has no header',
    () async {
      final FirebaseApp app = newApp();
      final TestProvider provider = TestProvider('token');
      app.appCheckProvider = provider;
      final FirebaseFirestore db = open(app);
      expect((await request(db)).appCheck, 'token');
      app.appCheckProvider = null;
      expect((await request(db)).metadata.containsKey(appCheckHeader), isFalse);
      expect(provider.calls, hasLength(1));
    },
  );

  group('14. T-race: the slot changes while A is pending', () {
    for (final bool toNull in <bool>[false, true]) {
      test(toNull ? 'set to null' : 'set to B', () async {
        final FirebaseApp app = newApp();
        final TestProvider a = TestProvider('token-a')
          ..gate = Completer<void>();
        final TestProvider b = TestProvider('token-b');
        app.appCheckProvider = a;
        final FirebaseFirestore db = open(app);
        final Future<ServerCall> call = request(db);
        await eventually(() => a.calls.isNotEmpty, 'A to be asked');
        app.appCheckProvider = toNull ? null : b;
        a.gate!.complete();
        final ServerCall sent = await call;
        expect(sent.metadata.containsKey(appCheckHeader), isFalse);
        expect(b.calls, isEmpty);
        expect(
          server.calls.where((ServerCall c) => c.appCheck == 'token-a'),
          isEmpty,
        );
      });
    }
  });

  group('15. T-close', () {
    test('terminate() while a token call is pending: the result is dropped, '
        'no listener is left', () async {
      final FirebaseApp app = newApp();
      final TestProvider a = TestProvider('token-a')..gate = Completer<void>();
      app.appCheckProvider = a;
      final FirebaseFirestore db = open(app);
      final Future<void> call = db
          .collection('c')
          .count()
          .get()
          .then<void>((_) {}, onError: (Object _) {});
      await eventually(() => a.calls.isNotEmpty, 'A to be asked');
      final Future<void> terminated = db.terminate();
      a.gate!.complete();
      await terminated;
      await call;
      expect(
        server.calls.where((ServerCall c) => c.appCheck == 'token-a'),
        isEmpty,
      );
      expect(a.changes.hasListener, isFalse);
    });

    test('a token call after close() asks no provider', () async {
      final FirebaseApp app = newApp();
      final TestProvider a = TestProvider('token-a');
      final TestProvider explicit = TestProvider('explicit');
      app.appCheckProvider = a;
      final FirebaseAppCheckTokenProvider fromApp =
          FirebaseAppCheckTokenProvider(null, app: app);
      final FirebaseAppCheckTokenProvider withExplicit =
          FirebaseAppCheckTokenProvider(explicit, app: app);
      await fromApp.close();
      await withExplicit.close();
      expect(await fromApp.token, isNull);
      expect(await withExplicit.token, isNull);
      expect(a.calls, isEmpty);
      expect(explicit.calls, isEmpty);
      expect(a.changes.hasListener, isFalse);
      expect(explicit.changes.hasListener, isFalse);
    });
  });

  test('16. T-host: a provider that outlived its host gives no header and is '
      'not called', () async {
    final FirebaseApp app = newApp();
    final _Host host = _Host(isCurrent: true);
    final TestProvider provider = TestProvider('hosted');
    app.installAppCheckProvider(provider, host: host);
    final FirebaseFirestore db = open(app);
    expect((await request(db)).appCheck, 'hosted');
    host.isCurrent = false;
    expect((await request(db)).metadata.containsKey(appCheckHeader), isFalse);
    expect(provider.calls, hasLength(1));
  });

  test('17. T-stream: a listener attached before the provider keeps its stream '
      'without the header; a reconnect carries the token', () async {
    final FirebaseApp app = newApp();
    final FirebaseFirestore db = open(app);
    final StreamSubscription<DocumentSnapshot<Map<String, Object?>>> sub = db
        .doc('c/d')
        .snapshots()
        .listen((_) {});
    addTearDown(sub.cancel);
    await eventually(
      () => server.callsOf('Listen').isNotEmpty,
      'the listen stream',
    );
    expect(
      server.callsOf('Listen').single.metadata.containsKey(appCheckHeader),
      isFalse,
    );

    app.appCheckProvider = TestProvider('token');
    expect((await request(db)).appCheck, 'token');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    // Not restarted.
    expect(server.callsOf('Listen'), hasLength(1));

    await db.disableNetwork();
    await db.enableNetwork();
    await eventually(
      () => server.callsOf('Listen').length >= 2,
      'the listen stream to reopen',
    );
    expect(server.callsOf('Listen').last.appCheck, 'token');
  });

  test('18. T-hang: after 10 s the request goes out without the header, the '
      'auth header intact, one warning, the late answer dropped', () {
    final FirebaseApp app = newApp();
    final TestProvider provider = TestProvider('late')
      ..gate = Completer<void>();
    app.appCheckProvider = provider;
    final List<String> printed = <String>[];
    runZoned(
      () => fakeAsync((FakeAsync async) {
        final ChannelOptionsProvider options = ChannelOptionsProvider(
          databaseId: DatabaseId.forDatabase('p', 'd'),
          credentialsProvider: EmulatorCredentialsProvider.forMockUserToken(
            'owner',
            'p',
          ),
          appCheckProvider: FirebaseAppCheckTokenProvider(null, app: app),
        );
        Map<String, String>? sent;
        Future<Map<String, String>> metadata() async {
          final Map<String, String> m = <String, String>{};
          for (final MetadataProvider p
              in options.callOptions.metadataProviders) {
            await p(m, 'uri');
          }
          return m;
        }

        unawaited(metadata().then((Map<String, String> m) => sent = m));
        async.elapse(const Duration(seconds: 9));
        expect(sent, isNull);
        async.elapse(const Duration(seconds: 1));
        expect(sent, isNotNull);
        expect(sent!.containsKey(appCheckHeader), isFalse);
        expect(sent!['Authorization'], 'Bearer owner');

        // A second hang: still one warning for the instance.
        Map<String, String>? second;
        unawaited(metadata().then((Map<String, String> m) => second = m));
        async.elapse(FirebaseAppCheckTokenProvider.providerWait);
        expect(second!.containsKey(appCheckHeader), isFalse);

        // The late answers are dropped.
        final Map<String, String> before = Map<String, String>.of(sent!);
        provider.gate!.complete();
        async.flushMicrotasks();
        expect(sent, before);
        expect(second!.containsKey(appCheckHeader), isFalse);
      }),
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) =>
            printed.add(line),
      ),
    );
    expect(
      printed.where((String l) => l.contains('did not answer')),
      hasLength(1),
    );
  });

  test('19. T-once: two concurrent requests after an invalidation pass '
      'forceRefresh once', () async {
    final FirebaseApp app = newApp();
    final TestProvider provider = TestProvider('token');
    app.appCheckProvider = provider;
    bool refused = false;
    server.refuse = (ServerCall call) {
      if (call.method == 'RunAggregationQuery' && !refused) {
        refused = true;
        return const GrpcError.unauthenticated('token refused');
      }
      return null;
    };
    final FirebaseFirestore db = open(app);
    await expectLater(
      db.collection('c').count().get(),
      throwsA(
        isA<FirestoreException>().having(
          (FirestoreException e) => e.errorCode,
          'code',
          FirestoreErrorCode.unauthenticated,
        ),
      ),
    );
    await Future.wait(<Future<void>>[
      db.collection('c').count().get(),
      db.collection('c').count().get(),
    ]);
    expect(provider.calls, hasLength(3));
    expect(provider.calls.first, isFalse);
    expect(provider.calls.where((bool force) => force), hasLength(1));
  });

  test('20. T-legacy: an empty token without an error gives no header and no '
      'warning', () async {
    final FirebaseApp app = newApp();
    app.appCheckProvider = TestProvider('');
    final FirebaseFirestore db = open(app);
    late ServerCall call;
    final List<String> printed = await capturePrints(() async {
      call = await request(db);
    });
    expect(call.metadata.containsKey(appCheckHeader), isFalse);
    expect(printed, isEmpty);
  });

  group('21. T-log: with debug logging, neither the token nor the error text '
      'reaches the log', () {
    late InternalLogLevel level;
    setUp(() {
      level = Log.level;
      Log.level = InternalLogLevel.d;
      addTearDown(() => Log.level = level);
    });

    Future<List<String>> getListenWrite(TestProvider provider) async {
      final FirebaseApp app = newApp();
      app.appCheckProvider = provider;
      final FirebaseFirestore db = open(app, mockUserToken: 'owner');
      return capturePrints(() async {
        await db.collection('c').count().get();
        final StreamSubscription<DocumentSnapshot<Map<String, Object?>>> sub =
            db.doc('c/d').snapshots().listen((_) {});
        await db.doc('c/e').set(<String, Object?>{'v': 1});
        await eventually(
          () =>
              server.callsOf('Listen').isNotEmpty &&
              server.callsOf('Write').isNotEmpty,
          'the listen and write streams',
        );
        await sub.cancel();
      });
    }

    test('a real-looking token', () async {
      final List<String> printed = await getListenWrite(
        TestProvider(realLookingToken),
      );
      expect(printed, isNotEmpty);
      for (final String method in <String>[
        'RunAggregationQuery',
        'Listen',
        'Write',
      ]) {
        expect(server.callsOf(method).first.appCheck, realLookingToken);
      }
      expect(printed.join('\n'), isNot(contains(realLookingToken)));
      expect(
        printed.join('\n'),
        isNot(contains(realLookingToken.substring(0, 20))),
      );
    });

    test('a failing provider', () async {
      final List<String> printed = await getListenWrite(
        TestProvider('unused')
          ..result = AppCheckTokenResult.failure(StateError(secretErrorText)),
      );
      expect(printed, contains(contains('StateError')));
      expect(printed.join('\n'), isNot(contains('exchange refused')));
      expect(
        printed.join('\n'),
        isNot(contains(realLookingToken.substring(0, 20))),
      );
    });
  });

  test('22. T-throw: the request is sent with the auth header, the warning '
      'names the type only', () async {
    final FirebaseApp app = newApp();
    app.appCheckProvider = TestProvider('unused')
      ..throwError = StateError(secretErrorText);
    final FirebaseFirestore db = open(app, mockUserToken: 'owner');
    late ServerCall call;
    final List<String> printed = await capturePrints(() async {
      call = await request(db);
    });
    expect(call.metadata.containsKey(appCheckHeader), isFalse);
    expect(call.metadata['authorization'], 'Bearer owner');
    expect(
      printed,
      contains(
        allOf(contains('Failed to get AppCheck token'), contains('StateError')),
      ),
    );
    expect(printed.join('\n'), isNot(contains('exchange refused')));
  });
}
