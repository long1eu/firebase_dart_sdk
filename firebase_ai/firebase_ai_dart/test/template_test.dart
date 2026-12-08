// TemplateGenerativeModel: the URL, headers and body of server prompt template calls on both
// backends, the stream, the argument checks and the failures.
library;

import 'dart:async';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

const Map<String, Object?> _inputs = <String, Object?>{
  'customerName': 'Ada',
  'items': <Object?>[1, 2.5, true, null],
};

void _expectHeaders(RecordedRequest request) {
  expect(request.method, 'POST');
  expect(request.header('content-type'), 'application/json');
  expect(request.header('x-goog-api-key'), fakeApiKey);
  expect(request.header('x-firebase-appid'), fakeAppId);
  expect(request.isAbortable, isTrue);
}

void main() {
  group('Gemini Developer API', () {
    test('generateContent sends the inputs to templateGenerateContent', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.json(generateResponseJson(text: 'hi Ada')),
        ),
      );
      final GenerateContentResponse response = await env
          .googleAI()
          .templateGenerativeModel()
          .generateContent('greeting-v1', inputs: _inputs);
      expect(response.text, 'hi Ada');
      final RecordedRequest request = env.server.requests.single;
      expect(
        request.url.toString(),
        'http://127.0.0.1:1/v1beta/projects/demo/templates/greeting-v1:templateGenerateContent',
      );
      _expectHeaders(request);
      expect(request.json, <String, Object?>{'inputs': _inputs});
    });

    test(
      'generateContentStream sends to templateStreamGenerateContent',
      () async {
        final AiTestEnv env = AiTestEnv(
          server: FakeServer(
            answer: sseBody(<Object?>[
              generateResponseJson(text: 'hi '),
              generateResponseJson(text: 'Ada'),
            ]),
          ),
        );
        final List<GenerateContentResponse> chunks = await env
            .googleAI()
            .templateGenerativeModel()
            .generateContentStream('greeting-v1', inputs: _inputs)
            .toList();
        expect(chunks.map((GenerateContentResponse c) => c.text), <String>[
          'hi ',
          'Ada',
        ]);
        final RecordedRequest request = env.server.requests.single;
        expect(
          request.url.toString(),
          'http://127.0.0.1:1/v1beta/projects/demo/templates/greeting-v1:templateStreamGenerateContent?alt=sse',
        );
        _expectHeaders(request);
        expect(request.json, <String, Object?>{'inputs': _inputs});
      },
    );

    test(
      'no inputs sends an empty object; a tool configuration is sent',
      () async {
        final AiTestEnv env = AiTestEnv(
          server: FakeServer(
            answer: ScriptedAnswer.json(generateResponseJson()),
          ),
        );
        final TemplateGenerativeModel model = env
            .googleAI()
            .templateGenerativeModel();
        await model.generateContent('t');
        await model.generateContent(
          't',
          toolConfig: const TemplateToolConfig(
            retrievalConfig: RetrievalConfig(
              latLng: LatLng(latitude: 46.77, longitude: 23.6),
              languageCode: 'ro-RO',
            ),
          ),
        );
        expect(env.server.requests[0].json, <String, Object?>{
          'inputs': <String, Object?>{},
        });
        expect(env.server.requests[1].json, <String, Object?>{
          'inputs': <String, Object?>{},
          'toolConfig': <String, Object?>{
            'retrievalConfig': <String, Object?>{
              'latLng': <String, Object?>{'latitude': 46.77, 'longitude': 23.6},
              'languageCode': 'ro-RO',
            },
          },
        });
      },
    );

    test('citations are renamed as for a model', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.json(<String, Object?>{
            'candidates': <Object?>[
              <String, Object?>{
                'content': <String, Object?>{
                  'role': 'model',
                  'parts': <Object?>[
                    <String, Object?>{'text': 'x'},
                  ],
                },
                'citationMetadata': <String, Object?>{
                  'citationSources': <Object?>[
                    <String, Object?>{'uri': 'https://example.com'},
                  ],
                },
              },
            ],
          }),
        ),
      );
      final GenerateContentResponse response = await env
          .googleAI()
          .templateGenerativeModel()
          .generateContent('t');
      expect(
        response.candidates.single.citationMetadata?.citations.single.uri,
        'https://example.com',
      );
    });
  });

  group('Agent Platform', () {
    test('the template goes after the location', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(answer: ScriptedAnswer.json(generateResponseJson())),
      );
      final TemplateGenerativeModel model = env
          .agentPlatform(location: 'europe-west4')
          .templateGenerativeModel();
      await model.generateContent('t1', inputs: _inputs);
      env.server.answer = sseBody(<Object?>[generateResponseJson()]);
      await model.generateContentStream('t1', inputs: _inputs).toList();
      expect(
        env.server.requests[0].url.toString(),
        'http://127.0.0.1:1/v1beta/projects/demo/locations/europe-west4/templates/t1:templateGenerateContent',
      );
      expect(
        env.server.requests[1].url.toString(),
        'http://127.0.0.1:1/v1beta/projects/demo/locations/europe-west4/templates/t1:templateStreamGenerateContent?alt=sse',
      );
      expect(env.server.requests[0].json, <String, Object?>{'inputs': _inputs});
    });
  });

  group('argument checks, before anything is sent', () {
    late AiTestEnv env;
    late TemplateGenerativeModel model;
    setUp(() {
      env = AiTestEnv();
      model = env.googleAI().templateGenerativeModel();
    });

    for (final String id in <String>[
      '',
      '-t',
      '.',
      '..',
      'a/b',
      'a:templateGenerateContent',
      'a?b',
      'a#b',
      'a b',
      'a%2Fb',
      'x' * 129,
    ]) {
      test(
        'template id "${id.length > 20 ? '${id.substring(0, 20)}...' : id}"',
        () async {
          await expectLater(
            model.generateContent(id),
            throwsA(isA<ArgumentError>()),
          );
          expect(
            () => model.generateContentStream(id),
            throwsA(isA<ArgumentError>()),
          );
          expect(env.server.requests, isEmpty);
        },
      );
    }

    test('the longest and the dotted ids are taken', () async {
      env.server.answer = ScriptedAnswer.json(generateResponseJson());
      await model.generateContent('x' * 128);
      await model.generateContent('my_template.v1-0');
      expect(env.server.requests, hasLength(2));
    });

    test('inputs JSON cannot encode name the field', () async {
      await expectLater(
        model.generateContent(
          't',
          inputs: <String, Object?>{
            'ok': 1,
            'bad': <Object?>[double.nan],
          },
        ),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => e.toString(),
            'toString',
            contains('inputs.bad[0]'),
          ),
        ),
      );
      expect(
        () => model.generateContentStream(
          't',
          inputs: <String, Object?>{'bad': Object()},
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(env.server.requests, isEmpty);
    });

    test('a location that is not finite', () async {
      await expectLater(
        model.generateContent(
          't',
          toolConfig: const TemplateToolConfig(
            retrievalConfig: RetrievalConfig(
              latLng: LatLng(latitude: double.infinity, longitude: 0),
            ),
          ),
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(env.server.requests, isEmpty);
    });

    test('negative durations', () {
      final FirebaseAI ai = env.googleAI();
      expect(
        () => ai.templateGenerativeModel(
          requestTimeout: const Duration(seconds: -1),
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => ai.templateGenerativeModel(
          streamIdleTimeout: const Duration(seconds: -1),
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => model.generateContentStream(
          't',
          timeout: const Duration(seconds: -1),
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('a missing project id is a StateError', () async {
      final AiTestEnv noProject = AiTestEnv(app: newTestApp(projectId: null));
      final TemplateGenerativeModel model = noProject
          .googleAI()
          .templateGenerativeModel();
      await expectLater(model.generateContent('t'), throwsStateError);
      expect(() => model.generateContentStream('t'), throwsStateError);
    });
  });

  group('the stream', () {
    test('is lazy and each listener sends its own request', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          handler: (_) => sseBody(<Object?>[generateResponseJson()]),
        ),
      );
      final Stream<GenerateContentResponse> stream = env
          .googleAI()
          .templateGenerativeModel()
          .generateContentStream('t');
      await Future<void>.delayed(Duration.zero);
      expect(env.server.requests, isEmpty);
      await stream.toList();
      await stream.toList();
      expect(env.server.requests, hasLength(2));
    });
  });

  group('failures', () {
    test('a 404 is not-found', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.envelope(
            404,
            errorStatus: 'NOT_FOUND',
            message: 'Template not found',
          ),
        ),
      );
      await expectLater(
        env.googleAI().templateGenerativeModel().generateContent('missing'),
        throwsA(
          isA<FirebaseAIException>()
              .having((FirebaseAIException e) => e.code, 'code', 'not-found')
              .having(
                (FirebaseAIException e) => e.httpStatus,
                'httpStatus',
                404,
              ),
        ),
      );
    });

    test('the abort trigger cancels the call', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(answer: ScriptedAnswer.live(holdHeaders: true)),
      );
      final Completer<void> stop = Completer<void>();
      final Future<GenerateContentResponse> pending = env
          .googleAI()
          .templateGenerativeModel()
          .generateContent('t', abortTrigger: stop.future);
      await Future<void>.delayed(Duration.zero);
      stop.complete();
      await expectLater(
        pending,
        throwsA(
          isA<FirebaseAIException>().having(
            (FirebaseAIException e) => e.code,
            'code',
            'cancelled',
          ),
        ),
      );
    });

    test('a closed instance fails with ai-closed', () async {
      final AiTestEnv env = AiTestEnv();
      final FirebaseAI ai = env.googleAI();
      final TemplateGenerativeModel model = ai.templateGenerativeModel();
      await ai.close();
      await expectLater(
        model.generateContent('t'),
        throwsA(
          isA<FirebaseAIException>().having(
            (FirebaseAIException e) => e.code,
            'code',
            'ai-closed',
          ),
        ),
      );
      await expectLater(
        model.generateContentStream('t').toList(),
        throwsA(
          isA<FirebaseAIException>().having(
            (FirebaseAIException e) => e.code,
            'code',
            'ai-closed',
          ),
        ),
      );
      expect(env.server.requests, isEmpty);
    });
  });
}
