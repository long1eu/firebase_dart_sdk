// AI Logic specification v3, §3.2-3.4 and §5.3: the exact URL, headers and JSON of every request,
// per backend, with §6 row 12 ("count bodies per backend").
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_ai_dart/src/version.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support/fakes.dart';

final List<Content> _prompt = <Content>[Content.text('Say hi')];

/// `gl-dart/<first word of Platform.version> fire/<package version>`.
final String _apiClient =
    'gl-dart/${Platform.version.split(' ').first} fire/$packageVersion';

/// Answers every task of the model `ok` with a success.
FakeServer _okServer() => FakeServer(
  handler: routes(<String, ScriptedAnswer Function()>{
    'ok:generateContent': () => ScriptedAnswer.json(
      generateResponseJson(text: 'hello', finishReason: 'STOP'),
    ),
    'ok:streamGenerateContent': () => sseBody(<Object?>[
      generateResponseJson(text: 'hello', finishReason: 'STOP'),
    ]),
    'ok:countTokens': () =>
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

/// A model with a value for every optional request field the Gemini Developer API accepts.
GenerativeModel _fullModel(FirebaseAI ai) => ai.generativeModel(
  model: 'ok',
  systemInstruction: Content.system('Be brief.'),
  tools: <Tool>[
    Tool.functionDeclarations(<FunctionDeclaration>[
      FunctionDeclaration(
        'lookup',
        'Looks up a word.',
        parameters: Schema.object(
          properties: const <String, Schema>{'word': Schema.string()},
        ),
      ),
    ]),
    Tool.googleSearch(),
  ],
  toolConfig: const ToolConfig(
    functionCallingConfig: FunctionCallingConfig(
      mode: FunctionCallingMode.any,
      allowedFunctionNames: <String>['lookup'],
    ),
  ),
  safetySettings: const <SafetySetting>[
    SafetySetting(HarmCategory.harassment, HarmBlockThreshold.low),
  ],
  generationConfig: const GenerationConfig(
    temperature: 0.5,
    maxOutputTokens: 64,
  ),
);

const Map<String, Object?> _systemInstructionJson = <String, Object?>{
  'role': 'system',
  'parts': <Object?>[
    <String, Object?>{'text': 'Be brief.'},
  ],
};

const List<Object?> _toolsJson = <Object?>[
  <String, Object?>{
    'functionDeclarations': <Object?>[
      <String, Object?>{
        'name': 'lookup',
        'description': 'Looks up a word.',
        'parameters': <String, Object?>{
          'type': 'OBJECT',
          'properties': <String, Object?>{
            'word': <String, Object?>{'type': 'STRING'},
          },
          'required': <Object?>['word'],
        },
      },
    ],
  },
  <String, Object?>{'googleSearch': <String, Object?>{}},
];

const Map<String, Object?> _toolConfigJson = <String, Object?>{
  'functionCallingConfig': <String, Object?>{
    'mode': 'ANY',
    'allowedFunctionNames': <Object?>['lookup'],
  },
};

const List<Object?> _safetyJson = <Object?>[
  <String, Object?>{
    'category': 'HARM_CATEGORY_HARASSMENT',
    'threshold': 'BLOCK_LOW_AND_ABOVE',
  },
];

const Map<String, Object?> _generationConfigJson = <String, Object?>{
  'temperature': 0.5,
  'maxOutputTokens': 64,
};

const List<Object?> _promptJson = <Object?>[
  <String, Object?>{
    'role': 'user',
    'parts': <Object?>[
      <String, Object?>{'text': 'Say hi'},
    ],
  },
];

const Map<String, Object?> _fullGenerateJson = <String, Object?>{
  'contents': _promptJson,
  'systemInstruction': _systemInstructionJson,
  'tools': _toolsJson,
  'toolConfig': _toolConfigJson,
  'safetySettings': _safetyJson,
  'generationConfig': _generationConfigJson,
};

/// Checks the headers of a request sent without tokens on an app that allows data collection.
void _expectPlainHeaders(RecordedRequest request) {
  expect(request.method, 'POST');
  expect(request.headerNames, <String>{
    'content-type',
    'x-goog-api-key',
    'x-goog-api-client',
    'x-firebase-appid',
  });
  expect(request.header('content-type'), 'application/json');
  expect(request.header('x-goog-api-key'), fakeApiKey);
  expect(request.header('x-goog-api-client'), _apiClient);
  expect(request.header('x-firebase-appid'), fakeAppId);
}

void main() {
  group('exact URL, headers and JSON, Gemini Developer API', () {
    test('generateContent', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      await _fullModel(env.googleAI()).generateContent(_prompt);
      final RecordedRequest request = env.server.requests.single;
      expect(request.url, modelUrl('ok', 'generateContent'));
      expect(
        request.url.toString(),
        'http://127.0.0.1:1/v1beta/projects/demo/models/ok:generateContent',
      );
      _expectPlainHeaders(request);
      expect(request.json, _fullGenerateJson);
      expect(request.isAbortable, isTrue);
    });

    test('generateContentStream', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      await _fullModel(env.googleAI()).generateContentStream(_prompt).toList();
      final RecordedRequest request = env.server.requests.single;
      expect(
        request.url.toString(),
        'http://127.0.0.1:1/v1beta/projects/demo/models/ok:streamGenerateContent?alt=sse',
      );
      _expectPlainHeaders(request);
      expect(request.json, _fullGenerateJson);
      expect(request.isAbortable, isTrue);
    });

    test('countTokens', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      await _fullModel(env.googleAI()).countTokens(_prompt);
      final RecordedRequest request = env.server.requests.single;
      expect(
        request.url.toString(),
        'http://127.0.0.1:1/v1beta/projects/demo/models/ok:countTokens',
      );
      _expectPlainHeaders(request);
      expect(request.json, <String, Object?>{
        'generateContentRequest': <String, Object?>{
          'model': 'models/ok',
          'contents': <Object?>[
            <String, Object?>{
              'parts': <Object?>[
                <String, Object?>{'text': 'Say hi'},
              ],
            },
          ],
          'systemInstruction': _systemInstructionJson,
          'tools': _toolsJson,
          'toolConfig': _toolConfigJson,
          'safetySettings': _safetyJson,
          'generationConfig': _generationConfigJson,
        },
      });
    });

    test('a model with no settings sends only the contents', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      final GenerativeModel model = env.googleAI().generativeModel(model: 'ok');
      await model.generateContent(_prompt);
      await model.countTokens(_prompt);
      expect(env.server.requests[0].json, <String, Object?>{
        'contents': _promptJson,
      });
      expect(env.server.requests[1].json, <String, Object?>{
        'generateContentRequest': <String, Object?>{
          'model': 'models/ok',
          'contents': <Object?>[
            <String, Object?>{
              'parts': <Object?>[
                <String, Object?>{'text': 'Say hi'},
              ],
            },
          ],
        },
      });
    });

    test('the production origin by default', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      final FirebaseAI ai = FirebaseAI.googleAI(
        app: env.app,
        httpClient: env.server,
      );
      addTearDown(ai.close);
      await ai.generativeModel(model: 'ok').generateContent(_prompt);
      expect(
        env.server.requests.single.url.toString(),
        'https://firebasevertexai.googleapis.com/v1beta/projects/demo/models/ok:generateContent',
      );
    });
  });

  group('exact URL, headers and JSON, Agent Platform', () {
    for (final String location in <String>['global', 'us-central1']) {
      test('generateContent, stream and count in $location', () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final GenerativeModel model = _fullModel(
          env.agentPlatform(location: location),
        );
        await model.generateContent(_prompt);
        await model.generateContentStream(_prompt).toList();
        await model.countTokens(_prompt);
        final List<RecordedRequest> requests = env.server.requests;
        final String path =
            '/v1beta/projects/demo/locations/$location/publishers/google/models/ok';
        expect(
          requests[0].url.toString(),
          'http://127.0.0.1:1$path:generateContent',
        );
        expect(
          requests[1].url.toString(),
          'http://127.0.0.1:1$path:streamGenerateContent?alt=sse',
        );
        expect(
          requests[2].url.toString(),
          'http://127.0.0.1:1$path:countTokens',
        );
        expect(
          requests[0].url,
          modelUrl('ok', 'generateContent', location: location),
        );
        for (final RecordedRequest request in requests) {
          _expectPlainHeaders(request);
        }
        expect(requests[0].json, _fullGenerateJson);
        expect(requests[1].json, _fullGenerateJson);
        expect(requests[2].json, <String, Object?>{
          'contents': _promptJson,
          'systemInstruction': _systemInstructionJson,
          'tools': _toolsJson,
          'generationConfig': _generationConfigJson,
        });
      });
    }
  });

  group('count bodies per backend', () {
    final List<Content> conversation = <Content>[
      Content.text('first'),
      Content.model(const <Part>[TextPart('reply')]),
      Content.text('second'),
    ];

    test('count bodies per backend', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      final CountTokensResponse developer = await _fullModel(
        env.googleAI(),
      ).countTokens(conversation);
      final CountTokensResponse agent = await _fullModel(
        env.agentPlatform(),
      ).countTokens(conversation);
      expect(developer.totalTokens, 3);
      expect(agent.totalTokens, 3);
      final Map<String, Object?> developerBody =
          env.server.requests[0].json! as Map<String, Object?>;
      final Map<String, Object?> agentBody =
          env.server.requests[1].json! as Map<String, Object?>;

      expect(developerBody.keys, <String>['generateContentRequest']);
      final Map<String, Object?> nested =
          developerBody['generateContentRequest']! as Map<String, Object?>;
      expect(nested['model'], 'models/ok');
      expect(nested['contents'], <Object?>[
        for (final String text in <String>['first', 'reply', 'second'])
          <String, Object?>{
            'parts': <Object?>[
              <String, Object?>{'text': text},
            ],
          },
      ], reason: 'roles are removed on the Developer API');
      expect(nested['systemInstruction'], _systemInstructionJson);
      expect(nested['tools'], _toolsJson);
      expect(nested['toolConfig'], _toolConfigJson);
      expect(nested['safetySettings'], _safetyJson);
      expect(nested['generationConfig'], _generationConfigJson);

      expect(agentBody, <String, Object?>{
        'contents': <Object?>[
          <String, Object?>{
            'role': 'user',
            'parts': <Object?>[
              <String, Object?>{'text': 'first'},
            ],
          },
          <String, Object?>{
            'role': 'model',
            'parts': <Object?>[
              <String, Object?>{'text': 'reply'},
            ],
          },
          <String, Object?>{
            'role': 'user',
            'parts': <Object?>[
              <String, Object?>{'text': 'second'},
            ],
          },
        ],
        'systemInstruction': _systemInstructionJson,
        'tools': _toolsJson,
        'generationConfig': _generationConfigJson,
      });
      expect(agentBody.containsKey('model'), isFalse);
      expect(agentBody.containsKey('safetySettings'), isFalse);
      expect(agentBody.containsKey('toolConfig'), isFalse);
    });

    test('the generate body has no model field on either backend', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      await env
          .googleAI()
          .generativeModel(model: 'models/ok')
          .generateContent(conversation);
      await env
          .agentPlatform()
          .generativeModel(model: 'ok')
          .generateContent(conversation);
      for (final RecordedRequest request in env.server.requests) {
        final Map<String, Object?> body = request.json! as Map<String, Object?>;
        expect(body.keys, <String>['contents']);
        expect(
          (body['contents']! as List<Object?>).map(
            (Object? c) => (c! as Map)['role'],
          ),
          <String>['user', 'model', 'user'],
          reason: 'roles are kept in a generate body',
        );
      }
      expect(env.server.requests[0].url, modelUrl('ok', 'generateContent'));
    });
  });

  group('schemas', () {
    test('upper-case schema types', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      await env
          .googleAI()
          .generativeModel(model: 'ok')
          .generateContent(
            _prompt,
            generationConfig: GenerationConfig(
              responseMimeType: 'application/json',
              responseSchema: Schema.object(
                properties: <String, Schema>{
                  's': Schema.string(),
                  'e': Schema.enumString(enumValues: const <String>['a', 'b']),
                  'i': Schema.integer(format: 'int32'),
                  'n': Schema.number(),
                  'b': Schema.boolean(),
                  'l': Schema.array(items: Schema.string()),
                  'u': Schema.anyOf(
                    schemas: const <Schema>[Schema.string(), Schema.integer()],
                  ),
                },
              ),
            ),
          );
      final Map<String, Object?> config =
          (env.server.requests.single.json!
                  as Map<String, Object?>)['generationConfig']!
              as Map<String, Object?>;
      expect(config, <String, Object?>{
        'responseMimeType': 'application/json',
        'responseSchema': <String, Object?>{
          'type': 'OBJECT',
          'properties': <String, Object?>{
            's': <String, Object?>{'type': 'STRING'},
            'e': <String, Object?>{
              'type': 'STRING',
              'format': 'enum',
              'enum': <Object?>['a', 'b'],
            },
            'i': <String, Object?>{'type': 'INTEGER', 'format': 'int32'},
            'n': <String, Object?>{'type': 'NUMBER'},
            'b': <String, Object?>{'type': 'BOOLEAN'},
            'l': <String, Object?>{
              'type': 'ARRAY',
              'items': <String, Object?>{'type': 'STRING'},
            },
            'u': <String, Object?>{
              'anyOf': <Object?>[
                <String, Object?>{'type': 'STRING'},
                <String, Object?>{'type': 'INTEGER'},
              ],
            },
          },
          'required': <Object?>['s', 'e', 'i', 'n', 'b', 'l', 'u'],
        },
      });
    });

    test('required from optionalProperties', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      final Schema parameters = Schema.object(
        properties: <String, Schema>{
          'city': Schema.string(),
          'unit': Schema.enumString(enumValues: const <String>['C', 'F']),
          'days': Schema.integer(),
          'where': Schema.object(
            properties: const <String, Schema>{
              'lat': Schema.number(),
              'lng': Schema.number(),
            },
            optionalProperties: const <String>['lng'],
          ),
        },
        optionalProperties: const <String>['unit', 'days'],
      );
      await env
          .googleAI()
          .generativeModel(
            model: 'ok',
            tools: <Tool>[
              Tool.functionDeclarations(<FunctionDeclaration>[
                FunctionDeclaration(
                  'weather',
                  'The weather.',
                  parameters: parameters,
                ),
              ]),
            ],
          )
          .generateContent(_prompt);
      final List<Object?> tools =
          (env.server.requests.single.json! as Map<String, Object?>)['tools']!
              as List<Object?>;
      final Map<String, Object?> sent =
          (((tools.single! as Map<String, Object?>)['functionDeclarations']!
                          as List<Object?>)
                      .single!
                  as Map<String, Object?>)['parameters']!
              as Map<String, Object?>;
      expect(sent['required'], <Object?>['city', 'where']);
      expect(
        ((sent['properties']! as Map<String, Object?>)['where']!
            as Map<String, Object?>)['required'],
        <Object?>['lat'],
      );
      expect(sent.containsKey('optionalProperties'), isFalse);
    });

    test('an optional name that is not a property is an ArgumentError', () {
      expect(
        () => Schema.object(
          properties: const <String, Schema>{'a': Schema.string()},
          optionalProperties: const <String>['b'],
        ),
        throwsArgumentError,
      );
    });
  });

  group('SafetySetting.method', () {
    const List<SafetySetting> withMethod = <SafetySetting>[
      SafetySetting(
        HarmCategory.harassment,
        HarmBlockThreshold.low,
        HarmBlockMethod.severity,
      ),
    ];
    const String unsupportedMessage =
        'SafetySetting.method is not supported by the Gemini Developer API; use '
        'FirebaseAI.agentPlatform or remove it.';

    void expectUnsupported(Object error) {
      expect(error, isA<FirebaseAIException>());
      final FirebaseAIException exception = error as FirebaseAIException;
      expect(exception.code, 'unsupported');
      expect(exception.message, unsupportedMessage);
      expect(exception.httpStatus, isNull);
    }

    test(
      'a per-call method → unsupported on the Developer API, nothing sent',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
        );
        expectUnsupported(
          await _failure(
            model.generateContent(_prompt, safetySettings: withMethod),
          ),
        );
        Object? streamError;
        try {
          model.generateContentStream(_prompt, safetySettings: withMethod);
        } on Object catch (error) {
          streamError = error;
        }
        expect(
          streamError,
          isNotNull,
          reason: 'the stream method throws before it returns',
        );
        expectUnsupported(streamError!);
        expect(env.server.requests, isEmpty);
      },
    );

    test(
      'a model method → unsupported for every call kind on the Developer API',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
          safetySettings: withMethod,
        );
        expectUnsupported(await _failure(model.generateContent(_prompt)));
        expectUnsupported(await _failure(model.countTokens(_prompt)));
        Object? chatError;
        try {
          model.startChat();
        } on Object catch (error) {
          chatError = error;
        }
        expectUnsupported(chatError!);
        expect(env.server.requests, isEmpty);
      },
    );

    test('Agent Platform sends the method', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      await env
          .agentPlatform()
          .generativeModel(model: 'ok')
          .generateContent(_prompt, safetySettings: withMethod);
      expect(
        (env.server.requests.single.json!
            as Map<String, Object?>)['safetySettings'],
        <Object?>[
          <String, Object?>{
            'category': 'HARM_CATEGORY_HARASSMENT',
            'threshold': 'BLOCK_LOW_AND_ABOVE',
            'method': 'SEVERITY',
          },
        ],
      );
    });
  });

  group('per-call arguments replace the model\'s', () {
    test(
      'each given value replaces the model\'s; the rest are the model\'s',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final GenerativeModel model = _fullModel(env.googleAI());
        await model.generateContent(
          _prompt,
          generationConfig: const GenerationConfig(maxOutputTokens: 7),
          tools: <Tool>[Tool.codeExecution()],
        );
        await model
            .generateContentStream(
              _prompt,
              safetySettings: const <SafetySetting>[
                SafetySetting(HarmCategory.hateSpeech, HarmBlockThreshold.none),
              ],
              toolConfig: const ToolConfig(
                functionCallingConfig: FunctionCallingConfig(
                  mode: FunctionCallingMode.none,
                ),
              ),
            )
            .toList();
        await model.generateContent(_prompt);
        final List<RecordedRequest> requests = env.server.requests;
        expect(requests[0].json, <String, Object?>{
          ..._fullGenerateJson,
          'generationConfig': <String, Object?>{'maxOutputTokens': 7},
          'tools': <Object?>[
            <String, Object?>{'codeExecution': <String, Object?>{}},
          ],
        });
        expect(requests[1].json, <String, Object?>{
          ..._fullGenerateJson,
          'safetySettings': <Object?>[
            <String, Object?>{
              'category': 'HARM_CATEGORY_HATE_SPEECH',
              'threshold': 'BLOCK_NONE',
            },
          ],
          'toolConfig': <String, Object?>{
            'functionCallingConfig': <String, Object?>{'mode': 'NONE'},
          },
        });
        expect(
          requests[2].json,
          _fullGenerateJson,
          reason: 'the model\'s values are unchanged',
        );
      },
    );

    test(
      'a chat\'s settings replace the model\'s; its tools are the model\'s',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final ChatSession chat = _fullModel(
          env.googleAI(),
        ).startChat(generationConfig: const GenerationConfig(topK: 2));
        await chat.sendMessage(Content.text('Say hi'));
        expect(env.server.requests.single.json, <String, Object?>{
          ..._fullGenerateJson,
          'generationConfig': <String, Object?>{'topK': 2},
        });
      },
    );
  });

  group('X-Firebase-AppId', () {
    test(
      'present, then absent after setAutomaticDataCollectionEnabled(false) on the same '
      'instance',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
        );
        await model.generateContent(_prompt);
        await env.app.setAutomaticDataCollectionEnabled(false);
        await model.generateContent(_prompt);
        await model.generateContentStream(_prompt).toList();
        await model.countTokens(_prompt);
        await env.app.setAutomaticDataCollectionEnabled(true);
        await model.generateContent(_prompt);
        final List<RecordedRequest> requests = env.server.requests;
        expect(requests[0].header('X-Firebase-AppId'), fakeAppId);
        for (final RecordedRequest request in requests.sublist(1, 4)) {
          expect(request.headerNames, isNot(contains('x-firebase-appid')));
          expect(request.header('x-goog-api-key'), fakeApiKey);
        }
        expect(requests[4].header('X-Firebase-AppId'), fakeAppId);
      },
    );

    test('absent when appId fails isTokenText; the call proceeds', () async {
      final AiTestEnv env = AiTestEnv(
        app: newTestApp(appId: '1:1234567890:web:has space'),
        server: _okServer(),
      );
      final GenerateContentResponse response = await env
          .googleAI()
          .generativeModel(model: 'ok')
          .generateContent(_prompt);
      expect(response.text, 'hello');
      final RecordedRequest request = env.server.requests.single;
      expect(request.headerNames, <String>{
        'content-type',
        'x-goog-api-key',
        'x-goog-api-client',
      });
    });
  });

  test('the app identity goes to Google, not to another server', () async {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: fakeApiKey,
        appId: fakeAppId,
        projectId: demoProjectId,
        iosBundleId: 'com.example.app',
      ),
      name: 'ai-identity',
    );
    final AiTestEnv env = AiTestEnv(app: app, server: _okServer());
    final Uri production = Uri.parse('https://firebasevertexai.googleapis.com');
    for (final Uri? origin in <Uri?>[production, null]) {
      final GenerativeModel model = env
          .googleAI(serverOrigin: origin)
          .generativeModel(model: 'ok');
      await model.generateContent(_prompt);
      await model.generateContentStream(_prompt).toList();
      await model.countTokens(_prompt);
    }
    expect(
      env.server.requests.map(
        (RecordedRequest r) => r.header('X-Ios-Bundle-Identifier'),
      ),
      <String?>[for (int i = 0; i < 6; i++) i < 3 ? 'com.example.app' : null],
    );
  });

  group('x-goog-api-client', () {
    test('the exact x-goog-api-client', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      await env
          .googleAI()
          .generativeModel(model: 'ok')
          .generateContent(_prompt);
      final String? header = env.server.requests.single.header(
        'x-goog-api-client',
      );
      expect(header, _apiClient);
      expect(
        header,
        matches(
          RegExp(
            '^gl-dart/[0-9A-Za-z._-]+ fire/${RegExp.escape(packageVersion)}\$',
          ),
        ),
      );
    });
  });

  group('tokens and no platform claims', () {
    test(
      'with Auth and App Check the request carries exactly the §3.3 headers',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        env
          ..installAuth(FakeAuthProvider())
          ..appCheck = SessionOnlyAppCheck();
        await env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContent(_prompt);
        final RecordedRequest request = env.server.requests.single;
        expect(request.headerNames, <String>{
          'content-type',
          'x-goog-api-key',
          'x-goog-api-client',
          'x-firebase-appid',
          'x-firebase-appcheck',
          'authorization',
        });
        expect(request.header('authorization'), 'Firebase $fakeAuthToken');
        expect(request.header('x-firebase-appcheck'), fakeAppCheckToken);
      },
    );
  });

  group('the echo route', () {
    late HttpServer echo;

    setUp(() async {
      echo = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      echo.listen((HttpRequest request) async {
        await request.drain<void>();
        final Map<String, String> headers = <String, String>{};
        request.headers.forEach((String name, List<String> values) {
          headers[name.toLowerCase()] = values.join(', ');
        });
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(generateResponseJson(text: jsonEncode(headers))));
        await request.response.close();
      });
    });

    tearDown(() => echo.close(force: true));

    test('the echo route shows the §3.3 headers', () async {
      final AiTestEnv env = AiTestEnv();
      env
        ..installAuth(FakeAuthProvider())
        ..appCheck = SessionOnlyAppCheck();
      final http.Client client = http.Client();
      addTearDown(client.close);
      final GenerateContentResponse response = await env
          .googleAI(
            httpClient: client,
            serverOrigin: Uri.parse('http://127.0.0.1:${echo.port}'),
          )
          .generativeModel(model: 'echo')
          .generateContent(_prompt);
      final Map<String, Object?> seen =
          jsonDecode(response.text!) as Map<String, Object?>;
      expect(seen['content-type'], 'application/json');
      expect(seen['x-goog-api-key'], fakeApiKey);
      expect(seen['x-goog-api-client'], _apiClient);
      expect(seen['x-firebase-appid'], fakeAppId);
      expect(seen['x-firebase-appcheck'], fakeAppCheckToken);
      expect(seen['authorization'], 'Firebase $fakeAuthToken');
      for (final String claim in <String>[
        'x-android-package',
        'x-android-cert',
        'x-ios-bundle-identifier',
      ]) {
        expect(seen.containsKey(claim), isFalse, reason: claim);
      }
    });
  });

  group('generation configuration fields, per backend', () {
    /// Sends generate, stream and count on both backends with [config] on the model and returns the
    /// `generationConfig` of each of the six bodies: Developer API (generate, stream, count nested),
    /// then Agent Platform (generate, stream, count flat).
    Future<List<Object?>> sendAll(GenerationConfig config) async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      for (final FirebaseAI ai in <FirebaseAI>[
        env.googleAI(),
        env.agentPlatform(),
      ]) {
        final GenerativeModel model = ai.generativeModel(
          model: 'ok',
          generationConfig: config,
        );
        await model.generateContent(_prompt);
        await model.generateContentStream(_prompt).toList();
        await model.countTokens(_prompt);
      }
      final List<RecordedRequest> sent = env.server.requests;
      expect(sent, hasLength(6));
      return <Object?>[
        for (final (int index, RecordedRequest request) in sent.indexed)
          switch (index) {
            2 =>
              ((request.json!
                      as Map<String, Object?>)['generateContentRequest']!
                  as Map<String, Object?>)['generationConfig'],
            _ => (request.json! as Map<String, Object?>)['generationConfig'],
          },
      ];
    }

    Future<void> expectEverywhere(
      GenerationConfig config,
      Map<String, Object?> expected,
    ) async {
      final List<Object?> bodies = await sendAll(config);
      for (final (int index, Object? body) in bodies.indexed) {
        expect(body, expected, reason: 'request $index');
      }
    }

    group('thinking', () {
      test('a budget with includeThoughts', () async {
        await expectEverywhere(
          const GenerationConfig(
            thinkingConfig: ThinkingConfig.withThinkingBudget(
              1024,
              includeThoughts: true,
            ),
          ),
          <String, Object?>{
            'thinkingConfig': <String, Object?>{
              'thinkingBudget': 1024,
              'includeThoughts': true,
            },
          },
        );
      });

      test(
        'a budget of 0 and of -1 are written, includeThoughts false too',
        () async {
          await expectEverywhere(
            const GenerationConfig(
              thinkingConfig: ThinkingConfig.withThinkingBudget(
                0,
                includeThoughts: false,
              ),
            ),
            <String, Object?>{
              'thinkingConfig': <String, Object?>{
                'thinkingBudget': 0,
                'includeThoughts': false,
              },
            },
          );
          await expectEverywhere(
            const GenerationConfig(
              thinkingConfig: ThinkingConfig.withThinkingBudget(-1),
            ),
            <String, Object?>{
              'thinkingConfig': <String, Object?>{'thinkingBudget': -1},
            },
          );
        },
      );

      const Map<ThinkingLevel, String> levels = <ThinkingLevel, String>{
        ThinkingLevel.minimal: 'MINIMAL',
        ThinkingLevel.low: 'LOW',
        ThinkingLevel.medium: 'MEDIUM',
        ThinkingLevel.high: 'HIGH',
      };
      levels.forEach((ThinkingLevel level, String wire) {
        test('the level $wire has no budget', () async {
          await expectEverywhere(
            GenerationConfig(
              thinkingConfig: ThinkingConfig.withThinkingLevel(level),
            ),
            <String, Object?>{
              'thinkingConfig': <String, Object?>{'thinkingLevel': wire},
            },
          );
        });
      });

      test('a level with includeThoughts', () async {
        await expectEverywhere(
          const GenerationConfig(
            thinkingConfig: ThinkingConfig.withThinkingLevel(
              ThinkingLevel.low,
              includeThoughts: true,
            ),
          ),
          <String, Object?>{
            'thinkingConfig': <String, Object?>{
              'thinkingLevel': 'LOW',
              'includeThoughts': true,
            },
          },
        );
      });
    });

    group('image configuration', () {
      test('an aspect ratio and a size', () async {
        await expectEverywhere(
          const GenerationConfig(
            imageConfig: ImageConfig(aspectRatio: '16:9', imageSize: '2K'),
          ),
          <String, Object?>{
            'imageConfig': <String, Object?>{
              'aspectRatio': '16:9',
              'imageSize': '2K',
            },
          },
        );
      });

      test('one of the two, and a value the client does not know', () async {
        await expectEverywhere(
          const GenerationConfig(imageConfig: ImageConfig(imageSize: '512')),
          <String, Object?>{
            'imageConfig': <String, Object?>{'imageSize': '512'},
          },
        );
        await expectEverywhere(
          const GenerationConfig(imageConfig: ImageConfig(aspectRatio: '7:5')),
          <String, Object?>{
            'imageConfig': <String, Object?>{'aspectRatio': '7:5'},
          },
        );
      });
    });

    group('response modalities', () {
      test('every modality, in the order given', () async {
        await expectEverywhere(
          const GenerationConfig(
            responseModalities: <ResponseModality>[
              ResponseModality.text,
              ResponseModality.image,
              ResponseModality.audio,
            ],
          ),
          <String, Object?>{
            'responseModalities': <Object?>['TEXT', 'IMAGE', 'AUDIO'],
          },
        );
        await expectEverywhere(
          const GenerationConfig(
            responseModalities: <ResponseModality>[
              ResponseModality.audio,
              ResponseModality.text,
            ],
          ),
          <String, Object?>{
            'responseModalities': <Object?>['AUDIO', 'TEXT'],
          },
        );
      });

      test('an empty list is written, a null list is not', () async {
        await expectEverywhere(
          const GenerationConfig(responseModalities: <ResponseModality>[]),
          <String, Object?>{'responseModalities': <Object?>[]},
        );
        await expectEverywhere(
          const GenerationConfig(maxOutputTokens: 5),
          <String, Object?>{'maxOutputTokens': 5},
        );
      });
    });

    group('speech configuration', () {
      test('a language and a voice nest the voice name', () async {
        await expectEverywhere(
          const GenerationConfig(
            speechConfig: SpeechConfig(
              languageCode: 'ro-RO',
              voiceName: 'Kore',
            ),
          ),
          <String, Object?>{
            'speechConfig': <String, Object?>{
              'languageCode': 'ro-RO',
              'voiceConfig': <String, Object?>{
                'prebuiltVoiceConfig': <String, Object?>{'voiceName': 'Kore'},
              },
            },
          },
        );
      });

      test('a voice alone, a language alone, and neither', () async {
        await expectEverywhere(
          const GenerationConfig(speechConfig: SpeechConfig(voiceName: 'Puck')),
          <String, Object?>{
            'speechConfig': <String, Object?>{
              'voiceConfig': <String, Object?>{
                'prebuiltVoiceConfig': <String, Object?>{'voiceName': 'Puck'},
              },
            },
          },
        );
        await expectEverywhere(
          const GenerationConfig(
            speechConfig: SpeechConfig(languageCode: 'en-US'),
          ),
          <String, Object?>{
            'speechConfig': <String, Object?>{'languageCode': 'en-US'},
          },
        );
        await expectEverywhere(
          const GenerationConfig(speechConfig: SpeechConfig()),
          <String, Object?>{'speechConfig': <String, Object?>{}},
        );
      });
    });

    group('responseJsonSchema', () {
      test('is sent verbatim, beside the MIME type', () async {
        const Map<String, Object?> schema = <String, Object?>{
          r'$schema': 'http://json-schema.org/draft-07/schema#',
          'type': 'object',
          'properties': <String, Object?>{
            'title': <String, Object?>{'type': 'string', 'maxLength': 40},
            'tags': <String, Object?>{
              'type': 'array',
              'items': <String, Object?>{'type': 'string'},
            },
          },
          'required': <Object?>['title'],
          'additionalProperties': false,
        };
        await expectEverywhere(
          const GenerationConfig(
            responseMimeType: 'application/json',
            responseJsonSchema: JsonSchema(schema),
          ),
          <String, Object?>{
            'responseMimeType': 'application/json',
            'responseJsonSchema': schema,
          },
        );
      });

      test(
        'is not turned into a Schema: no upper-case types, no required',
        () async {
          final List<Object?> bodies = await sendAll(
            const GenerationConfig(
              responseJsonSchema: JsonSchema(<String, Object?>{
                'type': 'string',
                'enum': <Object?>['a', 'b'],
              }),
            ),
          );
          for (final Object? body in bodies) {
            expect(
              (body! as Map<String, Object?>)['responseJsonSchema'],
              <String, Object?>{
                'type': 'string',
                'enum': <Object?>['a', 'b'],
              },
            );
            expect(
              (body as Map<String, Object?>).containsKey('responseSchema'),
              isFalse,
            );
          }
        },
      );

      test('a responseSchema beside it is sent too', () async {
        final List<Object?> bodies = await sendAll(
          GenerationConfig(
            responseSchema: Schema.enumString(
              enumValues: const <String>['x', 'y'],
            ),
            responseJsonSchema: const JsonSchema(<String, Object?>{
              'type': 'string',
            }),
          ),
        );
        for (final Object? body in bodies) {
          expect(body, <String, Object?>{
            'responseSchema': <String, Object?>{
              'type': 'STRING',
              'format': 'enum',
              'enum': <Object?>['x', 'y'],
            },
            'responseJsonSchema': <String, Object?>{'type': 'string'},
          });
        }
      });
    });

    group('numbers keep their JSON form', () {
      test('topK and the counts are integers, the rest are doubles', () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        for (final FirebaseAI ai in <FirebaseAI>[
          env.googleAI(),
          env.agentPlatform(),
        ]) {
          final GenerativeModel model = ai.generativeModel(
            model: 'ok',
            generationConfig: const GenerationConfig(
              topK: 40,
              candidateCount: 1,
              maxOutputTokens: 100,
              topP: 1.0,
              temperature: 0.0,
              presencePenalty: 2.0,
              frequencyPenalty: -1.0,
            ),
          );
          await model.generateContent(_prompt);
          await model.generateContentStream(_prompt).toList();
          await model.countTokens(_prompt);
        }
        expect(env.server.requests, hasLength(6));
        for (final RecordedRequest request in env.server.requests) {
          final String body = request.body;
          expect(body, contains('"topK":40,'), reason: body);
          expect(body, isNot(contains('"topK":40.0')));
          expect(body, contains('"candidateCount":1,'));
          expect(body, contains('"maxOutputTokens":100,'));
          expect(body, contains('"topP":1.0,'));
          expect(body, contains('"temperature":0.0,'));
          expect(body, contains('"presencePenalty":2.0,'));
          expect(body, contains('"frequencyPenalty":-1.0'));
        }
      });

      test('a per-call configuration keeps them too', () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        await env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContent(
              _prompt,
              generationConfig: const GenerationConfig(topK: 1, topP: 0.0),
            );
        final String body = env.server.requests.single.body;
        expect(body, contains('"topP":0.0,"topK":1}'));
        expect(body, isNot(contains('"topK":1.0')));
      });
    });
  });

  group('tools and tool configuration, per backend', () {
    /// Sends the three calls on both backends and returns the six JSON bodies (same order as above).
    Future<List<Map<String, Object?>>> sendAll({
      List<Tool>? tools,
      ToolConfig? toolConfig,
    }) async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      for (final FirebaseAI ai in <FirebaseAI>[
        env.googleAI(),
        env.agentPlatform(),
      ]) {
        final GenerativeModel model = ai.generativeModel(
          model: 'ok',
          tools: tools,
          toolConfig: toolConfig,
        );
        await model.generateContent(_prompt);
        await model.generateContentStream(_prompt).toList();
        await model.countTokens(_prompt);
      }
      return <Map<String, Object?>>[
        for (final RecordedRequest request in env.server.requests)
          request.json! as Map<String, Object?>,
      ];
    }

    /// Expects [tools] and [toolConfig] (each null: absent) in the generate and stream bodies of
    /// both backends and the Developer API count body, and no `toolConfig` in the Agent Platform
    /// count body.
    void expectShape(
      List<Map<String, Object?>> bodies, {
      required Object? tools,
      required Object? toolConfig,
    }) {
      Map<String, Object?> nested(Map<String, Object?> body) =>
          body['generateContentRequest']! as Map<String, Object?>;
      for (final int index in <int>[0, 1, 3, 4]) {
        expect(bodies[index]['tools'], tools, reason: 'request $index');
        expect(
          bodies[index]['toolConfig'],
          toolConfig,
          reason: 'request $index',
        );
      }
      expect(nested(bodies[2])['tools'], tools);
      expect(nested(bodies[2])['toolConfig'], toolConfig);
      expect(bodies[5]['tools'], tools);
      expect(bodies[5].containsKey('toolConfig'), isFalse);
    }

    test('the four built-in tools are empty objects', () async {
      final List<Map<String, Object?>> bodies = await sendAll(
        tools: <Tool>[
          Tool.googleSearch(),
          Tool.codeExecution(),
          Tool.urlContext(),
          Tool.googleMaps(),
        ],
      );
      expectShape(
        bodies,
        tools: <Object?>[
          <String, Object?>{'googleSearch': <String, Object?>{}},
          <String, Object?>{'codeExecution': <String, Object?>{}},
          <String, Object?>{'urlContext': <String, Object?>{}},
          <String, Object?>{'googleMaps': <String, Object?>{}},
        ],
        toolConfig: null,
      );
    });

    test('a retrieval configuration with a position and a language', () async {
      final List<Map<String, Object?>> bodies = await sendAll(
        tools: <Tool>[Tool.googleMaps()],
        toolConfig: const ToolConfig(
          retrievalConfig: RetrievalConfig(
            latLng: LatLng(latitude: 46.77, longitude: 23.59),
            languageCode: 'ro',
          ),
        ),
      );
      expectShape(
        bodies,
        tools: <Object?>[
          <String, Object?>{'googleMaps': <String, Object?>{}},
        ],
        toolConfig: <String, Object?>{
          'retrievalConfig': <String, Object?>{
            'latLng': <String, Object?>{'latitude': 46.77, 'longitude': 23.59},
            'languageCode': 'ro',
          },
        },
      );
    });

    test(
      'a retrieval configuration with a language only, and with a position only',
      () async {
        expectShape(
          await sendAll(
            toolConfig: const ToolConfig(
              retrievalConfig: RetrievalConfig(languageCode: 'en'),
            ),
          ),
          tools: null,
          toolConfig: <String, Object?>{
            'retrievalConfig': <String, Object?>{'languageCode': 'en'},
          },
        );
        expectShape(
          await sendAll(
            toolConfig: const ToolConfig(
              retrievalConfig: RetrievalConfig(
                latLng: LatLng(latitude: -33.5, longitude: 151.25),
              ),
            ),
          ),
          tools: null,
          toolConfig: <String, Object?>{
            'retrievalConfig': <String, Object?>{
              'latLng': <String, Object?>{
                'latitude': -33.5,
                'longitude': 151.25,
              },
            },
          },
        );
      },
    );

    const Map<FunctionCallingMode, String> modes =
        <FunctionCallingMode, String>{
          FunctionCallingMode.auto: 'AUTO',
          FunctionCallingMode.any: 'ANY',
          FunctionCallingMode.none: 'NONE',
        };
    modes.forEach((FunctionCallingMode mode, String wire) {
      test('the function calling mode $wire', () async {
        expectShape(
          await sendAll(
            toolConfig: ToolConfig(
              functionCallingConfig: FunctionCallingConfig(mode: mode),
            ),
          ),
          tools: null,
          toolConfig: <String, Object?>{
            'functionCallingConfig': <String, Object?>{'mode': wire},
          },
        );
      });
    });

    test('function calling and retrieval together', () async {
      expectShape(
        await sendAll(
          toolConfig: const ToolConfig(
            functionCallingConfig: FunctionCallingConfig(
              mode: FunctionCallingMode.any,
              allowedFunctionNames: <String>['a', 'b'],
            ),
            retrievalConfig: RetrievalConfig(languageCode: 'de'),
          ),
        ),
        tools: null,
        toolConfig: <String, Object?>{
          'functionCallingConfig': <String, Object?>{
            'mode': 'ANY',
            'allowedFunctionNames': <Object?>['a', 'b'],
          },
          'retrievalConfig': <String, Object?>{'languageCode': 'de'},
        },
      );
    });

    test('an empty list of tools is written as an empty list', () async {
      final List<Map<String, Object?>> bodies = await sendAll(tools: <Tool>[]);
      expectShape(bodies, tools: <Object?>[], toolConfig: null);
    });
  });

  group('part bodies', () {
    // 00 01 02 FA FB.
    final Uint8List bytes = Uint8List.fromList(<int>[0, 1, 2, 250, 251]);
    const String base64Bytes = 'AAEC+vs=';

    final List<Content> conversation = <Content>[
      Content.multi(<Part>[
        const TextPart('what is this'),
        InlineDataPart('image/png', bytes),
        const FileData('application/pdf', 'gs://bucket/doc.pdf'),
      ]),
      Content.model(const <Part>[
        FunctionCall(
          'lookup',
          <String, Object?>{'word': 'dart'},
          id: 'call-1',
          thoughtSignature: 'sig-1',
        ),
        ExecutableCodePart(language: CodeLanguage.python, code: 'print(1)'),
        CodeExecutionResultPart(outcome: CodeOutcome.ok, output: '1'),
        TextPart('thinking', isThought: true),
      ]),
      Content.functionResponse('lookup', const <String, Object?>{
        'result': 'a language',
      }, id: 'call-1'),
      Content(ContentRole.function, const <Part>[
        FunctionResponse('lookup', <String, Object?>{'ok': true, 'n': 2}),
      ]),
      Content.inlineData('audio/wav', bytes),
      Content(null, const <Part>[
        UnknownPart(<String, Object?>{
          'videoMetadata': <String, Object?>{'startOffset': '1s'},
          'thoughtSignature': 'sig-2',
        }),
      ]),
    ];

    final List<List<Object?>> partsJson = <List<Object?>>[
      <Object?>[
        <String, Object?>{'text': 'what is this'},
        <String, Object?>{
          'inlineData': <String, Object?>{
            'mimeType': 'image/png',
            'data': base64Bytes,
          },
        },
        <String, Object?>{
          'fileData': <String, Object?>{
            'mimeType': 'application/pdf',
            'fileUri': 'gs://bucket/doc.pdf',
          },
        },
      ],
      <Object?>[
        <String, Object?>{
          'functionCall': <String, Object?>{
            'id': 'call-1',
            'name': 'lookup',
            'args': <String, Object?>{'word': 'dart'},
          },
          'thoughtSignature': 'sig-1',
        },
        <String, Object?>{
          'executableCode': <String, Object?>{
            'language': 'PYTHON',
            'code': 'print(1)',
          },
        },
        <String, Object?>{
          'codeExecutionResult': <String, Object?>{
            'outcome': 'OUTCOME_OK',
            'output': '1',
          },
        },
        <String, Object?>{'text': 'thinking', 'thought': true},
      ],
      <Object?>[
        <String, Object?>{
          'functionResponse': <String, Object?>{
            'id': 'call-1',
            'name': 'lookup',
            'response': <String, Object?>{'result': 'a language'},
          },
        },
      ],
      <Object?>[
        <String, Object?>{
          'functionResponse': <String, Object?>{
            'name': 'lookup',
            'response': <String, Object?>{'ok': true, 'n': 2},
          },
        },
      ],
      <Object?>[
        <String, Object?>{
          'inlineData': <String, Object?>{
            'mimeType': 'audio/wav',
            'data': base64Bytes,
          },
        },
      ],
      <Object?>[
        <String, Object?>{
          'videoMetadata': <String, Object?>{'startOffset': '1s'},
          'thoughtSignature': 'sig-2',
        },
      ],
    ];

    const List<String?> roles = <String?>[
      'user',
      'model',
      'user',
      'function',
      'user',
      null,
    ];

    List<Object?> contentsJson({required bool withRoles}) => <Object?>[
      for (final (int index, List<Object?> parts) in partsJson.indexed)
        <String, Object?>{
          if (withRoles && roles[index] != null) 'role': roles[index],
          'parts': parts,
        },
    ];

    test('generate and stream send every part kind on both backends', () async {
      final AiTestEnv env = AiTestEnv(server: _okServer());
      for (final FirebaseAI ai in <FirebaseAI>[
        env.googleAI(),
        env.agentPlatform(),
      ]) {
        final GenerativeModel model = ai.generativeModel(model: 'ok');
        await model.generateContent(conversation);
        await model.generateContentStream(conversation).toList();
      }
      expect(env.server.requests, hasLength(4));
      for (final RecordedRequest request in env.server.requests) {
        expect(request.json, <String, Object?>{
          'contents': contentsJson(withRoles: true),
        });
      }
    });

    test(
      'count: roles are removed on the Developer API only, parts are the same',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        await env
            .googleAI()
            .generativeModel(model: 'ok')
            .countTokens(conversation);
        await env
            .agentPlatform()
            .generativeModel(model: 'ok')
            .countTokens(conversation);
        final Map<String, Object?> developer =
            env.server.requests[0].json! as Map<String, Object?>;
        expect(developer, <String, Object?>{
          'generateContentRequest': <String, Object?>{
            'model': 'models/ok',
            'contents': contentsJson(withRoles: false),
          },
        });
        expect(env.server.requests[1].json, <String, Object?>{
          'contents': contentsJson(withRoles: true),
        });
      },
    );

    test(
      'a chat send writes the function response of a tool round trip',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        final ChatSession chat = env
            .googleAI()
            .generativeModel(model: 'ok')
            .startChat(
              history: <Content>[
                Content.text('weather?'),
                Content.model(const <Part>[
                  FunctionCall('weather', <String, Object?>{
                    'city': 'Cluj',
                  }, id: 'w1'),
                ]),
              ],
            );
        await chat.sendMessage(
          Content.functionResponses(const <FunctionResponse>[
            FunctionResponse('weather', <String, Object?>{'temp': 3}, id: 'w1'),
          ]),
        );
        final List<Object?> contents =
            (env.server.requests.single.json!
                    as Map<String, Object?>)['contents']!
                as List<Object?>;
        expect(contents, hasLength(3));
        expect(contents[1], <String, Object?>{
          'role': 'model',
          'parts': <Object?>[
            <String, Object?>{
              'functionCall': <String, Object?>{
                'id': 'w1',
                'name': 'weather',
                'args': <String, Object?>{'city': 'Cluj'},
              },
            },
          ],
        });
        expect(contents[2], <String, Object?>{
          'role': 'user',
          'parts': <Object?>[
            <String, Object?>{
              'functionResponse': <String, Object?>{
                'id': 'w1',
                'name': 'weather',
                'response': <String, Object?>{'temp': 3},
              },
            },
          ],
        });
      },
    );

    test(
      'thought is written only when true, the signature when present',
      () async {
        final AiTestEnv env = AiTestEnv(server: _okServer());
        await env.googleAI().generativeModel(model: 'ok').generateContent(
          <Content>[
            Content.multi(const <Part>[
              TextPart('a', isThought: false),
              TextPart('b', isThought: true, thoughtSignature: 's'),
              TextPart('c', thoughtSignature: 's2'),
            ]),
          ],
        );
        final Map<String, Object?> content =
            ((env.server.requests.single.json!
                            as Map<String, Object?>)['contents']!
                        as List<Object?>)
                    .single!
                as Map<String, Object?>;
        expect(content['parts'], <Object?>[
          <String, Object?>{'text': 'a'},
          <String, Object?>{
            'text': 'b',
            'thought': true,
            'thoughtSignature': 's',
          },
          <String, Object?>{'text': 'c', 'thoughtSignature': 's2'},
        ]);
      },
    );
  });
}
