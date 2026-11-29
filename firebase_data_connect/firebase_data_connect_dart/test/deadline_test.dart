// Departure 9 of docs/data_connect_decisions.md: `requestTimeout` bounds each attempt, token wait included.
//
// `FakeCall.timeLeft` is the timeout `execute` received. What `tokensFor` received is seen
// through real `TokenSource` behaviour: with providers that hang, the call ends when the
// `timeLeft` it passed runs out.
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
  serviceId: 'items',
  connector: 'default',
);

const Duration _millisecond = Duration(milliseconds: 1);

TypeMatcher<DataConnectException> _isCode(String code) =>
    isA<DataConnectException>().having((e) => e.code, 'code', code);

/// What a future settled with, read inside `fakeAsync`.
final class _Outcome<T> {
  _Outcome(Future<T> future) {
    future.then<void>(
      (T result) {
        value = result;
        done = true;
      },
      onError: (Object failure) {
        error = failure;
        done = true;
      },
    );
  }

  bool done = false;
  T? value;
  Object? error;
}

void main() {
  test('60 s default', () async {
    final FakeTransport transport = FakeTransport();
    final DataConnect dc = DataConnect.test(
      newTestApp(),
      connector: _connector,
      transportFactory: transport.create,
      elapsed: () => Duration.zero,
    );
    addTearDown(dc.close);

    await dc.executeQuery('ListItems');
    expect(transport.calls.single.timeLeft, const Duration(seconds: 60));
  });

  test('a 1 s value is accepted', () async {
    final FakeTransport transport = FakeTransport();
    final DataConnect dc = DataConnect.test(
      newTestApp(),
      connector: _connector,
      requestTimeout: const Duration(seconds: 1),
      transportFactory: transport.create,
      elapsed: () => Duration.zero,
    );
    addTearDown(dc.close);

    await dc.executeQuery('ListItems');
    expect(transport.calls.single.timeLeft, const Duration(seconds: 1));
  });

  test('zero or negative throws ArgumentError', () {
    for (final Duration timeout in <Duration>[
      Duration.zero,
      -_millisecond,
      const Duration(seconds: -60),
    ]) {
      final FakeTransport transport = FakeTransport();
      expect(
        () => DataConnect.test(
          newTestApp(),
          connector: _connector,
          requestTimeout: timeout,
          transportFactory: transport.create,
        ),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => '$e',
            'text',
            contains('requestTimeout'),
          ),
        ),
        reason: '$timeout',
      );
      expect(transport.configs, isEmpty);
    }
  });

  group('timeLeft passed to tokensFor is the attempt\'s remaining time', () {
    test('a hanging Auth provider ends the call at requestTimeout', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider()..holdCalls();
        installAuth(app, auth);
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          requestTimeout: const Duration(seconds: 3),
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );

        final _Outcome<Map<String, Object?>> call = _Outcome(
          dc.executeQuery('ListItems'),
        );
        async.elapse(const Duration(seconds: 3) - _millisecond);
        expect(call.done, isFalse);
        async.elapse(_millisecond);
        expect(call.error, _isCode('deadline-exceeded'));
        expect(transport.calls, isEmpty);
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });

    test('a hanging App Check provider ends the call at requestTimeout', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        installAuth(app, FakeAuthProvider());
        app.appCheckProvider = FakeAppCheckProvider()..holdCalls();
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          requestTimeout: const Duration(seconds: 3),
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );

        final _Outcome<Map<String, Object?>> call = _Outcome(
          dc.executeQuery('ListItems'),
        );
        async.elapse(const Duration(seconds: 3) - _millisecond);
        expect(call.done, isFalse);
        async.elapse(_millisecond);
        expect(call.error, _isCode('deadline-exceeded'));
        expect(transport.calls, isEmpty);
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });

    test('the second attempt gets a whole budget of its own', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider.answering(
          (bool force) => force
              ? Completer<GetTokenResult>().future
              : Future<GetTokenResult>.value(GetTokenResult(fakeAuthToken)),
        );
        installAuth(app, auth);
        final FakeTransport transport = FakeTransport()
          ..answerAfter(
            const Duration(seconds: 2),
            const WireFailure(RpcStatus.unauthenticated),
          );
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          requestTimeout: const Duration(seconds: 3),
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );

        final _Outcome<Map<String, Object?>> call = _Outcome(
          dc.executeQuery('ListItems'),
        );
        async.elapse(const Duration(seconds: 2));
        expect(auth.calls, <bool>[false, true]);
        // The forced fetch started at 2 s; its budget is 3 s, not the 1 s left of the first.
        async.elapse(const Duration(seconds: 3) - _millisecond);
        expect(call.done, isFalse);
        async.elapse(_millisecond);
        expect(call.error, _isCode('deadline-exceeded'));
        expect(transport.calls, hasLength(1));
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });
  });

  test('a TimeoutException from tokensFor ends the call deadline-exceeded', () {
    fakeAsync((FakeAsync async) {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider()..holdCalls();
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = DataConnect.test(
        app,
        connector: _connector,
        requestTimeout: const Duration(seconds: 5),
        transportFactory: transport.create,
        elapsed: () => async.elapsed,
      );

      final _Outcome<Map<String, Object?>> call = _Outcome(
        dc.executeQuery('ListItems'),
      );
      async.elapse(const Duration(seconds: 5));
      expect(
        call.error,
        _isCode('deadline-exceeded')
            .having((e) => e.cause, 'cause', isNull)
            .having((e) => e.serverMessage, 'serverMessage', isNull),
      );
      expect(auth.calls, <bool>[false], reason: 'not retried');
      expect(transport.calls, isEmpty);
      unawaited(dc.close());
      async.flushMicrotasks();
    });
  });

  test(
    'with requestTimeout above the provider wait, a hanging provider is unavailable',
    () {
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

        final _Outcome<Map<String, Object?>> call = _Outcome(
          dc.executeQuery('ListItems'),
        );
        async.elapse(TokenSource.providerWait);
        expect(call.error, _isCode('unavailable'));
        expect(transport.calls, isEmpty);
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    },
  );

  group('the token wait counts against the attempt', () {
    test('the transport gets what the token wait left', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        installAuth(
          app,
          FakeAuthProvider.answering(
            (bool _) => Future<GetTokenResult>.delayed(
              const Duration(seconds: 2),
              () => GetTokenResult(fakeAuthToken),
            ),
          ),
        );
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          requestTimeout: const Duration(seconds: 5),
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );

        final _Outcome<Map<String, Object?>> call = _Outcome(
          dc.executeQuery('ListItems'),
        );
        async.elapse(const Duration(seconds: 2));
        expect(call.done, isTrue);
        expect(transport.calls.single.timeLeft, const Duration(seconds: 3));
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });

    test('the second attempt is measured from its own token wait', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        installAuth(
          app,
          FakeAuthProvider.answering(
            (bool force) => force
                ? Future<GetTokenResult>.delayed(
                    const Duration(seconds: 1),
                    () => GetTokenResult('FAKE-DC-AUTH-NEW'),
                  )
                : Future<GetTokenResult>.value(GetTokenResult(fakeAuthToken)),
          ),
        );
        final FakeTransport transport = FakeTransport()
          ..answerAfter(
            const Duration(seconds: 2),
            const WireFailure(RpcStatus.unauthenticated),
          );
        final DataConnect dc = DataConnect.test(
          app,
          connector: _connector,
          requestTimeout: const Duration(seconds: 5),
          transportFactory: transport.create,
          elapsed: () => async.elapsed,
        );

        final _Outcome<Map<String, Object?>> call = _Outcome(
          dc.executeQuery('ListItems'),
        );
        async.elapse(const Duration(seconds: 3));
        expect(call.done, isTrue);
        expect(transport.calls, hasLength(2));
        expect(transport.calls[0].timeLeft, const Duration(seconds: 5));
        expect(transport.calls[1].timeLeft, const Duration(seconds: 4));
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });
  });

  test('a timed-out mutation is not retried', () async {
    final FirebaseApp app = newTestApp();
    final FakeAuthProvider auth = FakeAuthProvider.answering(
      (bool force) async =>
          GetTokenResult(force ? 'FAKE-DC-AUTH-NEW' : fakeAuthToken),
    );
    installAuth(app, auth);
    final FakeTransport transport = FakeTransport()
      ..fail(RpcStatus.deadlineExceeded)
      ..respond(<String, Object?>{'id': 'item-1'});
    final DataConnect dc = DataConnect.test(
      app,
      connector: _connector,
      transportFactory: transport.create,
    );
    addTearDown(dc.close);

    await expectLater(
      dc.executeMutation('CreateItem'),
      throwsA(_isCode('deadline-exceeded')),
    );
    expect(transport.calls, hasLength(1));
    expect(transport.calls.single.kind, OperationKind.mutation);
    expect(transport.pending, 1);
    expect(auth.calls, <bool>[false]);
  });
}
