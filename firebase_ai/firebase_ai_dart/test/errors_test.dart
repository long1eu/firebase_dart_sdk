// Errors (spec §5.8): the code, the fields and the message of every failure of a call.
@TestOn('vm')
library;

import 'dart:convert';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support/fakes.dart';

final List<Content> _prompt = <Content>[Content.text('Say hi')];

/// The exception of one `generateContent` call answered with [answer].
Future<FirebaseAIException> _failure(
  ScriptedAnswer answer, {
  String? location,
  AiTestEnv? env,
}) async {
  final AiTestEnv environment = env ?? AiTestEnv();
  environment.server.enqueue(answer);
  final FirebaseAI ai = location == null
      ? environment.googleAI()
      : environment.agentPlatform(location: location);
  try {
    await ai.generativeModel(model: 'ok').generateContent(_prompt);
  } on FirebaseAIException catch (error) {
    return error;
  }
  fail('the call succeeded');
}

/// A text of [length] ASCII letters.
String _long(int length) => 'm' * length;

void main() {
  group('each status class with a JSON, a non-JSON and a cut body', () {
    const List<(int, String, String)> table = <(int, String, String)>[
      (400, 'INVALID_ARGUMENT', 'invalid-argument'),
      (401, 'UNAUTHENTICATED', 'unauthenticated'),
      (403, 'PERMISSION_DENIED', 'permission-denied'),
      (404, 'NOT_FOUND', 'not-found'),
      (409, 'ABORTED', 'aborted'),
      (416, 'OUT_OF_RANGE', 'out-of-range'),
      (429, 'RESOURCE_EXHAUSTED', 'resource-exhausted'),
      (499, 'CANCELLED', 'cancelled'),
      (500, 'INTERNAL', 'internal'),
      (501, 'UNIMPLEMENTED', 'unimplemented'),
      (503, 'UNAVAILABLE', 'unavailable'),
      (504, 'DEADLINE_EXCEEDED', 'deadline-exceeded'),
    ];

    for (final (int status, String wire, String code) in table) {
      test('$status with a JSON envelope', () async {
        final FirebaseAIException error = await _failure(
          ScriptedAnswer.envelope(
            status,
            errorStatus: wire,
            message: 'server says $status',
          ),
        );
        expect(error.code, code);
        expect(error.httpStatus, status);
        expect(error.serverStatus, wire);
        expect(error.serverMessage, 'server says $status');
        expect(error.message, contains('$status'));
        expect(error.message, isNot(contains('server says')));
        expect(error.toString(), isNot(contains('server says')));
        expect(error.cause, isNull);
        expect(error.response, isNull);
      });

      test('$status with a non-JSON body', () async {
        final FirebaseAIException error = await _failure(
          ScriptedAnswer.text(
            'upstream said no',
            status: status,
            headers: const <String, String>{'content-type': 'text/plain'},
          ),
        );
        expect(error.code, code, reason: 'from the HTTP status');
        expect(error.httpStatus, status);
        expect(error.serverStatus, isNull);
        expect(error.serverMessage, isNull);
        expect(error.reason, isNull);
        expect(error.message, isNot(contains('upstream said no')));
      });

      test('$status with a body cut at 64 KiB', () async {
        final FirebaseAIException error = await _failure(
          ScriptedAnswer.envelope(
            status,
            errorStatus: wire,
            message: _long(70 * 1024),
          ),
        );
        expect(error.code, code, reason: 'the status keeps its code');
        expect(error.code, isNot('response-too-large'));
        expect(error.httpStatus, status);
        expect(
          error.serverMessage,
          isNull,
          reason: 'a cut JSON body does not parse',
        );
        expect(error.serverStatus, isNull);
        expect(error.message, contains('64 KiB'));
      });
    }

    test('an unmapped status is unknown, with its httpStatus', () async {
      for (final int status in <int>[402, 418, 502, 599]) {
        final FirebaseAIException error = await _failure(
          ScriptedAnswer.text('no', status: status),
        );
        expect(error.code, 'unknown', reason: 'HTTP $status');
        expect(error.httpStatus, status);
      }
    });

    test('a known error.status wins over the HTTP status', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.envelope(400, errorStatus: 'FAILED_PRECONDITION'),
      );
      expect(error.code, 'failed-precondition');
      expect(error.httpStatus, 400);
    });

    test(
      'an unknown error.status keeps the HTTP code and is reported as sent',
      () async {
        final FirebaseAIException error = await _failure(
          ScriptedAnswer.envelope(429, errorStatus: 'SOMETHING_NEW'),
        );
        expect(error.code, 'resource-exhausted');
        expect(error.serverStatus, 'SOMETHING_NEW');
      },
    );

    test('a cut body that still parses keeps its fields', () async {
      // An envelope followed by whitespace: the cut falls in the whitespace.
      final String body =
          jsonEncode(
            errorEnvelopeJson(
              429,
              status: 'RESOURCE_EXHAUSTED',
              message: 'slow down',
              details: <Object?>[
                retryInfoDetail('7s'),
                errorInfoDetail('RATE_LIMIT_EXCEEDED'),
              ],
            ),
          ) +
          ' ' * (70 * 1024);
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.text(body, status: 429, headers: jsonHeaders),
      );
      expect(error.code, 'resource-exhausted');
      expect(error.serverMessage, 'slow down');
      expect(error.reason, 'RATE_LIMIT_EXCEEDED');
      expect(error.retryAfter, const Duration(seconds: 7));
      expect(error.message, contains('64 KiB'));
    });
  });

  test('404 with an HTML body', () async {
    // §6 row 1: a non-JSON 4xx is an exception with its status, never a FormatException.
    final FirebaseAIException error = await _failure(
      ScriptedAnswer.text(
        '<html><body>Not Found</body></html>',
        status: 404,
        headers: htmlHeaders,
      ),
    );
    expect(error.code, 'not-found');
    expect(error.httpStatus, 404);
    expect(error.serverMessage, isNull);
    expect(error.cause, isNull);
    expect(error.message, isNot(contains('<html>')));
    expect(
      error.message,
      isNot(contains('location')),
      reason: 'no hint on the Developer API',
    );
  });

  group('countTokens', () {
    test('a 200 gives totalTokens', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        ScriptedAnswer.json(<String, Object?>{'totalTokens': 3}),
      );

      final CountTokensResponse response = await env
          .googleAI()
          .generativeModel(model: 'ok')
          .countTokens(_prompt);

      expect(response.totalTokens, 3);
    });

    test('a 400 envelope maps like the other calls', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        ScriptedAnswer.envelope(
          400,
          errorStatus: 'INVALID_ARGUMENT',
          message: 'bad count',
        ),
      );

      final Future<CountTokensResponse> call = env
          .googleAI()
          .generativeModel(model: 'ok')
          .countTokens(_prompt);

      await expectLater(
        call,
        throwsA(
          isA<FirebaseAIException>()
              .having(
                (FirebaseAIException e) => e.code,
                'code',
                'invalid-argument',
              )
              .having(
                (FirebaseAIException e) => e.httpStatus,
                'httpStatus',
                400,
              )
              .having(
                (FirebaseAIException e) => e.serverMessage,
                'serverMessage',
                'bad count',
              ),
        ),
      );
    });

    test('an Agent Platform 404 that is not JSON names the location', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        ScriptedAnswer.text(
          '<html>not found</html>',
          status: 404,
          headers: htmlHeaders,
        ),
      );

      final Future<CountTokensResponse> call = env
          .agentPlatform(location: 'us-central1')
          .generativeModel(model: 'ok')
          .countTokens(_prompt);

      await expectLater(
        call,
        throwsA(
          isA<FirebaseAIException>()
              .having((FirebaseAIException e) => e.code, 'code', 'not-found')
              .having(
                (FirebaseAIException e) => e.message,
                'message',
                contains('check the location'),
              ),
        ),
      );
    });
  });

  group('the Agent Platform location hint', () {
    test('a 404 whose body is not JSON names the location', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.text(
          '<html>not found</html>',
          status: 404,
          headers: htmlHeaders,
        ),
        location: 'us-central1',
      );
      expect(error.code, 'not-found');
      expect(error.message, contains('check the location'));
    });

    test('no hint for a JSON 404', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.envelope(
          404,
          errorStatus: 'NOT_FOUND',
          message: 'model not found',
        ),
        location: 'us-central1',
      );
      expect(error.code, 'not-found');
      expect(error.message, isNot(contains('location')));
    });

    test('no hint for a JSON 404 cut at 64 KiB', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.envelope(
          404,
          errorStatus: 'NOT_FOUND',
          message: _long(70 * 1024),
        ),
        location: 'us-central1',
      );
      expect(error.code, 'not-found');
      expect(error.message, contains('64 KiB'), reason: 'the body was cut');
      expect(error.message, isNot(contains('location')));
    });

    test('no hint for a 404 whose JSON body is null', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.text('null', status: 404, headers: jsonHeaders),
        location: 'us-central1',
      );
      expect(error.code, 'not-found');
      expect(error.message, isNot(contains('location')));
    });

    test('no hint for another non-JSON status', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.text(
          '<html>bad</html>',
          status: 400,
          headers: htmlHeaders,
        ),
        location: 'us-central1',
      );
      expect(error.message, isNot(contains('location')));
    });

    test('no hint on the Developer API', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.text(
          '<html>not found</html>',
          status: 404,
          headers: htmlHeaders,
        ),
      );
      expect(error.message, isNot(contains('location')));
    });
  });

  group('api-not-enabled', () {
    test('a 403 SERVICE_DISABLED of the AI Logic service', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.envelope(
          403,
          errorStatus: 'PERMISSION_DENIED',
          message: 'disabled',
          details: <Object?>[serviceDisabledDetail()],
        ),
      );
      expect(error.code, 'api-not-enabled');
      expect(error.httpStatus, 403);
      expect(error.reason, 'SERVICE_DISABLED');
      expect(
        error.message,
        contains(
          'https://console.firebase.google.com/project/$demoProjectId/ailogic/',
        ),
      );
    });

    test('the same on Agent Platform', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.envelope(
          403,
          details: <Object?>[serviceDisabledDetail()],
        ),
        location: 'global',
      );
      expect(error.code, 'api-not-enabled');
    });

    test('SERVICE_DISABLED for another service', () async {
      // §6 row 8: api-not-enabled only for the AI Logic service.
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.envelope(
          403,
          errorStatus: 'PERMISSION_DENIED',
          details: <Object?>[
            serviceDisabledDetail('firebaseappcheck.googleapis.com'),
          ],
        ),
      );
      expect(error.code, 'permission-denied');
      expect(error.reason, 'SERVICE_DISABLED');
      expect(error.message, isNot(contains('ailogic')));
    });

    test('only for a 403, only for the googleapis.com domain', () async {
      final FirebaseAIException on400 = await _failure(
        ScriptedAnswer.envelope(
          400,
          details: <Object?>[serviceDisabledDetail()],
        ),
      );
      expect(on400.code, 'invalid-argument');

      final FirebaseAIException otherDomain = await _failure(
        ScriptedAnswer.envelope(
          403,
          details: <Object?>[
            errorInfoDetail(
              'SERVICE_DISABLED',
              domain: 'example.com',
              metadata: const <String, String>{
                'service': 'firebasevertexai.googleapis.com',
              },
            ),
          ],
        ),
      );
      expect(otherDomain.code, 'permission-denied');
    });
  });

  group('reason from ErrorInfo', () {
    test('the reason of the first ErrorInfo detail', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.envelope(
          400,
          errorStatus: 'INVALID_ARGUMENT',
          message: 'API key not valid. Please pass a valid API key.',
          details: <Object?>[
            <String, Object?>{'@type': 'type.googleapis.com/google.rpc.Help'},
            errorInfoDetail('API_KEY_INVALID'),
            errorInfoDetail('SECOND_REASON'),
          ],
        ),
      );
      expect(error.code, 'invalid-argument');
      expect(error.reason, 'API_KEY_INVALID');
    });

    test('no code is derived from message text', () async {
      // §6 row 8: Android and FlutterFire match "quota" or "API key not valid" in the message.
      final FirebaseAIException quotaText = await _failure(
        ScriptedAnswer.envelope(
          400,
          message: 'Quota exceeded for quota metric',
        ),
      );
      expect(quotaText.code, 'invalid-argument');
      expect(quotaText.reason, isNull);

      final FirebaseAIException keyText = await _failure(
        ScriptedAnswer.envelope(403, message: 'API key not valid'),
      );
      expect(keyText.code, 'permission-denied');
      expect(keyText.reason, isNull);
    });

    test(
      'a reason with control characters is sanitized; a non-text reason is null',
      () async {
        final FirebaseAIException sanitized = await _failure(
          ScriptedAnswer.envelope(
            400,
            details: <Object?>[errorInfoDetail('BAD\r\nREASON\u0000')],
          ),
        );
        expect(sanitized.reason, 'BADREASON');

        final FirebaseAIException notText = await _failure(
          ScriptedAnswer.envelope(
            400,
            details: <Object?>[
              <String, Object?>{
                '@type': 'type.googleapis.com/google.rpc.ErrorInfo',
                'reason': 7,
              },
            ],
          ),
        );
        expect(notText.reason, isNull);
      },
    );
  });

  group('retryAfter table', () {
    // §6 row 14. RetryInfo first; otherwise the Retry-After header; clamped to 0 to 24 h.
    Future<Duration?> retryAfter({
      Object? retryDelay,
      bool withRetryInfo = true,
      String? header,
      int status = 429,
    }) async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.envelope(
          status,
          details: withRetryInfo
              ? <Object?>[retryInfoDetail(retryDelay)]
              : null,
          headers: header == null
              ? const <String, String>{}
              : <String, String>{'retry-after': header},
        ),
      );
      return error.retryAfter;
    }

    test('RetryInfo alone', () async {
      expect(await retryAfter(retryDelay: '7s'), const Duration(seconds: 7));
      expect(await retryAfter(retryDelay: '0s'), Duration.zero);
      expect(
        await retryAfter(retryDelay: '1.5s'),
        const Duration(milliseconds: 1500),
      );
      expect(
        await retryAfter(retryDelay: '0.123456789s'),
        const Duration(microseconds: 123456),
      );
      expect(
        await retryAfter(retryDelay: '999999s'),
        const Duration(hours: 24),
      );
      expect(await retryAfter(retryDelay: '86400s'), const Duration(hours: 24));
      expect(await retryAfter(retryDelay: '86401s'), const Duration(hours: 24));
    });

    test('the header alone', () async {
      expect(
        await retryAfter(withRetryInfo: false, header: '9'),
        const Duration(seconds: 9),
      );
      expect(
        await retryAfter(withRetryInfo: false, header: '0'),
        Duration.zero,
      );
      expect(
        await retryAfter(withRetryInfo: false, header: '999999'),
        const Duration(hours: 24),
      );
    });

    test('both: RetryInfo wins', () async {
      expect(
        await retryAfter(retryDelay: '7s', header: '9'),
        const Duration(seconds: 7),
      );
    });

    test('a malformed RetryInfo falls back to the header', () async {
      for (final Object? malformed in <Object?>[
        '7',
        '-1s',
        '1.5ms',
        '7 s',
        '1234567s',
        '1.1234567890s',
        '',
        7,
        null,
      ]) {
        expect(
          await retryAfter(retryDelay: malformed, header: '9'),
          const Duration(seconds: 9),
          reason: 'retryDelay $malformed',
        );
      }
    });

    test('malformed values leave it null', () async {
      for (final String header in <String>[
        '9.5',
        '-1',
        '1234567',
        'Wed, 21 Oct 2015 07:28:00 GMT',
        ' 9',
        '',
      ]) {
        expect(
          await retryAfter(withRetryInfo: false, header: header),
          isNull,
          reason: 'Retry-After "$header"',
        );
      }
      expect(await retryAfter(retryDelay: 'soon'), isNull);
      expect(await retryAfter(withRetryInfo: false), isNull);
    });

    test('any non-2xx carries it, not only 429', () async {
      expect(
        await retryAfter(status: 503, withRetryInfo: false, header: '30'),
        const Duration(seconds: 30),
      );
      expect(
        await retryAfter(status: 500, retryDelay: '2s'),
        const Duration(seconds: 2),
      );
    });

    test('the header on a non-JSON body', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.text(
          'busy',
          status: 503,
          headers: const <String, String>{'retry-after': '12'},
        ),
      );
      expect(error.retryAfter, const Duration(seconds: 12));
    });
  });

  group('a 3xx on the VM → unavailable with httpStatus null', () {
    for (final int status in <int>[301, 302, 303, 307, 308]) {
      test('$status', () async {
        final FirebaseAIException error = await _failure(
          ScriptedAnswer.text(
            '',
            status: status,
            headers: <String, String>{
              'location': modelUrl('ok', 'generateContent').toString(),
            },
          ),
        );
        expect(error.code, 'unavailable');
        expect(error.httpStatus, isNull);
        expect(error.cause, isNull);
      });
    }

    test('a redirect the client followed by itself', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.text(
          jsonEncode(generateResponseJson()),
          headers: jsonHeaders,
          responseUrl: Uri.parse('https://elsewhere.example/v1beta/x'),
        ),
      );
      expect(error.code, 'unavailable');
      expect(error.httpStatus, isNull);
    });
  });

  group('serverMessage sanitized and cut', () {
    test('control characters are removed', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.envelope(
          400,
          message: 'line one\r\nline two\u0000\u001b[31m red\u007f\u0085 end',
        ),
      );
      expect(error.serverMessage, 'line oneline two[31m red end');
    });

    test('cut to 1 KiB of UTF-8 at a character boundary', () async {
      final FirebaseAIException ascii = await _failure(
        ScriptedAnswer.envelope(400, message: _long(3000)),
      );
      expect(ascii.serverMessage, _long(1024));

      // 'é' is two bytes: 512 of them fill the 1 KiB exactly; a leading 'a' leaves room for 511.
      final FirebaseAIException twoByte = await _failure(
        ScriptedAnswer.envelope(400, message: 'a${'é' * 600}'),
      );
      expect(twoByte.serverMessage, 'a${'é' * 511}');
      expect(
        utf8.encode(twoByte.serverMessage!).length,
        lessThanOrEqualTo(1024),
      );
    });

    test('it is never part of the message or toString', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.envelope(400, message: 'FAKE-SERVER-TEXT'),
      );
      expect(error.serverMessage, 'FAKE-SERVER-TEXT');
      expect(error.message, isNot(contains('FAKE-SERVER-TEXT')));
      expect(error.toString(), isNot(contains('FAKE-SERVER-TEXT')));
    });

    test('a non-text message is null', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.json(<String, Object?>{
          'error': <String, Object?>{
            'code': 400,
            'message': 42,
            'status': 'INVALID_ARGUMENT',
          },
        }, status: 400),
      );
      expect(error.code, 'invalid-argument');
      expect(error.serverMessage, isNull);
    });
  });

  group('httpStatus null for local failures', () {
    test('a transport failure', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.failure(http.ClientException('FAKE-CONNECTION-REFUSED')),
      );
      expect(error.code, 'unavailable');
      expect(error.httpStatus, isNull);
    });

    test('a success body that is not JSON, or not an object', () async {
      for (final String body in <String>['not json', '[1, 2]', '"text"', '']) {
        final FirebaseAIException error = await _failure(
          ScriptedAnswer.text(body, headers: jsonHeaders),
        );
        expect(error.code, 'parse-failed', reason: 'body "$body"');
        expect(error.httpStatus, isNull);
      }
    });

    test('a success body that is not valid UTF-8', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.chunks(<List<int>>[
          <int>[0x7B, 0x22, 0xFF, 0x22, 0x3A, 0x31, 0x7D],
        ], headers: jsonHeaders),
      );
      expect(error.code, 'parse-failed');
      expect(error.httpStatus, isNull);
    });

    test('an Auth provider failure', () async {
      final AiTestEnv env = AiTestEnv();
      env.installAuth(ThrowingAuth());
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.json(generateResponseJson()),
        env: env,
      );
      expect(error.code, 'unauthenticated');
      expect(error.httpStatus, isNull);
      expect(env.server.requests, isEmpty);
    });

    test('a client that aborts on its own reports a neutral cancel', () async {
      // The client raised RequestAbortedException although no abortTrigger, close() or deadline
      // asked for it: the message does not blame an abortTrigger.
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.failure(
          http.RequestAbortedException(modelUrl('ok', 'generateContent')),
        ),
      );
      expect(error.code, 'cancelled');
      expect(error.httpStatus, isNull);
      expect(error.message, isNot(contains('abortTrigger')));
      expect(error.message, 'The request was aborted.');
    });

    test('a cancel by the abortTrigger names it', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(ScriptedAnswer.live(holdHeaders: true));
      final Future<GenerateContentResponse> call = env
          .googleAI()
          .generativeModel(model: 'ok')
          .generateContent(
            _prompt,
            abortTrigger: Future<void>.delayed(Duration.zero),
          );
      await expectLater(
        call,
        throwsA(
          isA<FirebaseAIException>()
              .having((FirebaseAIException e) => e.code, 'code', 'cancelled')
              .having(
                (FirebaseAIException e) => e.httpStatus,
                'httpStatus',
                isNull,
              )
              .having(
                (FirebaseAIException e) => e.message,
                'message',
                contains('abortTrigger'),
              ),
        ),
      );
    });
  });

  group('cause null for token and transport failures', () {
    test(
      'a throwing Auth provider: cause null, causeType named, nothing of its text',
      () async {
        final AiTestEnv env = AiTestEnv();
        env.installAuth(ThrowingAuth(providerError('FAKE-AUTH-SECRET')));
        final FirebaseAIException error = await _failure(
          ScriptedAnswer.json(generateResponseJson()),
          env: env,
        );
        expect(error.code, 'unauthenticated');
        expect(error.cause, isNull);
        expect(error.message, isNot(contains('FAKE-AUTH-SECRET')));
        expect(error.toString(), isNot(contains('FAKE-AUTH-SECRET')));
      },
    );

    test('a client exception before the headers', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.failure(
          http.ClientException('FAKE-CLIENT-TEXT', Uri.parse('http://x/')),
        ),
      );
      expect(error.code, 'unavailable');
      expect(error.cause, isNull);
      expect(error.message, isNot(contains('FAKE-CLIENT-TEXT')));
      expect(
        error.message,
        contains('ClientException'),
        reason: 'the runtime type is named',
      );
    });

    test('a client exception from the body', () async {
      final FirebaseAIException error = await _failure(
        ScriptedAnswer.text(
          '{"candidates": [',
          headers: jsonHeaders,
          bodyError: http.ClientException('FAKE-CLIENT-TEXT'),
        ),
      );
      expect(error.code, 'unavailable');
      expect(error.cause, isNull);
      expect(error.httpStatus, isNull);
      expect(error.message, isNot(contains('FAKE-CLIENT-TEXT')));
    });
  });

  test(
    'messages never hold the API key, the prompt or the request URL',
    () async {
      final List<ScriptedAnswer> answers = <ScriptedAnswer>[
        ScriptedAnswer.envelope(
          400,
          errorStatus: 'INVALID_ARGUMENT',
          message: fakeApiKey,
        ),
        ScriptedAnswer.text(
          '<html>$fakeApiKey</html>',
          status: 404,
          headers: htmlHeaders,
        ),
        ScriptedAnswer.failure(
          http.ClientException(
            'failed: $fakeApiKey',
            modelUrl('ok', 'generateContent'),
          ),
        ),
        ScriptedAnswer.text('not json', headers: jsonHeaders),
      ];
      for (final ScriptedAnswer answer in answers) {
        final FirebaseAIException error = await _failure(answer);
        for (final String text in <String>[
          error.message ?? '',
          error.toString(),
        ]) {
          expect(text, isNot(contains(fakeApiKey)));
          expect(text, isNot(contains('Say hi')));
          expect(text, isNot(contains('127.0.0.1')));
        }
      }
    },
  );

  test('every code used is listed in firebaseAIExceptionCodes', () async {
    final List<FirebaseAIException> errors = <FirebaseAIException>[
      await _failure(
        ScriptedAnswer.envelope(
          403,
          details: <Object?>[serviceDisabledDetail()],
        ),
      ),
      await _failure(ScriptedAnswer.text('x', status: 418)),
      await _failure(ScriptedAnswer.text('not json', headers: jsonHeaders)),
      await _failure(ScriptedAnswer.failure(http.ClientException('x'))),
    ];
    for (final FirebaseAIException error in errors) {
      expect(firebaseAIExceptionCodes, contains(error.code));
      expect(error.plugin, 'firebase_ai');
    }
  });
}
