// The errors of §5.8: the exception's fields and text, the codes, and the errors the client makes
// itself for transport and token failures, cancels and closes.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show
        CapExceededException,
        TokenFailure,
        TokenFetchException,
        TransportException,
        TransportFailure;
import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:cloud_functions_dart/src/exception.dart'
    show exceptionOfFailure;
import 'package:cloud_functions_dart/src/platform.dart' show isWeb;
import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart'
    show FirebaseApp, FirebaseException;
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support/fakes.dart';

const String _network =
    'The request did not reach the server, or the connection broke.';

const String _webSuffix =
    ' On the web this is also how a response without CORS headers appears.';

/// A [FirebaseFunctions] of [app] (a new test app by default) whose client is [server].
FirebaseFunctions _functionsOn(FakeServer server, {FirebaseApp? app}) {
  final FirebaseFunctions functions = FirebaseFunctions.test(
    app ?? testApp(),
    httpClient: server,
  );
  addTearDown(functions.close);
  return functions;
}

/// The exception of one call of `f` on [functions].
Future<FirebaseFunctionsException> _errorOfCall(
  FirebaseFunctions functions,
) async {
  try {
    await functions.httpsCallable('f').call();
  } on FirebaseFunctionsException catch (error) {
    return error;
  }
  fail('the call did not fail');
}

/// The exception of one call answered with [answer].
Future<FirebaseFunctionsException> _errorOf(ScriptedAnswer answer) =>
    _errorOfCall(_functionsOn(FakeServer(answer: answer)));

/// The exception of one call whose app has the Auth provider [auth]; no request may be sent.
Future<FirebaseFunctionsException> _tokenErrorWith(
  FakeAuthProvider auth,
) async {
  final FirebaseApp app = testApp();
  installAuth(app, auth);
  final FakeServer server = FakeServer(answer: ScriptedAnswer.result(1));
  final FirebaseFunctionsException error = await _errorOfCall(
    _functionsOn(server, app: app),
  );
  expect(
    server.requests,
    isEmpty,
    reason: 'a failed token fetch sends nothing',
  );
  return error;
}

/// Waits, one event-loop turn at a time, until [condition] holds.
Future<void> _until(bool Function() condition) async {
  for (int turn = 0; turn < 1000 && !condition(); turn++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(condition(), isTrue, reason: 'the condition never held');
}

Matcher _error({
  required String code,
  required String message,
  int? httpStatus,
  Object? details,
}) => isA<FirebaseFunctionsException>()
    .having((FirebaseFunctionsException e) => e.code, 'code', code)
    .having((FirebaseFunctionsException e) => e.message, 'message', message)
    .having(
      (FirebaseFunctionsException e) => e.httpStatus,
      'httpStatus',
      httpStatus,
    )
    .having((FirebaseFunctionsException e) => e.details, 'details', details);

/// [exceptionOfFailure] of [error] for a call that was not closed.
FirebaseFunctionsException? _mapped(Object error, {bool closed = false}) =>
    exceptionOfFailure(
      error,
      closed: closed,
      instanceClosed: false,
      deadlineMessage: 'The call did not finish within 70 s.',
    );

bool _hasControl(String text) =>
    text.runes.any((int rune) => rune < 0x20 || (rune >= 0x7f && rune <= 0x9f));

void main() {
  test('message sanitized', () async {
    final String raw =
        'bad\u0000\u0007 news\n\t\r\u001b\u007f\u0085\u009f${'x' * 2000}';
    final FirebaseFunctionsException error = await _errorOf(
      ScriptedAnswer.envelope(
        400,
        errorStatus: 'INVALID_ARGUMENT',
        message: raw,
      ),
    );
    expect(error.code, 'invalid-argument');
    expect(error.message, 'bad news${'x' * (1024 - 'bad news'.length)}');
    expect(_hasControl(error.message!), isFalse);
    expect(utf8.encode(error.message!).length, 1024);

    // The cap counts UTF-8 bytes and never cuts a character.
    final FirebaseFunctionsException wide = await _errorOf(
      ScriptedAnswer.envelope(500, errorStatus: 'INTERNAL', message: 'é' * 600),
    );
    expect(wide.message, 'é' * 512);
    final FirebaseFunctionsException emoji = await _errorOf(
      ScriptedAnswer.envelope(
        500,
        errorStatus: 'INTERNAL',
        message: 'a${'😀' * 300}',
      ),
    );
    expect(emoji.message, 'a${'😀' * 255}');

    // A short clean message is kept as it is.
    final FirebaseFunctionsException clean = await _errorOf(
      ScriptedAnswer.envelope(
        404,
        errorStatus: 'NOT_FOUND',
        message: 'no such "doc" é',
      ),
    );
    expect(clean.message, 'no such "doc" é');
  });

  test('message and httpStatus', () async {
    final FirebaseFunctionsException withStatus = await _errorOf(
      ScriptedAnswer.envelope(
        404,
        errorStatus: 'NOT_FOUND',
        message: 'gone',
        details: <String, Object?>{'secret': 'FAKE-DETAIL-MARKER'},
      ),
    );
    expect(
      withStatus.toString(),
      '[firebase_functions/not-found] gone (HTTP 404)',
    );
    expect(withStatus.toString(), isNot(contains('FAKE-DETAIL-MARKER')));
    expect(withStatus.details, <String, Object?>{
      'secret': 'FAKE-DETAIL-MARKER',
    });
    expect(withStatus.plugin, 'firebase_functions');
    expect(withStatus, isA<FirebaseException>());

    final FirebaseFunctionsException noStatus = await _errorOf(
      ScriptedAnswer.failure(http.ClientException('refused')),
    );
    expect(noStatus.httpStatus, isNull);
    expect(noStatus.toString(), '[firebase_functions/unavailable] $_network');

    // The text never holds the details, the cause or a stack trace.
    final FirebaseFunctionsException built = FirebaseFunctionsException(
      code: 'internal',
      message: 'm',
      details: 'FAKE-DETAIL-MARKER',
      httpStatus: 500,
      stackTrace: StackTrace.current,
    );
    expect(built.toString(), '[firebase_functions/internal] m (HTTP 500)');
    expect(
      const FirebaseFunctionsException(
        code: 'aborted',
        message: 'x',
      ).toString(),
      '[firebase_functions/aborted] x',
    );
  });

  test('equality is FirebaseException\'s: plugin, code and message', () {
    const FirebaseFunctionsException a = FirebaseFunctionsException(
      code: 'not-found',
      message: 'm',
      details: 1,
      httpStatus: 404,
    );
    const FirebaseFunctionsException b = FirebaseFunctionsException(
      code: 'not-found',
      message: 'm',
      details: 2,
      httpStatus: 400,
    );
    const FirebaseException plain = FirebaseException(
      plugin: 'firebase_functions',
      code: 'not-found',
      message: 'm',
    );
    expect(a == b, isTrue);
    expect(a.hashCode, b.hashCode);
    expect(a == plain, isTrue);
    expect(plain == a, isTrue);
    expect(a.hashCode, plain.hashCode);
    expect(
      a == const FirebaseFunctionsException(code: 'not-found', message: 'n'),
      isFalse,
    );
    expect(
      a == const FirebaseFunctionsException(code: 'aborted', message: 'm'),
      isFalse,
    );
  });

  test('FunctionsErrorCode has the 16 canonical codes', () {
    expect(
      FunctionsErrorCode.values.map((FunctionsErrorCode c) => c.code),
      <String>{
        'cancelled',
        'unknown',
        'invalid-argument',
        'deadline-exceeded',
        'not-found',
        'already-exists',
        'permission-denied',
        'resource-exhausted',
        'failed-precondition',
        'aborted',
        'out-of-range',
        'unimplemented',
        'internal',
        'unavailable',
        'data-loss',
        'unauthenticated',
      },
    );
  });

  test('network error is unavailable', () async {
    // A client exception before the headers (the transport rethrows it as TransportException).
    final FirebaseFunctionsException refused = await _errorOf(
      ScriptedAnswer.failure(
        http.ClientException(
          'Connection refused: https://h.example/f?key=FAKE-URL-MARKER',
          Uri.parse('https://h.example/f?key=FAKE-URL-MARKER'),
        ),
      ),
    );
    expect(refused, _error(code: 'unavailable', message: _network));
    expect(refused.toString(), isNot(contains('FAKE-URL-MARKER')));

    // Any other exception of the client.
    expect(
      await _errorOfCall(_functionsOn(FakeServer())),
      _error(code: 'unavailable', message: _network),
    );

    // A body stream that breaks after the headers.
    expect(
      await _errorOf(
        ScriptedAnswer.chunks(
          <List<int>>[utf8.encode('{"res')],
          headers: jsonHeaders,
          bodyError: http.ClientException('Connection reset by peer'),
        ),
      ),
      _error(code: 'unavailable', message: _network),
    );

    // The mapping itself: the transport's network failure and a raw client exception.
    expect(
      _mapped(
        const TransportException(
          TransportFailure.network,
          causeType: 'SocketException',
          detail: 'FAKE-DETAIL-MARKER',
        ),
      ),
      _error(code: 'unavailable', message: _network),
    );
    expect(
      _mapped(
        http.ClientException('x', Uri.parse('https://h.example/?key=FAKE')),
      ),
      _error(code: 'unavailable', message: _network),
    );
  });

  test('every token failure has cause null', () async {
    expect(
      await _tokenErrorWith(
        FakeAuthProvider.throwing(StateError('FAKE-PROVIDER-SECRET')),
      ),
      _error(
        code: 'unauthenticated',
        message:
            'Could not get the ID token of the signed-in user (StateError).',
      ),
    );
    // Text that is not a token (a space, CR, LF) fails without a type name.
    expect(
      await _tokenErrorWith(FakeAuthProvider('FAKE-AUTH\r\nX-Injected: 1')),
      _error(
        code: 'unauthenticated',
        message: 'Could not get the ID token of the signed-in user.',
      ),
    );
    expect(
      await _tokenErrorWith(FakeAuthProvider('a' * 8193)),
      _error(
        code: 'failed-precondition',
        message: 'The ID token is longer than 8192 characters.',
      ),
    );

    // Every failure of the token step, as the transport reports it.
    expect(
      _mapped(
        const TokenFetchException(
          TokenFailure.authProviderFailed,
          causeType: 'FormatException',
        ),
      ),
      _error(
        code: 'unauthenticated',
        message:
            'Could not get the ID token of the signed-in user (FormatException).',
      ),
    );
    expect(
      _mapped(const TokenFetchException(TokenFailure.authProviderFailed)),
      _error(
        code: 'unauthenticated',
        message: 'Could not get the ID token of the signed-in user.',
      ),
    );
    expect(
      _mapped(const TokenFetchException(TokenFailure.authTimedOut)),
      _error(
        code: 'unavailable',
        message: 'The auth token provider did not answer within 10 s.',
      ),
    );
    expect(
      _mapped(const TokenFetchException(TokenFailure.authTokenTooLong)),
      _error(
        code: 'failed-precondition',
        message: 'The ID token is longer than 8192 characters.',
      ),
    );
    expect(
      _mapped(const TokenFetchException(TokenFailure.destinationRefused)),
      _error(
        code: 'failed-precondition',
        message: 'Tokens may not be sent to this URL.',
      ),
    );
  });

  test('an Auth provider that never answers is unavailable after 10 s', () {
    fakeAsync((FakeAsync async) {
      final FirebaseApp app = newTestApp();
      final FakeAuthProvider auth = FakeAuthProvider();
      installAuth(app, auth);
      auth.holdCalls();
      final FakeServer server = FakeServer(answer: ScriptedAnswer.result(1));
      final FirebaseFunctions functions = FirebaseFunctions.test(
        app,
        httpClient: server,
        elapsed: () => async.elapsed,
      );
      final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
        functions.httpsCallable('f').call(),
      );
      async.elapse(const Duration(seconds: 9));
      expect(call.isDone, isFalse);
      async.elapse(const Duration(seconds: 2));
      expect(
        call.error,
        _error(
          code: 'unavailable',
          message: 'The auth token provider did not answer within 10 s.',
        ),
      );
      expect(server.requests, isEmpty);
      unawaited(functions.close());
      unawaited(app.delete());
      async.flushMicrotasks();
    });
  });

  test(
    'TransportException(cancelled) is cancelled with the trigger\'s message',
    () async {
      // While the headers are awaited.
      final FakeServer waiting = FakeServer(
        answer: ScriptedAnswer.live(holdHeaders: true),
      );
      final Completer<void> trigger = Completer<void>();
      final Future<HttpsCallableResult> call = _functionsOn(
        waiting,
      ).httpsCallable('f').callAbortable(null, abortTrigger: trigger.future);
      await _until(() => waiting.requests.isNotEmpty);
      trigger.complete();
      await expectLater(
        call,
        throwsA(_error(code: 'cancelled', message: 'The call was cancelled.')),
      );
      await Future<void>.delayed(Duration.zero);
      expect(waiting.requests.single.aborted, isTrue);

      // While the body is read.
      final FakeServer reading = FakeServer(
        answer: ScriptedAnswer.live(headers: jsonHeaders),
      );
      final Completer<void> later = Completer<void>();
      final Future<HttpsCallableResult> second = _functionsOn(
        reading,
      ).httpsCallable('f').callAbortable(null, abortTrigger: later.future);
      await _until(
        () =>
            reading.exchanges.isNotEmpty &&
            reading.exchanges.single.body.listened,
      );
      reading.exchanges.single.body.addText('{"result":');
      later.completeError(StateError('the trigger failed'));
      await expectLater(
        second,
        throwsA(_error(code: 'cancelled', message: 'The call was cancelled.')),
      );
      await Future<void>.delayed(Duration.zero);
      expect(reading.requests.single.aborted, isTrue);
    },
  );

  test(
    'TransportException(cancelled) is cancelled with the close\'s message',
    () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.live(holdHeaders: true),
      );
      final FirebaseFunctions functions = _functionsOn(server);
      final Future<HttpsCallableResult> call = functions
          .httpsCallable('f')
          .call();
      await _until(() => server.requests.isNotEmpty);
      final Future<void> closing = functions.close();
      await expectLater(
        call,
        throwsA(
          _error(
            code: 'cancelled',
            message: 'This FirebaseFunctions was closed.',
          ),
        ),
      );
      await closing;
      await Future<void>.delayed(Duration.zero);
      expect(server.requests.single.aborted, isTrue);

      // The mapping picks the message by the reason the call recorded.
      expect(
        _mapped(const TransportException(TransportFailure.cancelled)),
        _error(code: 'cancelled', message: 'The call was cancelled.'),
      );
      expect(
        _mapped(
          const TransportException(TransportFailure.cancelled),
          closed: true,
        ),
        _error(
          code: 'cancelled',
          message: 'This FirebaseFunctions was closed.',
        ),
      );
    },
  );

  test('TransportException(redirected) is unavailable', () async {
    expect(
      await _errorOf(
        ScriptedAnswer.text(
          '',
          status: 302,
          headers: <String, String>{'location': 'https://elsewhere.example/'},
        ),
      ),
      _error(code: 'unavailable', message: _network),
    );
    expect(
      _mapped(const TransportException(TransportFailure.redirected)),
      _error(code: 'unavailable', message: _network),
    );
  });

  test('the other failures of a send', () {
    expect(
      _mapped(TimeoutException('late', const Duration(seconds: 70))),
      _error(
        code: 'deadline-exceeded',
        message: 'The call did not finish within 70 s.',
      ),
    );
    expect(
      _mapped(const CapExceededException(32 * 1024 * 1024)),
      _error(code: 'internal', message: 'Response is larger than 32 MiB.'),
    );
    const FirebaseFunctionsException own = FirebaseFunctionsException(
      code: 'not-found',
      message: 'm',
    );
    expect(identical(_mapped(own), own), isTrue);
    expect(_mapped(ArgumentError('programmer error')), isNull);
    expect(_mapped(StateError('deleted')), isNull);
  });

  test('the web suffix only when isWeb', () async {
    expect(isWeb, isFalse);
    final FirebaseFunctionsException error = await _errorOf(
      ScriptedAnswer.failure(http.ClientException('refused')),
    );
    expect(error.message, _network);
    expect(error.message, isNot(contains(_webSuffix.trim())));
  });
}
