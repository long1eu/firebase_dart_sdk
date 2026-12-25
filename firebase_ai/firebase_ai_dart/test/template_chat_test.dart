// Template chats and template tools: the history sent to templateGenerateContent and
// templateStreamGenerateContent, the `templateFunctions` body, automatic template functions, the
// JSON Schema of a function's inputs and the argument checks.
library;

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

/// A reply whose first candidate calls [name] with [args] (id `id-<name>`).
Map<String, Object?> _callReply(String name, Map<String, Object?> args) =>
    <String, Object?>{
      'candidates': <Object?>[
        <String, Object?>{
          'content': <String, Object?>{
            'role': 'model',
            'parts': <Object?>[
              <String, Object?>{
                'functionCall': <String, Object?>{
                  'id': 'id-$name',
                  'name': name,
                  'args': args,
                },
              },
            ],
          },
        },
      ],
    };

Map<String, Object?> _body(RecordedRequest request) =>
    request.json! as Map<String, Object?>;

Map<String, Object?> _user(String text) => <String, Object?>{
  'role': 'user',
  'parts': <Object?>[
    <String, Object?>{'text': text},
  ],
};

Map<String, Object?> _model(String text) => <String, Object?>{
  'role': 'model',
  'parts': <Object?>[
    <String, Object?>{'text': text},
  ],
};

final Schema _citySchema = Schema.object(
  properties: <String, Schema>{
    'city': Schema.string(description: 'The city.'),
    'unit': Schema.enumString(
      enumValues: const <String>['c', 'f'],
      nullable: true,
    ),
  },
  optionalProperties: const <String>['unit'],
);

const String _base = 'http://127.0.0.1:1/v1beta/projects/demo';

void main() {
  group('sendMessage', () {
    test(
      'sends the inputs and the history to templateGenerateContent',
      () async {
        final AiTestEnv env = AiTestEnv(
          server: FakeServer.answering(<ScriptedAnswer>[
            ScriptedAnswer.json(generateResponseJson(text: 'Hi Ada.')),
            ScriptedAnswer.json(generateResponseJson(text: 'Two items.')),
          ]),
        );
        final ChatSession chat = env
            .googleAI()
            .templateGenerativeModel()
            .startChat(
              'shop-v1',
              inputs: <String, Object?>{'customerName': 'Ada'},
              history: <Content>[
                Content.text('Earlier'),
                Content.model(const <Part>[TextPart('Noted.')]),
              ],
            );
        expect((await chat.sendMessage(Content.text('Hello'))).text, 'Hi Ada.');
        expect(
          (await chat.sendMessage(Content.text('How many?'))).text,
          'Two items.',
        );
        final List<RecordedRequest> requests = env.server.requests;
        expect(
          requests[0].url.toString(),
          '$_base/templates/shop-v1:templateGenerateContent',
        );
        expect(_body(requests[0]), <String, Object?>{
          'inputs': <String, Object?>{'customerName': 'Ada'},
          'history': <Object?>[
            _user('Earlier'),
            _model('Noted.'),
            _user('Hello'),
          ],
        });
        expect(_body(requests[1]), <String, Object?>{
          'inputs': <String, Object?>{'customerName': 'Ada'},
          'history': <Object?>[
            _user('Earlier'),
            _model('Noted.'),
            _user('Hello'),
            _model('Hi Ada.'),
            _user('How many?'),
          ],
        });
        expect(chat.history, hasLength(6));
      },
    );

    test('Agent Platform puts the template after the location', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(answer: ScriptedAnswer.json(generateResponseJson())),
      );
      await env
          .agentPlatform(location: 'europe-west4')
          .templateGenerativeModel()
          .startChat('t1')
          .sendMessage(Content.text('Hi'));
      final RecordedRequest request = env.server.requests.single;
      expect(
        request.url.toString(),
        '$_base/locations/europe-west4/templates/t1:templateGenerateContent',
      );
      expect(_body(request), <String, Object?>{
        'inputs': <String, Object?>{},
        'history': <Object?>[_user('Hi')],
      });
    });

    test('the inputs are copied when the chat starts', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(answer: ScriptedAnswer.json(generateResponseJson())),
      );
      final Map<String, Object?> inputs = <String, Object?>{
        'list': <Object?>[1],
      };
      final ChatSession chat = env
          .googleAI()
          .templateGenerativeModel()
          .startChat('t', inputs: inputs);
      inputs['added'] = true;
      (inputs['list']! as List<Object?>).add(2);
      await chat.sendMessage(Content.text('Hi'));
      expect(_body(env.server.requests.single)['inputs'], <String, Object?>{
        'list': <Object?>[1],
      });
    });

    test('a failed send leaves the history unchanged', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.envelope(
            404,
            errorStatus: 'NOT_FOUND',
            message: 'Template not found',
          ),
        ),
      );
      final ChatSession chat = env
          .googleAI()
          .templateGenerativeModel()
          .startChat('missing');
      await expectLater(
        chat.sendMessage(Content.text('Hi')),
        throwsA(
          isA<FirebaseAIException>().having(
            (FirebaseAIException e) => e.code,
            'code',
            'not-found',
          ),
        ),
      );
      expect(chat.history, isEmpty);
    });
  });

  group('sendMessageStream', () {
    test(
      'sends to templateStreamGenerateContent and appends the turn',
      () async {
        final AiTestEnv env = AiTestEnv(
          server: FakeServer(
            answer: sseBody(<Object?>[
              generateResponseJson(text: 'Hi '),
              generateResponseJson(text: 'Ada.', finishReason: 'STOP'),
            ]),
          ),
        );
        final ChatSession chat = env
            .googleAI()
            .templateGenerativeModel()
            .startChat('t', inputs: <String, Object?>{'name': 'Ada'});
        final List<GenerateContentResponse> chunks = await chat
            .sendMessageStream(Content.text('Hello'))
            .toList();
        expect(chunks.map((GenerateContentResponse c) => c.text), <String>[
          'Hi ',
          'Ada.',
        ]);
        final RecordedRequest request = env.server.requests.single;
        expect(
          request.url.toString(),
          '$_base/templates/t:templateStreamGenerateContent?alt=sse',
        );
        expect(_body(request), <String, Object?>{
          'inputs': <String, Object?>{'name': 'Ada'},
          'history': <Object?>[_user('Hello')],
        });
        expect(chat.history.map((Content c) => c.toJson()), <Object?>[
          _user('Hello'),
          <String, Object?>{
            'role': 'model',
            'parts': <Object?>[
              <String, Object?>{'text': 'Hi '},
              <String, Object?>{'text': 'Ada.'},
            ],
          },
        ]);
      },
    );
  });

  group('template tools', () {
    test(
      'are sent as templateFunctions and googleMaps, with the tool configuration',
      () async {
        final AiTestEnv env = AiTestEnv(
          server: FakeServer(
            answer: ScriptedAnswer.json(generateResponseJson()),
          ),
        );
        final TemplateGenerativeModel model = env
            .googleAI()
            .templateGenerativeModel(
              tools: <TemplateTool>[
                TemplateTool.functionDeclarations(<TemplateFunctionDeclaration>[
                  TemplateFunctionDeclaration(
                    'weather',
                    parameters: _citySchema,
                  ),
                  const TemplateFunctionDeclaration('now'),
                ]),
                const TemplateTool.googleMaps(),
              ],
              toolConfig: const TemplateToolConfig(
                retrievalConfig: RetrievalConfig(languageCode: 'ro-RO'),
              ),
            );
        await model.startChat('t').sendMessage(Content.text('Hi'));
        await model.generateContent(
          't',
          toolConfig: const TemplateToolConfig(
            retrievalConfig: RetrievalConfig(languageCode: 'en-US'),
          ),
        );
        final Object tools = <Object?>[
          <String, Object?>{
            'templateFunctions': <Object?>[
              <String, Object?>{
                'name': 'weather',
                'inputSchema': <String, Object?>{
                  'type': 'object',
                  'properties': <String, Object?>{
                    'city': <String, Object?>{
                      'type': 'string',
                      'description': 'The city.',
                    },
                    'unit': <String, Object?>{
                      'type': <Object?>['string', 'null'],
                      'enum': <Object?>['c', 'f', null],
                    },
                  },
                  'required': <Object?>['city'],
                  'additionalProperties': false,
                },
              },
              <String, Object?>{'name': 'now'},
            ],
          },
          <String, Object?>{'googleMaps': <String, Object?>{}},
        ];
        expect(_body(env.server.requests[0]), <String, Object?>{
          'inputs': <String, Object?>{},
          'history': <Object?>[_user('Hi')],
          'tools': tools,
          'toolConfig': <String, Object?>{
            'retrievalConfig': <String, Object?>{'languageCode': 'ro-RO'},
          },
        });
        expect(_body(env.server.requests[1]), <String, Object?>{
          'inputs': <String, Object?>{},
          'tools': tools,
          'toolConfig': <String, Object?>{
            'retrievalConfig': <String, Object?>{'languageCode': 'en-US'},
          },
        });
      },
    );

    test('an empty tool list sends no tools', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(answer: ScriptedAnswer.json(generateResponseJson())),
      );
      await env
          .googleAI()
          .templateGenerativeModel(tools: const <TemplateTool>[])
          .generateContent('t');
      expect(_body(env.server.requests.single), <String, Object?>{
        'inputs': <String, Object?>{},
      });
    });

    test(
      'a chat runs an automatic template function and sends its result',
      () async {
        final AiTestEnv env = AiTestEnv(
          server: FakeServer.answering(<ScriptedAnswer>[
            ScriptedAnswer.json(
              _callReply('weather', <String, Object?>{'city': 'Cluj'}),
            ),
            ScriptedAnswer.json(generateResponseJson(text: 'Clear in Cluj.')),
          ]),
        );
        final List<Map<String, Object?>> received = <Map<String, Object?>>[];
        final ChatSession chat = env
            .googleAI()
            .templateGenerativeModel(
              tools: <TemplateTool>[
                TemplateTool.functionDeclarations(<TemplateFunctionDeclaration>[
                  TemplateAutoFunctionDeclaration(
                    'weather',
                    parameters: _citySchema,
                    callable: (Map<String, Object?> args) {
                      received.add(args);
                      return <String, Object?>{'sky': 'clear'};
                    },
                  ),
                ]),
              ],
            )
            .startChat('weather-v1');
        final GenerateContentResponse response = await chat.sendMessage(
          Content.text('Weather?'),
        );
        expect(response.text, 'Clear in Cluj.');
        expect(received, <Object?>[
          <String, Object?>{'city': 'Cluj'},
        ]);
        final Map<String, Object?> second = _body(env.server.requests[1]);
        expect(second['history'], <Object?>[
          _user('Weather?'),
          <String, Object?>{
            'role': 'model',
            'parts': <Object?>[
              <String, Object?>{
                'functionCall': <String, Object?>{
                  'id': 'id-weather',
                  'name': 'weather',
                  'args': <String, Object?>{'city': 'Cluj'},
                },
              },
            ],
          },
          <String, Object?>{
            'role': 'user',
            'parts': <Object?>[
              <String, Object?>{
                'functionResponse': <String, Object?>{
                  'id': 'id-weather',
                  'name': 'weather',
                  'response': <String, Object?>{'sky': 'clear'},
                },
              },
            ],
          },
        ]);
        expect(chat.history, hasLength(4));
      },
    );

    test('a stream runs an automatic template function', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer.answering(<ScriptedAnswer>[
          sseBody(<Object?>[_callReply('now', <String, Object?>{})]),
          sseBody(<Object?>[
            generateResponseJson(text: 'Noon.', finishReason: 'STOP'),
          ]),
        ]),
      );
      final ChatSession chat = env
          .googleAI()
          .templateGenerativeModel(
            tools: <TemplateTool>[
              TemplateTool.functionDeclarations(<TemplateFunctionDeclaration>[
                TemplateAutoFunctionDeclaration(
                  'now',
                  callable: (Map<String, Object?> args) => <String, Object?>{
                    'time': '12:00',
                  },
                ),
              ]),
            ],
          )
          .startChat('clock');
      final List<GenerateContentResponse> chunks = await chat
          .sendMessageStream(Content.text('Time?'))
          .toList();
      expect(chunks.last.text, 'Noon.');
      expect(env.server.requests, hasLength(2));
      for (final RecordedRequest request in env.server.requests) {
        expect(
          request.url.toString(),
          '$_base/templates/clock:templateStreamGenerateContent?alt=sse',
        );
      }
      expect(
        (_body(env.server.requests[1])['history']! as List<Object?>).length,
        3,
      );
      expect(chat.history, hasLength(4));
    });

    test('a plain template function call is returned to the app', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.json(
            _callReply('weather', <String, Object?>{'city': 'Cluj'}),
          ),
        ),
      );
      final ChatSession chat = env
          .googleAI()
          .templateGenerativeModel(
            tools: <TemplateTool>[
              TemplateTool.functionDeclarations(
                const <TemplateFunctionDeclaration>[
                  TemplateFunctionDeclaration('weather'),
                ],
              ),
            ],
          )
          .startChat('t');
      final GenerateContentResponse response = await chat.sendMessage(
        Content.text('Weather?'),
      );
      expect(response.functionCalls.single.name, 'weather');
      expect(env.server.requests, hasLength(1));
    });

    test('generateContent does not run automatic functions', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.json(_callReply('now', <String, Object?>{})),
        ),
      );
      int runs = 0;
      final GenerateContentResponse response = await env
          .googleAI()
          .templateGenerativeModel(
            tools: <TemplateTool>[
              TemplateTool.functionDeclarations(<TemplateFunctionDeclaration>[
                TemplateAutoFunctionDeclaration(
                  'now',
                  callable: (Map<String, Object?> args) {
                    runs++;
                    return <String, Object?>{};
                  },
                ),
              ]),
            ],
          )
          .generateContent('t');
      expect(response.functionCalls.single.name, 'now');
      expect(runs, 0);
    });
  });

  group('argument checks, before anything is sent', () {
    late AiTestEnv env;
    late TemplateGenerativeModel model;

    setUp(() {
      env = AiTestEnv();
      model = env.googleAI().templateGenerativeModel();
    });

    test('startChat checks the id, the inputs, the history and maxTurns', () {
      expect(() => model.startChat('a/b'), throwsArgumentError);
      expect(
        () => model.startChat('t', inputs: <String, Object?>{'x': double.nan}),
        throwsArgumentError,
      );
      expect(
        () => model.startChat(
          't',
          history: <Content>[
            Content.model(const <Part>[TextPart('x')]),
          ],
        ),
        throwsArgumentError,
      );
      expect(() => model.startChat('t', maxTurns: 0), throwsArgumentError);
      expect(env.server.requests, isEmpty);
    });

    test(
      'templateGenerativeModel checks the tools and the tool configuration',
      () {
        expect(
          () => env.googleAI().templateGenerativeModel(
            tools: <TemplateTool>[
              TemplateTool.functionDeclarations(<TemplateFunctionDeclaration>[
                TemplateFunctionDeclaration(
                  'f',
                  parameters: Schema.object(
                    properties: const <String, Schema>{
                      'x': Schema.number(minimum: double.infinity),
                    },
                  ),
                ),
              ]),
            ],
          ),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => e.name,
              'name',
              startsWith('tools[0]'),
            ),
          ),
        );
        expect(
          () => env.googleAI().templateGenerativeModel(
            toolConfig: const TemplateToolConfig(
              retrievalConfig: RetrievalConfig(
                latLng: LatLng(latitude: double.nan, longitude: 0),
              ),
            ),
          ),
          throwsArgumentError,
        );
      },
    );

    test('a message breaking the chat rules throws', () {
      final ChatSession chat = model.startChat('t');
      expect(
        () => chat.sendMessage(Content.model(const <Part>[TextPart('x')])),
        throwsArgumentError,
      );
      expect(env.server.requests, isEmpty);
    });
  });

  group('Schema.toJsonSchema', () {
    test('writes JSON Schema as the iOS SDK does', () {
      final Schema schema = Schema.object(
        properties: <String, Schema>{
          'n': Schema.integer(format: 'int32', minimum: 1, maximum: 9),
          'list': Schema.array(
            items: Schema.boolean(nullable: true),
            minItems: 1,
          ),
          'either': Schema.anyOf(
            schemas: const <Schema>[Schema.string(), Schema.number()],
          ),
        },
        propertyOrdering: const <String>['n', 'list', 'either'],
        title: 'T',
      );
      expect(schema.toJsonSchema(), <String, Object?>{
        'type': 'object',
        'title': 'T',
        'properties': <String, Object?>{
          'n': <String, Object?>{
            'type': 'integer',
            'format': 'int32',
            'minimum': 1,
            'maximum': 9,
          },
          'list': <String, Object?>{
            'type': 'array',
            'items': <String, Object?>{
              'type': <Object?>['boolean', 'null'],
            },
            'minItems': 1,
          },
          'either': <String, Object?>{
            'anyOf': <Object?>[
              <String, Object?>{'type': 'string'},
              <String, Object?>{'type': 'number'},
            ],
          },
        },
        'required': <Object?>['n', 'list', 'either'],
        'additionalProperties': false,
        'propertyOrdering': <Object?>['n', 'list', 'either'],
      });
    });
  });

  test('a send after close fails with ai-closed', () async {
    final AiTestEnv env = AiTestEnv();
    final FirebaseAI ai = env.googleAI();
    final ChatSession chat = ai.templateGenerativeModel().startChat('t');
    await ai.close();
    await expectLater(
      chat.sendMessage(Content.text('Hi')),
      throwsA(
        isA<FirebaseAIException>().having(
          (FirebaseAIException e) => e.code,
          'code',
          'ai-closed',
        ),
      ),
    );
  });
}
