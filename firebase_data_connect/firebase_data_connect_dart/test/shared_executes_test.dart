// Identical queries in flight share one request; mutations never do.
library;

import 'dart:async';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:test/test.dart';

import 'support/fake_tokens.dart';
import 'support/fake_transport.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'svc',
  connector: 'conn',
);

Map<String, Object?> _sameMap(Map<String, Object?> data) => data;

typedef _Result = QueryResult<Map<String, Object?>, Map<String, Object?>>;

QueryRef<Map<String, Object?>, Map<String, Object?>> _ref(
  DataConnect dc, {
  Map<String, Object?>? variables = const <String, Object?>{'limit': 3},
  String name = 'ListItems',
}) => dc.query<Map<String, Object?>, Map<String, Object?>>(
  name,
  decode: _sameMap,
  variables: variables,
);

/// An Auth provider whose `onTokenChanged` stream a test replaces.
final class _SwitchableAuth extends AuthTokenProvider {
  _SwitchableAuth(this.changes);

  Stream<AuthTokenChange> changes;

  @override
  String? get uid => 'user-a';

  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) async =>
      GetTokenResult('token-a');

  @override
  Stream<AuthTokenChange> get onTokenChanged => changes;
}

WireResponse _response(Map<String, Object?> data) =>
    WireResponse(data: data, errors: const <GraphqlError>[]);

void main() {
  late FakeTransport transport;
  late FirebaseApp app;
  late DataConnect dc;

  setUp(() {
    transport = FakeTransport();
    app = newTestApp();
    int ticks = 0;
    dc = DataConnect.test(
      app,
      connector: _connector,
      transportFactory: transport.create,
      // Each reading is one second later, so a shared fetchTime is one reading, not a coincidence.
      now: () => DateTime.utc(2026).add(Duration(seconds: ticks++)),
    );
  });

  tearDown(() => dc.close());

  /// Lets the calls in flight reach the transport.
  Future<void> settle() => Future<void>.delayed(Duration.zero);

  group('one request', () {
    test(
      '5 identical executes send 1 request and get the same result',
      () async {
        transport.hold();
        final List<Future<_Result>> results = <Future<_Result>>[
          for (int i = 0; i < 5; i++) _ref(dc).execute(),
        ];
        await settle();
        expect(transport.calls, hasLength(1));
        transport.held.single.complete(_response(<String, Object?>{'n': 1}));
        final List<_Result> done = await Future.wait(results);
        for (final _Result result in done) {
          expect(result.data, <String, Object?>{'n': 1});
          expect(result.fetchTime, done.first.fetchTime);
        }
        expect(transport.calls, hasLength(1));
      },
    );

    test('each caller gets its own data map', () async {
      transport.hold();
      final Future<_Result> first = _ref(dc).execute();
      final Future<_Result> second = _ref(dc).execute();
      await settle();
      transport.held.single.complete(_response(<String, Object?>{'n': 1}));
      final _Result a = await first;
      final _Result b = await second;
      expect(identical(a.data, b.data), isFalse);
      a.data['n'] = 2;
      expect(b.data, <String, Object?>{'n': 1});
    });

    test('variables in another key order are the same query', () async {
      transport.hold();
      final Future<_Result> first = _ref(
        dc,
        variables: <String, Object?>{
          'a': 1,
          'b': <String, Object?>{'x': 1, 'y': 2},
        },
      ).execute();
      final Future<_Result> second = _ref(
        dc,
        variables: <String, Object?>{
          'b': <String, Object?>{'y': 2, 'x': 1},
          'a': 1,
        },
      ).execute();
      await settle();
      expect(transport.calls, hasLength(1));
      transport.held.single.complete(_response(<String, Object?>{}));
      await Future.wait(<Future<_Result>>[first, second]);
    });

    test('executeQuery shares with a reference of the same query', () async {
      transport.hold();
      final Future<Map<String, Object?>> untyped = dc.executeQuery(
        'ListItems',
        variables: <String, Object?>{'limit': 3},
      );
      final Future<_Result> typed = _ref(dc).execute();
      await settle();
      expect(transport.calls, hasLength(1));
      transport.held.single.complete(_response(<String, Object?>{'n': 1}));
      expect(await untyped, <String, Object?>{'n': 1});
      expect((await typed).data, <String, Object?>{'n': 1});
    });

    test('a subscribe stream gets one result per shared request', () async {
      transport.respond(<String, Object?>{'n': 0});
      final List<_Result> events = <_Result>[];
      final StreamSubscription<_Result> subscription = _ref(
        dc,
      ).subscribe().listen(events.add);
      await settle();
      transport.hold();
      final List<Future<_Result>> results = <Future<_Result>>[
        for (int i = 0; i < 3; i++) _ref(dc).execute(),
      ];
      await settle();
      transport.held.single.complete(_response(<String, Object?>{'n': 1}));
      await Future.wait(results);
      await settle();
      expect(events.map((_Result r) => r.data), <Object?>[
        <String, Object?>{'n': 0},
        <String, Object?>{'n': 1},
      ]);
      expect(transport.calls, hasLength(2));
      await subscription.cancel();
    });
  });

  group('separate requests', () {
    test('different variables', () async {
      transport
        ..hold()
        ..hold();
      final Future<_Result> first = _ref(
        dc,
        variables: <String, Object?>{'limit': 3},
      ).execute();
      final Future<_Result> second = _ref(
        dc,
        variables: <String, Object?>{'limit': 4},
      ).execute();
      await settle();
      expect(transport.calls.map((FakeCall c) => c.variables), <Object?>[
        <String, Object?>{'limit': 3},
        <String, Object?>{'limit': 4},
      ]);
      transport.held[0].complete(_response(<String, Object?>{'n': 3}));
      transport.held[1].complete(_response(<String, Object?>{'n': 4}));
      expect((await first).data, <String, Object?>{'n': 3});
      expect((await second).data, <String, Object?>{'n': 4});
    });

    test('no variables and empty variables', () async {
      transport
        ..hold()
        ..hold();
      final Future<_Result> first = _ref(dc, variables: null).execute();
      final Future<_Result> second = _ref(
        dc,
        variables: <String, Object?>{},
      ).execute();
      await settle();
      expect(transport.calls, hasLength(2));
      for (final Completer<WireResult> held in transport.held) {
        held.complete(_response(<String, Object?>{}));
      }
      await Future.wait(<Future<_Result>>[first, second]);
    });

    test('a different operation name', () async {
      transport
        ..hold()
        ..hold();
      final Future<_Result> first = _ref(dc, name: 'ListItems').execute();
      final Future<_Result> second = _ref(dc, name: 'ListOthers').execute();
      await settle();
      expect(transport.calls.map((FakeCall c) => c.operationName), <String>[
        'ListItems',
        'ListOthers',
      ]);
      for (final Completer<WireResult> held in transport.held) {
        held.complete(_response(<String, Object?>{}));
      }
      await Future.wait(<Future<_Result>>[first, second]);
    });

    test('two instances of one connector', () async {
      final DataConnect other = DataConnect.test(
        app,
        connector: _connector,
        transportFactory: transport.create,
      );
      addTearDown(other.close);
      transport
        ..hold()
        ..hold();
      final Future<_Result> first = _ref(dc).execute();
      final Future<_Result> second = _ref(other).execute();
      await settle();
      expect(transport.calls, hasLength(2));
      for (final Completer<WireResult> held in transport.held) {
        held.complete(_response(<String, Object?>{}));
      }
      await Future.wait(<Future<_Result>>[first, second]);
    });

    test('identical mutations are never shared', () async {
      transport
        ..hold()
        ..hold()
        ..hold();
      final List<Future<Object?>> results = <Future<Object?>>[
        for (int i = 0; i < 3; i++)
          dc
              .mutation<Map<String, Object?>, Map<String, Object?>>(
                'AddItem',
                decode: _sameMap,
                variables: <String, Object?>{'name': 'a'},
              )
              .execute(),
      ];
      await settle();
      expect(transport.calls, hasLength(3));
      expect(
        transport.calls.map((FakeCall c) => c.kind),
        everyElement(OperationKind.mutation),
      );
      for (final Completer<WireResult> held in transport.held) {
        held.complete(_response(<String, Object?>{'id': 1}));
      }
      await Future.wait(results);
    });

    test(
      'a query after a mutation does not join a request sent before it',
      () async {
        transport
          ..hold()
          ..respond(<String, Object?>{'id': 1})
          ..hold();
        final Future<_Result> before = _ref(dc).execute();
        await settle();
        await dc.executeMutation('AddItem');
        final Future<_Result> after = _ref(dc).execute();
        await settle();
        expect(transport.calls.map((FakeCall c) => c.kind), <OperationKind>[
          OperationKind.query,
          OperationKind.mutation,
          OperationKind.query,
        ]);
        // The older request ends first: it must not take the newer one's entry with it.
        transport.held[0].complete(_response(<String, Object?>{'n': 'old'}));
        expect((await before).data, <String, Object?>{'n': 'old'});
        final Future<_Result> third = _ref(dc).execute();
        await settle();
        expect(transport.calls, hasLength(3));
        transport.held[1].complete(_response(<String, Object?>{'n': 'new'}));
        expect((await after).data, <String, Object?>{'n': 'new'});
        expect((await third).data, <String, Object?>{'n': 'new'});
      },
    );

    test('after close() a query fails at once and joins nothing', () async {
      transport.hold();
      final Future<_Result> inFlight = _ref(dc).execute();
      final Future<void> check = expectLater(
        inFlight,
        throwsA(isA<DataConnectException>()),
      );
      await settle();
      final QueryRef<Map<String, Object?>, Map<String, Object?>> made = _ref(
        dc,
      );
      final Future<void> closing = dc.close();
      await expectLater(made.execute(), throwsStateError);
      await closing;
      await check;
      expect(transport.calls, hasLength(1));
    });

    test('a request that ended is not joined', () async {
      transport
        ..respond(<String, Object?>{'n': 1})
        ..fail(RpcStatus.unavailable)
        ..respond(<String, Object?>{'n': 3});
      expect((await _ref(dc).execute()).data, <String, Object?>{'n': 1});
      await expectLater(
        _ref(dc).execute(),
        throwsA(isA<DataConnectException>()),
      );
      expect((await _ref(dc).execute()).data, <String, Object?>{'n': 3});
      expect(transport.calls, hasLength(3));
    });
  });

  group('auth', () {
    late FakeAuthProvider auth;

    setUp(() {
      auth = FakeAuthProvider('token-a', 'user-a');
      installAuth(app, auth);
    });

    test('a user change starts a new request', () async {
      transport
        ..hold()
        ..hold();
      final Future<_Result> first = _ref(dc).execute();
      await settle();
      auth
        ..changeUser('user-b', 'token-b')
        ..giveToken('token-b');
      final Future<_Result> second = _ref(dc).execute();
      await settle();
      expect(transport.calls.map((FakeCall c) => c.authToken), <String>[
        'token-a',
        'token-b',
      ]);
      transport.held[0].complete(_response(<String, Object?>{'user': 'a'}));
      transport.held[1].complete(_response(<String, Object?>{'user': 'b'}));
      expect((await first).data, <String, Object?>{'user': 'a'});
      expect((await second).data, <String, Object?>{'user': 'b'});
    });

    test('a sign-out starts a new request', () async {
      transport
        ..hold()
        ..hold();
      final Future<_Result> first = _ref(dc).execute();
      await settle();
      auth.changeUser(null);
      final Future<_Result> second = _ref(dc).execute();
      await settle();
      expect(transport.calls, hasLength(2));
      for (final Completer<WireResult> held in transport.held) {
        held.complete(_response(<String, Object?>{}));
      }
      await Future.wait(<Future<_Result>>[first, second]);
    });

    test('two users of one app with the same query: never one request', () async {
      transport.hold();
      final Future<_Result> userA = _ref(dc).execute();
      // The switch comes before user-a's tokens: that call is not sent (retry_test.dart), and
      // user-b's identical query does not join it.
      final Future<void> aborted = expectLater(
        userA,
        throwsA(
          isA<DataConnectException>().having(
            (DataConnectException e) => e.code,
            'code',
            'aborted',
          ),
        ),
      );
      auth
        ..changeUser('user-b', 'token-b')
        ..giveToken('token-b');
      final Future<_Result> userB = _ref(dc).execute();
      await settle();
      await aborted;
      expect(transport.calls.map((FakeCall c) => c.authToken), <String>[
        'token-b',
      ]);
      transport.held.single.complete(_response(<String, Object?>{'user': 'b'}));
      expect((await userB).data, <String, Object?>{'user': 'b'});
    });

    test(
      'a provider that cannot be listened to is not counted as watched',
      () async {
        // A single-subscription stream that already has its listener: listen throws.
        final StreamController<AuthTokenChange> taken =
            StreamController<AuthTokenChange>();
        addTearDown(taken.close);
        taken.stream.listen((AuthTokenChange _) {});
        final _SwitchableAuth provider = _SwitchableAuth(taken.stream);
        app.authProvider = provider;

        await expectLater(_ref(dc).execute(), throwsStateError);
        await expectLater(
          _ref(dc).execute(),
          throwsStateError,
          reason: 'not watched: the next query must not run unwatched',
        );
        expect(transport.calls, isEmpty);

        // Once the stream can be listened to, its token changes end the shares.
        final StreamController<AuthTokenChange> changes =
            StreamController<AuthTokenChange>.broadcast(sync: true);
        addTearDown(changes.close);
        provider.changes = changes.stream;
        transport
          ..hold()
          ..hold();
        final Future<_Result> first = _ref(dc).execute();
        await settle();
        changes.add(AuthTokenChange('token-2'));
        final Future<_Result> second = _ref(dc).execute();
        await settle();
        expect(transport.calls, hasLength(2));
        for (final Completer<WireResult> held in transport.held) {
          held.complete(_response(<String, Object?>{}));
        }
        await Future.wait(<Future<_Result>>[first, second]);
      },
    );

    test('a new token of the same user starts a new request', () async {
      transport
        ..hold()
        ..hold();
      final Future<_Result> first = _ref(dc).execute();
      await settle();
      auth
        ..changeUser('user-a', 'token-a2')
        ..giveToken('token-a2');
      final Future<_Result> second = _ref(dc).execute();
      await settle();
      expect(transport.calls.map((FakeCall c) => c.authToken), <String>[
        'token-a',
        'token-a2',
      ]);
      for (final Completer<WireResult> held in transport.held) {
        held.complete(_response(<String, Object?>{}));
      }
      await Future.wait(<Future<_Result>>[first, second]);
    });

    test('a replaced Auth provider starts a new request', () async {
      transport
        ..hold()
        ..hold();
      final Future<_Result> first = _ref(dc).execute();
      await settle();
      installAuth(app, FakeAuthProvider('token-c', 'user-a'));
      final Future<_Result> second = _ref(dc).execute();
      await settle();
      expect(transport.calls.map((FakeCall c) => c.authToken), <String>[
        'token-a',
        'token-c',
      ]);
      for (final Completer<WireResult> held in transport.held) {
        held.complete(_response(<String, Object?>{}));
      }
      await Future.wait(<Future<_Result>>[first, second]);
    });

    test(
      'a subscribe stream of the next user gets no data of a request sent before the switch',
      () async {
        transport
          ..hold()
          ..hold();
        final Future<_Result> userA = _ref(dc).execute();
        await settle();
        auth.changeUser(null);
        auth
          ..changeUser('user-b', 'token-b')
          ..giveToken('token-b');
        final List<_Result> events = <_Result>[];
        final StreamSubscription<_Result> subscription = _ref(
          dc,
        ).subscribe().listen(events.add);
        await settle();
        expect(transport.calls, hasLength(2));
        transport.held[0].complete(_response(<String, Object?>{'user': 'a'}));
        expect((await userA).data, <String, Object?>{'user': 'a'});
        await settle();
        expect(events, isEmpty);
        transport.held[1].complete(_response(<String, Object?>{'user': 'b'}));
        await settle();
        expect(events.map((_Result r) => r.data), <Object?>[
          <String, Object?>{'user': 'b'},
        ]);
        // A listener that joins now is replayed B's data, not A's.
        final List<_Result> late = <_Result>[];
        final StreamSubscription<_Result> lateSubscription = _ref(
          dc,
        ).subscribe().listen(late.add);
        await settle();
        expect(late.map((_Result r) => r.data), <Object?>[
          <String, Object?>{'user': 'b'},
        ]);
        await subscription.cancel();
        await lateSubscription.cancel();
      },
    );

    test('the same user shares', () async {
      transport.hold();
      final Future<_Result> first = _ref(dc).execute();
      await settle();
      final Future<_Result> second = _ref(dc).execute();
      await settle();
      expect(transport.calls, hasLength(1));
      transport.held.single.complete(_response(<String, Object?>{}));
      await Future.wait(<Future<_Result>>[first, second]);
    });
  });

  group('failures', () {
    test('a failure reaches every caller', () async {
      transport.hold();
      final List<Future<_Result>> results = <Future<_Result>>[
        for (int i = 0; i < 3; i++) _ref(dc).execute(),
      ];
      // Each caller's error is checked below, one after another; until then it must not count as
      // unhandled (dart2wasm reports it as soon as the first expectation is awaited).
      for (final Future<_Result> result in results) {
        result.ignore();
      }
      await settle();
      transport.held.single.complete(const WireFailure(RpcStatus.unavailable));
      for (final Future<_Result> result in results) {
        await expectLater(
          result,
          throwsA(
            isA<DataConnectException>().having(
              (DataConnectException e) => e.code,
              'code',
              'unavailable',
            ),
          ),
        );
      }
      expect(transport.calls, hasLength(1));
    });

    test(
      'GraphQL errors reach every caller, each with its own decode',
      () async {
        transport.hold();
        final Future<_Result> first = _ref(dc).execute();
        final Future<QueryResult<String, Map<String, Object?>>> second = dc
            .query<String, Map<String, Object?>>(
              'ListItems',
              decode: (Map<String, Object?> data) => 'decoded ${data['n']}',
              variables: <String, Object?>{'limit': 3},
            )
            .execute();
        first.ignore();
        second.ignore();
        await settle();
        transport.held.single.complete(
          WireResponse(
            data: <String, Object?>{'n': 1},
            errors: <GraphqlError>[GraphqlError(message: 'partial')],
          ),
        );
        await expectLater(
          first,
          throwsA(
            isA<DataConnectOperationException<Map<String, Object?>>>().having(
              (DataConnectOperationException<Map<String, Object?>> e) => e.data,
              'data',
              <String, Object?>{'n': 1},
            ),
          ),
        );
        await expectLater(
          second,
          throwsA(
            isA<DataConnectOperationException<String>>().having(
              (DataConnectOperationException<String> e) => e.data,
              'data',
              'decoded 1',
            ),
          ),
        );
        expect(transport.calls, hasLength(1));
      },
    );

    test('each caller gets its own rawData and error extensions', () async {
      transport.hold();
      final Future<_Result> first = _ref(dc).execute();
      final Future<_Result> second = _ref(dc).execute();
      first.ignore();
      second.ignore();
      await settle();
      transport.held.single.complete(
        WireResponse(
          data: <String, Object?>{
            'n': <String, Object?>{'v': 1},
          },
          errors: <GraphqlError>[
            GraphqlError(
              message: 'partial',
              extensions: const <String, Object?>{
                'workarounds': <Object?>[
                  <String, Object?>{'description': 'retry'},
                ],
              },
            ),
          ],
        ),
      );
      Future<DataConnectOperationException<Map<String, Object?>>> caught(
        Future<_Result> result,
      ) async {
        try {
          await result;
        } on DataConnectOperationException<Map<String, Object?>> catch (e) {
          return e;
        }
        throw StateError('no error');
      }

      final DataConnectOperationException<Map<String, Object?>> a =
          await caught(first);
      final DataConnectOperationException<Map<String, Object?>> b =
          await caught(second);
      (a.rawData!['n']! as Map<String, Object?>)['v'] = 2;
      ((a.errors.single.extensions['workarounds']! as List<Object?>).single!
              as Map<String, Object?>)['description'] =
          'changed';
      expect(b.rawData, <String, Object?>{
        'n': <String, Object?>{'v': 1},
      });
      expect(b.errors.single.extensions, <String, Object?>{
        'workarounds': <Object?>[
          <String, Object?>{'description': 'retry'},
        ],
      });
      expect(transport.calls, hasLength(1));
    });

    test(
      'close() ends every caller of a shared request with client-closed',
      () async {
        transport.hold();
        final List<Future<_Result>> results = <Future<_Result>>[
          for (int i = 0; i < 3; i++) _ref(dc).execute(),
        ];
        await settle();
        final List<Future<void>> checks = <Future<void>>[
          for (final Future<_Result> result in results)
            expectLater(
              result,
              throwsA(
                isA<DataConnectException>().having(
                  (DataConnectException e) => e.code,
                  'code',
                  'client-closed',
                ),
              ),
            ),
        ];
        await dc.close();
        await Future.wait(checks);
      },
    );
  });

  group('one caller stops waiting', () {
    test('its own timeout leaves the others their result', () {
      fakeAsync((FakeAsync async) {
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = DataConnect.test(
          newTestApp(),
          connector: _connector,
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );
        transport.answerAfter(
          const Duration(seconds: 5),
          _response(<String, Object?>{'n': 1}),
        );
        Object? impatient;
        final List<_Result> patient = <_Result>[];
        _ref(dc)
            .execute()
            .timeout(const Duration(seconds: 1))
            .then<void>((_) {}, onError: (Object error) => impatient = error);
        for (int i = 0; i < 2; i++) {
          _ref(dc).execute().then(patient.add);
        }
        async.elapse(const Duration(seconds: 2));
        expect(impatient, isA<TimeoutException>());
        expect(patient, isEmpty);
        async.elapse(const Duration(seconds: 4));
        expect(patient.map((_Result r) => r.data), <Object?>[
          <String, Object?>{'n': 1},
          <String, Object?>{'n': 1},
        ]);
        expect(transport.calls, hasLength(1));
        // Nothing is left to join: the next execute sends its own request.
        _ref(dc).execute();
        async.flushMicrotasks();
        expect(transport.calls, hasLength(2));
        dc.close();
        async.flushMicrotasks();
      });
    });

    test('the request timeout ends every caller with deadline-exceeded', () {
      fakeAsync((FakeAsync async) {
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = DataConnect.test(
          newTestApp(),
          connector: _connector,
          requestTimeout: const Duration(seconds: 2),
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        )..executeQuery('Warm');
        async.flushMicrotasks();
        transport.hold();
        final List<Object> errors = <Object>[];
        for (int i = 0; i < 3; i++) {
          _ref(dc).execute().then<void>((_) {}, onError: errors.add);
        }
        async.elapse(const Duration(seconds: 3));
        expect(errors, hasLength(3));
        expect(
          errors,
          everyElement(
            isA<DataConnectException>().having(
              (DataConnectException e) => e.code,
              'code',
              'deadline-exceeded',
            ),
          ),
        );
        expect(transport.calls, hasLength(2));
        dc.close();
        async.flushMicrotasks();
      });
    });
  });
}
