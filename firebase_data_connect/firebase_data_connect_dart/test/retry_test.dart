// Departure 1 of docs/data_connect_decisions.md: the one retry after an Auth refusal, and the token
// failures that are never retried. A token failure on the second attempt is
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
}) => DataConnect.test(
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

  // A call is sent only for the caller it was made for. An Auth provider answers a token request
  // for whoever is signed in when its refresh ends, so each test moves the user inside one wait.
  group('a call is bound to its user', () {
    test(
      'a switch during the token refresh: the mutation is not sent',
      () async {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider('token-a', 'user-a');
        installAuth(app, auth);
        auth.holdCalls();
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = _dataConnect(app, transport);
        addTearDown(dc.close);

        final Future<void> result = expectLater(
          dc.executeMutation('UpdateProfile'),
          throwsA(_isCode('aborted').having((e) => e.cause, 'cause', isNull)),
        );
        await pumpEventQueue();
        auth.changeUser('user-b', 'token-b');
        auth.waiting.single.complete(GetTokenResult('token-b'));
        await result;
        expect(transport.calls, isEmpty);
      },
    );

    test(
      'a sign-out during the token refresh: nothing goes out anonymously',
      () async {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider('token-a', 'user-a');
        installAuth(app, auth);
        auth.holdCalls();
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = _dataConnect(app, transport);
        addTearDown(dc.close);

        final Future<void> result = expectLater(
          dc.executeMutation('UpdateProfile'),
          _throwsCode('aborted'),
        );
        await pumpEventQueue();
        auth.changeUser(null, '');
        auth.waiting.single.completeError(
          const FirebaseNoSignedInUserException(),
        );
        await result;
        expect(transport.calls, isEmpty);
      },
    );

    test(
      'a sign-out and a sign-in of the same user during the wait for App Check: the '
      'mutation is not sent anonymously',
      () async {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider('token-a', 'user-a');
        installAuth(app, auth);
        final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
        app.appCheckProvider = appCheck;
        auth.holdCalls();
        appCheck.holdCalls();
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = _dataConnect(app, transport);
        addTearDown(dc.close);

        final Future<void> result = expectLater(
          dc.executeMutation('UpdateProfile'),
          throwsA(
            _isCode('aborted')
                .having((e) => e.cause, 'cause', isNull)
                .having((e) => e.serverMessage, 'serverMessage', isNull)
                .having((e) => e.message, 'message', contains('signed out')),
          ),
        );
        await pumpEventQueue();
        // The Auth provider answers while nobody is signed in: no token.
        auth.changeUser(null, '');
        auth.waiting.single.completeError(
          const FirebaseNoSignedInUserException(),
        );
        await pumpEventQueue();
        // The same user is back before App Check answers.
        auth.changeUser('user-a', 'token-a');
        appCheck.waiting.single.complete(
          const AppCheckTokenResult(fakeAppCheckToken),
        );
        await result;
        expect(transport.calls, isEmpty);
      },
    );

    test('a sign-in during the wait of a call made without a user: sent '
        'without the Auth token, with App Check', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('');
      installAuth(app, auth);
      app.appCheckProvider = FakeAppCheckProvider();
      auth.holdCalls();
      final FakeTransport transport = FakeTransport()
        ..respond(<String, Object?>{'public': true});
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      final Future<Map<String, Object?>> result = dc.executeQuery('ListItems');
      await pumpEventQueue();
      // The provider answers the waiting call with the token of the user who signed in.
      auth.changeUser('user-b', 'token-b');
      auth.waiting.single.complete(GetTokenResult('token-b'));
      expect(await result, <String, Object?>{'public': true});
      expect(transport.calls.single.authToken, isNull);
      expect(transport.calls.single.appCheckToken, fakeAppCheckToken);
      expect(transport.calls.single.tokens.hasAuthToken, isFalse);
    });

    test('a call made without a user that is refused after a sign-in: no '
        'retry, and the new user\'s token is not refreshed', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('');
      installAuth(app, auth);
      auth.holdCalls();
      final FakeTransport transport = FakeTransport()
        ..fail(RpcStatus.unauthenticated)
        ..respond(<String, Object?>{'id': 'item-1'});
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      final Future<void> result = expectLater(
        dc.executeMutation('UpdateProfile'),
        _throwsCode('unauthenticated'),
      );
      await pumpEventQueue();
      auth.changeUser('user-b', 'token-b');
      auth.waiting.single.complete(GetTokenResult('token-b'));
      await result;
      expect(transport.calls.single.authToken, isNull);
      expect(transport.pending, 1);
      expect(auth.calls, <bool>[false]);
      // No refresh is owed: user-b's next call does not force one.
      auth
        ..answer = ((bool _) async => GetTokenResult('token-b'))
        ..waiting.clear();
      await dc.executeMutation('UpdateProfile');
      expect(auth.calls, <bool>[false, false]);
      expect(transport.calls.last.authToken, 'token-b');
    });

    test('Auth is installed during the wait of a call made without a user: '
        'sent as it was made', () async {
      final FirebaseApp app = newTestApp();
      final FakeAppCheckProvider appCheck = FakeAppCheckProvider()..holdCalls();
      app.appCheckProvider = appCheck;
      final FakeTransport transport = FakeTransport()
        ..respond(<String, Object?>{'public': true});
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      final Future<Map<String, Object?>> result = dc.executeQuery('ListItems');
      await pumpEventQueue();
      final FakeAuthProvider auth = FakeAuthProvider('token-b', 'user-b');
      installAuth(app, auth);
      appCheck.waiting.single.complete(AppCheckTokenResult(fakeAppCheckToken));
      expect(await result, <String, Object?>{'public': true});
      expect(transport.calls.single.authToken, isNull);
      expect(transport.calls.single.appCheckToken, fakeAppCheckToken);
      expect(auth.calls, isEmpty);
    });

    test('a replaced Auth provider without a user id during the token wait: '
        'not sent, with or without the token', () async {
      // A service account has no user id but is not "no user": its call is not sent anonymously.
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider accountX = FakeAuthProvider('token-x');
      installAuth(app, accountX);
      accountX.holdCalls();
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      final Future<void> result = expectLater(
        dc.executeMutation('UpdateProfile'),
        _throwsCode('aborted'),
      );
      await pumpEventQueue();
      installAuth(app, FakeAuthProvider('token-y'));
      accountX.waiting.single.complete(GetTokenResult('token-x'));
      await result;
      expect(transport.calls, isEmpty);
    });

    test('a query made without a user, answered after a sign-in: its data is '
        'the caller\'s only, tagged as no user\'s', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('');
      installAuth(app, auth);
      auth.holdCalls();
      final FakeTransport transport = FakeTransport()
        ..respond(<String, Object?>{'owner': 'nobody'})
        ..respond(<String, Object?>{'owner': 'user-b'});
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);
      final QueryRef<Map<String, Object?>, void> ref = dc
          .query<Map<String, Object?>, void>(
            'ListItems',
            decode: (Map<String, Object?> data) => data,
          );

      final Future<QueryResult<Map<String, Object?>, void>> anonymous = ref
          .execute();
      await pumpEventQueue();
      auth.changeUser('user-b', 'token-b');
      await pumpEventQueue();
      // user-b listens before the request of nobody is answered.
      final List<Object?> events = <Object?>[];
      final StreamSubscription<Object?> subscription = ref.subscribe().listen(
        (QueryResult<Map<String, Object?>, void> result) =>
            events.add(result.data),
        onError: events.add,
      );
      addTearDown(subscription.cancel);
      await pumpEventQueue();
      expect(auth.waiting, hasLength(2));
      auth.waiting[0].complete(GetTokenResult('token-b'));
      expect((await anonymous).data, <String, Object?>{'owner': 'nobody'});
      await pumpEventQueue();
      expect(events, isEmpty, reason: 'not published to user-b');
      auth.waiting[1].complete(GetTokenResult('token-b'));
      await pumpEventQueue();
      expect(transport.calls.map((FakeCall call) => call.authToken), <String?>[
        null,
        'token-b',
      ]);
      expect(events, <Object?>[
        <String, Object?>{'owner': 'user-b'},
      ]);
    });

    test('a switch while the refused attempt is in flight: no retry, and the '
        'new user\'s token is not refreshed', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('token-a', 'user-a');
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport()
        ..hold()
        ..respond(<String, Object?>{'id': 'item-1'});
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      final Future<void> result = expectLater(
        dc.executeMutation('UpdateProfile'),
        _throwsCode('aborted'),
      );
      await pumpEventQueue();
      auth
        ..changeUser('user-b', 'token-b')
        ..giveToken('token-b');
      transport.held.single.complete(
        const WireFailure(RpcStatus.unauthenticated),
      );
      await result;
      expect(transport.calls.map((FakeCall call) => call.authToken), <String>[
        'token-a',
      ]);
      expect(transport.pending, 1);
      expect(auth.calls, <bool>[false], reason: 'no fetch for user-b');
      // No refresh is owed either: user-b's next call does not force one.
      await dc.executeMutation('UpdateProfile');
      expect(auth.calls, <bool>[false, false]);
    });

    test(
      'a switch between the refused attempt and its retry: not sent again',
      () async {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider('token-a', 'user-a');
        installAuth(app, auth);
        final FakeTransport transport = FakeTransport()
          ..fail(RpcStatus.unauthenticated)
          ..respond(<String, Object?>{'id': 'item-1'});
        final DataConnect dc = _dataConnect(app, transport);
        addTearDown(dc.close);
        final Completer<GetTokenResult> forced = Completer<GetTokenResult>();
        auth.answer = (bool force) =>
            force ? forced.future : Future.value(GetTokenResult('token-a'));

        final Future<void> result = expectLater(
          dc.executeMutation('UpdateProfile'),
          _throwsCode('aborted'),
        );
        await pumpEventQueue();
        expect(auth.calls, <bool>[false, true]);
        auth.changeUser('user-b', 'token-b');
        forced.complete(GetTokenResult('token-b'));
        await result;
        expect(transport.calls.map((FakeCall call) => call.authToken), <String>[
          'token-a',
        ]);
        expect(transport.pending, 1);
      },
    );

    test(
      'a sign-out between the refused attempt and its retry: not sent again',
      () async {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider('token-a', 'user-a');
        installAuth(app, auth);
        final FakeTransport transport = FakeTransport()
          ..fail(RpcStatus.unauthenticated)
          ..respond(<String, Object?>{'id': 'item-1'});
        final DataConnect dc = _dataConnect(app, transport);
        addTearDown(dc.close);
        final Completer<GetTokenResult> forced = Completer<GetTokenResult>();
        auth.answer = (bool force) =>
            force ? forced.future : Future.value(GetTokenResult('token-a'));

        final Future<void> result = expectLater(
          dc.executeMutation('UpdateProfile'),
          _throwsCode('aborted'),
        );
        await pumpEventQueue();
        auth.changeUser(null, '');
        forced.completeError(const FirebaseNoSignedInUserException());
        await result;
        expect(transport.calls, hasLength(1));
        expect(transport.pending, 1);
      },
    );

    test('a replaced Auth provider without a user id between the attempts: '
        'not sent again', () async {
      // Two service accounts: both have a null uid, so only the provider tells them apart.
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider accountX = FakeAuthProvider('token-x');
      installAuth(app, accountX);
      final FakeTransport transport = FakeTransport()
        ..hold()
        ..respond(<String, Object?>{'id': 'item-1'});
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      final Future<void> result = expectLater(
        dc.executeMutation('UpdateProfile'),
        _throwsCode('aborted'),
      );
      await pumpEventQueue();
      final FakeAuthProvider accountY = FakeAuthProvider('token-y');
      installAuth(app, accountY);
      transport.held.single.complete(
        const WireFailure(RpcStatus.unauthenticated),
      );
      await result;
      expect(transport.calls.map((FakeCall call) => call.authToken), <String>[
        'token-x',
      ]);
      expect(accountY.calls, isEmpty);
    });

    test('a sign-in between the refused attempt of a provider without a user '
        'id and its retry: not sent again, not even without the token', () async {
      // The first attempt carried a token, so the call was not made for "no user".
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('token-x');
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport()
        ..fail(RpcStatus.unauthenticated)
        ..respond(<String, Object?>{'id': 'item-1'});
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);
      final Completer<GetTokenResult> forced = Completer<GetTokenResult>();
      auth.answer = (bool force) =>
          force ? forced.future : Future.value(GetTokenResult('token-x'));

      final Future<void> result = expectLater(
        dc.executeMutation('UpdateProfile'),
        _throwsCode('aborted'),
      );
      await pumpEventQueue();
      auth.changeUser('user-b', 'token-b');
      forced.complete(GetTokenResult('token-b'));
      await result;
      expect(transport.calls.map((FakeCall call) => call.authToken), <String>[
        'token-x',
      ]);
      expect(transport.pending, 1);
    });

    test('a shared query, A to B to A: the sharers fail, nothing is sent as B '
        'and nothing is published as A\'s', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('token-a', 'user-a');
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport()
        ..fail(RpcStatus.unauthenticated)
        ..hold();
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);
      final Completer<GetTokenResult> forced = Completer<GetTokenResult>();
      auth.answer = (bool force) =>
          force ? forced.future : Future.value(GetTokenResult('token-a'));
      final QueryRef<Map<String, Object?>, void> ref = dc
          .query<Map<String, Object?>, void>(
            'ListItems',
            decode: (Map<String, Object?> data) => data,
          );

      // The stream's first fetch is the request; two more callers join it under (user-a, id).
      final List<Object?> streamEvents = <Object?>[];
      final StreamSubscription<Object?> subscription = ref.subscribe().listen(
        (QueryResult<Map<String, Object?>, void> result) =>
            streamEvents.add(result.data),
        onError: streamEvents.add,
      );
      addTearDown(subscription.cancel);
      final List<_Outcome<Object?>> sharers = <_Outcome<Object?>>[
        _Outcome<Object?>(ref.execute()),
        _Outcome<Object?>(ref.execute()),
      ];
      await pumpEventQueue();
      expect(transport.calls, hasLength(1));
      expect(auth.calls, <bool>[false, true]);

      // user-b signs in while the retry waits for its token; the provider answers for user-b.
      auth.changeUser('user-b', 'token-b');
      forced.complete(GetTokenResult('token-b'));
      await pumpEventQueue();
      // user-a is back before a response could arrive.
      auth
        ..changeUser('user-a', 'token-a')
        ..giveToken('token-a');
      if (transport.held.isNotEmpty) {
        // Without the binding the query was re-sent with user-b's token: this is its response.
        transport.held.single.complete(
          const WireResponse(
            data: <String, Object?>{'owner': 'user-b'},
            errors: <GraphqlError>[],
          ),
        );
      }
      await pumpEventQueue();

      expect(transport.calls.map((FakeCall call) => call.authToken), <String>[
        'token-a',
      ]);
      for (final _Outcome<Object?> sharer in sharers) {
        expect(sharer.error, _isCode('aborted'));
      }
      expect(streamEvents, <Object?>[_isCode('aborted')]);

      // Nothing of user-b is kept for user-a's later listeners.
      final List<Object?> laterEvents = <Object?>[];
      final StreamSubscription<Object?> later = ref.subscribe().listen(
        (QueryResult<Map<String, Object?>, void> result) =>
            laterEvents.add(result.data),
        onError: laterEvents.add,
      );
      addTearDown(later.cancel);
      await pumpEventQueue();
      expect(laterEvents, isEmpty);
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
