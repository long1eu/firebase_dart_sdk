// `QueryRef.subscribe()` in 0.1.0 (the group names number its rules 1 to 4), with fake time and the fake transport. The
// hub fans out the raw data map and each listener's own ref decodes it.
library;

import 'dart:async';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show RpcStatus;
import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/api/subscriptions.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:test/test.dart';

import 'support/fake_tokens.dart';
import 'support/fake_transport.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'svc',
  connector: 'conn',
);

Map<String, Object?> _items(int count) => <String, Object?>{
  'items': <Object?>[
    for (int i = 0; i < count; i++) <String, Object?>{'id': 'i$i'},
  ],
};

int _countOf(Map<String, Object?> data) =>
    (data['items']! as List<Object?>).length;

Map<String, Object?> _sameMap(Map<String, Object?> data) => data;

/// What a listener received, in order: data, errors, and whether the stream ended.
final class _Recorder<T> {
  _Recorder(Stream<QueryResult<T, Map<String, Object?>>> stream) {
    subscription = stream.listen(
      (QueryResult<T, Map<String, Object?>> result) => events.add(result.data),
      onError: (Object error) => events.add(error),
      onDone: () => done = true,
    );
  }

  final List<Object?> events = <Object?>[];
  late final StreamSubscription<QueryResult<T, Map<String, Object?>>>
  subscription;
  bool done = false;

  /// Cancels without awaiting (never await a cancel future inside the fake zone).
  void cancel() => unawaited(subscription.cancel());
}

/// A test inside the fake zone with a fresh instance over a fake transport.
void _fakeTest(
  String description,
  void Function(FakeAsync async, FakeTransport transport, DataConnect dc) body,
) {
  test(description, () {
    fakeAsync((FakeAsync async) {
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = DataConnect.test(
        newTestApp(),
        connector: _connector,
        transportFactory: transport.create,
        elapsed: () => async.elapsed,
      );
      body(async, transport, dc);
      unawaited(dc.close());
      async.flushMicrotasks();
    });
  });
}

QueryRef<Map<String, Object?>, Map<String, Object?>> _ref(
  DataConnect dc, {
  Map<String, Object?>? variables,
  String name = 'ListItems',
}) => dc.query<Map<String, Object?>, Map<String, Object?>>(
  name,
  decode: _sameMap,
  variables: variables,
);

/// An Auth provider without a user id whose `onTokenChanged` is the stream it was given.
final class _StreamAuth extends AuthTokenProvider {
  _StreamAuth(this.onTokenChanged);

  @override
  final Stream<AuthTokenChange> onTokenChanged;

  @override
  String? get uid => null;

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async =>
      IdTokenResult(fakeAuthToken);
}

TypeMatcher<DataConnectException> _code(String code) =>
    isA<DataConnectException>().having(
      (DataConnectException e) => e.code,
      'code',
      code,
    );

void main() {
  group('5.10 item 1: the first listener', () {
    _fakeTest('runs the query once and gets its result', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport.respond(_items(2));
      final Stream<QueryResult<Map<String, Object?>, Map<String, Object?>>>
      stream = _ref(dc).subscribe();
      expect(stream.isBroadcast, isTrue);
      async.flushMicrotasks();
      expect(
        transport.calls,
        isEmpty,
        reason: 'nothing runs before a listener',
      );
      final _Recorder<Map<String, Object?>> recorder =
          _Recorder<Map<String, Object?>>(stream);
      async.flushMicrotasks();
      expect(transport.calls, hasLength(1));
      expect(transport.calls.single.kind, OperationKind.query);
      expect(transport.calls.single.operationName, 'ListItems');
      expect(recorder.events, <Object?>[_items(2)]);
      expect(recorder.done, isFalse);
    });

    _fakeTest('gets the error of that query, and the stream stays open', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      final QueryRef<Map<String, Object?>, Map<String, Object?>> ref = _ref(dc);
      transport
        ..fail(RpcStatus.notFound)
        ..respond(_items(1));
      final _Recorder<Map<String, Object?>> recorder =
          _Recorder<Map<String, Object?>>(ref.subscribe());
      async.flushMicrotasks();
      expect(recorder.events, <Object?>[_code('not-found')]);
      expect(recorder.done, isFalse);
      unawaited(ref.execute());
      async.flushMicrotasks();
      expect(recorder.events, hasLength(2));
      expect(recorder.events.last, _items(1));
    });

    _fakeTest('a second listener of the same id does not run the query again', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport.respond(_items(1));
      final _Recorder<Map<String, Object?>> first =
          _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
      async.flushMicrotasks();
      final _Recorder<Map<String, Object?>> second =
          _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
      async.flushMicrotasks();
      expect(transport.calls, hasLength(1));
      expect(first.events, <Object?>[_items(1)]);
      expect(second.events, <Object?>[_items(1)]);
    });

    _fakeTest('variables that break the value rules end the stream', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      final _Recorder<Map<String, Object?>> recorder =
          _Recorder<Map<String, Object?>>(
            _ref(dc, variables: <String, Object?>{'x': double.nan}).subscribe(),
          );
      async.flushMicrotasks();
      expect(recorder.events, <Object?>[isA<ArgumentError>()]);
      expect(recorder.done, isTrue);
      expect(transport.calls, isEmpty);
    });
  });

  group('5.10 item 2: later results', () {
    _fakeTest('every successful execute of the id reaches every listener', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport
        ..respond(_items(1))
        ..respond(_items(2))
        ..respond(_items(3));
      final _Recorder<Map<String, Object?>> a = _Recorder<Map<String, Object?>>(
        _ref(dc).subscribe(),
      );
      async.flushMicrotasks();
      final _Recorder<Map<String, Object?>> b = _Recorder<Map<String, Object?>>(
        _ref(dc).subscribe(),
      );
      async.flushMicrotasks();
      unawaited(_ref(dc).execute());
      async.flushMicrotasks();
      unawaited(dc.executeQuery('ListItems'));
      async.flushMicrotasks();
      expect(a.events, <Object?>[_items(1), _items(2), _items(3)]);
      expect(b.events, <Object?>[_items(1), _items(2), _items(3)]);
    });

    _fakeTest('variables in another key order are the same id', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport
        ..respond(_items(1))
        ..respond(_items(2));
      final _Recorder<Map<String, Object?>> recorder =
          _Recorder<Map<String, Object?>>(
            _ref(
              dc,
              variables: <String, Object?>{
                'a': 1,
                'm': <String, Object?>{'x': 1, 'y': 2},
              },
            ).subscribe(),
          );
      async.flushMicrotasks();
      unawaited(
        _ref(
          dc,
          variables: <String, Object?>{
            'm': <String, Object?>{'y': 2, 'x': 1},
            'a': 1,
          },
        ).execute(),
      );
      async.flushMicrotasks();
      expect(recorder.events, <Object?>[_items(1), _items(2)]);
    });

    _fakeTest('another id is not delivered', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport
        ..respond(_items(1))
        ..respond(_items(2))
        ..respond(_items(3));
      final _Recorder<Map<String, Object?>> recorder =
          _Recorder<Map<String, Object?>>(
            _ref(dc, variables: <String, Object?>{'a': 1}).subscribe(),
          );
      async.flushMicrotasks();
      unawaited(_ref(dc, variables: <String, Object?>{'a': 2}).execute());
      unawaited(_ref(dc, name: 'Other').execute());
      async.flushMicrotasks();
      expect(recorder.events, <Object?>[_items(1)]);
    });

    _fakeTest('an older request answering last is not emitted', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport.respond(_items(1));
      final _Recorder<Map<String, Object?>> recorder =
          _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
      async.flushMicrotasks();
      // The mutation in between keeps the second execute from joining the first one's request.
      transport
        ..answerAfter(
          const Duration(seconds: 2),
          WireResponse(data: _items(2), errors: const <GraphqlError>[]),
        )
        ..respond(<String, Object?>{})
        ..answerAfter(
          const Duration(seconds: 1),
          WireResponse(data: _items(3), errors: const <GraphqlError>[]),
        );
      unawaited(_ref(dc).execute());
      async.flushMicrotasks();
      unawaited(dc.executeMutation('Touch'));
      async.flushMicrotasks();
      unawaited(_ref(dc).execute());
      async.elapse(const Duration(seconds: 3));
      expect(recorder.events, <Object?>[_items(1), _items(3)]);
    });

    _fakeTest('a failed execute is not emitted; its caller gets the error', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport
        ..respond(_items(1))
        ..fail(RpcStatus.unavailable)
        ..respond(
          _items(9),
          errors: <GraphqlError>[GraphqlError(message: 'partial')],
        );
      final _Recorder<Map<String, Object?>> recorder =
          _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
      async.flushMicrotasks();
      final List<Object> errors = <Object>[];
      _ref(dc).execute().then<void>((_) {}, onError: errors.add);
      async.flushMicrotasks();
      _ref(dc).execute().then<void>((_) {}, onError: errors.add);
      async.flushMicrotasks();
      expect(errors, <Object>[_code('unavailable'), _code('partial-error')]);
      expect(recorder.events, <Object?>[_items(1)]);
    });
  });

  group('request order', () {
    /// Starts two executes of the default ref that do not share a request (a mutation in between),
    /// both held; returns their completers, the older first.
    (Completer<WireResult>, Completer<WireResult>) startTwo(
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport
        ..hold()
        ..respond(<String, Object?>{})
        ..hold();
      unawaited(_ref(dc).execute());
      async.flushMicrotasks();
      unawaited(dc.executeMutation('Touch'));
      async.flushMicrotasks();
      unawaited(_ref(dc).execute());
      async.flushMicrotasks();
      return (transport.held[transport.held.length - 2], transport.held.last);
    }

    WireResponse dataOf(int count) =>
        WireResponse(data: _items(count), errors: const <GraphqlError>[]);

    _fakeTest('an older response after a newer one is dropped', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport.respond(_items(1));
      final _Recorder<Map<String, Object?>> recorder =
          _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
      async.flushMicrotasks();
      final (Completer<WireResult> older, Completer<WireResult> newer) =
          startTwo(async, transport, dc);
      newer.complete(dataOf(3));
      async.flushMicrotasks();
      older.complete(dataOf(2));
      async.flushMicrotasks();
      expect(recorder.events, <Object?>[_items(1), _items(3)]);
    });

    _fakeTest(
      'a listener joining after the dropped response gets the newer data',
      (FakeAsync async, FakeTransport transport, DataConnect dc) {
        transport.respond(_items(1));
        _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        final (Completer<WireResult> older, Completer<WireResult> newer) =
            startTwo(async, transport, dc);
        newer.complete(dataOf(3));
        async.flushMicrotasks();
        older.complete(dataOf(2));
        async.flushMicrotasks();
        final _Recorder<Map<String, Object?>> joiner =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(joiner.events, <Object?>[_items(3)]);
      },
    );

    _fakeTest('responses in request order all arrive', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport.respond(_items(1));
      final _Recorder<Map<String, Object?>> recorder =
          _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
      async.flushMicrotasks();
      final (Completer<WireResult> older, Completer<WireResult> newer) =
          startTwo(async, transport, dc);
      older.complete(dataOf(2));
      async.flushMicrotasks();
      newer.complete(dataOf(2));
      async.flushMicrotasks();
      expect(
        recorder.events,
        <Object?>[_items(1), _items(2), _items(2)],
        reason: 'a newer request with equal data is still delivered',
      );
    });

    test('the same sequence number is delivered again', () {
      final SubscriptionHub hub = SubscriptionHub(uid: () => null);
      final FakeTransport transport = FakeTransport()..hold();
      fakeAsync((FakeAsync async) {
        final DataConnect dc = DataConnect.test(
          newTestApp(),
          connector: _connector,
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );
        final QueryRef<Map<String, Object?>, Map<String, Object?>> ref = _ref(
          dc,
        );
        final _Recorder<Map<String, Object?>> recorder =
            _Recorder<Map<String, Object?>>(hub.subscribe(ref));
        async.flushMicrotasks();
        final DateTime at = DateTime.utc(2026);
        final int sequence = hub.nextSequence();
        hub
          ..publish(
            ref.operationId,
            _items(1),
            at,
            uid: null,
            sequence: sequence,
          )
          ..publish(
            ref.operationId,
            _items(2),
            at,
            uid: null,
            sequence: sequence,
          )
          ..publish(
            ref.operationId,
            _items(3),
            at,
            uid: null,
            sequence: sequence - 1,
          );
        async.flushMicrotasks();
        expect(recorder.events, <Object?>[_items(1), _items(2)]);
        unawaited(hub.close());
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });

    test('holds across a user switch and back', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider(fakeAuthToken, 'user-1');
        installAuth(app, auth);
        final FakeTransport transport = FakeTransport()
          ..respond(_items(1))
          ..hold()
          ..hold();
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );
        final _Recorder<Map<String, Object?>> recorder =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        unawaited(_ref(dc).execute());
        async.flushMicrotasks();
        final Completer<WireResult> user1Older = transport.held[0];
        auth.changeUser('user-2');
        async.flushMicrotasks();
        unawaited(_ref(dc).execute());
        async.flushMicrotasks();
        final Completer<WireResult> user2Newer = transport.held[1];
        user2Newer.complete(dataOf(5));
        async.flushMicrotasks();
        expect(recorder.events, <Object?>[_items(1), _items(5)]);
        auth.changeUser('user-1');
        async.flushMicrotasks();
        user1Older.complete(dataOf(2));
        async.flushMicrotasks();
        expect(
          recorder.events,
          <Object?>[_items(1), _items(5)],
          reason: 'user-1 is signed in again, but its request is older',
        );
        final _Recorder<Map<String, Object?>> joiner =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(joiner.events, isEmpty, reason: 'stored for user-2');
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });
  });

  group('two refs, one id, two decoders', () {
    _fakeTest('each listener gets its own type', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport
        ..respond(_items(1))
        ..respond(_items(2));
      final QueryRef<int, Map<String, Object?>> counting = dc
          .query<int, Map<String, Object?>>('ListItems', decode: _countOf);
      final QueryRef<String, Map<String, Object?>> naming = dc
          .query<String, Map<String, Object?>>(
            'ListItems',
            decode: (Map<String, Object?> data) =>
                ((data['items']! as List<Object?>).first!
                        as Map<String, Object?>)['id']!
                    as String,
          );
      expect(counting.operationId, naming.operationId);
      final _Recorder<int> counts = _Recorder<int>(counting.subscribe());
      async.flushMicrotasks();
      final _Recorder<String> names = _Recorder<String>(naming.subscribe());
      async.flushMicrotasks();
      unawaited(counting.execute());
      async.flushMicrotasks();
      expect(counts.events, <Object?>[1, 2]);
      expect(names.events, <Object?>['i0', 'i0']);
      expect(transport.calls, hasLength(2));
    });

    _fakeTest('one decode failure reaches only its listener', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport
        ..respond(_items(1))
        ..respond(_items(0));
      final StateError thrown = StateError('no first item');
      final QueryRef<int, Map<String, Object?>> counting = dc
          .query<int, Map<String, Object?>>('ListItems', decode: _countOf);
      final QueryRef<String, Map<String, Object?>> naming = dc
          .query<String, Map<String, Object?>>(
            'ListItems',
            decode: (Map<String, Object?> data) {
              final List<Object?> items = data['items']! as List<Object?>;
              if (items.isEmpty) {
                throw thrown;
              }
              return (items.first! as Map<String, Object?>)['id']! as String;
            },
          );
      final _Recorder<int> counts = _Recorder<int>(counting.subscribe());
      final _Recorder<String> names = _Recorder<String>(naming.subscribe());
      async.flushMicrotasks();
      unawaited(counting.execute());
      async.flushMicrotasks();
      expect(counts.events, <Object?>[1, 0]);
      expect(names.events, <Object?>[
        'i0',
        _code(
          'codec-failed',
        ).having((DataConnectException e) => e.cause, 'cause', same(thrown)),
      ]);
      expect(names.done, isFalse);
      expect(counts.done, isFalse);
    });

    _fakeTest('listeners never share a map', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport
        ..respond(_items(1))
        ..respond(_items(1));
      final QueryRef<int, Map<String, Object?>> clearing = dc
          .query<int, Map<String, Object?>>(
            'ListItems',
            decode: (Map<String, Object?> data) {
              (data['items']! as List<Object?>).clear();
              return 0;
            },
          );
      final _Recorder<int> cleared = _Recorder<int>(clearing.subscribe());
      final _Recorder<Map<String, Object?>> plain =
          _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
      async.flushMicrotasks();
      unawaited(_ref(dc).execute());
      async.flushMicrotasks();
      expect(cleared.events, <Object?>[0, 0]);
      expect(plain.events, <Object?>[_items(1), _items(1)]);
    });
  });

  group('5.10 item 3: a listener joining while others listen', () {
    _fakeTest('gets the last data, decoded by its ref', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport
        ..respond(_items(1))
        ..respond(_items(2));
      final _Recorder<Map<String, Object?>> first =
          _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
      async.flushMicrotasks();
      unawaited(_ref(dc).execute());
      async.flushMicrotasks();
      final _Recorder<int> joiner = _Recorder<int>(
        dc
            .query<int, Map<String, Object?>>('ListItems', decode: _countOf)
            .subscribe(),
      );
      async.flushMicrotasks();
      expect(joiner.events, <Object?>[2]);
      expect(first.events, <Object?>[_items(1), _items(2)]);
      expect(transport.calls, hasLength(2));
    });

    _fakeTest(
      'gets nothing while the first query is still in flight, then its result',
      (FakeAsync async, FakeTransport transport, DataConnect dc) {
        transport.hold();
        final _Recorder<Map<String, Object?>> first =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        final _Recorder<Map<String, Object?>> joiner =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(joiner.events, isEmpty);
        transport.held.single.complete(
          WireResponse(data: _items(4), errors: const <GraphqlError>[]),
        );
        async.flushMicrotasks();
        expect(first.events, <Object?>[_items(4)]);
        expect(joiner.events, <Object?>[_items(4)]);
        expect(transport.calls, hasLength(1));
      },
    );

    test('uid change blocks replay', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider(fakeAuthToken, 'user-1');
        installAuth(app, auth);
        final FakeTransport transport = FakeTransport()
          ..respond(_items(1))
          ..respond(_items(2));
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );
        final _Recorder<Map<String, Object?>> first =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(first.events, <Object?>[_items(1)]);
        auth.changeUser('user-2');
        final _Recorder<Map<String, Object?>> joiner =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(
          joiner.events,
          isEmpty,
          reason: 'stored for user-1, joined as user-2',
        );
        unawaited(_ref(dc).execute());
        async.flushMicrotasks();
        expect(joiner.events, <Object?>[_items(2)]);
        expect(first.events, <Object?>[_items(1), _items(2)]);
        final _Recorder<Map<String, Object?>> third =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(third.events, <Object?>[_items(2)], reason: 'stored for user-2');
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });

    test('a sign-out between store and join blocks replay', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider(fakeAuthToken, 'user-1');
        installAuth(app, auth);
        final FakeTransport transport = FakeTransport()..respond(_items(1));
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );
        _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        auth.changeUser(null);
        final _Recorder<Map<String, Object?>> joiner =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(joiner.events, isEmpty);
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });

    _fakeTest('no Auth provider: uid is null and replay works', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport.respond(_items(1));
      final _Recorder<Map<String, Object?>> first =
          _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
      async.flushMicrotasks();
      final _Recorder<Map<String, Object?>> joiner =
          _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
      async.flushMicrotasks();
      expect(first.events, <Object?>[_items(1)]);
      expect(joiner.events, <Object?>[_items(1)]);
      unawaited(_ref(dc).execute());
      async.flushMicrotasks();
      expect(joiner.events, hasLength(2));
    });
  });

  // What a group keeps for later listeners was fetched with one token. The user id alone cannot
  // tell two identities apart: service accounts have none, and a user's claims change.
  group('stored data and the identity it was fetched for', () {
    test('a token change of the same user blocks replay', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider(fakeAuthToken, 'user-1');
        installAuth(app, auth);
        final FakeTransport transport = FakeTransport()
          ..respond(_items(1))
          ..respond(_items(2));
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );
        final _Recorder<Map<String, Object?>> first =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(first.events, <Object?>[_items(1)]);
        // The same user with new claims.
        auth.changeUser('user-1', 'FAKE-DC-AUTH-FEWER-CLAIMS');
        final _Recorder<Map<String, Object?>> joiner =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(
          joiner.events,
          isEmpty,
          reason: 'fetched with the token before the change',
        );
        expect(transport.calls, hasLength(1));
        unawaited(_ref(dc).execute());
        async.flushMicrotasks();
        expect(joiner.events, <Object?>[_items(2)]);
        expect(first.events, <Object?>[_items(1), _items(2)]);
        final _Recorder<Map<String, Object?>> third =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(third.events, <Object?>[_items(2)]);
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });

    test('a token-change error blocks replay', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final StreamController<AuthTokenChange> changes =
            StreamController<AuthTokenChange>.broadcast(sync: true);
        app.authProvider = _StreamAuth(changes.stream);
        final FakeTransport transport = FakeTransport()..respond(_items(1));
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );
        _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        changes.addError(StateError('FAKE-DC-STREAM-ERROR'));
        final _Recorder<Map<String, Object?>> joiner =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(joiner.events, isEmpty);
        unawaited(dc.close());
        unawaited(changes.close());
        async.flushMicrotasks();
      });
    });

    test('a replaced provider without a user id blocks replay', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        // Two service accounts: neither has a uid.
        installAuth(app, FakeAuthProvider('FAKE-DC-ACCOUNT-X'));
        final FakeTransport transport = FakeTransport()
          ..respond(_items(1))
          ..respond(_items(2));
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );
        final _Recorder<Map<String, Object?>> first =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(first.events, <Object?>[_items(1)]);
        // A stream obtained under X and listened to under Y joins as Y.
        final Stream<QueryResult<Map<String, Object?>, Map<String, Object?>>>
        obtainedBefore = _ref(dc).subscribe();
        installAuth(app, FakeAuthProvider('FAKE-DC-ACCOUNT-Y'));
        final _Recorder<Map<String, Object?>> joiner =
            _Recorder<Map<String, Object?>>(obtainedBefore);
        async.flushMicrotasks();
        expect(joiner.events, isEmpty, reason: 'stored for account X');
        expect(transport.calls, hasLength(1));
        unawaited(_ref(dc).execute());
        async.flushMicrotasks();
        expect(transport.calls[1].authToken, 'FAKE-DC-ACCOUNT-Y');
        expect(joiner.events, <Object?>[_items(2)]);
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });

    test('the response to a request of a replaced provider is not published', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        installAuth(app, FakeAuthProvider('FAKE-DC-ACCOUNT-X'));
        final FakeTransport transport = FakeTransport()
          ..hold()
          ..respond(_items(2));
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );
        final _Recorder<Map<String, Object?>> first =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(transport.calls.single.authToken, 'FAKE-DC-ACCOUNT-X');
        installAuth(app, FakeAuthProvider('FAKE-DC-ACCOUNT-Y'));
        // Nothing was called since the replacement: the publish itself must notice it.
        transport.held.single.complete(
          WireResponse(data: _items(1), errors: const <GraphqlError>[]),
        );
        async.flushMicrotasks();
        expect(first.events, isEmpty, reason: 'fetched as account X');
        final _Recorder<Map<String, Object?>> joiner =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(joiner.events, isEmpty, reason: 'nothing of X was kept');
        // Account Y's own request reaches both.
        unawaited(_ref(dc).execute());
        async.flushMicrotasks();
        expect(first.events, <Object?>[_items(2)]);
        expect(joiner.events, <Object?>[_items(2)]);
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });

    test('a token refreshed by the Auth retry of the first fetch still '
        'reaches the listener', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider(fakeAuthToken, 'user-1');
        installAuth(app, auth);
        String current = fakeAuthToken;
        auth.answer = (bool force) async {
          if (force) {
            // A real provider announces the token it refreshed, and gives it from then on. The
            // announcement falls into the token wait, so the runner fetches once more.
            current = 'FAKE-DC-AUTH-REFRESHED';
            auth.changeUser('user-1', current);
          }
          return IdTokenResult(current);
        };
        final FakeTransport transport = FakeTransport()
          ..fail(RpcStatus.unauthenticated)
          ..respond(_items(1));
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );
        final _Recorder<Map<String, Object?>> first =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(transport.calls, hasLength(2));
        expect(transport.calls.last.authToken, 'FAKE-DC-AUTH-REFRESHED');
        expect(auth.calls, <bool>[false, true, false]);
        expect(first.events, <Object?>[_items(1)]);
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });

    test('a provider that cannot be listened to ends the stream', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final StreamController<AuthTokenChange> taken =
            StreamController<AuthTokenChange>();
        taken.stream.listen((AuthTokenChange _) {});
        app.authProvider = _StreamAuth(taken.stream);
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );
        final _Recorder<Map<String, Object?>> recorder =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(recorder.events, <Object?>[isStateError]);
        expect(recorder.done, isTrue);
        expect(transport.calls, isEmpty);
        unawaited(dc.close());
        unawaited(taken.close());
        async.flushMicrotasks();
      });
    });
  });

  group('5.10 item 4: the end', () {
    _fakeTest('when the last listener cancels, nothing is kept', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport
        ..respond(_items(1))
        ..respond(_items(2))
        ..respond(_items(3));
      final _Recorder<Map<String, Object?>> a = _Recorder<Map<String, Object?>>(
        _ref(dc).subscribe(),
      );
      final _Recorder<Map<String, Object?>> b = _Recorder<Map<String, Object?>>(
        _ref(dc).subscribe(),
      );
      async.flushMicrotasks();
      a.cancel();
      b.cancel();
      async.flushMicrotasks();
      unawaited(_ref(dc).execute());
      async.flushMicrotasks();
      expect(a.events, <Object?>[_items(1)]);
      expect(b.events, <Object?>[_items(1)]);
      final _Recorder<Map<String, Object?>> again =
          _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
      async.flushMicrotasks();
      expect(
        transport.calls,
        hasLength(3),
        reason: 'the new first listener runs the query',
      );
      expect(again.events, <Object?>[
        _items(3),
      ], reason: 'no replay of _items(2)');
    });

    _fakeTest('one listener cancelling leaves the others', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport
        ..respond(_items(1))
        ..respond(_items(2));
      final _Recorder<Map<String, Object?>> a = _Recorder<Map<String, Object?>>(
        _ref(dc).subscribe(),
      );
      final _Recorder<Map<String, Object?>> b = _Recorder<Map<String, Object?>>(
        _ref(dc).subscribe(),
      );
      async.flushMicrotasks();
      a.cancel();
      async.flushMicrotasks();
      unawaited(_ref(dc).execute());
      async.flushMicrotasks();
      expect(a.events, <Object?>[_items(1)]);
      expect(b.events, <Object?>[_items(1), _items(2)]);
    });

    _fakeTest('after close() each stream emits client-closed and closes', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      transport.respond(_items(1));
      final _Recorder<Map<String, Object?>> a = _Recorder<Map<String, Object?>>(
        _ref(dc).subscribe(),
      );
      final _Recorder<Map<String, Object?>> b = _Recorder<Map<String, Object?>>(
        _ref(dc, name: 'Other').subscribe(),
      );
      async.flushMicrotasks();
      unawaited(dc.close());
      async.flushMicrotasks();
      expect(a.events, <Object?>[_items(1), _code('client-closed')]);
      expect(a.done, isTrue);
      expect(b.events.last, _code('client-closed'));
      expect(b.done, isTrue);
    });

    _fakeTest('a stream listened to after close() ends with client-closed', (
      FakeAsync async,
      FakeTransport transport,
      DataConnect dc,
    ) {
      final Stream<QueryResult<Map<String, Object?>, Map<String, Object?>>>
      stream = _ref(dc).subscribe();
      unawaited(dc.close());
      async.flushMicrotasks();
      final _Recorder<Map<String, Object?>> recorder =
          _Recorder<Map<String, Object?>>(stream);
      async.flushMicrotasks();
      expect(recorder.events, <Object?>[_code('client-closed')]);
      expect(recorder.done, isTrue);
      expect(transport.calls, isEmpty);
    });

    _fakeTest(
      'a first query in flight at close() ends its stream with client-closed',
      (FakeAsync async, FakeTransport transport, DataConnect dc) {
        transport.hold();
        final _Recorder<Map<String, Object?>> recorder =
            _Recorder<Map<String, Object?>>(_ref(dc).subscribe());
        async.flushMicrotasks();
        expect(transport.calls, hasLength(1));
        unawaited(dc.close());
        async.flushMicrotasks();
        expect(recorder.events, <Object?>[_code('client-closed')]);
        expect(recorder.done, isTrue);
      },
    );
  });
}
