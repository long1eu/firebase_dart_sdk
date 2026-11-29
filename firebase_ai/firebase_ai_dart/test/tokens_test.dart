// AI Logic specification v3, §5.7 (tokens and headers), with §6 rows 17a and 17b and the lead's
// rulings of code review 1: AI Logic's use of `TokenSource`. The rule itself is tested in
// `_firebase_transport_dart`; this file tests what reaches the request, the caller and the log.
library;

import 'package:fake_async/fake_async.dart';
import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

const String _noProviderInfo =
    'No App Check provider: requests carry no App Check token; with App Check enforced for AI '
    'Logic they will be refused.';
const String _sentWithout = 'the request was sent without an App Check token.';

final List<Content> _prompt = <Content>[Content.text('Say hi')];

/// Answers every task of the model `ok` with a success.
FakeServer _okServer() => FakeServer(
  handler: routes(<String, ScriptedAnswer Function()>{
    'gemini-ok:generateContent': () => ScriptedAnswer.json(
      generateResponseJson(text: 'hello', finishReason: 'STOP'),
    ),
    'gemini-ok:streamGenerateContent': () => sseBody(<Object?>[
      generateResponseJson(text: 'hello', finishReason: 'STOP'),
    ]),
    'gemini-ok:countTokens': () =>
        ScriptedAnswer.json(<String, Object?>{'totalTokens': 3}),
  }),
);

/// The exception [future] fails with.
Future<FirebaseAIException> _failure(Future<Object?> future) async {
  try {
    await future;
  } on FirebaseAIException catch (error) {
    return error;
  }
  fail('expected a FirebaseAIException');
}

/// Checks a failure of the token step: [code] and [message], no HTTP status, no cause, no server
/// fields.
void _expectTokenFailure(
  FirebaseAIException error, {
  required String code,
  required String message,
}) {
  expect(error.code, code);
  expect(error.message, message);
  expect(error.plugin, 'firebase_ai');
  expect(error.httpStatus, isNull);
  expect(error.cause, isNull);
  expect(error.serverStatus, isNull);
  expect(error.serverMessage, isNull);
}

/// The five call kinds of a model and its chat, each started by the returned function.
Map<String, Future<Object?> Function()> _callKinds(GenerativeModel model) =>
    <String, Future<Object?> Function()>{
      'generateContent': () => model.generateContent(_prompt),
      'generateContentStream': () =>
          model.generateContentStream(_prompt).toList(),
      'countTokens': () => model.countTokens(_prompt),
      'sendMessage': () =>
          model.startChat().sendMessage(Content.text('Say hi')),
      'sendMessageStream': () =>
          model.startChat().sendMessageStream(Content.text('Say hi')).toList(),
    };

/// A 401 or 403 envelope for every task of the model `ok`.
FakeServer _refusingServer(int status) => FakeServer(
  answer: ScriptedAnswer.envelope(
    status,
    errorStatus: status == 401 ? 'UNAUTHENTICATED' : 'PERMISSION_DENIED',
    message: 'refused',
  ),
);

void main() {
  group('Authorization: Firebase', () {
    test(
      'an Auth token is sent as "Firebase <token>" by every call kind',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final FakeAuthProvider auth = FakeAuthProvider();
        env.installAuth(auth);
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'gemini-ok',
        );
        for (final Future<Object?> Function() call in _callKinds(
          model,
        ).values) {
          await call();
        }
        expect(env.server.requests, hasLength(5));
        for (final RecordedRequest request in env.server.requests) {
          expect(request.header('Authorization'), 'Firebase $fakeAuthToken');
        }
        expect(auth.calls, <bool>[false, false, false, false, false]);
      },
    );

    test(
      'no Auth provider: no Authorization header, the call proceeds',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final GenerateContentResponse response = await env
            .googleAI()
            .generativeModel(model: 'gemini-ok')
            .generateContent(_prompt);
        expect(response.text, 'hello');
        expect(env.server.requests.single.header('Authorization'), isNull);
      },
    );

    test(
      'a signed-out provider: no Authorization header, the call proceeds',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final FakeAuthProvider auth = FakeAuthProvider.throwing(
          const FirebaseNoSignedInUserException('signed out'),
        );
        env.installAuth(auth);
        await env
            .googleAI()
            .generativeModel(model: 'gemini-ok')
            .generateContent(_prompt);
        expect(auth.calls, <bool>[false]);
        expect(env.server.requests.single.header('Authorization'), isNull);
      },
    );
  });

  group('Auth failures fail the call before anything is sent', () {
    test('ThrowingAuth → unauthenticated, naming the causeType', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      env.installAuth(ThrowingAuth());
      final GenerativeModel model = env.googleAI().generativeModel(
        model: 'gemini-ok',
      );
      for (final MapEntry<String, Future<Object?> Function()> kind
          in _callKinds(model).entries) {
        final FirebaseAIException error = await _failure(kind.value());
        _expectTokenFailure(
          error,
          code: 'unauthenticated',
          message:
              'The Auth provider failed or gave a token that is not token text '
              '(_FakeProviderError); nothing was sent.',
        );
        expect(
          error.toString(),
          isNot(contains('FAKE-AUTH-ERROR')),
          reason: kind.key,
        );
      }
      expect(env.server.requests, isEmpty);
    });

    test(
      'a token that is not token text → unauthenticated, no causeType',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        env.installAuth(FakeAuthProvider('FAKE AUTH TOKEN'));
        final FirebaseAIException error = await _failure(
          env
              .googleAI()
              .generativeModel(model: 'gemini-ok')
              .generateContent(_prompt),
        );
        _expectTokenFailure(
          error,
          code: 'unauthenticated',
          message:
              'The Auth provider failed or gave a token that is not token text; nothing was sent.',
        );
        expect(env.server.requests, isEmpty);
      },
    );

    test('SilentAuth → unavailable after the 10 s wait, nothing sent', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(
          server: _okServer(),
          autoTearDown: false,
        );
        final SilentAuth auth = SilentAuth();
        env.installAuth(auth);
        final Probe<GenerateContentResponse> call =
            Probe<GenerateContentResponse>(
              env
                  .googleAI()
                  .generativeModel(model: 'gemini-ok')
                  .generateContent(_prompt),
            );
        async.elapse(const Duration(milliseconds: 9999));
        expect(call.isDone, isFalse);
        expect(auth.calls, <bool>[false]);
        async.elapse(const Duration(milliseconds: 1));
        _expectTokenFailure(
          call.error as FirebaseAIException,
          code: 'unavailable',
          message:
              'The Auth provider did not answer within 10 s; nothing was sent.',
        );
        expect(env.server.requests, isEmpty);
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test('SilentAuth on a stream → unavailable, nothing sent', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(
          server: _okServer(),
          autoTearDown: false,
        );
        env.installAuth(SilentAuth());
        final StreamRecorder<GenerateContentResponse> stream =
            StreamRecorder<GenerateContentResponse>(
              env
                  .googleAI()
                  .generativeModel(model: 'gemini-ok')
                  .generateContentStream(_prompt),
            );
        async.elapse(const Duration(seconds: 10));
        expect(stream.events, isEmpty);
        expect(stream.errors, hasLength(1));
        _expectTokenFailure(
          stream.errors.single as FirebaseAIException,
          code: 'unavailable',
          message:
              'The Auth provider did not answer within 10 s; nothing was sent.',
        );
        expect(stream.done, isTrue);
        expect(env.server.requests, isEmpty);
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test('an Auth token of 8193 characters → failed-precondition', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      env.installAuth(FakeAuthProvider('a' * 8193));
      final FirebaseAIException error = await _failure(
        env
            .googleAI()
            .generativeModel(model: 'gemini-ok')
            .generateContent(_prompt),
      );
      _expectTokenFailure(
        error,
        code: 'failed-precondition',
        message:
            'The Auth token is longer than 8192 characters; nothing was sent.',
      );
      expect(env.server.requests, isEmpty);
    });

    test('an Auth token of 8192 characters is sent', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      final String token = 'a' * 8192;
      env.installAuth(FakeAuthProvider(token));
      await env
          .googleAI()
          .generativeModel(model: 'gemini-ok')
          .generateContent(_prompt);
      expect(
        env.server.requests.single.header('Authorization'),
        'Firebase $token',
      );
    });
  });

  group('the call deadline covers the token wait', () {
    test(
      'a timeout shorter than 10 s with a pending Auth provider → deadline-exceeded',
      () {
        fakeAsync((FakeAsync async) {
          final AiTestEnv env = AiTestEnv(
            server: _okServer(),
            autoTearDown: false,
          );
          env.installAuth(SilentAuth());
          final Probe<GenerateContentResponse> call =
              Probe<GenerateContentResponse>(
                env
                    .googleAI()
                    .generativeModel(model: 'gemini-ok')
                    .generateContent(
                      _prompt,
                      timeout: const Duration(seconds: 3),
                    ),
              );
          async.elapse(const Duration(milliseconds: 2500));
          expect(call.isDone, isFalse);
          async.elapse(const Duration(milliseconds: 500));
          _expectTokenFailure(
            call.error as FirebaseAIException,
            code: 'deadline-exceeded',
            message:
                "A deadline passed: the call's timeout or, for a stream, its idle timeout.",
          );
          expect(env.server.requests, isEmpty);
          env.dispose();
          async.flushMicrotasks();
        });
      },
    );

    test(
      'a timeout shorter than 10 s with a pending App Check provider → deadline-exceeded',
      () {
        fakeAsync((FakeAsync async) {
          final AiTestEnv env = AiTestEnv(
            server: _okServer(),
            autoTearDown: false,
          );
          env.appCheck = FakeAppCheckProvider.silent();
          final StreamRecorder<GenerateContentResponse> stream =
              StreamRecorder<GenerateContentResponse>(
                env
                    .googleAI()
                    .generativeModel(model: 'gemini-ok')
                    .generateContentStream(
                      _prompt,
                      timeout: const Duration(seconds: 3),
                    ),
              );
          async.elapse(const Duration(milliseconds: 2500));
          expect(stream.errors, isEmpty);
          async.elapse(const Duration(milliseconds: 500));
          expect(stream.errors, hasLength(1));
          final FirebaseAIException error =
              stream.errors.single as FirebaseAIException;
          expect(error.code, 'deadline-exceeded');
          expect(error.httpStatus, isNull);
          expect(error.cause, isNull);
          expect(env.server.requests, isEmpty);
          env.dispose();
          async.flushMicrotasks();
        });
      },
    );
  });

  group('App Check session tokens', () {
    test('a session token is sent as X-Firebase-AppCheck', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      final SessionOnlyAppCheck appCheck = SessionOnlyAppCheck();
      env.appCheck = appCheck;
      await env
          .googleAI()
          .generativeModel(model: 'gemini-ok')
          .generateContent(_prompt);
      expect(
        env.server.requests.single.header('X-Firebase-AppCheck'),
        fakeAppCheckToken,
      );
      expect(appCheck.calls, <bool>[false]);
      expect(env.log.lines, isEmpty);
    });

    test(
      'a failed session request sends the placeholder, with the warning',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        env.appCheck = FailingAppCheck();
        final GenerateContentResponse response = await env
            .googleAI()
            .generativeModel(model: 'gemini-ok')
            .generateContent(_prompt);
        expect(response.text, 'hello');
        expect(
          env.server.requests.single.header('X-Firebase-AppCheck'),
          AppCheckTokenResult.placeholderToken,
        );
        expect(env.log.at(AILogLevel.warning), <String>[
          'App Check: FailingAppCheck reported String together with a token; that token was sent.',
        ]);
      },
    );

    test(
      'a session provider that throws: no header, the call proceeds',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        env.appCheck = FakeAppCheckProvider.throwing(
          providerError('FAKE-APPCHECK-ERROR'),
        );
        final GenerateContentResponse response = await env
            .googleAI()
            .generativeModel(model: 'gemini-ok')
            .generateContent(_prompt);
        expect(response.text, 'hello');
        expect(
          env.server.requests.single.header('X-Firebase-AppCheck'),
          isNull,
        );
        expect(env.log.at(AILogLevel.warning), <String>[
          'App Check: FakeAppCheckProvider threw _FakeProviderError; $_sentWithout',
        ]);
      },
    );

    test(
      'a session provider that never answers: sent without a header after 10 s',
      () {
        fakeAsync((FakeAsync async) {
          final AiTestEnv env = AiTestEnv(
            server: _okServer(),
            autoTearDown: false,
          );
          env.appCheck = FakeAppCheckProvider.silent();
          final Probe<GenerateContentResponse> call =
              Probe<GenerateContentResponse>(
                env
                    .googleAI()
                    .generativeModel(model: 'gemini-ok')
                    .generateContent(_prompt),
              );
          async.elapse(const Duration(milliseconds: 9999));
          expect(env.server.requests, isEmpty);
          async.elapse(const Duration(milliseconds: 1));
          expect(call.value.text, 'hello');
          expect(
            env.server.requests.single.header('X-Firebase-AppCheck'),
            isNull,
          );
          expect(env.log.at(AILogLevel.warning), <String>[
            'App Check: FakeAppCheckProvider did not answer in 10 s; $_sentWithout',
          ]);
          env.dispose();
          async.flushMicrotasks();
        });
      },
    );
  });

  group('limited-use tokens', () {
    test(
      'one limited-use call per request and per chat send, and getToken never called',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final LimitedUseAppCheck appCheck = LimitedUseAppCheck();
        int minted = 0;
        appCheck.limitedAnswer = () async =>
            AppCheckTokenResult('FAKE-LIMITED-${++minted}');
        env.appCheck = appCheck;
        final GenerativeModel model = env
            .googleAI(useLimitedUseAppCheckTokens: true)
            .generativeModel(model: 'gemini-ok');
        final ChatSession chat = model.startChat();
        await model.generateContent(_prompt);
        await model.generateContentStream(_prompt).toList();
        await model.countTokens(_prompt);
        await chat.sendMessage(Content.text('one'));
        await chat.sendMessage(Content.text('two'));
        await chat.sendMessageStream(Content.text('three')).toList();
        expect(appCheck.limitedCalls, 6);
        expect(appCheck.calls, isEmpty);
        expect(
          <String?>[
            for (final RecordedRequest request in env.server.requests)
              request.header('X-Firebase-AppCheck'),
          ],
          <String>[for (int i = 1; i <= 6; i++) 'FAKE-LIMITED-$i'],
        );
        expect(env.log.lines, isEmpty);
      },
    );

    test(
      'a minting failure that returns an unexpired real token sends that token, with the '
      'sentPlaceholder warning text',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final LimitedUseAppCheck appCheck = LimitedUseAppCheck();
        appCheck.limitedAnswer = () async => const AppCheckTokenResult(
          'FAKE-STILL-VALID-TOKEN',
          error: 'FAKE-APPCHECK-ERROR',
        );
        env.appCheck = appCheck;
        final GenerateContentResponse response = await env
            .googleAI(useLimitedUseAppCheckTokens: true)
            .generativeModel(model: 'gemini-ok')
            .generateContent(_prompt);
        expect(response.text, 'hello');
        expect(
          env.server.requests.single.header('X-Firebase-AppCheck'),
          'FAKE-STILL-VALID-TOKEN',
        );
        expect(env.log.at(AILogLevel.warning), <String>[
          'App Check: LimitedUseAppCheck reported String together with a token; that token was sent.',
        ]);
        expect(appCheck.calls, isEmpty);
      },
    );

    test('limited-use mint failure sends the placeholder', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      final LimitedUseAppCheck appCheck = LimitedUseAppCheck();
      appCheck.limitedAnswer = () async =>
          const AppCheckTokenResult.failure('FAKE-APPCHECK-ERROR');
      env.appCheck = appCheck;
      final GenerativeModel model = env
          .googleAI(useLimitedUseAppCheckTokens: true)
          .generativeModel(model: 'gemini-ok');
      final GenerateContentResponse response = await model.generateContent(
        _prompt,
      );
      await model.generateContentStream(_prompt).toList();
      expect(response.text, 'hello');
      expect(env.server.requests, hasLength(2));
      for (final RecordedRequest request in env.server.requests) {
        expect(
          request.header('X-Firebase-AppCheck'),
          AppCheckTokenResult.placeholderToken,
        );
      }
      expect(env.log.at(AILogLevel.warning), <String>[
        'App Check: LimitedUseAppCheck reported String together with a token; that token was sent.',
      ]);
      expect(appCheck.limitedCalls, 2);
      expect(appCheck.calls, isEmpty);
    });

    test(
      'a limited-use mint that throws: no header, the call proceeds',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final LimitedUseAppCheck appCheck = LimitedUseAppCheck();
        appCheck.limitedAnswer = () => Future<AppCheckTokenResult>.error(
          providerError('FAKE-APPCHECK-ERROR'),
        );
        env.appCheck = appCheck;
        final GenerateContentResponse response = await env
            .googleAI(useLimitedUseAppCheckTokens: true)
            .generativeModel(model: 'gemini-ok')
            .generateContent(_prompt);
        expect(response.text, 'hello');
        expect(
          env.server.requests.single.header('X-Firebase-AppCheck'),
          isNull,
        );
        expect(env.log.at(AILogLevel.warning), <String>[
          'App Check: LimitedUseAppCheck threw _FakeProviderError; $_sentWithout',
        ]);
        expect(appCheck.calls, isEmpty);
      },
    );

    test(
      'a limited-use mint that never answers: sent without a header after 10 s',
      () {
        fakeAsync((FakeAsync async) {
          final AiTestEnv env = AiTestEnv(
            server: _okServer(),
            autoTearDown: false,
          );
          final LimitedUseAppCheck appCheck = LimitedUseAppCheck()
            ..holdLimitedCalls();
          env.appCheck = appCheck;
          final Probe<GenerateContentResponse> call =
              Probe<GenerateContentResponse>(
                env
                    .googleAI(useLimitedUseAppCheckTokens: true)
                    .generativeModel(model: 'gemini-ok')
                    .generateContent(_prompt),
              );
          async.elapse(const Duration(seconds: 10));
          expect(call.value.text, 'hello');
          expect(
            env.server.requests.single.header('X-Firebase-AppCheck'),
            isNull,
          );
          expect(appCheck.limitedCalls, 1);
          expect(appCheck.calls, isEmpty);
          env.dispose();
          async.flushMicrotasks();
        });
      },
    );

    test('provider without limited-use support sends no header', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      final SessionOnlyAppCheck appCheck = SessionOnlyAppCheck();
      env.appCheck = appCheck;
      final GenerativeModel model = env
          .googleAI(useLimitedUseAppCheckTokens: true)
          .generativeModel(model: 'gemini-ok');
      await model.generateContent(_prompt);
      await model.generateContentStream(_prompt).toList();
      await model.startChat().sendMessage(Content.text('Say hi'));
      expect(env.server.requests, hasLength(3));
      for (final RecordedRequest request in env.server.requests) {
        expect(request.header('X-Firebase-AppCheck'), isNull);
        expect(request.headerNames, isNot(contains('x-firebase-appcheck')));
      }
      expect(
        appCheck.calls,
        isEmpty,
        reason: 'the session token is never sent instead',
      );
      expect(env.log.at(AILogLevel.warning), <String>[
        'App Check: SessionOnlyAppCheck cannot mint limited-use tokens; $_sentWithout',
      ]);
    });
  });

  group('logging', () {
    test(
      'the info line without an App Check provider, logged once at the first request',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'gemini-ok',
        );
        expect(
          env.log.lines,
          isEmpty,
          reason: 'nothing is logged at construction',
        );
        await model.generateContent(_prompt);
        await model.generateContentStream(_prompt).toList();
        await model.countTokens(_prompt);
        expect(env.log.at(AILogLevel.info), <String>[_noProviderInfo]);
        expect(env.log.lines, hasLength(1));
      },
    );

    test('no info line when the app has an App Check provider', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      env.appCheck = SessionOnlyAppCheck();
      await env
          .googleAI()
          .generativeModel(model: 'gemini-ok')
          .generateContent(_prompt);
      expect(env.log.lines, isEmpty);
    });

    test(
      'a logger that throws does not change the outcome of the call',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        int lines = 0;
        final GenerativeModel model = env
            .googleAI(
              logger: (AILogLevel level, String message) {
                lines++;
                throw StateError('a broken logger');
              },
            )
            .generativeModel(model: 'gemini-ok');
        expect((await model.generateContent(_prompt)).text, 'hello');
        env.appCheck = FailingAppCheck();
        expect((await model.generateContent(_prompt)).text, 'hello');
        expect(
          lines,
          2,
          reason: 'the info line and the warning both reached the logger',
        );
      },
    );
  });

  group('providers are read at every request', () {
    test(
      'a provider set after construction is used by the next request',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'gemini-ok',
        );
        await model.generateContent(_prompt);
        env
          ..installAuth(FakeAuthProvider())
          ..appCheck = SessionOnlyAppCheck();
        await model.generateContent(_prompt);
        env.appCheck = null;
        await model.generateContent(_prompt);
        final List<RecordedRequest> requests = env.server.requests;
        expect(requests[0].header('Authorization'), isNull);
        expect(requests[0].header('X-Firebase-AppCheck'), isNull);
        expect(requests[1].header('Authorization'), 'Firebase $fakeAuthToken');
        expect(requests[1].header('X-Firebase-AppCheck'), fakeAppCheckToken);
        expect(requests[2].header('Authorization'), 'Firebase $fakeAuthToken');
        expect(requests[2].header('X-Firebase-AppCheck'), isNull);
      },
    );
  });

  group('after a 401', () {
    test(
      'a 401 that carried an Auth token forces the next Auth fetch, with no resend',
      () async {
        final AiTestEnv env = AiTestEnv(server: _refusingServer(401));
        final FakeAuthProvider auth = FakeAuthProvider();
        env.installAuth(auth);
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'gemini-ok',
        );
        final FirebaseAIException error = await _failure(
          model.generateContent(_prompt),
        );
        expect(error.code, 'unauthenticated');
        expect(error.httpStatus, 401);
        expect(
          env.server.requests,
          hasLength(1),
          reason: 'the call is not sent again',
        );
        expect(auth.calls, <bool>[false]);
        await _failure(model.generateContent(_prompt));
        expect(auth.calls, <bool>[false, true]);
        expect(env.server.requests, hasLength(2));
      },
    );

    test(
      'a stream answered 401 with an Auth token forces the next Auth fetch',
      () async {
        final AiTestEnv env = AiTestEnv(server: _refusingServer(401));
        final FakeAuthProvider auth = FakeAuthProvider();
        env.installAuth(auth);
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'gemini-ok',
        );
        final FirebaseAIException error = await _failure(
          model.generateContentStream(_prompt).toList(),
        );
        expect(error.httpStatus, 401);
        await _failure(model.countTokens(_prompt));
        expect(auth.calls, <bool>[false, true]);
        expect(env.server.requests, hasLength(2));
      },
    );

    test('a 401 that carried no Auth token forces nothing', () async {
      final AiTestEnv env = AiTestEnv(server: _refusingServer(401));
      final FakeAuthProvider auth = FakeAuthProvider.throwing(
        const FirebaseNoSignedInUserException('signed out'),
      );
      env.installAuth(auth);
      final GenerativeModel model = env.googleAI().generativeModel(
        model: 'gemini-ok',
      );
      await _failure(model.generateContent(_prompt));
      expect(env.server.requests.single.header('Authorization'), isNull);
      auth.answer = (bool _) async => GetTokenResult(fakeAuthToken);
      await _failure(model.generateContent(_prompt));
      expect(auth.calls, <bool>[false, false]);
      expect(
        env.server.requests.last.header('Authorization'),
        'Firebase $fakeAuthToken',
      );
    });

    test('App Check is never invalidated after a 401', () async {
      final AiTestEnv env = AiTestEnv(server: _refusingServer(401));
      final FakeAuthProvider auth = FakeAuthProvider();
      final SessionOnlyAppCheck appCheck = SessionOnlyAppCheck();
      env
        ..installAuth(auth)
        ..appCheck = appCheck;
      final GenerativeModel model = env.googleAI().generativeModel(
        model: 'gemini-ok',
      );
      await _failure(model.generateContent(_prompt));
      await _failure(model.generateContent(_prompt));
      await _failure(model.generateContent(_prompt));
      expect(appCheck.calls, <bool>[false, false, false]);
      expect(auth.calls.first, isFalse);
      expect(auth.calls[1], isTrue);
    });

    test('a 403 with an Auth token forces nothing', () async {
      final AiTestEnv env = AiTestEnv(server: _refusingServer(403));
      final FakeAuthProvider auth = FakeAuthProvider();
      final SessionOnlyAppCheck appCheck = SessionOnlyAppCheck();
      env
        ..installAuth(auth)
        ..appCheck = appCheck;
      final GenerativeModel model = env.googleAI().generativeModel(
        model: 'gemini-ok',
      );
      final FirebaseAIException error = await _failure(
        model.generateContent(_prompt),
      );
      expect(error.httpStatus, 403);
      await _failure(model.generateContent(_prompt));
      expect(auth.calls, <bool>[false, false]);
      expect(appCheck.calls, <bool>[false, false]);
    });

    test('a 3xx with an Auth token forces nothing', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.text(
            '',
            status: 302,
            headers: const <String, String>{
              'location': 'https://example.test/',
            },
          ),
        ),
      );
      final FakeAuthProvider auth = FakeAuthProvider();
      env.installAuth(auth);
      final GenerativeModel model = env.googleAI().generativeModel(
        model: 'gemini-ok',
      );
      final FirebaseAIException error = await _failure(
        model.generateContent(_prompt),
      );
      expect(error.code, 'unavailable');
      await _failure(model.generateContent(_prompt));
      expect(auth.calls, <bool>[false, false]);
    });

    test('an SSE error event with code 401 forces nothing', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: sseBody(<Object?>[
            errorEnvelopeJson(
              401,
              status: 'UNAUTHENTICATED',
              message: 'refused',
            ),
          ]),
        ),
      );
      final FakeAuthProvider auth = FakeAuthProvider();
      env.installAuth(auth);
      final GenerativeModel model = env.googleAI().generativeModel(
        model: 'gemini-ok',
      );
      final FirebaseAIException error = await _failure(
        model.generateContentStream(_prompt).toList(),
      );
      expect(error.code, 'unauthenticated');
      expect(error.httpStatus, 401);
      await _failure(model.generateContentStream(_prompt).toList());
      expect(auth.calls, <bool>[false, false]);
    });
  });

  group('the App Check outcome named in a 401 or 403 message', () {
    final Map<String, (AppCheckTokenProvider?, bool)> outcomes =
        <String, (AppCheckTokenProvider?, bool)>{
          'none': (null, false),
          'sent': (SessionOnlyAppCheck(), false),
          'sentPlaceholder': (FailingAppCheck(), false),
          'empty': (SessionOnlyAppCheck(''), false),
          'providerFailed': (
            FakeAppCheckProvider.throwing(providerError('FAKE-ERROR')),
            false,
          ),
          'unsupported': (SessionOnlyAppCheck(), true),
        };
    for (final int status in <int>[401, 403]) {
      final String wire = status == 401
          ? 'UNAUTHENTICATED'
          : 'PERMISSION_DENIED';
      for (final MapEntry<String, (AppCheckTokenProvider?, bool)> outcome
          in outcomes.entries) {
        test('$status, App Check ${outcome.key}', () async {
          final AiTestEnv env = AiTestEnv(server: _refusingServer(status));
          env.appCheck = outcome.value.$1;
          final FirebaseAIException error = await _failure(
            env
                .googleAI(useLimitedUseAppCheckTokens: outcome.value.$2)
                .generativeModel(model: 'gemini-ok')
                .generateContent(_prompt),
          );
          expect(error.httpStatus, status);
          expect(
            error.message,
            'The server answered $status $wire. App Check: ${outcome.key}.',
          );
          expect(error.serverMessage, 'refused');
        });
      }
    }

    test('a stream answered 403 names the outcome', () async {
      final AiTestEnv env = AiTestEnv(server: _refusingServer(403));
      final FirebaseAIException error = await _failure(
        env
            .googleAI()
            .generativeModel(model: 'gemini-ok')
            .generateContentStream(_prompt)
            .toList(),
      );
      expect(
        error.message,
        'The server answered 403 PERMISSION_DENIED. App Check: none.',
      );
    });

    test('other statuses do not name App Check', () async {
      for (final (int status, String wire) in <(int, String)>[
        (400, 'INVALID_ARGUMENT'),
        (404, 'NOT_FOUND'),
        (429, 'RESOURCE_EXHAUSTED'),
        (500, 'INTERNAL'),
      ]) {
        final AiTestEnv env = AiTestEnv(
          server: FakeServer(
            answer: ScriptedAnswer.envelope(status, errorStatus: wire),
          ),
        );
        env.appCheck = SessionOnlyAppCheck();
        final FirebaseAIException error = await _failure(
          env
              .googleAI()
              .generativeModel(model: 'gemini-ok')
              .generateContent(_prompt),
        );
        expect(error.message, 'The server answered $status $wire.');
      }
    });
  });

  group(
    'rulings: nothing is asked of a provider for a call that cannot be sent',
    () {
      test('the API key is checked before the token step', () async {
        final AiTestEnv env = AiTestEnv(
          app: newTestApp(apiKey: ''),
          server: _okServer(),
        );
        final FakeAuthProvider auth = FakeAuthProvider();
        final LimitedUseAppCheck appCheck = LimitedUseAppCheck();
        env
          ..installAuth(auth)
          ..appCheck = appCheck;
        final GenerativeModel model = env
            .googleAI(useLimitedUseAppCheckTokens: true)
            .generativeModel(model: 'gemini-ok');
        for (final MapEntry<String, Future<Object?> Function()> kind
            in _callKinds(model).entries) {
          await expectLater(
            kind.value(),
            throwsA(
              isA<StateError>().having(
                (StateError e) => e.message,
                'message',
                contains('FirebaseOptions.apiKey'),
              ),
            ),
            reason: kind.key,
          );
        }
        expect(auth.calls, isEmpty);
        expect(
          appCheck.limitedCalls,
          0,
          reason: 'no limited-use token is minted',
        );
        expect(appCheck.calls, isEmpty);
        expect(env.server.requests, isEmpty);
      });

      for (final bool withError in <bool>[false, true]) {
        final String how = withError ? 'with an error' : 'with a value';
        test(
          'an abortTrigger already completed $how asks no provider',
          () async {
            final AiTestEnv env = AiTestEnv(server: _okServer());
            final FakeAuthProvider auth = FakeAuthProvider();
            final LimitedUseAppCheck appCheck = LimitedUseAppCheck();
            env
              ..installAuth(auth)
              ..appCheck = appCheck;
            final GenerativeModel model = env
                .googleAI(useLimitedUseAppCheckTokens: true)
                .generativeModel(model: 'gemini-ok');
            Future<void> trigger() {
              final Future<void> done = withError
                  ? Future<void>.error(StateError('FAKE-TRIGGER-ERROR'))
                  : Future<void>.value();
              done.ignore();
              return done;
            }

            final Map<String, Future<Object?> Function()> kinds =
                <String, Future<Object?> Function()>{
                  'generateContent': () =>
                      model.generateContent(_prompt, abortTrigger: trigger()),
                  'generateContentStream': () => model
                      .generateContentStream(_prompt, abortTrigger: trigger())
                      .toList(),
                  'countTokens': () =>
                      model.countTokens(_prompt, abortTrigger: trigger()),
                  'sendMessage': () => model.startChat().sendMessage(
                    Content.text('hi'),
                    abortTrigger: trigger(),
                  ),
                  'sendMessageStream': () => model
                      .startChat()
                      .sendMessageStream(
                        Content.text('hi'),
                        abortTrigger: trigger(),
                      )
                      .toList(),
                };
            for (final MapEntry<String, Future<Object?> Function()> kind
                in kinds.entries) {
              final FirebaseAIException error = await _failure(kind.value());
              expect(error.code, 'cancelled', reason: kind.key);
              expect(error.httpStatus, isNull, reason: kind.key);
            }
            expect(auth.calls, isEmpty);
            expect(appCheck.limitedCalls, 0);
            expect(env.server.requests, isEmpty);
          },
        );
      }
    },
  );
}
