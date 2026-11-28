// AI Logic specification v3, §5.2, §5.8 and §6 row 9, repeating the two parts of SHARED §10's
// sentinel test on FirebaseAIException:
// (1) one marker in the Auth token, the App Check token, the limited-use token and every provider
//     error text, through every token path of SHARED §5.9 that AI Logic can reach;
// (2) markerClient for a request and for a body stream (SHARED T5b).
// Further sentinels: the API key, a prompt, a function argument, server text and a partial
// aggregate, across every failure path. The marker must be absent from every message, toString
// and log line; each case also shows where the marker did go, so every assertion can fail.
@TestOn('vm')
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import '../support/fakes.dart';

/// The marker. It is token text, so a provider can hand it out as a token.
const String _marker = 'SENTINEL-q7Zx';

final List<Content> _prompt = <Content>[Content.text('Say hi')];

/// A prompt that carries the marker in a text, a function argument and a function response.
final List<Content> _markedPrompt = <Content>[
  Content.text('prompt $_marker'),
  Content.model(<Part>[
    const FunctionCall('lookup', <String, Object?>{'q': 'argument $_marker'}),
  ]),
  Content.functionResponse('lookup', <String, Object?>{
    'result': 'result $_marker',
  }),
];

/// The texts of [error] and of [log] that hold the marker: its `toString`, its message, its safe
/// string and every log line.
List<String> _leaks(Object error, LogRecorder log) => <String>[
  for (final String text in <String>[
    error.toString(),
    Error.safeToString(error),
    if (error is FirebaseAIException) error.message ?? '',
    if (error is ArgumentError) '${error.message}',
    if (error is StateError) error.message,
    ...log.lines.map((LogLine line) => line.toString()),
  ])
    if (text.contains(_marker)) text,
];

void _expectNoLeak(Object error, AiTestEnv env, {String? reason}) {
  expect(_leaks(error, env.log), isEmpty, reason: reason);
}

/// What [run] throws, or fails the test when it completes.
Future<Object> _thrown(Future<Object?> Function() run) async {
  try {
    await run();
  } on Object catch (error) {
    return error;
  }
  fail('expected the call to fail');
}

/// The five call kinds of [model] with [prompt].
Map<String, Future<Object?> Function()> _callKinds(
  GenerativeModel model, [
  List<Content>? prompt,
]) {
  final List<Content> contents = prompt ?? _prompt;
  return <String, Future<Object?> Function()>{
    'generateContent': () => model.generateContent(contents),
    'generateContentStream': () =>
        model.generateContentStream(contents).toList(),
    'countTokens': () => model.countTokens(contents),
    'sendMessage': () =>
        model.startChat().sendMessage(Content.text('hi $_marker')),
    'sendMessageStream': () => model
        .startChat()
        .sendMessageStream(Content.text('hi $_marker'))
        .toList(),
  };
}

/// Answers every request 401 with a fixed envelope, so a call whose tokens were fetched fails
/// with a message that names its App Check outcome.
FakeServer _refusing() => FakeServer(
  answer: ScriptedAnswer.envelope(
    401,
    errorStatus: 'UNAUTHENTICATED',
    message: 'refused',
  ),
);

/// One token path of SHARED §5.9: how the providers are set up.
final class _TokenPath {
  const _TokenPath(
    this.name,
    this.setUp, {
    this.limitedUse = false,
    this.code = 'unauthenticated',
    this.sends = true,
    this.appCheckHeader,
  });

  final String name;
  final void Function(AiTestEnv env) setUp;
  final bool limitedUse;

  /// The code of every call: `unauthenticated` from the server's 401, or the token failure's.
  final String code;

  /// Whether the request is sent.
  final bool sends;

  /// The X-Firebase-AppCheck header of the sent request: [_absent] for none, null when the path
  /// is about Auth only and the header is not checked.
  final String? appCheckHeader;
}

/// The [_TokenPath.appCheckHeader] of a request sent without the header.
const String _absent = '<absent>';

Exception _markedError() => providerError('provider failed: $_marker');

void _markedAuth(AiTestEnv env) =>
    env.installAuth(FakeAuthProvider('AUTH-$_marker'));

final List<_TokenPath> _tokenPaths = <_TokenPath>[
  _TokenPath(
    'Auth provider throws',
    (AiTestEnv env) => env.installAuth(ThrowingAuth(_markedError())),
    sends: false,
  ),
  _TokenPath(
    'Auth token not token text',
    (AiTestEnv env) => env.installAuth(FakeAuthProvider('AUTH $_marker')),
    sends: false,
  ),
  _TokenPath(
    'Auth token too long',
    (AiTestEnv env) => env.installAuth(FakeAuthProvider(_marker * 700)),
    code: 'failed-precondition',
    sends: false,
  ),
  const _TokenPath('Auth token sent', _markedAuth),
  _TokenPath('App Check sent', (AiTestEnv env) {
    _markedAuth(env);
    env.appCheck = SessionOnlyAppCheck('APPCHECK-$_marker');
  }, appCheckHeader: 'APPCHECK-$_marker'),
  _TokenPath(
    'App Check sentPlaceholder (placeholder)',
    (AiTestEnv env) {
      _markedAuth(env);
      env.appCheck = FailingAppCheck(_markedError());
    },
    appCheckHeader: AppCheckTokenResult.placeholderToken,
  ),
  _TokenPath(
    'App Check sentPlaceholder (unexpired real token)',
    (AiTestEnv env) {
      _markedAuth(env);
      env.appCheck = FakeAppCheckProvider.staleWithError(
        token: 'APPCHECK-$_marker',
        error: _markedError(),
      );
    },
    appCheckHeader: 'APPCHECK-$_marker',
  ),
  _TokenPath('App Check empty (empty token)', (AiTestEnv env) {
    _markedAuth(env);
    env.appCheck = FakeAppCheckProvider.answering(
      (bool _) async => AppCheckTokenResult('', error: _markedError()),
    );
  }, appCheckHeader: _absent),
  _TokenPath('App Check empty (not token text)', (AiTestEnv env) {
    _markedAuth(env);
    env.appCheck = SessionOnlyAppCheck('APPCHECK $_marker');
  }, appCheckHeader: _absent),
  _TokenPath('App Check providerFailed', (AiTestEnv env) {
    _markedAuth(env);
    env.appCheck = FakeAppCheckProvider.throwing(_markedError());
  }, appCheckHeader: _absent),
  _TokenPath(
    'App Check unsupported',
    (AiTestEnv env) {
      _markedAuth(env);
      env.appCheck = SessionOnlyAppCheck('APPCHECK-$_marker');
    },
    limitedUse: true,
    appCheckHeader: _absent,
  ),
  _TokenPath(
    'limited-use token sent',
    (AiTestEnv env) {
      _markedAuth(env);
      env.appCheck = LimitedUseAppCheck(
        token: 'SESSION-$_marker',
        limitedToken: 'LIMITED-$_marker',
      );
    },
    limitedUse: true,
    appCheckHeader: 'LIMITED-$_marker',
  ),
  _TokenPath(
    'limited-use mint failure (placeholder)',
    (AiTestEnv env) {
      _markedAuth(env);
      env.appCheck = LimitedUseAppCheck()
        ..limitedAnswer = () async =>
            AppCheckTokenResult.failure(_markedError());
    },
    limitedUse: true,
    appCheckHeader: AppCheckTokenResult.placeholderToken,
  ),
  _TokenPath(
    'limited-use mint failure (unexpired real token)',
    (AiTestEnv env) {
      _markedAuth(env);
      env.appCheck = LimitedUseAppCheck()
        ..limitedAnswer = () async =>
            AppCheckTokenResult('LIMITED-$_marker', error: _markedError());
    },
    limitedUse: true,
    appCheckHeader: 'LIMITED-$_marker',
  ),
  _TokenPath(
    'limited-use mint throws',
    (AiTestEnv env) {
      _markedAuth(env);
      env.appCheck = LimitedUseAppCheck()
        ..limitedAnswer = () =>
            Future<AppCheckTokenResult>.error(_markedError());
    },
    limitedUse: true,
    appCheckHeader: _absent,
  ),
  _TokenPath(
    'limited-use token not token text',
    (AiTestEnv env) {
      _markedAuth(env);
      env.appCheck = LimitedUseAppCheck(limitedToken: 'LIMITED $_marker');
    },
    limitedUse: true,
    appCheckHeader: _absent,
  ),
];

/// The live stream used by the failure paths that need time: a request whose body the test
/// feeds, a first chunk carrying the marker, then [end] makes it fail.
Future<FirebaseAIException> _failAfterChunk(
  AiTestEnv env,
  GenerativeModel model,
  Future<void> Function(Completer<void> abort) end,
) async {
  env.server.enqueue(ScriptedAnswer.live(headers: sseHeaders));
  final Completer<void> abort = Completer<void>();
  final Future<Object> failure = _thrown(
    () => model
        .generateContentStream(_markedPrompt, abortTrigger: abort.future)
        .toList(),
  );
  await pumpEventQueue();
  env.server.exchanges.last.body.addText(
    sseEvent(generateResponseJson(text: 'chunk $_marker')),
  );
  await pumpEventQueue();
  await end(abort);
  final Object error = await failure;
  expect(error, isA<FirebaseAIException>());
  return error as FirebaseAIException;
}

final class _Unencodable {
  @override
  String toString() => 'unencodable $_marker';
}

void main() {
  test('the check finds the marker when it is there', () {
    final LogRecorder log = LogRecorder();
    expect(
      _leaks(
        const FirebaseAIException(code: 'unknown', message: 'x $_marker'),
        log,
      ),
      isNotEmpty,
    );
    expect(_leaks(StateError('x'), log), isEmpty);
    log.call(AILogLevel.warning, 'x $_marker');
    expect(_leaks(StateError('x'), log), isNotEmpty);
  });

  group('part 1: one marker through every token path', () {
    for (final _TokenPath path in _tokenPaths) {
      test(path.name, () async {
        final AiTestEnv env = AiTestEnv(server: _refusing());
        path.setUp(env);
        final GenerativeModel model = env
            .googleAI(useLimitedUseAppCheckTokens: path.limitedUse)
            .generativeModel(model: 'ok');
        for (final MapEntry<String, Future<Object?> Function()> kind
            in _callKinds(model).entries) {
          final Object error = await _thrown(kind.value);
          expect(error, isA<FirebaseAIException>(), reason: kind.key);
          final FirebaseAIException exception = error as FirebaseAIException;
          expect(exception.code, path.code, reason: kind.key);
          expect(exception.cause, isNull, reason: kind.key);
          _expectNoLeak(error, env, reason: kind.key);
        }
        if (!path.sends) {
          expect(env.server.requests, isEmpty);
          return;
        }
        expect(env.server.requests, hasLength(5));
        final RecordedRequest request = env.server.requests.first;
        expect(
          request.header('Authorization'),
          'Firebase AUTH-$_marker',
          reason: 'the marked Auth token was in play',
        );
        final String? appCheckHeader = path.appCheckHeader;
        if (appCheckHeader != null) {
          expect(
            request.header('X-Firebase-AppCheck'),
            appCheckHeader == _absent ? isNull : appCheckHeader,
          );
        }
      });
    }

    test('Auth timeout, with a marked App Check token', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(
          server: _refusing(),
          autoTearDown: false,
        );
        env
          ..installAuth(SilentAuth())
          ..appCheck = SessionOnlyAppCheck('APPCHECK-$_marker');
        final Probe<GenerateContentResponse> call =
            Probe<GenerateContentResponse>(
              env
                  .googleAI()
                  .generativeModel(model: 'ok')
                  .generateContent(_markedPrompt),
            );
        async.elapse(const Duration(seconds: 10));
        expect((call.error as FirebaseAIException).code, 'unavailable');
        _expectNoLeak(call.error, env);
        expect(env.server.requests, isEmpty);
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test('App Check timedOut, then skipped, with a marked Auth token', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(
          server: _refusing(),
          autoTearDown: false,
        );
        _markedAuth(env);
        env.appCheck = FakeAppCheckProvider.silent();
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
        );
        final Probe<GenerateContentResponse> timedOut =
            Probe<GenerateContentResponse>(
              model.generateContent(_markedPrompt),
            );
        async.elapse(const Duration(seconds: 10));
        final FirebaseAIException first = timedOut.error as FirebaseAIException;
        expect(first.message, contains('App Check: timedOut.'));
        _expectNoLeak(first, env);
        final StreamRecorder<GenerateContentResponse> skipped =
            StreamRecorder<GenerateContentResponse>(
              model.generateContentStream(_markedPrompt),
            );
        async.flushMicrotasks();
        final FirebaseAIException second =
            skipped.errors.single as FirebaseAIException;
        expect(second.message, contains('App Check: skipped.'));
        _expectNoLeak(second, env);
        expect(env.server.requests, hasLength(2));
        expect(
          env.server.requests.first.header('Authorization'),
          'Firebase AUTH-$_marker',
        );
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test('limited-use mint timed out, with a marked Auth token', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(
          server: _refusing(),
          autoTearDown: false,
        );
        _markedAuth(env);
        env.appCheck = LimitedUseAppCheck(limitedToken: 'LIMITED-$_marker')
          ..holdLimitedCalls();
        final Probe<CountTokensResponse> call = Probe<CountTokensResponse>(
          env
              .googleAI(useLimitedUseAppCheckTokens: true)
              .generativeModel(model: 'ok')
              .countTokens(_markedPrompt),
        );
        async.elapse(const Duration(seconds: 10));
        final FirebaseAIException error = call.error as FirebaseAIException;
        expect(error.message, contains('App Check: timedOut.'));
        _expectNoLeak(error, env);
        env.dispose();
        async.flushMicrotasks();
      });
    });
  });

  group(
    'part 2: markerClient, so the marker cannot appear through TransportException',
    () {
      for (final bool afterHeaders in <bool>[false, true]) {
        final String where = afterHeaders
            ? 'from the body stream'
            : 'from send';
        test('the client fails $where', () async {
          final AiTestEnv env = AiTestEnv();
          final ThrowingClient client = markerClient(
            _marker,
            afterHeaders: afterHeaders,
          );
          expect(
            client.exception.toString(),
            contains(_marker),
            reason: 'the marker is in play',
          );
          final GenerativeModel model = env
              .googleAI(httpClient: client)
              .generativeModel(model: 'ok');
          final Map<String, Future<Object?> Function()> kinds = _callKinds(
            model,
            _markedPrompt,
          );
          for (final MapEntry<String, Future<Object?> Function()> kind
              in kinds.entries) {
            final Object error = await _thrown(kind.value);
            expect(error, isA<FirebaseAIException>(), reason: kind.key);
            final FirebaseAIException exception = error as FirebaseAIException;
            expect(exception.code, 'unavailable', reason: kind.key);
            expect(
              exception.message,
              'A network failure (ClientException).',
              reason: kind.key,
            );
            expect(exception.cause, isNull, reason: kind.key);
            expect(exception.httpStatus, isNull, reason: kind.key);
            expect(exception.serverMessage, isNull, reason: kind.key);
            _expectNoLeak(error, env, reason: kind.key);
          }
          expect(client.sends, kinds.length);
        });
      }

      test(
        'a body that fails after a marked chunk keeps the chunk only in response',
        () async {
          final AiTestEnv env = AiTestEnv(
            server: FakeServer(
              answer: sseBody(
                <Object?>[generateResponseJson(text: 'chunk $_marker')],
                bodyError: http.ClientException(
                  'Connection closed: $_marker',
                  Uri.parse('http://127.0.0.1:1/$_marker?key=$_marker'),
                ),
              ),
            ),
          );
          final Object error = await _thrown(
            () => env
                .googleAI()
                .generativeModel(model: 'ok')
                .generateContentStream(_prompt)
                .toList(),
          );
          final FirebaseAIException exception = error as FirebaseAIException;
          expect(exception.code, 'unavailable');
          expect(exception.response?.text, 'chunk $_marker');
          expect(exception.cause, isNull);
          _expectNoLeak(error, env);
        },
      );
    },
  );

  group('the API key, a prompt, a function argument and server text', () {
    /// An environment whose API key holds the marker.
    AiTestEnv markedEnv(FakeServer server) => AiTestEnv(
      app: newTestApp(apiKey: 'KEY-$_marker'),
      server: server,
    );

    final Map<String, (ScriptedAnswer Function(), String)> unaryPaths =
        <String, (ScriptedAnswer Function(), String)>{
          '400 envelope quoting the prompt': (
            () => ScriptedAnswer.envelope(
              400,
              errorStatus: 'INVALID_ARGUMENT',
              message: 'Bad prompt: prompt $_marker, key KEY-$_marker',
            ),
            'invalid-argument',
          ),
          '403 SERVICE_DISABLED': (
            () => ScriptedAnswer.envelope(
              403,
              errorStatus: 'PERMISSION_DENIED',
              message: 'disabled $_marker',
              details: <Object?>[serviceDisabledDetail()],
            ),
            'api-not-enabled',
          ),
          '429 with RetryInfo and a marked reason': (
            () => ScriptedAnswer.envelope(
              429,
              errorStatus: 'RESOURCE_EXHAUSTED',
              message: 'quota $_marker',
              details: <Object?>[
                retryInfoDetail('7s'),
                errorInfoDetail('REASON_$_marker'),
              ],
              headers: const <String, String>{'retry-after': '9'},
            ),
            'resource-exhausted',
          ),
          'an unknown error.status holding the marker': (
            () => ScriptedAnswer.envelope(
              400,
              errorStatus: 'STATUS_$_marker',
              message: 'm',
            ),
            'invalid-argument',
          ),
          '404 HTML': (
            () => ScriptedAnswer.text(
              '<html>no route for $_marker</html>',
              status: 404,
              headers: htmlHeaders,
            ),
            'not-found',
          ),
          '500 text': (
            () => ScriptedAnswer.text('upstream said $_marker', status: 500),
            'internal',
          ),
          'an error body cut at 64 KiB': (
            () => ScriptedAnswer.text(
              '{"error":{"code":400,"message":"${_marker * 6000}"}}',
              status: 400,
              headers: jsonHeaders,
            ),
            'invalid-argument',
          ),
          'a redirect to a marked URL': (
            () => ScriptedAnswer.text(
              'moved to $_marker',
              status: 302,
              headers: const <String, String>{
                'location': 'https://example.test/$_marker?key=$_marker',
              },
            ),
            'unavailable',
          ),
          'a success body that is not JSON': (
            () =>
                ScriptedAnswer.text('not json $_marker', headers: jsonHeaders),
            'parse-failed',
          ),
          'a success body that is a JSON array': (
            () => ScriptedAnswer.json(<Object?>[_marker]),
            'parse-failed',
          ),
          'a success body nested 129 deep': (
            () => ScriptedAnswer.text(
              '{"m":"$_marker","x":${'[' * 128}${']' * 128}}',
              headers: jsonHeaders,
            ),
            'parse-failed',
          ),
        };

    for (final MapEntry<String, (ScriptedAnswer Function(), String)> path
        in unaryPaths.entries) {
      test('unary: ${path.key}', () async {
        final AiTestEnv env = markedEnv(
          FakeServer(handler: (RecordedRequest _) => path.value.$1()),
        );
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
        );
        for (final Future<Object?> Function() call
            in <Future<Object?> Function()>[
              () => model.generateContent(_markedPrompt),
              () => model.startChat().sendMessage(Content.text('hi $_marker')),
            ]) {
          final Object error = await _thrown(call);
          expect(error, isA<FirebaseAIException>());
          expect((error as FirebaseAIException).code, path.value.$2);
          _expectNoLeak(error, env);
        }
        expect(
          env.server.requests.first.header('x-goog-api-key'),
          'KEY-$_marker',
        );
        expect(env.server.requests.first.body, contains('argument $_marker'));
      });
    }

    test('server text reaches only serverMessage (and reason)', () async {
      final AiTestEnv env = markedEnv(
        FakeServer(
          handler: (RecordedRequest _) =>
              unaryPaths['429 with RetryInfo and a marked reason']!.$1(),
        ),
      );
      final Object error = await _thrown(
        () => env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContent(_markedPrompt),
      );
      final FirebaseAIException exception = error as FirebaseAIException;
      expect(exception.serverMessage, 'quota $_marker');
      expect(exception.reason, 'REASON_$_marker');
      expect(exception.retryAfter, const Duration(seconds: 7));
      _expectNoLeak(error, env);
    });

    test('a countTokens body over its cap', () async {
      final AiTestEnv env = markedEnv(
        FakeServer(
          answer: ScriptedAnswer.text(
            '{"totalTokens":1,"m":"${_marker * 90000}"}',
            headers: jsonHeaders,
          ),
        ),
      );
      final Object error = await _thrown(
        () => env
            .googleAI()
            .generativeModel(model: 'ok')
            .countTokens(_markedPrompt),
      );
      expect((error as FirebaseAIException).code, 'response-too-large');
      _expectNoLeak(error, env);
    });

    test('an Auth provider that fails', () async {
      final AiTestEnv env = markedEnv(_refusing());
      env.installAuth(ThrowingAuth(_markedError()));
      final Object error = await _thrown(
        () => env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContent(_markedPrompt),
      );
      expect((error as FirebaseAIException).code, 'unauthenticated');
      _expectNoLeak(error, env);
    });

    for (final String end in <String>[
      'deadline-exceeded',
      'cancelled',
      'ai-closed',
    ]) {
      test('unary: $end before the headers', () async {
        final AiTestEnv env = markedEnv(
          FakeServer(
            answer: ScriptedAnswer.live(
              holdHeaders: true,
              headers: jsonHeaders,
            ),
          ),
        );
        final FirebaseAI ai = env.googleAI();
        final Completer<void> abort = Completer<void>();
        final Future<Object> failure = _thrown(
          () => ai
              .generativeModel(model: 'ok')
              .generateContent(
                _markedPrompt,
                timeout: end == 'deadline-exceeded'
                    ? const Duration(milliseconds: 100)
                    : null,
                abortTrigger: abort.future,
              ),
        );
        await pumpEventQueue();
        expect(env.server.requests, hasLength(1));
        if (end == 'cancelled') {
          abort.complete();
        } else if (end == 'ai-closed') {
          await ai.close();
        }
        final Object error = await failure;
        expect((error as FirebaseAIException).code, end);
        _expectNoLeak(error, env);
      });
    }

    test(
      'an argument JSON cannot encode is refused without its text',
      () async {
        final AiTestEnv env = markedEnv(_refusing());
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
        );
        final Object error = await _thrown(
          () => model.generateContent(<Content>[
            Content.model(<Part>[
              FunctionCall('lookup', <String, Object?>{'q': _Unencodable()}),
            ]),
          ]),
        );
        expect(error, isA<ArgumentError>());
        expect(error.toString(), isNot(contains('unencodable')));
        _expectNoLeak(error, env);
        expect(env.server.requests, isEmpty);
      },
    );

    test('an API key with CR/LF is refused without the key', () {
      final AiTestEnv env = AiTestEnv(
        app: newTestApp(apiKey: 'KEY-$_marker\r\nX: 1'),
      );
      Object? error;
      try {
        env.googleAI();
      } on Object catch (caught) {
        error = caught;
      }
      expect(error, isA<ArgumentError>());
      _expectNoLeak(error!, env);
    });

    test('a missing API key is named without the other options', () async {
      final AiTestEnv env = AiTestEnv(app: newTestApp(apiKey: ''));
      final Object error = await _thrown(
        () => env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContent(_markedPrompt),
      );
      expect(error, isA<StateError>());
      _expectNoLeak(error, env);
    });
  });

  group('a partial aggregate across every stream failure path', () {
    AiTestEnv markedEnv([FakeServer? server]) => AiTestEnv(
      app: newTestApp(apiKey: 'KEY-$_marker'),
      server: server,
    );

    final String chunk = sseEvent(generateResponseJson(text: 'chunk $_marker'));
    final Map<String, (String, String)> scripted = <String, (String, String)>{
      'an error event quoting the prompt': (
        sseEvent(
          errorEnvelopeJson(
            400,
            status: 'INVALID_ARGUMENT',
            message: 'bad: prompt $_marker',
          ),
        ),
        'invalid-argument',
      ),
      'event data that is not JSON': (
        'data: {"$_marker" oops\n\n',
        'parse-failed',
      ),
      'event data that is a JSON array': (
        sseEvent(<Object?>[_marker]),
        'parse-failed',
      ),
      'event data nested 129 deep': (
        'data: {"m":"$_marker","x":${'[' * 128}${']' * 128}}\n\n',
        'parse-failed',
      ),
      'a body that ends inside an event': (
        'data: {"m":"$_marker"',
        'parse-failed',
      ),
    };

    for (final MapEntry<String, (String, String)> path in scripted.entries) {
      test(path.key, () async {
        final AiTestEnv env = markedEnv(
          FakeServer(answer: ScriptedAnswer.sse('$chunk${path.value.$1}')),
        );
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
        );
        for (final Stream<GenerateContentResponse> Function() stream
            in <Stream<GenerateContentResponse> Function()>[
              () => model.generateContentStream(_markedPrompt),
              () => model.startChat().sendMessageStream(
                Content.text('hi $_marker'),
              ),
            ]) {
          final Object error = await _thrown(() => stream().toList());
          final FirebaseAIException exception = error as FirebaseAIException;
          expect(exception.code, path.value.$2);
          expect(
            exception.response?.text,
            'chunk $_marker',
            reason: 'the partial is kept',
          );
          _expectNoLeak(error, env);
        }
      });
    }

    test('a non-2xx stream answer quoting the prompt', () async {
      final AiTestEnv env = markedEnv(
        FakeServer(
          answer: ScriptedAnswer.envelope(
            400,
            errorStatus: 'INVALID_ARGUMENT',
            message: _marker,
          ),
        ),
      );
      final Object error = await _thrown(
        () => env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContentStream(_markedPrompt)
            .toList(),
      );
      expect((error as FirebaseAIException).serverMessage, _marker);
      _expectNoLeak(error, env);
    });

    test('the idle timeout after a marked chunk', () async {
      final AiTestEnv env = markedEnv();
      final GenerativeModel model = env.googleAI().generativeModel(
        model: 'ok',
        // Real time: long enough that the marked chunk always arrives before the bound fires.
        streamIdleTimeout: const Duration(seconds: 2),
      );
      final FirebaseAIException error = await _failAfterChunk(
        env,
        model,
        (Completer<void> _) async {},
      );
      expect(error.code, 'deadline-exceeded');
      expect(error.response?.text, 'chunk $_marker');
      _expectNoLeak(error, env);
    });

    test('the abortTrigger after a marked chunk', () async {
      final AiTestEnv env = markedEnv();
      final GenerativeModel model = env.googleAI().generativeModel(model: 'ok');
      final FirebaseAIException error = await _failAfterChunk(
        env,
        model,
        (Completer<void> abort) async => abort.complete(),
      );
      expect(error.code, 'cancelled');
      expect(error.response?.text, 'chunk $_marker');
      _expectNoLeak(error, env);
    });

    test('close() after a marked chunk', () async {
      final AiTestEnv env = markedEnv();
      final FirebaseAI ai = env.googleAI();
      final FirebaseAIException error = await _failAfterChunk(
        env,
        ai.generativeModel(model: 'ok'),
        (Completer<void> _) => ai.close(),
      );
      expect(error.code, 'ai-closed');
      expect(error.response?.text, 'chunk $_marker');
      _expectNoLeak(error, env);
    });
  });
}
