// App Check specification v3, 5.4.2 to 5.4.4 and 5.9: what the debug exchange makes of each
// answer of the server, seen through the public API.
import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

const String _parsePrefix = 'The App Check server answered with ';

/// The exception [call] throws; fails the test when it completes or throws anything else.
Future<FirebaseAppCheckException> _failureOf(Future<Object?> call) async {
  try {
    await call;
  } on FirebaseAppCheckException catch (error) {
    return error;
  }
  fail('expected a FirebaseAppCheckException');
}

/// A debug rig without a store whose client answers with [steps]; torn down after the test.
AppCheckRig _rig(List<ScriptStep> steps) {
  final AppCheckRig rig = AppCheckRig.debug(script: steps, useStore: false);
  addTearDown(rig.tearDown);
  return rig;
}

String _tokenBody(String token, {String ttl = '3600s'}) =>
    jsonEncode(<String, String>{'token': token, 'ttl': ttl});

/// A JSON body of exactly [size] bytes: a valid token answer padded with spaces.
List<int> _paddedTokenBody(int size) {
  final String json = _tokenBody(fakeAppCheckToken);
  return utf8.encode(json.padRight(size));
}

/// An `http.Client` that never answers by itself and ignores the abort trigger: the test
/// completes each request's answer when it likes.
final class _DeafClient extends http.BaseClient {
  final List<http.BaseRequest> requests = <http.BaseRequest>[];
  final List<Completer<http.StreamedResponse>> answers =
      <Completer<http.StreamedResponse>>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request);
    final Completer<http.StreamedResponse> answer =
        Completer<http.StreamedResponse>();
    answers.add(answer);
    return answer.future;
  }

  void answer(int index, String token) {
    answers[index].complete(
      ScriptedClient.responseFor(requests[index], 200, body: _tokenBody(token)),
    );
  }
}

void main() {
  group('a 200', () {
    test('gives the token and its expiry', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.token(fakeAppCheckToken, ttl: '3600s'),
      ]);

      final AppCheckToken token = await rig.appCheck.getToken();

      expect(token.token, fakeAppCheckToken);
      expect(token.expireTime, fakeWallStart.add(const Duration(hours: 1)));
      expect(token.expireTime.isUtc, isTrue);
      expect(rig.client.requests, hasLength(1));
    });

    test('gives a limited-use token and its expiry', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.token('fake-limited-use-token', ttl: '300s'),
      ]);

      final AppCheckToken token = await rig.appCheck.getLimitedUseToken();

      expect(token.token, 'fake-limited-use-token');
      expect(token.expireTime, fakeWallStart.add(const Duration(minutes: 5)));
    });

    test('expiry from send time', () async {
      final PendingStep pending = PendingStep();
      final AppCheckRig rig = _rig(<ScriptStep>[pending]);

      final Future<AppCheckToken> call = rig.appCheck.getToken();
      await pumpEventQueue();
      expect(pending.request, isNotNull, reason: 'the request was sent');
      // The request takes 5 s on both clocks.
      rig.clocks.advance(const Duration(seconds: 5));
      pending.completer.complete(
        ScriptedClient.responseFor(
          pending.request!,
          200,
          body: _tokenBody(fakeAppCheckToken),
        ),
      );
      final AppCheckToken token = await call;

      // Counted from before the send, not from the answer (which would give 01:00:05).
      expect(token.expireTime, fakeWallStart.add(const Duration(hours: 1)));
    });

    test('a ttl over 7 days is cut to 7 days', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.token(fakeAppCheckToken, ttl: '999999s'),
      ]);

      final AppCheckToken token = await rig.appCheck.getToken();

      expect(token.expireTime, fakeWallStart.add(const Duration(days: 7)));
    });

    test('unknown fields are ignored', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.respond(
          200,
          body: jsonEncode(<String, Object>{
            'token': fakeAppCheckToken,
            'ttl': '3600s',
            'extra': <String, int>{'nested': 1},
          }),
        ),
      ]);

      final AppCheckToken token = await rig.appCheck.getToken();

      expect(token.token, fakeAppCheckToken);
    });
  });

  group('status', () {
    test('a 201 with a valid body is fetch-status-error', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.respond(201, body: _tokenBody(fakeAppCheckToken)),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error.code, 'fetch-status-error');
      expect(error.message, 'The App Check server refused the token request.');
      expect(error.httpStatus, 201);
      expect(error.plugin, 'firebase_app_check');
    });

    for (final int status in <int>[204, 400, 403, 404, 429, 500, 503]) {
      test('a $status is fetch-status-error with httpStatus $status', () async {
        final AppCheckRig rig = _rig(<ScriptStep>[ScriptStep.respond(status)]);

        final FirebaseAppCheckException error = await _failureOf(
          rig.appCheck.getToken(),
        );

        expect(error.code, 'fetch-status-error');
        expect(error.httpStatus, status);
        expect('$error', contains('(HTTP $status)'));
      });
    }
  });

  group('each fetch-parse-error text of 5.9', () {
    final Map<String, ScriptStep Function()> cases =
        <String, ScriptStep Function()>{
          'a body that is not JSON': () =>
              ScriptStep.respond(200, body: 'this is not json'),
          'a body that is not UTF-8': () =>
              ScriptStep.bytes(200, <int>[0x7b, 0xff, 0xfe, 0x7d]),
          'an empty body': () => ScriptStep.respond(200),
          'no token (a body without one)': () =>
              ScriptStep.respond(200, body: '{"ttl":"3600s"}'),
          'no token (a list)': () => ScriptStep.respond(200, body: '[]'),
          'no token (a number)': () =>
              ScriptStep.respond(200, body: '{"token":5,"ttl":"3600s"}'),
          'no token (null)': () =>
              ScriptStep.respond(200, body: '{"token":null,"ttl":"3600s"}'),
          'an invalid token (empty)': () =>
              ScriptStep.respond(200, body: _tokenBody('')),
          'an invalid token (a space)': () =>
              ScriptStep.respond(200, body: _tokenBody('fake app-check')),
          'an invalid token (a non-ASCII character)': () =>
              ScriptStep.respond(200, body: _tokenBody('fake-tök')),
          'an invalid token (8193 characters)': () =>
              ScriptStep.respond(200, body: _tokenBody('t' * 8193)),
          'an invalid token (the debug token)': () =>
              ScriptStep.respond(200, body: _tokenBody(fakeDebugToken)),
          'an invalid token (the debug token in upper case)': () =>
              ScriptStep.respond(
                200,
                body: _tokenBody(fakeDebugToken.toUpperCase()),
              ),
          'an invalid token (the debug token inside a longer one)': () =>
              ScriptStep.respond(
                200,
                body: _tokenBody('eyJ.${fakeDebugToken.toUpperCase()}.sig'),
              ),
          'an invalid ttl (missing)': () =>
              ScriptStep.respond(200, body: '{"token":"$fakeAppCheckToken"}'),
          'an invalid ttl (no unit)': () =>
              ScriptStep.token(fakeAppCheckToken, ttl: '3600'),
          'an invalid ttl (under 60 s)': () =>
              ScriptStep.token(fakeAppCheckToken, ttl: '59.999s'),
          'an invalid ttl (a number)': () => ScriptStep.respond(
            200,
            body: '{"token":"$fakeAppCheckToken","ttl":3600}',
          ),
        };
    final Map<String, String> expected = <String, String>{
      'a body that is not JSON': 'a body that is not JSON',
      'a body that is not UTF-8': 'a body that is not JSON',
      'an empty body': 'a body that is not JSON',
      'no token (a body without one)': 'no token',
      'no token (a list)': 'no token',
      'no token (a number)': 'no token',
      'no token (null)': 'no token',
      'an invalid token (empty)': 'an invalid token',
      'an invalid token (a space)': 'an invalid token',
      'an invalid token (a non-ASCII character)': 'an invalid token',
      'an invalid token (8193 characters)': 'an invalid token',
      'an invalid token (the debug token)': 'an invalid token',
      'an invalid token (the debug token in upper case)': 'an invalid token',
      'an invalid token (the debug token inside a longer one)':
          'an invalid token',
      'an invalid ttl (missing)': 'an invalid ttl',
      'an invalid ttl (no unit)': 'an invalid ttl',
      'an invalid ttl (under 60 s)': 'an invalid ttl',
      'an invalid ttl (a number)': 'an invalid ttl',
    };
    cases.forEach((String name, ScriptStep Function() step) {
      test('$name → "${expected[name]}"', () async {
        final AppCheckRig rig = _rig(<ScriptStep>[step()]);

        final FirebaseAppCheckException error = await _failureOf(
          rig.appCheck.getToken(),
        );

        expect(error.code, 'fetch-parse-error');
        expect(error.message, '$_parsePrefix${expected[name]}.');
        expect(error.httpStatus, isNull);
        expect(error.serverStatus, isNull);
        expect(error.serverMessage, isNull);
        expect(error.cause, isNull);
      });
    });

    test('a token that equals the debug token is not cached', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.respond(200, body: _tokenBody(fakeDebugToken)),
      ]);

      await _failureOf(rig.appCheck.getToken());
      final AppCheckTokenResult result = await rig.appCheck.tokenProvider
          .getToken(forceRefresh: false);

      expect(result.token, isNot(contains(fakeDebugToken)));
      expect(result.token, AppCheckTokenResult.placeholderToken);
    });
  });

  group('size', () {
    test('a 17 KiB 200 is fetch-parse-error', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.bytes(200, _paddedTokenBody(17 * 1024)),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error.code, 'fetch-parse-error');
      expect(error.message, '${_parsePrefix}an oversized body.');
    });

    test('a 17 KiB 201 is fetch-parse-error', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.bytes(201, _paddedTokenBody(17 * 1024)),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error.code, 'fetch-parse-error');
      expect(error.message, '${_parsePrefix}an oversized body.');
      expect(error.httpStatus, isNull);
    });
  });

  group('the error body', () {
    test('gives serverStatus and serverMessage', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.respond(
          403,
          body: jsonEncode(<String, Object>{
            'error': <String, Object>{
              'code': 403,
              'message': 'App attestation failed.',
              'status': 'PERMISSION_DENIED',
            },
          }),
        ),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error.code, 'fetch-status-error');
      expect(error.httpStatus, 403);
      expect(error.serverStatus, 'PERMISSION_DENIED');
      expect(error.serverMessage, 'App attestation failed.');
      expect(error.message, 'The App Check server refused the token request.');
      expect('$error', isNot(contains('App attestation failed')));
    });

    final Map<String, String> otherShapes = <String, String>{
      'not JSON': 'Forbidden',
      'empty': '',
      'a list': '[{"error":{"status":"PERMISSION_DENIED"}}]',
      'error is a string': '{"error":"PERMISSION_DENIED"}',
      'error is a list': '{"error":["PERMISSION_DENIED"]}',
      'no error field': '{"status":"PERMISSION_DENIED","message":"no"}',
      'fields of other types': '{"error":{"status":7,"message":["a"]}}',
    };
    otherShapes.forEach((String name, String body) {
      test('a body of another shape ($name) gives nulls', () async {
        final AppCheckRig rig = _rig(<ScriptStep>[
          ScriptStep.respond(403, body: body),
        ]);

        final FirebaseAppCheckException error = await _failureOf(
          rig.appCheck.getToken(),
        );

        expect(error.code, 'fetch-status-error');
        expect(error.httpStatus, 403);
        expect(error.serverStatus, isNull);
        expect(error.serverMessage, isNull);
      });
    });

    final Map<String, String?> statuses = <String, String?>{
      'PERMISSION_DENIED': 'PERMISSION_DENIED',
      'A': 'A',
      'A' * 64: 'A' * 64,
      'A' * 65: null,
      'permission_denied': null,
      'PERMISSION-DENIED': null,
      'PERMISSION DENIED': null,
      'PERMISSION_DENIED\n': null,
      'DENIED1': null,
      '': null,
    };
    statuses.forEach((String status, String? kept) {
      final String shown = status.length > 20
          ? '${status.length} letters'
          : jsonEncode(status);
      test('serverStatus $shown → ${kept == null ? 'null' : 'kept'}', () async {
        final AppCheckRig rig = _rig(<ScriptStep>[
          ScriptStep.respond(
            403,
            body: jsonEncode(<String, Object>{
              'error': <String, Object>{'status': status, 'message': 'm'},
            }),
          ),
        ]);

        final FirebaseAppCheckException error = await _failureOf(
          rig.appCheck.getToken(),
        );

        expect(error.serverStatus, kept);
        expect(error.serverMessage, 'm');
      });
    });

    test('the echoed debug token is redacted, ignoring case', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.respond(
          400,
          body: jsonEncode(<String, Object>{
            'error': <String, Object>{
              'message':
                  'Debug token $fakeDebugToken is unknown '
                  '(${fakeDebugToken.toUpperCase()}).',
              'status': 'INVALID_ARGUMENT',
            },
          }),
        ),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(
        error.serverMessage,
        'Debug token <redacted> is unknown (<redacted>).',
      );
    });

    test('control characters are removed from serverMessage', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.respond(
          400,
          body: jsonEncode(<String, Object>{
            'error': <String, Object>{
              'message': 'line one\nline\ttwo\u0000\u001b[31m\u007f\u0085!',
            },
          }),
        ),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error.serverMessage, 'line onelinetwo[31m!');
    });

    test('serverMessage is cut to 1 KiB after the redaction', () async {
      // Cut first, the message would end with the first characters of the debug token.
      final String message = '${'a' * 1020}$fakeDebugToken';
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.respond(
          400,
          body: jsonEncode(<String, Object>{
            'error': <String, Object>{'message': message},
          }),
        ),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error.serverMessage, '${'a' * 1020}<red');
    });
  });

  test('deadline', () {
    fakeAsync((FakeAsync async) {
      final FakeClocks clocks = FakeClocks.following(async);
      final RecordingLogger logger = RecordingLogger();
      final _DeafClient client = _DeafClient();
      final FirebaseApp app = FirebaseApp.withOptions(
        fakeOptions(),
        name: uniqueAppName(),
      );
      final FirebaseAppCheck appCheck = FirebaseAppCheck(
        app,
        provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
        httpClient: client,
        logger: logger.log,
        clock: clocks.wallNow,
        elapsed: clocks.elapsedNow,
        random: fixedRandom(0.5),
      );
      final List<AppCheckToken> announced = <AppCheckToken>[];
      appCheck.onTokenChanged.listen(announced.add);

      Object? outcome;
      appCheck.getToken().then<void>(
        (AppCheckToken token) => outcome = token,
        onError: (Object error) => outcome = error,
      );
      async.elapse(const Duration(milliseconds: 6999));
      expect(outcome, isNull, reason: 'still inside the 7 s');
      expect(client.requests, hasLength(1));

      async.elapse(const Duration(milliseconds: 1));
      expect(outcome, isA<FirebaseAppCheckException>());
      final FirebaseAppCheckException error =
          outcome! as FirebaseAppCheckException;
      expect(error.code, 'fetch-timeout');
      expect(error.message, 'The App Check token request timed out.');
      expect(error.cause, isNull);
      // The first unreachable failure with random 0.5 opens a window of 1 s.
      expect(error.retryAfter, fakeWallStart.add(const Duration(seconds: 8)));
      expect(
        logger.at(AppCheckLogLevel.warning),
        contains(
          'App Check token request failed for app ${app.name}: fetch-timeout; '
          'next attempt in 1 s.',
        ),
      );

      // The late answer changes nothing.
      final int linesBefore = logger.lines.length;
      client.answer(0, 'fake-late-token');
      async.flushMicrotasks();
      expect(announced, isEmpty);
      expect(logger.lines, hasLength(linesBefore));

      Object? throttledOutcome;
      appCheck.getToken().then<void>(
        (AppCheckToken token) => throttledOutcome = token,
        onError: (Object error) => throttledOutcome = error,
      );
      async.flushMicrotasks();
      expect(
        (throttledOutcome! as FirebaseAppCheckException).code,
        'throttled',
        reason: 'the late answer did not reset the gate',
      );

      // Past the end of the 1 s window.
      async.elapse(const Duration(seconds: 2));
      AppCheckToken? next;
      appCheck.getToken().then<void>((AppCheckToken token) => next = token);
      async.flushMicrotasks();
      expect(
        client.requests,
        hasLength(2),
        reason: 'the late token was not kept',
      );
      client.answer(1, 'fake-app-check-token-2');
      async.flushMicrotasks();
      expect(next?.token, 'fake-app-check-token-2');

      unawaited(appCheck.close());
      unawaited(app.delete());
      async.flushMicrotasks();
    });
  });

  group('transport failures', () {
    test(
      'a client that throws gives fetch-network-error with a null cause',
      () async {
        final AppCheckRig rig = _rig(<ScriptStep>[
          ScriptStep.fail(
            http.ClientException(
              'Connection refused',
              Uri.parse('https://firebaseappcheck.googleapis.com/'),
            ),
          ),
        ]);

        final FirebaseAppCheckException error = await _failureOf(
          rig.appCheck.getToken(),
        );

        expect(error.code, 'fetch-network-error');
        expect(
          error.message,
          'The App Check token request could not reach the server.',
        );
        expect(error.cause, isNull);
        expect(error.httpStatus, isNull);
      },
    );

    test('a client that throws something other than a ClientException gives '
        'fetch-network-error with a null cause', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.fail(const FormatException('odd failure')),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getLimitedUseToken(),
      );

      expect(error.code, 'fetch-network-error');
      expect(error.cause, isNull);
    });

    test(
      'a response with a URL on another origin gives fetch-network-error',
      () async {
        final AppCheckRig rig = _rig(<ScriptStep>[
          ScriptStep.respond(
            200,
            body: _tokenBody(fakeAppCheckToken),
            url: Uri.parse(
              'https://evil.example.test/v1/projects/$fakeProjectId/apps/'
              '$fakeAppId:exchangeDebugToken',
            ),
          ),
        ]);
        final List<AppCheckToken> announced = <AppCheckToken>[];
        rig.appCheck.onTokenChanged.listen(announced.add);

        final FirebaseAppCheckException error = await _failureOf(
          rig.appCheck.getToken(),
        );
        await pumpEventQueue();

        expect(error.code, 'fetch-network-error');
        expect(error.cause, isNull);
        expect(rig.client.requests, hasLength(1));
        expect(
          announced,
          isEmpty,
          reason: 'the token of that response is dropped',
        );
      },
    );

    test(
      'a response on the same origin with another path is accepted',
      () async {
        final AppCheckRig rig = _rig(<ScriptStep>[
          ScriptStep.respond(
            200,
            body: _tokenBody(fakeAppCheckToken),
            url: Uri.parse('https://firebaseappcheck.googleapis.com/other'),
          ),
        ]);

        final AppCheckToken token = await rig.appCheck.getToken();

        expect(token.token, fakeAppCheckToken);
      },
    );
  });

  test(
    'firebaseAppCheckExceptionCodes is exactly the codes of 5.9, in order',
    () {
      expect(firebaseAppCheckExceptionCodes, <String>[
        'fetch-network-error',
        'fetch-timeout',
        'fetch-status-error',
        'fetch-parse-error',
        'throttled',
        'provider-error',
        'provider-timeout',
        'app-check-closed',
      ]);
    },
  );

  group('a body that stalls after the headers', () {
    for (final int status in <int>[200, 403]) {
      test('fails at 7 s from the send with fetch-timeout (status $status)', () {
        fakeAsync((FakeAsync async) {
          final PendingStep pending = PendingStep();
          final AppCheckRig rig = AppCheckRig.debug(
            script: <ScriptStep>[pending],
            fakeTime: async,
            useStore: false,
          );
          final StreamController<List<int>> body =
              StreamController<List<int>>();

          Object? outcome;
          rig.appCheck.getToken().then<void>(
            (AppCheckToken token) => outcome = token,
            onError: (Object error) => outcome = error,
          );
          async.flushMicrotasks();
          expect(pending.request, isNotNull, reason: 'the request was sent');

          // The headers arrive at 5 s, with the first bytes of the body; then nothing.
          async.elapse(const Duration(seconds: 5));
          pending.completer.complete(
            ScriptedResponse(
              body.stream,
              status,
              url: pending.request!.url,
              request: pending.request,
            ),
          );
          body.add(utf8.encode('{"token":"fake-'));
          async.flushMicrotasks();
          expect(body.hasListener, isTrue, reason: 'the body is being read');

          async.elapse(const Duration(milliseconds: 1999));
          expect(outcome, isNull, reason: 'still inside the 7 s');

          async.elapse(const Duration(milliseconds: 1));
          expect(outcome, isA<FirebaseAppCheckException>());
          final FirebaseAppCheckException error =
              outcome! as FirebaseAppCheckException;
          expect(error.code, 'fetch-timeout');
          expect(error.message, 'The App Check token request timed out.');
          expect(error.httpStatus, isNull);
          expect(
            rig.client.aborted.single,
            isTrue,
            reason: 'the request was aborted',
          );
          expect(
            body.hasListener,
            isFalse,
            reason: 'the body is no longer read',
          );

          rig.tearDownInFake(async);
        });
      });
    }
  });
}
