// Spec 5.6 rule 4 and departure 6.1-1: the one retry after an Auth refusal, and the token failures
// that are never retried. Lead ruling 6 (code review 1): a token failure on the second attempt is
// returned as that token failure.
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

const String _oldToken = 'FAKE-DC-AUTH-OLD';
const String _newToken = 'FAKE-DC-AUTH-NEW';

/// A provider error whose type name the message may carry.
final class _ProviderError implements Exception {
  const _ProviderError();

  @override
  String toString() => '_ProviderError: FAKE-DC-PROVIDER-TEXT';
}

DataConnect _dataConnect(
  FirebaseApp app,
  FakeTransport transport, {
  Duration Function()? elapsed,
}) => DataConnect(
  app,
  connector: _connector,
  transportFactory: transport.create,
  elapsed: elapsed,
);

/// An Auth provider that gives [_oldToken] unforced and [forced] when forced.
FakeAuthProvider _refreshingAuth({String forced = _newToken}) =>
    FakeAuthProvider.answering(
      (bool force) async => GetTokenResult(force ? forced : _oldToken),
    );

TypeMatcher<DataConnectException> _isCode(String code) =>
    isA<DataConnectException>().having((e) => e.code, 'code', code);

Matcher _throwsCode(String code) => throwsA(_isCode(code));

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
  group('no ID token: no invalidate, no retry', () {
    test('an app without an Auth provider', () async {
      final FirebaseApp app = newTestApp();
      final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
      app.appCheckProvider = appCheck;
      final FakeTransport transport = FakeTransport()
        ..fail(RpcStatus.unauthenticated)
        ..respond(<String, Object?>{});
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      await expectLater(
        dc.executeQuery('ListItems'),
        _throwsCode('unauthenticated'),
      );
      expect(transport.calls, hasLength(1));
      expect(transport.calls.single.authToken, isNull);
      expect(transport.pending, 1);
      expect(appCheck.calls, <bool>[false]);
    });

    final Map<String, FakeAuthProvider Function()> signedOut =
        <String, FakeAuthProvider Function()>{
          'a provider that gives an empty token': () => FakeAuthProvider(''),
          'a provider that throws FirebaseNoSignedInUserException': () =>
              FakeAuthProvider.throwing(
                const FirebaseNoSignedInUserException(),
              ),
        };
    signedOut.forEach((String name, FakeAuthProvider Function() create) {
      test(name, () async {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = create();
        installAuth(app, auth);
        final FakeTransport transport = FakeTransport()
          ..fail(RpcStatus.unauthenticated);
        final DataConnect dc = _dataConnect(app, transport);
        addTearDown(dc.close);

        await expectLater(
          dc.executeQuery('ListItems'),
          _throwsCode('unauthenticated'),
        );
        expect(transport.calls, hasLength(1));
        expect(transport.calls.single.authToken, isNull);
        expect(auth.calls, <bool>[false]);

        // No invalidate: the next call does not force a refresh.
        await dc.executeQuery('ListItems');
        expect(auth.calls, <bool>[false, false]);
      });
    });
  });

  test('auth changed: sent once more with the new token', () async {
    final FirebaseApp app = newTestApp();
    final FakeAuthProvider auth = _refreshingAuth();
    installAuth(app, auth);
    final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
    app.appCheckProvider = appCheck;
    final FakeTransport transport = FakeTransport()
      ..fail(RpcStatus.unauthenticated)
      ..respond(<String, Object?>{'ok': true});
    final DataConnect dc = _dataConnect(app, transport);
    addTearDown(dc.close);

    expect(await dc.executeQuery('ListItems'), <String, Object?>{'ok': true});
    expect(transport.calls, hasLength(2));
    expect(transport.calls[0].authToken, _oldToken);
    expect(transport.calls[1].authToken, _newToken);
    expect(transport.calls[1].appCheckToken, fakeAppCheckToken);
    expect(auth.calls, <bool>[false, true]);
    expect(appCheck.calls, <bool>[false, false]);
  });

  test('only App Check changed: sent once more', () async {
    final FirebaseApp app = newTestApp();
    final FakeAuthProvider auth = FakeAuthProvider(_oldToken);
    installAuth(app, auth);
    int minted = 0;
    final FakeAppCheckProvider appCheck = FakeAppCheckProvider.answering(
      (bool _) async => AppCheckTokenResult('FAKE-DC-APPCHECK-${minted++}'),
    );
    app.appCheckProvider = appCheck;
    final FakeTransport transport = FakeTransport()
      ..fail(RpcStatus.unauthenticated)
      ..respond(<String, Object?>{'ok': true});
    final DataConnect dc = _dataConnect(app, transport);
    addTearDown(dc.close);

    expect(await dc.executeQuery('ListItems'), <String, Object?>{'ok': true});
    expect(transport.calls, hasLength(2));
    expect(transport.calls[0].authToken, _oldToken);
    expect(transport.calls[1].authToken, _oldToken);
    expect(transport.calls[0].appCheckToken, 'FAKE-DC-APPCHECK-0');
    expect(transport.calls[1].appCheckToken, 'FAKE-DC-APPCHECK-1');
    expect(auth.calls, <bool>[false, true]);
    expect(appCheck.calls, <bool>[false, false]);
  });

  test('unchanged (sameTokensAs): no second request', () async {
    final FirebaseApp app = newTestApp();
    final FakeAuthProvider auth = FakeAuthProvider(_oldToken);
    installAuth(app, auth);
    app.appCheckProvider = FakeAppCheckProvider();
    final FakeTransport transport = FakeTransport()
      ..fail(RpcStatus.unauthenticated, serverMessage: 'token refused')
      ..respond(<String, Object?>{'ok': true});
    final DataConnect dc = _dataConnect(app, transport);
    addTearDown(dc.close);

    await expectLater(
      dc.executeQuery('ListItems'),
      throwsA(
        _isCode('unauthenticated')
            .having((e) => e.serverMessage, 'serverMessage', 'token refused')
            .having((e) => e.cause, 'cause', isNull),
      ),
    );
    expect(transport.calls, hasLength(1));
    expect(transport.pending, 1);
    expect(auth.calls, <bool>[false, true]);
  });

  test('only TokenKind.auth is invalidated, never appCheck', () async {
    final FirebaseApp app = newTestApp();
    final FakeAuthProvider auth = _refreshingAuth();
    installAuth(app, auth);
    final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
    app.appCheckProvider = appCheck;
    final FakeTransport transport = FakeTransport()
      ..fail(RpcStatus.unauthenticated)
      ..fail(RpcStatus.unauthenticated);
    final DataConnect dc = _dataConnect(app, transport);
    addTearDown(dc.close);

    await expectLater(
      dc.executeQuery('ListItems'),
      _throwsCode('unauthenticated'),
    );
    await dc.executeQuery('ListItems');
    expect(auth.calls, <bool>[false, true, false]);
    expect(appCheck.calls, <bool>[false, false, false]);
    expect(appCheck.forcedCount, 0);
  });

  test('second refusal within 60 s: no retry', () {
    fakeAsync((FakeAsync async) {
      final FirebaseApp app = newTestApp();
      int generation = 0;
      final FakeAuthProvider auth = FakeAuthProvider.answering((
        bool force,
      ) async {
        if (force) {
          generation++;
        }
        return GetTokenResult('FAKE-DC-AUTH-$generation');
      });
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport()
        ..fail(RpcStatus.unauthenticated)
        ..respond(<String, Object?>{'n': 1});
      final DataConnect dc = _dataConnect(
        app,
        transport,
        elapsed: () => async.elapsed,
      );

      final _Outcome<Map<String, Object?>> first = _Outcome(
        dc.executeQuery('ListItems'),
      );
      async.flushMicrotasks();
      expect(first.value, <String, Object?>{'n': 1});
      expect(auth.calls, <bool>[false, true]);
      expect(transport.calls, hasLength(2));

      async.elapse(const Duration(seconds: 30));
      transport
        ..fail(RpcStatus.unauthenticated)
        ..respond(<String, Object?>{'n': 2});
      final _Outcome<Map<String, Object?>> second = _Outcome(
        dc.executeQuery('ListItems'),
      );
      async.flushMicrotasks();
      expect(second.error, _isCode('unauthenticated'));
      expect(transport.calls, hasLength(3), reason: 'one request, no retry');
      expect(transport.pending, 1);
      expect(auth.calls, <bool>[false, true, false, false]);

      // The refresh owed by the second refusal is forced once 60 s have passed since the last.
      async.elapse(const Duration(seconds: 31));
      final _Outcome<Map<String, Object?>> third = _Outcome(
        dc.executeQuery('ListItems'),
      );
      async.flushMicrotasks();
      expect(third.value, <String, Object?>{'n': 2});
      expect(auth.calls.last, isTrue);
      expect(transport.calls.last.authToken, 'FAKE-DC-AUTH-2');
      unawaited(dc.close());
      async.flushMicrotasks();
    });
  });

  group('mutation retried once', () {
    test('a mutation is sent once more with the new token', () async {
      final FirebaseApp app = newTestApp();
      installAuth(app, _refreshingAuth());
      final FakeTransport transport = FakeTransport()
        ..fail(RpcStatus.unauthenticated)
        ..respond(<String, Object?>{'id': 'item-1'});
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      expect(await dc.executeMutation('CreateItem'), <String, Object?>{
        'id': 'item-1',
      });
      expect(transport.calls.map((FakeCall call) => call.kind), <Object>[
        OperationKind.mutation,
        OperationKind.mutation,
      ]);
      expect(transport.calls[1].authToken, _newToken);
    });

    test('a mutation refused twice is not sent a third time', () async {
      final FirebaseApp app = newTestApp();
      installAuth(app, _refreshingAuth());
      final FakeTransport transport = FakeTransport()
        ..fail(RpcStatus.unauthenticated)
        ..fail(RpcStatus.unauthenticated)
        ..respond(<String, Object?>{'id': 'item-1'});
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      await expectLater(
        dc.executeMutation('CreateItem'),
        _throwsCode('unauthenticated'),
      );
      expect(transport.calls, hasLength(2));
      expect(transport.pending, 1);
    });
  });

  group('TokenFetchException gives its code, no cause, no retry', () {
    test('the provider throws: unauthenticated naming causeType', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider.throwing(
        const _ProviderError(),
      );
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      await expectLater(
        dc.executeQuery('ListItems'),
        throwsA(
          _isCode('unauthenticated')
              .having((e) => e.cause, 'cause', isNull)
              .having((e) => e.serverMessage, 'serverMessage', isNull)
              .having(
                (e) => e.message,
                'message',
                allOf(
                  contains('authProviderFailed'),
                  contains('${const _ProviderError().runtimeType}'),
                  isNot(contains('FAKE-DC-PROVIDER-TEXT')),
                ),
              ),
        ),
      );
      expect(transport.calls, isEmpty);
      expect(auth.calls, <bool>[false]);
    });

    test('authTokenTooLong: failed-precondition', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider(
        'A' * (maxTokenLength + 1),
      );
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      await expectLater(
        dc.executeQuery('ListItems'),
        throwsA(
          _isCode('failed-precondition')
              .having((e) => e.cause, 'cause', isNull)
              .having(
                (e) => e.message,
                'message',
                contains('authTokenTooLong'),
              ),
        ),
      );
      expect(transport.calls, isEmpty);
      expect(auth.calls, <bool>[false]);
    });

    test('authTimedOut: unavailable', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider()..holdCalls();
        installAuth(app, auth);
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = _dataConnect(
          app,
          transport,
          elapsed: () => async.elapsed,
        );

        final _Outcome<Map<String, Object?>> call = _Outcome(
          dc.executeQuery('ListItems'),
        );
        async.elapse(TokenSource.providerWait);
        expect(
          call.error,
          _isCode('unavailable')
              .having((e) => e.cause, 'cause', isNull)
              .having((e) => e.message, 'message', contains('authTimedOut')),
        );
        expect(transport.calls, isEmpty);
        expect(auth.calls, <bool>[false]);
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });
  });

  group('a token failure on the second attempt is returned as it is', () {
    test('a forced token that is too long: failed-precondition', () async {
      final FirebaseApp app = newTestApp();
      installAuth(app, _refreshingAuth(forced: 'A' * (maxTokenLength + 1)));
      final FakeTransport transport = FakeTransport()
        ..fail(RpcStatus.unauthenticated, serverMessage: 'token refused');
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      await expectLater(
        dc.executeQuery('ListItems'),
        throwsA(
          _isCode('failed-precondition')
              .having((e) => e.serverMessage, 'serverMessage', isNull)
              .having((e) => e.cause, 'cause', isNull),
        ),
      );
      expect(transport.calls, hasLength(1));
    });

    test(
      'a forced refresh that throws: the token failure, not the refusal',
      () async {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider.answering(
          (bool force) => force
              ? Future<GetTokenResult>.error(const _ProviderError())
              : Future<GetTokenResult>.value(GetTokenResult(_oldToken)),
        );
        installAuth(app, auth);
        final FakeTransport transport = FakeTransport()
          ..fail(RpcStatus.unauthenticated, serverMessage: 'token refused');
        final DataConnect dc = _dataConnect(app, transport);
        addTearDown(dc.close);

        await expectLater(
          dc.executeQuery('ListItems'),
          throwsA(
            _isCode('unauthenticated')
                .having((e) => e.serverMessage, 'serverMessage', isNull)
                .having((e) => e.cause, 'cause', isNull)
                .having(
                  (e) => e.message,
                  'message',
                  allOf(
                    contains('authProviderFailed'),
                    contains('${const _ProviderError().runtimeType}'),
                  ),
                ),
          ),
        );
        expect(transport.calls, hasLength(1));
        expect(auth.calls, <bool>[false, true]);
      },
    );
  });

  group('closed during tokensFor: client-closed, nothing sent', () {
    test('during the first attempt', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider()..holdCalls();
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(app, transport);

      final Future<void> result = expectLater(
        dc.executeQuery('ListItems'),
        _throwsCode('client-closed'),
      );
      await pumpEventQueue();
      expect(auth.waiting, hasLength(1));
      await dc.close();
      auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
      await result;
      expect(transport.calls, isEmpty);
    });

    test('during the second attempt', () async {
      final FirebaseApp app = newTestApp();
      final Completer<GetTokenResult> forced = Completer<GetTokenResult>();
      final FakeAuthProvider auth = FakeAuthProvider.answering(
        (bool force) => force
            ? forced.future
            : Future<GetTokenResult>.value(GetTokenResult(_oldToken)),
      );
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport()
        ..fail(RpcStatus.unauthenticated)
        ..respond(<String, Object?>{});
      final DataConnect dc = _dataConnect(app, transport);

      final Future<void> result = expectLater(
        dc.executeQuery('ListItems'),
        _throwsCode('client-closed'),
      );
      await pumpEventQueue();
      expect(auth.calls, <bool>[false, true]);
      await dc.close();
      forced.complete(GetTokenResult(_newToken));
      await result;
      expect(transport.calls, hasLength(1));
    });
  });

  group('other results are not retried', () {
    final Map<String, WireFailure> failures = <String, WireFailure>{
      'permission-denied': const WireFailure(RpcStatus.permissionDenied),
      'unavailable': const WireFailure(RpcStatus.unavailable),
      'invalid-response': const WireFailure(
        RpcStatus.unauthenticated,
        invalidResponse: true,
      ),
    };
    failures.forEach((String code, WireFailure failure) {
      test(code, () async {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = _refreshingAuth();
        installAuth(app, auth);
        final FakeTransport transport = FakeTransport()
          ..answer(failure)
          ..respond(<String, Object?>{});
        final DataConnect dc = _dataConnect(app, transport);
        addTearDown(dc.close);

        await expectLater(dc.executeQuery('ListItems'), _throwsCode(code));
        expect(transport.calls, hasLength(1));
        expect(auth.calls, <bool>[false]);
      });
    });
  });
}
