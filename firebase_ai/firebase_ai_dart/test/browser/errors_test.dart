// Error answers and headers through BrowserClient against tool/ai_fake_server.dart (spec §5.8,
// §5.10). Run with tool/test_browser_ai.sh.
@TestOn('browser')
@Tags(<String>['browser'])
library;

import 'dart:convert';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_ai_dart/src/version.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import '../support/fakes.dart';
import 'server_port.dart';

final List<Content> _prompt = <Content>[Content.text('Say hi')];

http.Client _client() {
  final http.Client client = http.Client(); // BrowserClient
  addTearDown(client.close);
  return client;
}

FirebaseAI _googleAI(AiTestEnv env) =>
    env.googleAI(httpClient: _client(), serverOrigin: serverOrigin);

FirebaseAI _agentPlatform(AiTestEnv env) =>
    env.agentPlatform(httpClient: _client(), serverOrigin: serverOrigin);

Future<FirebaseAIException> _failure(
  String model, {
  bool agentPlatform = false,
}) async {
  final AiTestEnv env = AiTestEnv();
  final FirebaseAI ai = agentPlatform ? _agentPlatform(env) : _googleAI(env);
  try {
    await ai.generativeModel(model: model).generateContent(_prompt);
  } on FirebaseAIException catch (error) {
    return error;
  }
  fail('the call to $model succeeded');
}

/// The request headers the echo route saw, lower-case names.
Future<Map<String, Object?>> _echo(FirebaseAI ai) async {
  final GenerateContentResponse response = await ai
      .generativeModel(model: 'echo')
      .generateContent(_prompt);
  return jsonDecode(response.text!) as Map<String, Object?>;
}

void main() {
  setUpAll(loadServerPort);

  test('the 400 route gives invalid-argument', () async {
    final FirebaseAIException error = await _failure('bad-request');
    expect(error.code, 'invalid-argument');
    expect(error.httpStatus, 400);
    expect(error.serverStatus, 'INVALID_ARGUMENT');
    expect(error.serverMessage, 'bad');
  });

  test(
    'the 404 HTML route gives not-found, with the location hint on Agent Platform',
    () async {
      final FirebaseAIException developer = await _failure('html');
      expect(developer.code, 'not-found');
      expect(developer.httpStatus, 404);
      expect(developer.serverMessage, isNull);
      expect(developer.message, isNot(contains('location')));

      final FirebaseAIException agent = await _failure(
        'html',
        agentPlatform: true,
      );
      expect(agent.code, 'not-found');
      expect(agent.message, contains('check the location'));
    },
  );

  test('the 403 routes give api-not-enabled and permission-denied', () async {
    final FirebaseAIException disabled = await _failure('disabled');
    expect(disabled.code, 'api-not-enabled');
    expect(disabled.httpStatus, 403);
    expect(disabled.reason, 'SERVICE_DISABLED');

    final FirebaseAIException other = await _failure('other-disabled');
    expect(other.code, 'permission-denied');
    expect(other.reason, 'SERVICE_DISABLED');
  });

  test(
    'the 429 route gives resource-exhausted with the RetryInfo delay',
    () async {
      final FirebaseAIException error = await _failure('quota');
      expect(error.code, 'resource-exhausted');
      expect(error.httpStatus, 429);
      expect(
        error.retryAfter,
        const Duration(seconds: 7),
        reason: 'RetryInfo wins over Retry-After',
      );
    },
  );

  test(
    'the 302 route gives unavailable: the browser refuses the redirect',
    () async {
      for (final bool agentPlatform in <bool>[false, true]) {
        final FirebaseAIException error = await _failure(
          'redirect',
          agentPlatform: agentPlatform,
        );
        expect(error.code, 'unavailable');
        expect(error.httpStatus, isNull);
        expect(error.cause, isNull);
      }
    },
  );

  group('the echo route shows the §3.3 headers', () {
    test('without providers', () async {
      final Map<String, Object?> headers = await _echo(_googleAI(AiTestEnv()));

      expect(headers['x-goog-api-key'], fakeApiKey);
      expect(headers['x-goog-api-client'], 'gl-dart/web fire/$packageVersion');
      expect(headers['x-firebase-appid'], fakeAppId);
      expect(headers['content-type'], 'application/json');
      expect(headers.containsKey('authorization'), isFalse);
      expect(headers.containsKey('x-firebase-appcheck'), isFalse);
    });

    test('with Auth and App Check, on both backends', () async {
      for (final bool agentPlatform in <bool>[false, true]) {
        final AiTestEnv env = AiTestEnv();
        env
          ..installAuth(FakeAuthProvider())
          ..appCheck = SessionOnlyAppCheck();
        final Map<String, Object?> headers = await _echo(
          agentPlatform ? _agentPlatform(env) : _googleAI(env),
        );

        expect(headers['authorization'], 'Firebase $fakeAuthToken');
        expect(headers['x-firebase-appcheck'], fakeAppCheckToken);
        expect(headers['x-goog-api-key'], fakeApiKey);
      }
    });

    test('no app id while data collection is off', () async {
      final Map<String, Object?> headers = await _echo(
        _googleAI(AiTestEnv(dataCollection: false)),
      );

      expect(headers.containsKey('x-firebase-appid'), isFalse);
      expect(headers['x-goog-api-key'], fakeApiKey);
    });
  });
}
