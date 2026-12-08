// A change of the signed-in user there and back inside one token wait, or while a request is in
// flight: the caller read before and after is the same, so only the announcements of the Auth
// provider (and what the instance saw of it before) tell that the token may be another user's.
//
// The rule (OperationRunner): an Auth token is sent only when it was fetched in a wait in which
// the provider announced nothing; a call made with no user never carries the token of a provider
// that showed a user id before. The hub: a response of a request that started before the user
// changed is not published, also when the same user is signed in again.
import 'dart:async';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show RpcStatus;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/retry.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:test/test.dart';

import 'support/fake_tokens.dart';
import 'support/fake_transport.dart';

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

QueryRef<Map<String, Object?>, void> _ref(DataConnect dc) =>
    dc.query<Map<String, Object?>, void>(
      'ListItems',
      decode: (Map<String, Object?> data) => data,
    );

/// Listens to `subscribe()` of [ref] and records the data and the errors.
List<Object?> _listen(QueryRef<Map<String, Object?>, void> ref) {
  final List<Object?> events = <Object?>[];
  final StreamSubscription<Object?> subscription = ref.subscribe().listen(
    (QueryResult<Map<String, Object?>, void> result) => events.add(result.data),
    onError: events.add,
  );
  addTearDown(subscription.cancel);
  return events;
}

WireResponse _owner(String owner) => WireResponse(
  data: <String, Object?>{'owner': owner},
  errors: const <GraphqlError>[],
);

Matcher _throwsCode(String code) =>
    throwsA(isA<DataConnectException>().having((e) => e.code, 'code', code));

void main() {
  group('a call made with no user never carries a user\'s token', () {
    test('a sign-in and a sign-out inside one token wait: sent without the '
        'Auth token, with App Check', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('');
      installAuth(app, auth);
      final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
      app.appCheckProvider = appCheck;
      auth.holdCalls();
      appCheck.holdCalls();
      final FakeTransport transport = FakeTransport()..answer(_owner('nobody'));
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);
      final QueryRef<Map<String, Object?>, void> ref = _ref(dc);

      // The stream's first fetch is the request; execute() joins it.
      final List<Object?> events = _listen(ref);
      final Future<QueryResult<Map<String, Object?>, void>> result = ref
          .execute();
      await pumpEventQueue();
      expect(auth.waiting, hasLength(1));
      // user-a signs in; the provider answers the waiting call with user-a's token.
      auth.changeUser('user-a', 'token-a');
      auth.waiting.single.complete(IdTokenResult('token-a'));
      await pumpEventQueue();
      // user-a signs out before App Check answers: the caller is "no user" again.
      auth.changeUser(null, '');
      appCheck.waiting.single.complete(
        const AppCheckTokenResult(fakeAppCheckToken),
      );

      expect((await result).data, <String, Object?>{'owner': 'nobody'});
      expect(transport.calls, hasLength(1));
      expect(transport.calls.single.authToken, isNull);
      expect(transport.calls.single.tokens.hasAuthToken, isFalse);
      expect(transport.calls.single.appCheckToken, fakeAppCheckToken);
      await pumpEventQueue();
      expect(
        events,
        isEmpty,
        reason: 'the request started before the user changed',
      );
    });

    test('the provider announces only the sign-out, after it answered: the '
        'tokens are fetched again', () async {
      // The instance never reads the user id while user-a is signed in; only the event of the
      // wait tells that the token is not to be trusted.
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('');
      installAuth(app, auth);
      final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
      app.appCheckProvider = appCheck;
      auth.holdCalls();
      appCheck.holdCalls();
      final FakeTransport transport = FakeTransport()..answer(_owner('nobody'));
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      final Future<Map<String, Object?>> result = dc.executeMutation(
        'UpdateProfile',
      );
      await pumpEventQueue();
      auth.uid = 'user-a';
      auth.waiting.single.complete(IdTokenResult('token-a'));
      await pumpEventQueue();
      auth
        ..throwOnCall(const FirebaseNoSignedInUserException())
        ..changeUser(null, '');
      appCheck
        ..giveToken(fakeAppCheckToken)
        ..waiting.single.complete(const AppCheckTokenResult(fakeAppCheckToken));

      expect(await result, <String, Object?>{'owner': 'nobody'});
      expect(auth.calls, <bool>[false, false]);
      expect(transport.calls.single.authToken, isNull);
      expect(transport.calls.single.appCheckToken, fakeAppCheckToken);
    });

    test('a provider that showed a user before and announces nothing: the '
        'token is not sent', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('token-a', 'user-a');
      installAuth(app, auth);
      final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
      app.appCheckProvider = appCheck;
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      await dc.executeMutation('UpdateProfile');
      expect(transport.calls.single.authToken, 'token-a');
      auth.changeUser(null, '');

      auth.holdCalls();
      appCheck.holdCalls();
      final Future<Map<String, Object?>> result = dc.executeMutation(
        'UpdateProfile',
      );
      await pumpEventQueue();
      // In and out again without a single event.
      auth.uid = 'user-a';
      auth.waiting.single.complete(IdTokenResult('token-a'));
      await pumpEventQueue();
      auth.uid = null;
      appCheck.waiting.single.complete(
        const AppCheckTokenResult(fakeAppCheckToken),
      );

      await result;
      expect(transport.calls, hasLength(2));
      expect(transport.calls.last.authToken, isNull);
      expect(transport.calls.last.appCheckToken, fakeAppCheckToken);
      expect(auth.calls, <bool>[false, false], reason: 'no second fetch');
    });

    test('a refused call that went out without the token is not retried, and '
        'no refresh is owed', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('');
      installAuth(app, auth);
      final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
      app.appCheckProvider = appCheck;
      auth.holdCalls();
      appCheck.holdCalls();
      final FakeTransport transport = FakeTransport()
        ..fail(RpcStatus.unauthenticated);
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      final Future<void> result = expectLater(
        dc.executeMutation('UpdateProfile'),
        _throwsCode('unauthenticated'),
      );
      await pumpEventQueue();
      auth.changeUser('user-a', 'token-a');
      auth.waiting.single.complete(IdTokenResult('token-a'));
      await pumpEventQueue();
      auth.changeUser(null, '');
      appCheck.waiting.single.complete(
        const AppCheckTokenResult(fakeAppCheckToken),
      );
      await result;
      expect(transport.calls.single.authToken, isNull);
      expect(auth.calls, <bool>[false]);
    });
  });

  group('a provider without a user id (a service account)', () {
    test('a quiet wait: its token is sent', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('token-x');
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      await dc.executeMutation('UpdateProfile');
      expect(transport.calls.single.authToken, 'token-x');
      expect(auth.calls, <bool>[false]);
    });

    test('a refresh announced during the wait: fetched once more, then '
        'sent with the token', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('token-x');
      installAuth(app, auth);
      bool refreshed = false;
      auth.answer = (bool _) async {
        if (!refreshed) {
          refreshed = true;
          auth.changeUser(null, 'token-x2');
        }
        return IdTokenResult('token-x2');
      };
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      await dc.executeMutation('UpdateProfile');
      expect(transport.calls.single.authToken, 'token-x2');
      expect(auth.calls, <bool>[false, false]);
    });

    test('an announcement in every wait: sent without the token after '
        '${OperationRunner.maxTokenRounds} fetches', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('token-x');
      installAuth(app, auth);
      auth.answer = (bool _) async {
        auth.changeUser(null, 'token-x');
        return IdTokenResult('token-x');
      };
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      await dc.executeMutation('UpdateProfile');
      expect(transport.calls.single.authToken, isNull);
      expect(auth.calls, hasLength(OperationRunner.maxTokenRounds));
    });
  });

  group('a call made for a user never carries another user\'s token', () {
    test('a switch to another user and back inside one token wait: sent '
        'with a token fetched again', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('token-a', 'user-a');
      installAuth(app, auth);
      final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
      app.appCheckProvider = appCheck;
      auth.holdCalls();
      appCheck.holdCalls();
      final FakeTransport transport = FakeTransport()..answer(_owner('user-a'));
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      final Future<Map<String, Object?>> result = dc.executeMutation(
        'UpdateProfile',
      );
      await pumpEventQueue();
      // user-b signs in; the provider answers the waiting call with user-b's token.
      auth.changeUser('user-b', 'token-b');
      auth.waiting.single.complete(IdTokenResult('token-b'));
      await pumpEventQueue();
      // user-a is back before App Check answers.
      auth
        ..changeUser('user-a', 'token-a')
        ..giveToken('token-a');
      appCheck
        ..giveToken(fakeAppCheckToken)
        ..waiting.single.complete(const AppCheckTokenResult(fakeAppCheckToken));

      expect(await result, <String, Object?>{'owner': 'user-a'});
      expect(transport.calls.map((FakeCall call) => call.authToken), <String?>[
        'token-a',
      ]);
      expect(auth.calls, <bool>[false, false]);
    });

    test('a sign-out and a sign-in inside one token wait, the provider '
        'answered before: sent with a token fetched again', () async {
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

      final Future<Map<String, Object?>> result = dc.executeMutation(
        'UpdateProfile',
      );
      await pumpEventQueue();
      auth.waiting.single.complete(IdTokenResult('token-a-old-session'));
      await pumpEventQueue();
      auth
        ..changeUser(null, '')
        ..changeUser('user-a', 'token-a-new-session')
        ..giveToken('token-a-new-session');
      appCheck
        ..giveToken(fakeAppCheckToken)
        ..waiting.single.complete(const AppCheckTokenResult(fakeAppCheckToken));

      await result;
      expect(transport.calls.map((FakeCall call) => call.authToken), <String?>[
        'token-a-new-session',
      ]);
    });

    test('the provider announces a change in every wait: aborted after '
        '${OperationRunner.maxTokenRounds} fetches, nothing sent', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('token-a', 'user-a');
      installAuth(app, auth);
      auth.answer = (bool _) async {
        auth.changeUser('user-a', 'token-a');
        return IdTokenResult('token-a');
      };
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);

      await expectLater(
        dc.executeMutation('UpdateProfile'),
        throwsA(
          isA<DataConnectException>()
              .having((e) => e.code, 'code', 'aborted')
              .having((e) => e.cause, 'cause', isNull)
              .having((e) => e.message, 'message', isNot(contains('token-a'))),
        ),
      );
      expect(transport.calls, isEmpty);
      expect(auth.calls, hasLength(OperationRunner.maxTokenRounds));
    });

    test('the rounds share the budget of the attempt', () async {
      Duration clock = Duration.zero;
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('token-a', 'user-a');
      installAuth(app, auth);
      auth.answer = (bool _) async {
        // Each fetch takes 40 s of the 60 s budget and announces a change.
        clock += const Duration(seconds: 40);
        auth.changeUser('user-a', 'token-a');
        return IdTokenResult('token-a');
      };
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = DataConnect.test(
        app,
        connector: _connector,
        transportFactory: transport.create,
        elapsed: () => clock,
      );
      addTearDown(dc.close);

      await expectLater(
        dc.executeMutation('UpdateProfile'),
        _throwsCode('deadline-exceeded'),
      );
      expect(transport.calls, isEmpty);
      expect(auth.calls, hasLength(2));
    });
  });

  group('a response is not published once its user changed', () {
    test('user-a to user-b and back while the request is in flight: the '
        'caller gets it, the streams do not', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('token-a', 'user-a');
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport()
        ..hold()
        ..answer(_owner('user-a, asked again'));
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);
      final QueryRef<Map<String, Object?>, void> ref = _ref(dc);

      final List<Object?> events = _listen(ref);
      final Future<QueryResult<Map<String, Object?>, void>> result = ref
          .execute();
      await pumpEventQueue();
      expect(transport.calls.single.authToken, 'token-a');
      auth
        ..changeUser('user-b', 'token-b')
        ..changeUser('user-a', 'token-a');
      transport.held.single.complete(_owner('user-a'));

      expect((await result).data, <String, Object?>{'owner': 'user-a'});
      await pumpEventQueue();
      expect(events, isEmpty);
      // Nothing was kept for a listener that joins later either.
      final List<Object?> later = _listen(ref);
      await pumpEventQueue();
      expect(later, isEmpty);

      // A request that starts after the change is published as before.
      await ref.execute();
      await pumpEventQueue();
      const Map<String, Object?> again = <String, Object?>{
        'owner': 'user-a, asked again',
      };
      expect(events, <Object?>[again]);
      expect(later, <Object?>[again]);
    });

    test('a sign-in and a sign-out while a request made with no user is in '
        'flight: not published', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('');
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport()..hold();
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);
      final QueryRef<Map<String, Object?>, void> ref = _ref(dc);

      final List<Object?> events = _listen(ref);
      await pumpEventQueue();
      expect(transport.calls.single.authToken, isNull);
      auth
        ..changeUser('user-a', 'token-a')
        ..changeUser(null, '');
      transport.held.single.complete(_owner('nobody'));
      await pumpEventQueue();
      expect(events, isEmpty);
    });

    test('a new token of the same user while the request is in flight: '
        'published', () async {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider('token-a', 'user-a');
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport()..hold();
      final DataConnect dc = _dataConnect(app, transport);
      addTearDown(dc.close);
      final QueryRef<Map<String, Object?>, void> ref = _ref(dc);

      final List<Object?> events = _listen(ref);
      await pumpEventQueue();
      auth.changeUser('user-a', 'token-a2');
      transport.held.single.complete(_owner('user-a'));
      await pumpEventQueue();
      expect(events, <Object?>[
        <String, Object?>{'owner': 'user-a'},
      ]);
    });
  });
}
