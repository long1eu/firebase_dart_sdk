// Functions specification v3, §5.8 and §5.11 rule 5, repeating the shared sentinel test (S §10,
// threats T5 and T5b) on FirebaseFunctionsException: no message, toString, cause, details or
// warning holds a token, the request data, the text of a provider's error or a URL's query.
//
// Every secret below contains the word SENTINEL, so a partial copy is caught too. None is a real
// token or key. Each scenario also checks that the secrets were really in play (sent in the
// request, or in the provider's error), so every absence check can fail.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:cloud_functions_dart/src/firebase_functions.dart'
    show callEngineOf;
import 'package:cloud_functions_dart/src/https_callable.dart' show newCallable;
import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import '../support/fakes.dart';

const String _marker = 'SENTINEL';
const String _authToken = 'SENTINEL-AUTH-TOKEN';
const String _appCheckToken = 'SENTINEL-APPCHECK-TOKEN';
const String _limitedToken = 'SENTINEL-LIMITED-TOKEN';
const String _dataValue = 'SENTINEL-DATA-VALUE';

/// A key that is not short plain text (it has spaces), so an encoder message must hide it.
const String _spacedKey = 'SENTINEL key with spaces';

/// A plain key longer than 40 characters, so an encoder message must hide it.
const String _longKey = 'SENTINELSENTINELSENTINELSENTINELSENTINELSENTINEL';

/// The data of every call: sentinels as values and as keys that messages must not repeat.
Map<String, Object?> _data() => <String, Object?>{
  'note': _dataValue,
  _spacedKey: _dataValue,
  _longKey: <Object?>[_dataValue],
};

final Uri _queryUrl = Uri.parse(
  'https://us-central1-demo-functions.cloudfunctions.net/f?key=SENTINEL-KEY',
);

/// A provider error whose text quotes the tokens, as a careless provider's would.
final class _LeakyError implements Exception {
  const _LeakyError();

  @override
  String toString() =>
      '_LeakyError: the request carried $_authToken and $_appCheckToken '
      'to $_queryUrl with $_dataValue';
}

/// An object the encoder refuses, whose toString holds a sentinel.
final class _Unencodable {
  const _Unencodable();

  @override
  String toString() => 'Unencodable($_dataValue)';
}

/// The warnings of every instance of the current test.
final List<String> _warnings = <String>[];

/// Everything a caller can print of [object].
List<String> _textsOf(Object? object) => <String>[
  '$object',
  if (object is FirebaseFunctionsException) ...<String>[
    '${object.message}',
    object.code,
    '${object.details}',
    '${object.httpStatus}',
  ],
  if (object is FirebaseException) '${object.message}',
  if (object is ArgumentError) ...<String>[
    '${object.message}',
    '${object.invalidValue}',
    '${object.name}',
  ],
  if (object is StateError) object.message,
];

/// Checks that no text of [object] and no warning holds the marker.
void _expectClean(String scenario, Object? object) {
  for (final String text in _textsOf(object)) {
    expect(text, isNot(contains(_marker)), reason: scenario);
  }
  for (final String warning in _warnings) {
    expect(warning, isNot(contains(_marker)), reason: '$scenario: warning');
  }
}

/// Checks that [request] carried the sentinel tokens and data, so the scenario had them in play.
void _expectSentinelsSent(RecordedRequest request, {bool appCheck = true}) {
  expect(request.header('Authorization'), 'Bearer $_authToken');
  if (appCheck) {
    expect(request.header('X-Firebase-AppCheck'), _appCheckToken);
  }
  expect(request.body, contains(_dataValue));
}

/// An instance whose app has sentinel providers ([auth] and [appCheck] replace them).
///
/// In real async the app is deleted and the instance closed when the test ends; with [fake] they
/// are left to the fake zone.
FirebaseFunctions _functions(
  http.Client client, {
  FakeAuthProvider? auth,
  FakeAppCheckProvider? appCheck,
  bool noAppCheck = false,
  String? emulatorHost,
  Duration timeout = const Duration(seconds: 70),
  Duration Function()? elapsed,
  bool fake = false,
}) {
  final FirebaseApp app = fake ? newTestApp() : testApp();
  installAuth(app, auth ?? FakeAuthProvider(_authToken));
  if (!noAppCheck) {
    app.appCheckProvider =
        appCheck ??
        FakeLimitedUseProvider(
          token: _appCheckToken,
          limitedToken: _limitedToken,
        );
  }
  final FirebaseFunctions functions = FirebaseFunctions.test(
    app,
    httpClient: client,
    emulatorHost: emulatorHost,
    timeout: timeout,
    onWarning: _warnings.add,
    elapsed: elapsed,
  );
  if (!fake) {
    addTearDown(functions.close);
  }
  return functions;
}

/// What [future] fails with; fails the test when it succeeds.
Future<Object> _errorOf(Future<Object?> future) async {
  try {
    await future;
  } on Object catch (error) {
    return error;
  }
  fail('expected the call to fail');
}

/// The single error [stream] emits.
Future<Object> _streamErrorOf(Stream<CallableStreamEvent> stream) async {
  final List<Object> errors = <Object>[];
  await stream.handleError(errors.add).drain<void>();
  return errors.single;
}

/// What [call] throws synchronously.
Object _thrownBy(void Function() call) {
  try {
    call();
  } on Object catch (error) {
    return error;
  }
  fail('expected a throw');
}

/// The response cases of §5.7 and §5.8 that end a unary call with an error. No body holds the
/// marker: server text may legitimately reach the message.
List<(String, ScriptedAnswer Function())> _failingAnswers() =>
    <(String, ScriptedAnswer Function())>[
      (
        '404 HTML',
        () => ScriptedAnswer.text(
          '<html>Not Found</html>',
          status: 404,
          headers: htmlHeaders,
        ),
      ),
      ('401 bare', () => ScriptedAnswer.text('', status: 401)),
      ('500 empty', () => ScriptedAnswer.text('', status: 500)),
      (
        '302',
        () => ScriptedAnswer.text(
          '',
          status: 302,
          headers: <String, String>{'location': 'https://evil.example.test/'},
        ),
      ),
      ('204', () => ScriptedAnswer.text('', status: 204)),
      ('200 not JSON', () => ScriptedAnswer.text('nope', headers: jsonHeaders)),
      ('200 array', () => ScriptedAnswer.json(<Object?>[1])),
      (
        '200 missing data',
        () => ScriptedAnswer.json(<String, Object?>{'x': 1}),
      ),
      (
        '200 NaN',
        () => ScriptedAnswer.text('{"result":NaN}', headers: jsonHeaders),
      ),
      (
        '200 too deep',
        () => ScriptedAnswer.text(
          '{"result":${'[' * 600}${']' * 600}}',
          headers: jsonHeaders,
        ),
      ),
      (
        '200 invalid Int64 wrapper',
        () => ScriptedAnswer.result(<String, Object?>{
          '@type': 'type.googleapis.com/google.protobuf.Int64Value',
          'value': 'abc',
        }),
      ),
      (
        '200 envelope OK without a result',
        () => ScriptedAnswer.envelope(200, errorStatus: 'OK'),
      ),
      (
        '200 envelope INTERNAL',
        () =>
            ScriptedAnswer.envelope(200, errorStatus: 'INTERNAL', message: 'm'),
      ),
      for (final String status in <String>[
        'CANCELLED',
        'UNKNOWN',
        'INVALID_ARGUMENT',
        'DEADLINE_EXCEEDED',
        'NOT_FOUND',
        'ALREADY_EXISTS',
        'PERMISSION_DENIED',
        'RESOURCE_EXHAUSTED',
        'FAILED_PRECONDITION',
        'ABORTED',
        'OUT_OF_RANGE',
        'UNIMPLEMENTED',
        'INTERNAL',
        'UNAVAILABLE',
        'DATA_LOSS',
        'UNAUTHENTICATED',
      ])
        (
          'envelope $status',
          () => ScriptedAnswer.envelope(
            400,
            errorStatus: status,
            message: 'server message',
            details: <String, Object?>{'reason': 'r'},
          ),
        ),
      (
        'envelope with an unknown status',
        () => ScriptedAnswer.envelope(400, errorStatus: 'NOT_A_STATUS'),
      ),
      (
        'envelope with a non-string status',
        () => ScriptedAnswer.json(<String, Object?>{
          'error': <String, Object?>{'status': 7},
        }, status: 503),
      ),
      (
        'envelope in list form',
        () => ScriptedAnswer.json(<Object?>[
          <String, Object?>{'error': errorEnvelopeBody('NOT_FOUND', 'm')},
        ], status: 404),
      ),
      (
        'network failure quoting the tokens and the data',
        () => ScriptedAnswer.failure(
          http.ClientException(
            'Connection failed: Bearer $_authToken, '
            'X-Firebase-AppCheck: $_appCheckToken, body {"data":"$_dataValue"}',
            _queryUrl,
          ),
        ),
      ),
      (
        'body stream failure quoting the tokens',
        () => ScriptedAnswer.chunks(
          <List<int>>[utf8.encode('{"res')],
          headers: jsonHeaders,
          bodyError: http.ClientException(
            'Connection reset: Bearer $_authToken',
            _queryUrl,
          ),
        ),
      ),
    ];

/// The SSE answers of §5.10 that end a stream with an error.
List<(String, ScriptedAnswer Function())> _failingStreams() =>
    <(String, ScriptedAnswer Function())>[
      (
        'error frame',
        () => ScriptedAnswer.sse(
          sseError(
            status: 'INTERNAL',
            message: 'm',
            details: <String, Object?>{'a': 1},
          ),
        ),
      ),
      (
        'error frame without status',
        () => ScriptedAnswer.sse(sseError(message: 'no status')),
      ),
      (
        'error frame with status OK',
        () => ScriptedAnswer.sse(sseError(status: 'OK')),
      ),
      ('invalid event', () => ScriptedAnswer.sse('data: nope\n\n')),
      ('ends without result', () => ScriptedAnswer.sse(sseMessage(1))),
      ('body cut mid-frame', () => ScriptedAnswer.sse('data: {"resu')),
      (
        'invalid UTF-8',
        () => ScriptedAnswer.chunks(<List<int>>[
          <int>[...utf8.encode('data: "'), 0xff, ...utf8.encode('"\n\n')],
        ], headers: sseHeaders),
      ),
      (
        'non-2xx HTML',
        () => ScriptedAnswer.text(
          '<html>x</html>',
          status: 500,
          headers: htmlHeaders,
        ),
      ),
      (
        'non-2xx envelope',
        () => ScriptedAnswer.envelope(
          403,
          errorStatus: 'PERMISSION_DENIED',
          message: 'm',
        ),
      ),
      (
        'redirect',
        () => ScriptedAnswer.text(
          '',
          status: 307,
          headers: <String, String>{'location': 'https://evil.example.test/'},
        ),
      ),
      (
        'body stream failure quoting the tokens',
        () => ScriptedAnswer.sse(
          sseMessage(1),
          bodyError: http.ClientException(
            'Connection reset: Bearer $_authToken, $_appCheckToken',
            _queryUrl,
          ),
        ),
      ),
      (
        'network failure before the headers',
        () => ScriptedAnswer.failure(
          http.ClientException('Connection failed: $_authToken', _queryUrl),
        ),
      ),
    ];

void main() {
  setUp(_warnings.clear);

  test('the controls hold the marker', () {
    expect('${const _LeakyError()}', contains(_marker));
    expect('${const _Unencodable()}', contains(_marker));
    expect('$_queryUrl', contains(_marker));
  });

  group('Part 1: §5.4 token paths', () {
    test('Auth provider throws an error quoting the tokens', () async {
      for (final FakeAuthProvider auth in <FakeAuthProvider>[
        FakeAuthProvider.throwing(const _LeakyError()),
        FakeAuthProvider.answering((bool _) => throw const _LeakyError()),
      ]) {
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.result('ok'),
        );
        final Object error = await _errorOf(
          _functions(server, auth: auth).httpsCallable('f').call(data: _data()),
        );
        expect(error, isA<FirebaseFunctionsException>());
        expect(
          (error as FirebaseFunctionsException).message,
          contains('_LeakyError'),
        );
        _expectClean('auth throws', error);
        expect(server.requests, isEmpty);
      }
    });

    test('Auth token that is not token text, and one too long', () async {
      for (final String token in <String>[
        'SENTINEL AUTH TOKEN',
        'SENTINEL-AUTH\r\nX: 1',
        'SENTINEL-${'a' * 8190}',
      ]) {
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.result('ok'),
        );
        final Object error = await _errorOf(
          _functions(
            server,
            auth: FakeAuthProvider(token),
          ).httpsCallable('f').call(data: _data()),
        );
        expect(error, isA<FirebaseFunctionsException>());
        _expectClean('auth token ${token.length}', error);
        expect(server.requests, isEmpty);
      }
    });

    test('Auth provider silent → unavailable', () {
      fakeAsync((FakeAsync async) {
        final FakeAuthProvider auth = FakeAuthProvider(_authToken)..holdCalls();
        final FakeServer server = FakeServer(answer: ScriptedAnswer.result(1));
        final Probe<HttpsCallableResult> probe = Probe<HttpsCallableResult>(
          _functions(
            server,
            auth: auth,
            elapsed: () => async.elapsed,
            fake: true,
          ).httpsCallable('f').call(data: _data()),
        );
        async.elapse(const Duration(seconds: 10));
        expect((probe.error as FirebaseFunctionsException).code, 'unavailable');
        _expectClean('auth silent', probe.error);
      });
    });

    test('the time runs out in the token wait → deadline-exceeded', () {
      fakeAsync((FakeAsync async) {
        final FakeAuthProvider auth = FakeAuthProvider(_authToken)..holdCalls();
        final FakeServer server = FakeServer(answer: ScriptedAnswer.result(1));
        final Probe<HttpsCallableResult> probe = Probe<HttpsCallableResult>(
          _functions(
            server,
            auth: auth,
            timeout: const Duration(seconds: 2),
            elapsed: () => async.elapsed,
            fake: true,
          ).httpsCallable('f').call(data: _data()),
        );
        async.elapse(const Duration(seconds: 2));
        expect(
          (probe.error as FirebaseFunctionsException).code,
          'deadline-exceeded',
        );
        _expectClean('token deadline', probe.error);
      });
    });

    test('App Check failures: the warnings name types only', () async {
      for (final (String label, FakeAppCheckProvider appCheck)
          in <(String, FakeAppCheckProvider)>[
            ('throws', FakeAppCheckProvider.throwing(const _LeakyError())),
            (
              'placeholder',
              FakeAppCheckProvider.placeholder(const _LeakyError()),
            ),
            ('not token text', FakeAppCheckProvider('SENTINEL APPCHECK')),
            (
              'token with an error',
              FakeAppCheckProvider.answering(
                (bool _) async => AppCheckTokenResult(
                  _appCheckToken,
                  error: const _LeakyError(),
                ),
              ),
            ),
          ]) {
        _warnings.clear();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.result('ok'),
        );
        await _functions(
          server,
          appCheck: appCheck,
        ).httpsCallable('f').call(data: _data());
        expect(_warnings, hasLength(1), reason: label);
        if (label != 'not token text') {
          expect(_warnings.single, contains('_LeakyError'), reason: label);
        }
        _expectSentinelsSent(server.requests.single, appCheck: false);
        _expectClean('App Check $label', null);
      }
    });

    test('App Check silent: the warning names the type only', () {
      fakeAsync((FakeAsync async) {
        final FakeAppCheckProvider appCheck = FakeAppCheckProvider(
          _appCheckToken,
        )..holdCalls();
        final FakeServer server = FakeServer(answer: ScriptedAnswer.result(1));
        final Probe<HttpsCallableResult> probe = Probe<HttpsCallableResult>(
          _functions(
            server,
            appCheck: appCheck,
            elapsed: () => async.elapsed,
            fake: true,
          ).httpsCallable('f').call(data: _data()),
        );
        async.elapse(const Duration(seconds: 10));
        expect(probe.value.data, 1);
        expect(_warnings, hasLength(1));
        _expectSentinelsSent(server.requests.single, appCheck: false);
        _expectClean('App Check silent', null);
      });
    });

    test('limited-use: the token is sent, nothing else shows it', () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.envelope(
          500,
          errorStatus: 'INTERNAL',
          message: 'm',
        ),
      );
      final Object error = await _errorOf(
        _functions(server)
            .httpsCallable(
              'f',
              options: const HttpsCallableOptions(
                limitedUseAppCheckTokens: true,
              ),
            )
            .call(data: _data()),
      );
      expect(
        server.requests.single.header('X-Firebase-AppCheck'),
        _limitedToken,
      );
      _expectClean('limited-use', error);
    });

    test(
      'limited-use with a provider that cannot mint: warning clean',
      () async {
        final FakeServer server = FakeServer(answer: ScriptedAnswer.result(1));
        await _functions(server, appCheck: FakeAppCheckProvider(_appCheckToken))
            .httpsCallable(
              'f',
              options: const HttpsCallableOptions(
                limitedUseAppCheckTokens: true,
              ),
            )
            .call(data: _data());
        expect(_warnings, hasLength(1));
        _expectClean('limited-use unsupported', null);
      },
    );

    test('remote emulator: warning clean', () async {
      final FakeServer server = FakeServer(answer: ScriptedAnswer.result(1));
      await _functions(
        server,
        emulatorHost: '10.0.0.5:5001',
      ).httpsCallable('f').call(data: _data());
      expect(_warnings, hasLength(1));
      _expectSentinelsSent(server.requests.single);
      _expectClean('remote emulator', null);
    });

    test('an app deleted mid-call', () {
      fakeAsync((FakeAsync async) {
        final FakeAuthProvider auth = FakeAuthProvider(_authToken)..holdCalls();
        final FakeServer server = FakeServer(answer: ScriptedAnswer.result(1));
        final FirebaseFunctions functions = _functions(
          server,
          auth: auth,
          elapsed: () => async.elapsed,
          fake: true,
        );
        final Probe<HttpsCallableResult> probe = Probe<HttpsCallableResult>(
          functions.httpsCallable('f').call(data: _data()),
        );
        async.flushMicrotasks();
        unawaited(functions.app.delete());
        async.flushMicrotasks();
        auth.waiting.single.complete(GetTokenResult(_authToken));
        async.elapse(const Duration(seconds: 1));
        expect((probe.error as FirebaseFunctionsException).code, 'cancelled');
        _expectClean('deleted app', probe.error);
        _expectClean(
          'call after delete',
          _thrownBy(() => functions.httpsCallable('f').call(data: _data())),
        );
      });
    });

    test('a refused destination', () async {
      final FakeServer server = FakeServer(answer: ScriptedAnswer.result(1));
      final FirebaseFunctions functions = _functions(server);
      final Object error = await _errorOf(
        newCallable(
          callEngineOf(functions),
          url: Uri.parse('https://SENTINEL.example.test/f'),
          options: const HttpsCallableOptions(),
          timeout: const Duration(seconds: 70),
          originChosenByApplication: false,
        ).call(data: _data()),
      );
      expect((error as FirebaseFunctionsException).code, 'failed-precondition');
      _expectClean('refused destination', error);
    });
  });

  group('Part 1: §5.7, §5.8 response and transport paths of a call', () {
    for (final (String label, ScriptedAnswer Function() answer)
        in _failingAnswers()) {
      test(label, () async {
        final FakeServer server = FakeServer(answer: answer());
        final Object error = await _errorOf(
          _functions(server).httpsCallable('f').call(data: _data()),
        );
        expect(error, isA<FirebaseFunctionsException>());
        _expectSentinelsSent(server.requests.single);
        _expectClean(label, error);
      });
    }

    test('deadline, cancel and close of a call in flight', () {
      fakeAsync((FakeAsync async) {
        for (final String how in <String>['deadline', 'cancel', 'close']) {
          final FakeServer server = FakeServer(
            answer: ScriptedAnswer.live(holdHeaders: true),
          );
          final FirebaseFunctions functions = _functions(
            server,
            timeout: const Duration(seconds: 5),
            elapsed: () => async.elapsed,
            fake: true,
          );
          final Completer<void> trigger = Completer<void>();
          final Probe<HttpsCallableResult> probe = Probe<HttpsCallableResult>(
            functions
                .httpsCallable('f')
                .call(data: _data(), abortTrigger: trigger.future),
          );
          async.flushMicrotasks();
          _expectSentinelsSent(server.requests.single);
          switch (how) {
            case 'cancel':
              trigger.complete();
            case 'close':
              unawaited(functions.close());
          }
          async.elapse(const Duration(seconds: 5));
          expect(probe.error, isA<FirebaseFunctionsException>(), reason: how);
          _expectClean(how, probe.error);
        }
      });
    });
  });

  group('Part 1: §5.10 stream paths', () {
    for (final (String label, ScriptedAnswer Function() answer)
        in _failingStreams()) {
      test('stream: $label', () async {
        final FakeServer server = FakeServer(answer: answer());
        final Object error = await _streamErrorOf(
          _functions(server).httpsCallable('f').stream(data: _data()),
        );
        expect(error, isA<FirebaseFunctionsException>());
        _expectSentinelsSent(server.requests.single);
        _expectClean(label, error);
      });
    }

    test('stream: headers deadline, idle timeout, cancel and close', () {
      fakeAsync((FakeAsync async) {
        for (final String how in <String>[
          'headers deadline',
          'idle timeout',
          'trigger',
          'close',
        ]) {
          final FakeServer server = FakeServer(
            answer: ScriptedAnswer.live(
              headers: sseHeaders,
              holdHeaders: how == 'headers deadline',
            ),
          );
          final FirebaseFunctions functions = _functions(
            server,
            timeout: const Duration(seconds: 5),
            elapsed: () => async.elapsed,
            fake: true,
          );
          final Completer<void> trigger = Completer<void>();
          final StreamRecorder<CallableStreamEvent> recorder =
              StreamRecorder<CallableStreamEvent>(
                functions
                    .httpsCallable('f')
                    .stream(data: _data(), abortTrigger: trigger.future),
              );
          async.flushMicrotasks();
          _expectSentinelsSent(server.requests.single);
          switch (how) {
            case 'trigger':
              trigger.complete();
            case 'close':
              unawaited(functions.close());
          }
          async.elapse(const Duration(seconds: 5));
          expect(recorder.errors, hasLength(1), reason: how);
          _expectClean(how, recorder.errors.single);
        }
      });
    });
  });

  group('Part 1: programmer errors never repeat request values', () {
    test('encoding errors name the path and the type, never a value or a '
        'long or spaced key', () {
      final FakeServer server = FakeServer(answer: ScriptedAnswer.result(1));
      final HttpsCallable callable = _functions(server).httpsCallable('f');
      for (final (String label, Object? data) in <(String, Object?)>[
        (
          'NaN next to sentinel values',
          <String, Object?>{..._data(), 'n': double.nan},
        ),
        ('NaN under a spaced key', <String, Object?>{_spacedKey: double.nan}),
        ('NaN under a long key', <String, Object?>{_longKey: double.infinity}),
        (
          'an object with a leaky toString',
          <String, Object?>{'v': const _Unencodable()},
        ),
        (
          'a Set of sentinels',
          <String, Object?>{
            'v': <String>{_dataValue},
          },
        ),
        (
          'a DateTime under a spaced key',
          <String, Object?>{_spacedKey: DateTime(2026)},
        ),
        (
          'a non-string key',
          <Object?, Object?>{1: _dataValue, 'note': _dataValue},
        ),
        ('too deep', <String, Object?>{'v': _nested(513, _dataValue)}),
      ]) {
        final Object error = _thrownBy(() => callable.call(data: data));
        expect(error, isA<ArgumentError>(), reason: label);
        _expectClean(label, error);
        final Object streamError = _thrownBy(() => callable.stream(data: data));
        expect(streamError, isA<ArgumentError>(), reason: label);
        _expectClean('$label (stream)', streamError);
      }
      expect(server.requests, isEmpty);
    });

    test('URL, region, name and emulator errors never repeat the input', () {
      final FakeServer server = FakeServer();
      final FirebaseFunctions functions = _functions(server);
      for (final (String label, void Function() call)
          in <(String, void Function())>[
            (
              'region as a URL',
              () => FirebaseFunctions.test(
                testApp(),
                region: 'https://user:SENTINEL@host.test/?key=SENTINEL',
                httpClient: server,
              ),
            ),
            (
              'region not a label',
              () => FirebaseFunctions.test(
                testApp(),
                region: 'SENTINEL_REGION',
                httpClient: server,
              ),
            ),
            (
              'customDomain with user info and a query',
              () => FirebaseFunctions.test(
                testApp(),
                customDomain: Uri.parse(
                  'https://user:SENTINEL@host.test/?key=SENTINEL',
                ),
                httpClient: server,
              ),
            ),
            (
              'customDomain over http to a named host',
              () => FirebaseFunctions.test(
                testApp(),
                customDomain: Uri.parse('http://SENTINEL.example.test'),
                httpClient: server,
              ),
            ),
            (
              'emulator host with user info',
              () => FirebaseFunctions.test(
                testApp(),
                emulatorHost: 'user:SENTINEL@127.0.0.1:5001',
                httpClient: server,
              ),
            ),
            (
              'emulator host on a production host',
              () => FirebaseFunctions.test(
                testApp(),
                emulatorHost: 'sentinel-SENTINEL.cloudfunctions.net:443',
                httpClient: server,
              ),
            ),
            (
              'FromUrl with a query',
              () => functions.httpsCallableFromUrl(_queryUrl),
            ),
            (
              'FromUrl over http to a named host',
              () => functions.httpsCallableFromUrl(
                Uri.parse('http://SENTINEL.example.test/f'),
              ),
            ),
            ('name with a slash', () => functions.httpsCallable('SENTINEL/x')),
            ('name too long', () => functions.httpsCallable(_marker * 8)),
            ('name with a space', () => functions.httpsCallable('SENTINEL x')),
          ]) {
        final Object error = _thrownBy(call);
        expect(error, isA<ArgumentError>(), reason: label);
        _expectClean(label, error);
      }
      expect(server.requests, isEmpty);
    });
  });

  group('Part 2: transport failure never shows the query', () {
    for (final (String label, bool afterHeaders, bool stream)
        in <(String, bool, bool)>[
          ('unary call', false, false),
          ('unary call, from the body', true, false),
          ('stream, before the headers', false, true),
          ('stream, from the body stream', true, true),
        ]) {
      test('transport failure never shows the query: $label', () async {
        final ThrowingClient client = ThrowingClient(
          _queryUrl,
          afterHeaders: afterHeaders,
        );
        expect(client.exception.message, contains(_marker));
        expect('${client.exception.uri}', contains(_marker));
        final HttpsCallable callable = _functions(client).httpsCallable('f');
        final Object error = stream
            ? await _streamErrorOf(callable.stream(data: _data()))
            : await _errorOf(callable.call(data: _data()));
        expect(client.sends, 1);
        expect(error, isA<FirebaseFunctionsException>());
        final FirebaseFunctionsException exception =
            error as FirebaseFunctionsException;
        expect(exception.code, 'unavailable');
        expect(exception.details, isNull);
        expect(exception.httpStatus, isNull);
        _expectClean(label, exception);
      });
    }
  });
}

/// [value] inside [depth] nested lists.
Object? _nested(int depth, Object? value) {
  Object? current = value;
  for (int i = 0; i < depth; i++) {
    current = <Object?>[current];
  }
  return current;
}
