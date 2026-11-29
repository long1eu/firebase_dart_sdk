// AI Logic specification v3, §5.9 rules 1-2 and §6 row 9: the server origin table, redirects
// refused, and header values with CR or LF refused.
library;

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import '../support/fakes.dart';

final List<Content> _prompt = <Content>[Content.text('Say hi')];

const String _redirectMessage =
    'The server answered with a redirect, which is never followed.';

/// The exception [future] fails with.
Future<FirebaseAIException> _failure(Future<Object?> future) async {
  try {
    await future;
  } on FirebaseAIException catch (error) {
    return error;
  }
  fail('expected a FirebaseAIException');
}

FakeServer _okServer() => FakeServer(
  handler: routes(<String, ScriptedAnswer Function()>{
    'gemini-ok:generateContent': () =>
        ScriptedAnswer.json(generateResponseJson(text: 'hello')),
    'gemini-ok:streamGenerateContent': () =>
        sseBody(<Object?>[generateResponseJson(text: 'hello')]),
    'gemini-ok:countTokens': () =>
        ScriptedAnswer.json(<String, Object?>{'totalTokens': 3}),
  }),
);

void _expectRedirectRefused(FirebaseAIException error) {
  expect(error.code, 'unavailable');
  expect(error.message, _redirectMessage);
  expect(error.httpStatus, isNull);
  expect(error.cause, isNull);
  expect(error.serverMessage, isNull);
}

void main() {
  group('the origin table', () {
    const Map<String, String> accepted = <String, String>{
      'https://example.test': 'https://example.test',
      'https://example.test:8443': 'https://example.test:8443',
      'https://example.test/': 'https://example.test',
      'http://127.0.0.1:1': 'http://127.0.0.1:1',
      'http://127.255.255.254:9': 'http://127.255.255.254:9',
      'http://localhost:9': 'http://localhost:9',
      'http://[::1]:9': 'http://[::1]:9',
    };
    for (final MapEntry<String, String> entry in accepted.entries) {
      test('accepted: ${entry.key}', () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final List<GenerativeModel> models = <GenerativeModel>[
          for (final FirebaseAI ai in <FirebaseAI>[
            env.googleAI(serverOrigin: Uri.parse(entry.key)),
            env.agentPlatform(serverOrigin: Uri.parse(entry.key)),
          ])
            ai.generativeModel(model: 'gemini-ok'),
        ];
        expect(
          env.server.requests,
          isEmpty,
          reason: 'construction sends nothing',
        );
        for (final GenerativeModel model in models) {
          await model.generateContent(_prompt);
        }
        expect(
          env.server.requests[0].url.toString(),
          '${entry.value}/v1beta/projects/demo/models/gemini-ok:generateContent',
        );
        expect(
          env.server.requests[1].url.toString(),
          '${entry.value}/v1beta/projects/demo/locations/global/publishers/google/models/'
          'gemini-ok:generateContent',
        );
      });
    }

    const List<String> refused = <String>[
      'http://example.test',
      'http://example.test:8080',
      'http://10.0.0.1:8080',
      'http://0.0.0.0:1',
      'http://127.0.0.09:1',
      'http://localhost.:1',
      'http://a.localhost:1',
      'http://[::ffff:127.0.0.1]:1',
      'ws://127.0.0.1:1',
      'wss://example.test:443',
      'ftp://example.test',
      'https://example.test/v1beta',
      'https://example.test?key=1',
      'https://example.test#f',
      'https:///',
      'example.test',
    ];
    for (final String origin in refused) {
      test('refused: $origin', () {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        expect(
          () => env.googleAI(serverOrigin: Uri.parse(origin)),
          throwsArgumentError,
        );
        expect(
          () => env.agentPlatform(serverOrigin: Uri.parse(origin)),
          throwsArgumentError,
        );
        expect(env.server.requests, isEmpty);
      });
    }

    test('an origin with user info is refused without naming the password', () {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      Object? error;
      try {
        env.googleAI(
          serverOrigin: Uri.parse('https://user:FAKE-PASSWORD@example.test'),
        );
      } on Object catch (caught) {
        error = caught;
      }
      expect(error, isA<ArgumentError>());
      expect(error.toString(), isNot(contains('FAKE-PASSWORD')));
      expect(error.toString(), isNot(contains('user:')));
    });

    test('a project id cannot add a path segment or a query', () {
      for (final String projectId in <String>[
        'demo/../other',
        'demo?x=1',
        'demo#f',
        ' demo',
      ]) {
        expect(
          () => FirebaseAI.googleAI(
            app: testApp(projectId: projectId),
            httpClient: FakeServer(),
          ),
          throwsArgumentError,
          reason: projectId,
        );
      }
    });
  });

  group('redirects refused', () {
    for (final int status in <int>[300, 301, 302, 303, 304, 307, 308]) {
      test('$status on generateContent, stream and count', () async {
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.text(
            '{"redirect": true}',
            status: status,
            headers: const <String, String>{
              'location': 'https://example.test/elsewhere',
            },
          ),
        );
        final AiTestEnv env = AiTestEnv(server: server);
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'gemini-ok',
        );
        _expectRedirectRefused(await _failure(model.generateContent(_prompt)));
        _expectRedirectRefused(
          await _failure(model.generateContentStream(_prompt).toList()),
        );
        _expectRedirectRefused(await _failure(model.countTokens(_prompt)));
        expect(
          server.requests,
          hasLength(3),
          reason: 'the Location is never requested',
        );
        for (final RecordedRequest request in server.requests) {
          expect(request.url.host, '127.0.0.1');
          expect(request.request.followRedirects, isFalse);
        }
      });
    }

    for (final String other in <String>[
      'https://example.test/v1beta/projects/demo/models/gemini-ok:generateContent',
      'http://127.0.0.1:2/v1beta/projects/demo/models/gemini-ok:generateContent',
      'http://localhost:1/v1beta/projects/demo/models/gemini-ok:generateContent',
    ]) {
      test('a response from another origin is refused: $other', () async {
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.chunks(
            <List<int>>[],
            headers: jsonHeaders,
            responseUrl: Uri.parse(other),
          ),
        );
        final AiTestEnv env = AiTestEnv(server: server);
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'gemini-ok',
        );
        _expectRedirectRefused(await _failure(model.generateContent(_prompt)));
        _expectRedirectRefused(
          await _failure(model.generateContentStream(_prompt).toList()),
        );
        _expectRedirectRefused(await _failure(model.countTokens(_prompt)));
      });
    }

    test(
      'a response from the same origin on another path is accepted',
      () async {
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.text(
            '{"totalTokens": 3}',
            headers: jsonHeaders,
            responseUrl: Uri.parse('http://127.0.0.1:1/somewhere/else'),
          ),
        );
        final AiTestEnv env = AiTestEnv(server: server);
        final CountTokensResponse response = await env
            .googleAI()
            .generativeModel(model: 'gemini-ok')
            .countTokens(_prompt);
        expect(response.totalTokens, 3);
      },
    );

    test('a redirect on a chat send leaves the history unchanged', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(answer: ScriptedAnswer.text('', status: 302)),
      );
      final ChatSession chat = env
          .googleAI()
          .generativeModel(model: 'gemini-ok')
          .startChat();
      _expectRedirectRefused(
        await _failure(chat.sendMessage(Content.text('hi'))),
      );
      expect(chat.history, isEmpty);
    });
  });

  group('header CR/LF refused', () {
    for (final String apiKey in <String>[
      'FAKE-KEY\r\nX-Injected: 1',
      'FAKE-KEY\nX-Injected: 1',
      'FAKE-KEY\r',
      ' FAKE-KEY',
    ]) {
      test(
        'an API key that is not a header value: ArgumentError at construction '
        '(${apiKey.codeUnits.length} code units)',
        () {
          final FirebaseApp app = testApp(apiKey: apiKey);
          for (final Object? Function() build in <Object? Function()>[
            () => FirebaseAI.googleAI(app: app, httpClient: FakeServer()),
            () => FirebaseAI.agentPlatform(app: app, httpClient: FakeServer()),
          ]) {
            Object? error;
            try {
              build();
            } on Object catch (caught) {
              error = caught;
            }
            expect(error, isA<ArgumentError>());
            expect(error.toString(), contains('apiKey'));
            expect(error.toString(), isNot(contains('FAKE-KEY')));
            expect(error.toString(), isNot(contains('X-Injected')));
          }
        },
      );
    }

    test('an app id with CR/LF: ArgumentError at construction', () {
      final FirebaseApp app = testApp(
        appId: '1:1234567890:web:x\r\nX-Injected: 1',
      );
      Object? error;
      try {
        FirebaseAI.googleAI(app: app, httpClient: FakeServer());
      } on Object catch (caught) {
        error = caught;
      }
      expect(error, isA<ArgumentError>());
      expect(error.toString(), contains('appId'));
      expect(error.toString(), isNot(contains('X-Injected')));
    });

    test('an Auth token with CR/LF: unauthenticated, nothing sent', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      env.installAuth(FakeAuthProvider('FAKE-AUTH\r\nX-Injected: 1'));
      final FirebaseAIException error = await _failure(
        env
            .googleAI()
            .generativeModel(model: 'gemini-ok')
            .generateContent(_prompt),
      );
      expect(error.code, 'unauthenticated');
      expect(error.httpStatus, isNull);
      expect(error.toString(), isNot(contains('X-Injected')));
      expect(env.server.requests, isEmpty);
    });

    test('an App Check token with CR/LF: no header, the call proceeds', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      env.appCheck = SessionOnlyAppCheck('FAKE-APPCHECK\r\nX-Injected: 1');
      final GenerateContentResponse response = await env
          .googleAI()
          .generativeModel(model: 'gemini-ok')
          .generateContent(_prompt);
      expect(response.text, 'hello');
      final RecordedRequest request = env.server.requests.single;
      expect(request.headerNames, isNot(contains('x-firebase-appcheck')));
      expect(request.headerNames, isNot(contains('x-injected')));
      expect(env.log.at(AILogLevel.warning), <String>[
        'App Check: SessionOnlyAppCheck gave no usable token; the request was sent without an '
            'App Check token.',
      ]);
    });

    test(
      'a limited-use token with CR/LF: no header, the call proceeds',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        env.appCheck = LimitedUseAppCheck(
          limitedToken: 'FAKE-LIMITED\nX-Injected: 1',
        );
        await env
            .googleAI(useLimitedUseAppCheckTokens: true)
            .generativeModel(model: 'gemini-ok')
            .generateContent(_prompt);
        final RecordedRequest request = env.server.requests.single;
        expect(request.headerNames, isNot(contains('x-firebase-appcheck')));
        expect(request.headerNames, isNot(contains('x-injected')));
      },
    );
  });
}
