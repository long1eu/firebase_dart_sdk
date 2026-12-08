// The rule of test/there_and_back_test.dart with the real `FirebaseAuth` of
// firebase_auth_providers_dart as the Auth provider, over its fake backend.
//
// `FirebaseAuth` shows a session on `uid` and `getAccessToken` while it still writes it to its
// storage, and announces it on `onTokenChanged` only after the write; a session that is replaced
// before the write ends may never be announced. With a slow storage a user can so come and go
// inside one token wait of a call without an event. The tests assert only whose token went out,
// so they hold whether or not the provider announces such a session.
@TestOn('vm')
library;

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import '../../../firebase_auth/firebase_auth_providers_dart/test/fakes.dart';
import '../../../firebase_auth/firebase_auth_providers_dart/test/harness.dart';
import 'support/fake_tokens.dart';
import 'support/fake_transport.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'items',
  connector: 'default',
);

/// A storage whose reads wait while [readGate] is set and whose writes wait while [writeGate]
/// is: a slow keyring.
final class _GatedStorage extends AuthStorage {
  final Map<String, String> _values = <String, String>{};
  Completer<void>? readGate;
  Completer<void>? writeGate;

  @override
  FutureOr<String?> read(String key) async {
    await readGate?.future;
    return _values[key];
  }

  @override
  Future<void> write(String key, String? value) async {
    await writeGate?.future;
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}

/// The user the token of [call] names; null without an Auth token.
String? _userOf(FakeCall call) {
  final String? token = call.authToken;
  return token == null
      ? null
      : IdTokenResult(token).claims['user_id'] as String?;
}

Future<void> _settle() async {
  await pump();
  await pump();
}

void main() {
  test('user A to user B and back inside one token wait: the call of A never '
      'carries the token of B', () async {
    final FakeBackend backend = FakeBackend();
    final List<(bool Function(http.Request), Completer<void>)> held =
        <(bool Function(http.Request), Completer<void>)>[];
    backend.handler = (http.Request request) async {
      for (final (bool Function(http.Request) matches, Completer<void> gate)
          in held.toList()) {
        if (matches(request)) {
          await gate.future;
        }
      }
      return backend.answer(request);
    };
    final _GatedStorage storage = _GatedStorage();
    final FirebaseAuth auth = backend.create(storage: storage);
    addTearDown(auth.dispose);
    final User userA = (await auth.signInAnonymously()).user!;
    final String uidA = auth.uid!;

    final FirebaseApp app = newTestApp();
    app.authProvider = auth;
    await _settle();
    final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
    app.appCheckProvider = appCheck;
    final FakeTransport transport = FakeTransport();
    final DataConnect dc = DataConnect.test(
      app,
      connector: _connector,
      transportFactory: transport.create,
    );
    addTearDown(dc.close);
    // A normal call first: the instance watches the provider and has seen user A.
    await dc.executeMutation('Warm');
    expect(_userOf(transport.calls.single), uidA);

    // A's token is about to expire: the next fetch refreshes it over the network.
    backend.clock.advance(const Duration(minutes: 57));
    final Completer<void> refresh = Completer<void>();
    held.add((
      (http.Request request) =>
          request.url.pathSegments.last == 'token' &&
          request.bodyFields['refresh_token'] == 'refresh:$uidA',
      refresh,
    ));
    appCheck.holdCalls();

    // The call of user A.
    final Future<Object?> call = dc
        .executeMutation('ForUserA')
        .then<Object?>((Map<String, Object?> data) => data)
        .catchError((Object error) => error);
    await pump();
    expect(appCheck.waiting, hasLength(1));

    // B signs in; the storage is slow, so B is installed while its session is still written.
    storage.writeGate = Completer<void>();
    final Future<Object?> signInB = auth
        .signInWithEmailAndPassword(email: 'b@example.com', password: 'x')
        .then<Object?>((UserCredential c) => c, onError: (Object e) => e);
    await _settle();
    expect(auth.uid, isNot(uidA), reason: 'B is visible on the provider');
    final String uidB = auth.uid!;

    // The refresh of A's token ends now: the provider answers for the current session.
    refresh.complete();
    await _settle();

    // Back to A before the write of B ended.
    final Future<Object?> backToA = auth
        .updateCurrentUser(userA)
        .then<Object?>((_) => null, onError: (Object e) => e);
    await _settle();
    expect(auth.uid, uidA);

    // App Check answers while the storage still writes.
    appCheck
      ..giveToken(fakeAppCheckToken)
      ..waiting.single.complete(const AppCheckTokenResult(fakeAppCheckToken));
    await _settle();
    storage.writeGate!.complete();
    storage.writeGate = null;
    final Object? outcome = await call;
    await signInB;
    await backToA;

    final List<String?> users = <String?>[
      for (final FakeCall sent in transport.calls.skip(1)) _userOf(sent),
    ];
    expect(users, isNot(contains(uidB)));
    expect(users, everyElement(uidA));
    // Sent as A, or not at all: nothing else is allowed.
    if (users.isEmpty) {
      expect(
        outcome,
        isA<DataConnectException>().having((e) => e.code, 'code', 'aborted'),
      );
    }
  });

  test('no user to user B and back while the session is restored at the '
      'start: the call made with no user carries no Auth token', () async {
    final FakeBackend backend = FakeBackend();
    final _GatedStorage storage = _GatedStorage()..readGate = Completer<void>();
    final FirebaseAuth auth = backend.create(storage: storage);
    addTearDown(auth.dispose);
    unawaited(auth.restore().then<void>((_) {}, onError: (Object _) {}));

    final FirebaseApp app = newTestApp();
    app.authProvider = auth;
    final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
    app.appCheckProvider = appCheck;
    appCheck.holdCalls();
    final FakeTransport transport = FakeTransport();
    final DataConnect dc = DataConnect.test(
      app,
      connector: _connector,
      transportFactory: transport.create,
    );
    addTearDown(dc.close);

    // A call at the start, with no user; the provider waits for the restore.
    expect(auth.uid, isNull);
    final Future<Map<String, Object?>> call = dc.executeMutation('AtStart');
    await pump();

    storage.writeGate = Completer<void>();
    final Future<Object?> signInB = auth
        .signInWithEmailAndPassword(email: 'b@example.com', password: 'x')
        .then<Object?>((UserCredential c) => c, onError: (Object e) => e);
    await _settle();
    // The restore ends: the waiting getAccessToken answers.
    storage.readGate!.complete();
    storage.readGate = null;
    await _settle();
    final Future<Object?> signOut = auth.signOut().then<Object?>(
      (_) => null,
      onError: (Object e) => e,
    );
    await _settle();
    expect(auth.uid, isNull);

    appCheck.giveToken(fakeAppCheckToken);
    for (final Completer<AppCheckTokenResult> waiting in appCheck.waiting) {
      if (!waiting.isCompleted) {
        waiting.complete(const AppCheckTokenResult(fakeAppCheckToken));
      }
    }
    await _settle();
    storage.writeGate!.complete();
    storage.writeGate = null;
    await call;
    await signInB;
    await signOut;

    expect(transport.calls, hasLength(1));
    expect(transport.calls.single.authToken, isNull);
    expect(transport.calls.single.appCheckToken, fakeAppCheckToken);
  });
}
