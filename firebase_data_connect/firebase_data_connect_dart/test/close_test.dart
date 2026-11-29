// `close()`: calls in flight and later calls end `client-closed`, the streams of `subscribe()` end,
// `close()` is idempotent, a deleted app closes the instance, and `close()` during the token wait
// ends `client-closed` with nothing sent.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_transport.dart';
import 'package:test/test.dart';

import 'support/fake_tokens.dart';
import 'support/fake_transport.dart';
import 'support/mock_rest.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'items',
  connector: 'default',
);

DataConnect _dataConnect(FirebaseApp app, FakeTransport transport) =>
    DataConnect.test(
      app,
      connector: _connector,
      transportFactory: transport.create,
    );

TypeMatcher<DataConnectException> _isCode(String code) =>
    isA<DataConnectException>().having((e) => e.code, 'code', code);

Matcher _throwsClientClosed() => throwsA(_isCode('client-closed'));

QueryRef<Map<String, Object?>, Object?> _listItems(DataConnect dc) =>
    dc.query<Map<String, Object?>, Object?>(
      'ListItems',
      decode: (Map<String, Object?> data) => data,
    );

/// The events of one listened stream.
final class _Events {
  _Events(Stream<Object?> stream) {
    stream.listen(
      data.add,
      onError: (Object error) => errors.add(error),
      onDone: () => done = true,
    );
  }

  final List<Object?> data = <Object?>[];
  final List<Object> errors = <Object>[];
  bool done = false;
}

void main() {
  group('in-flight and later calls end client-closed', () {
    test('a call waiting for its response', () async {
      final FakeTransport transport = FakeTransport()..hold();
      final DataConnect dc = _dataConnect(newTestApp(), transport);

      final Future<void> result = expectLater(
        dc.executeQuery('ListItems'),
        _throwsClientClosed(),
      );
      await pumpEventQueue();
      expect(transport.calls, hasLength(1));
      await dc.close();
      await result;
      expect(transport.closeCount, 1);
    });

    test('a REST call in flight is aborted', () async {
      final MockRestClient client = MockRestClient()..hold();
      final DataConnect dc = DataConnect.test(
        newTestApp(),
        connector: _connector,
        httpClient: client,
        transportFactory: RestTransport.new,
      );

      final Future<void> result = expectLater(
        dc.executeMutation('CreateItem'),
        _throwsClientClosed(),
      );
      await pumpEventQueue();
      expect(client.requests, hasLength(1));
      await dc.close();
      await result;
      // The mock counts the abort when the abort trigger's future completes, which is one turn
      // after the call has already ended client-closed.
      await pumpEventQueue();
      expect(client.abortCount, 1);
      expect(client.closeCount, 0, reason: 'an injected client is not closed');
    });

    test('later calls send nothing and ask for no token', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider();
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(app, transport);

      await dc.executeQuery('ListItems');
      await dc.close();
      await expectLater(dc.executeQuery('ListItems'), _throwsClientClosed());
      await expectLater(
        dc.executeMutation('CreateItem'),
        _throwsClientClosed(),
      );
      await expectLater(_listItems(dc).execute(), _throwsClientClosed());
      expect(transport.calls, hasLength(1));
      expect(auth.calls, <bool>[false]);
    });

    test('closed before the first call: no transport is created', () async {
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(newTestApp(), transport);

      await dc.close();
      await expectLater(dc.executeQuery('ListItems'), _throwsClientClosed());
      expect(transport.configs, isEmpty);
      expect(transport.closeCount, 0);
    });
  });

  group('close() during the token wait', () {
    test(
      'ends client-closed with nothing sent once the provider answers',
      () async {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider()..holdCalls();
        installAuth(app, auth);
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = _dataConnect(app, transport);

        final Future<void> result = expectLater(
          dc.executeQuery('ListItems'),
          _throwsClientClosed(),
        );
        await pumpEventQueue();
        await dc.close();
        auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
        await result;
        expect(transport.calls, isEmpty);
      },
    );

    test('ends client-closed when the provider never answers', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        installAuth(app, FakeAuthProvider()..holdCalls());
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );

        Object? error;
        dc
            .executeQuery('ListItems')
            .then<void>((_) {}, onError: (Object e) => error = e);
        async.flushMicrotasks();
        unawaited(dc.close());
        async.elapse(const Duration(seconds: 10));
        expect(error, _isCode('client-closed'));
        expect(transport.calls, isEmpty);
      });
    });

    test('an App Check wait ends the same way', () async {
      final FirebaseApp app = newTestApp();
      final FakeAppCheckProvider appCheck = FakeAppCheckProvider()..holdCalls();
      app.appCheckProvider = appCheck;
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(app, transport);

      final Future<void> result = expectLater(
        dc.executeQuery('ListItems'),
        _throwsClientClosed(),
      );
      await pumpEventQueue();
      await dc.close();
      appCheck.waiting.single.complete(AppCheckTokenResult(fakeAppCheckToken));
      await result;
      expect(transport.calls, isEmpty);
    });
  });

  group('streams closed', () {
    test('a stream that is listened to ends with client-closed', () async {
      final FakeTransport transport = FakeTransport()
        ..respond(<String, Object?>{'items': <Object?>[]});
      final DataConnect dc = _dataConnect(newTestApp(), transport);

      final _Events events = _Events(_listItems(dc).subscribe());
      await pumpEventQueue();
      expect(events.data, hasLength(1));

      await dc.close();
      await pumpEventQueue();
      expect(events.errors, <Matcher>[_isCode('client-closed')]);
      expect(events.done, isTrue);
    });

    test(
      'a stream listened to after close ends at once and sends nothing',
      () async {
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = _dataConnect(newTestApp(), transport);

        await dc.close();
        final _Events events = _Events(_listItems(dc).subscribe());
        await pumpEventQueue();
        expect(events.data, isEmpty);
        expect(events.errors, <Matcher>[_isCode('client-closed')]);
        expect(events.done, isTrue);
        expect(transport.calls, isEmpty);
      },
    );
  });

  group("the caller's own streams", () {
    test(
      'close() completes when the cancel of onTokenChanged never does',
      () async {
        final FirebaseApp app = newTestApp();
        final _NeverCancelledAuth auth = _NeverCancelledAuth();
        app.authProvider = auth;
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = _dataConnect(app, transport);
        // A query listens to onTokenChanged.
        await dc.executeQuery('ListItems');
        final int cancelsBefore = auth.cancels;

        await dc.close().timeout(const Duration(seconds: 5));
        expect(auth.cancels, greaterThan(cancelsBefore));
        expect(transport.closeCount, 1);
      },
    );
  });

  group('idempotent', () {
    test('a second close returns the same future and closes once', () async {
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(newTestApp(), transport);
      await dc.executeQuery('ListItems');

      final Future<void> first = dc.close();
      final Future<void> second = dc.close();
      expect(identical(first, second), isTrue);
      await first;
      await dc.close();
      expect(transport.closeCount, 1);
    });
  });

  group('app deletion closes', () {
    test(
      'calls end client-closed, at once and later; the transport closes',
      () async {
        final FirebaseApp app = newTestApp();
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = _dataConnect(app, transport);
        await dc.executeQuery('ListItems');

        unawaited(app.delete());
        // Before `onDeleteApp` is delivered.
        await expectLater(dc.executeQuery('ListItems'), _throwsClientClosed());
        await pumpEventQueue();
        await expectLater(
          dc.executeMutation('CreateItem'),
          _throwsClientClosed(),
        );
        expect(transport.calls, hasLength(1));
        expect(transport.closeCount, 1);
      },
    );

    test('streams end with client-closed', () async {
      final FirebaseApp app = newTestApp();
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(app, transport);
      final _Events events = _Events(_listItems(dc).subscribe());
      await pumpEventQueue();
      expect(events.data, hasLength(1));

      await app.delete();
      await pumpEventQueue();
      expect(events.errors, <Matcher>[_isCode('client-closed')]);
      expect(events.done, isTrue);
    });

    test('an app deleted during the token wait ends client-closed', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider()..holdCalls();
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(app, transport);

      final Future<void> result = expectLater(
        dc.executeQuery('ListItems'),
        _throwsClientClosed(),
      );
      await pumpEventQueue();
      await app.delete();
      auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
      await result;
      expect(transport.calls, isEmpty);
    });
  });
}

/// An Auth provider whose `onTokenChanged` subscriptions never finish cancelling.
final class _NeverCancelledAuth extends AuthTokenProvider {
  /// How many subscriptions were cancelled (their cancel futures never complete).
  int cancels = 0;

  @override
  String? get uid => null;

  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) async =>
      GetTokenResult(fakeAuthToken);

  @override
  Stream<AuthTokenChange> get onTokenChanged {
    return StreamController<AuthTokenChange>(
      onCancel: () {
        cancels += 1;
        return Completer<void>().future;
      },
    ).stream;
  }
}
