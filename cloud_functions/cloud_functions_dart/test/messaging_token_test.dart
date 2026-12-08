// The FCM registration token header (decision 24): `Firebase-Instance-ID-Token` carries what the
// messaging token source gives, and a source that gives nothing, fails or hangs leaves the header
// off without failing the call, as in the other SDKs.
@TestOn('vm')
library;

import 'dart:async';

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

const String _header = 'firebase-instance-id-token';
const String _token = 'fcm-token:APA91b_example-1';

/// An instance on [server] whose messaging token source is [source].
FirebaseFunctions _functionsOn(
  FakeServer server, {
  Future<String?> Function()? source,
  FirebaseApp? app,
}) {
  final FirebaseFunctions functions = FirebaseFunctions.test(
    app ?? testApp(),
    httpClient: server,
    messagingToken: source,
  );
  addTearDown(functions.close);
  return functions;
}

/// The header value of the one call made with [source]; the call must succeed.
Future<String?> _headerWith(Future<String?> Function()? source) async {
  final FakeServer server = FakeServer(answer: ScriptedAnswer.result('ok'));
  final HttpsCallableResult result = await _functionsOn(
    server,
    source: source,
  ).httpsCallable('f').call();
  expect(result.data, 'ok');
  return server.requests.single.header(_header);
}

void main() {
  test('a token from the source is sent', () async {
    expect(await _headerWith(() async => _token), _token);
  });

  test('a token is sent with the Auth and App Check tokens', () async {
    final FirebaseApp app = testApp();
    installAuth(app, FakeAuthProvider());
    app.appCheckProvider = FakeAppCheckProvider();
    final FakeServer server = FakeServer(answer: ScriptedAnswer.result('ok'));
    await _functionsOn(
      server,
      app: app,
      source: () async => _token,
    ).httpsCallable('f').call();
    final RecordedRequest request = server.requests.single;
    expect(request.header(_header), _token);
    expect(request.header('authorization'), 'Bearer $fakeAuthToken');
    expect(request.header('x-firebase-appcheck'), fakeAppCheckToken);
  });

  test('the source is asked once per call', () async {
    int asked = 0;
    final FakeServer server = FakeServer(answer: ScriptedAnswer.result('ok'));
    final HttpsCallable callable = _functionsOn(
      server,
      source: () async => 'token-${++asked}',
    ).httpsCallable('f');
    await callable.call();
    await callable.call();
    expect(asked, 2);
    expect(
      server.requests.map((RecordedRequest r) => r.header(_header)),
      <String>['token-1', 'token-2'],
    );
  });

  test('without a source there is no header', () async {
    expect(await _headerWith(null), isNull);
  });

  test('a null token sends no header', () async {
    expect(await _headerWith(() async => null), isNull);
  });

  test('an empty token sends no header', () async {
    expect(await _headerWith(() async => ''), isNull);
  });

  test('a value that is not token text sends no header', () async {
    expect(await _headerWith(() async => 'a b'), isNull);
    expect(await _headerWith(() async => 'a\r\nX-Other: 1'), isNull);
    expect(await _headerWith(() async => 'x' * 8193), isNull);
  });

  test('a source that throws sends no header and fails nothing', () async {
    expect(await _headerWith(() async => throw StateError('no FCM')), isNull);
    expect(await _headerWith(() => throw StateError('sync')), isNull);
  });

  test('a source that never answers is given up on after 10 s', () {
    fakeAsync((FakeAsync async) {
      final FakeServer server = FakeServer(answer: ScriptedAnswer.result('ok'));
      final FirebaseFunctions functions = FirebaseFunctions.test(
        testApp(),
        httpClient: server,
        messagingToken: () => Completer<String?>().future,
        elapsed: () => async.elapsed,
      );
      Object? data;
      functions
          .httpsCallable('f')
          .call()
          .then((HttpsCallableResult result) => data = result.data);
      async.elapse(const Duration(seconds: 9));
      expect(server.requests, isEmpty);
      async.elapse(const Duration(seconds: 1));
      expect(data, 'ok');
      expect(server.requests.single.header(_header), isNull);
      unawaited(functions.close());
      async.flushMicrotasks();
    });
  });

  test('a call cancelled while the source is pending sends nothing', () {
    fakeAsync((FakeAsync async) {
      final FakeServer server = FakeServer(answer: ScriptedAnswer.result('ok'));
      final FirebaseFunctions functions = FirebaseFunctions.test(
        testApp(),
        httpClient: server,
        messagingToken: () => Completer<String?>().future,
        elapsed: () => async.elapsed,
      );
      final Completer<void> abort = Completer<void>();
      Object? error;
      functions
          .httpsCallable('f')
          .callAbortable<Object?>(null, abortTrigger: abort.future)
          .then<void>((_) {}, onError: (Object e) => error = e);
      async.elapse(const Duration(seconds: 1));
      abort.complete();
      async.flushMicrotasks();
      expect(
        error,
        isA<FirebaseFunctionsException>().having(
          (FirebaseFunctionsException e) => e.code,
          'code',
          'cancelled',
        ),
      );
      expect(server.requests, isEmpty);
      unawaited(functions.close());
      async.flushMicrotasks();
    });
  });

  test('a stream carries the token', () async {
    final FakeServer server = FakeServer(
      answer: ScriptedAnswer.sse(sseResult(1)),
    );
    final List<CallableStreamEvent> events = await _functionsOn(
      server,
      source: () async => _token,
    ).httpsCallable('f').stream().toList();
    expect(events, isNotEmpty);
    expect(server.requests.single.header(_header), _token);
    expect(server.requests.single.header('accept'), 'text/event-stream');
  });

  test('a stream without a token has no header', () async {
    final FakeServer server = FakeServer(
      answer: ScriptedAnswer.sse(sseResult(1)),
    );
    await _functionsOn(
      server,
      source: () async => null,
    ).httpsCallable('f').stream().toList();
    expect(server.requests.single.header(_header), isNull);
  });
}
