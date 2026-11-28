// The local checks of §5.3 and nothing more: every check throws before anything is sent, the stream
// methods throw synchronously, and a value that cannot be encoded is an ArgumentError that names the wire
// path and never holds the value.
import 'dart:convert';
import 'dart:typed_data';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const String _marker = 'MARKER-NOT-FOR-MESSAGES';

const String _okBody =
    '{"candidates":[{"content":{"role":"model","parts":[{"text":"ok"}]},'
    '"finishReason":"STOP"}]}';

int _appCounter = 0;

/// A Gemini Developer API (or Agent Platform) client whose HTTP client records every request.
final class _Rig {
  _Rig({bool agentPlatform = false}) {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'test-api-key-marker',
        appId: '1:123:web:abc',
        projectId: 'demo-test',
      ),
      name: 'ai-validation-${_appCounter++}',
    );
    final http.Client client = MockClient((http.Request request) async {
      requests.add(request);
      return http.Response(
        _okBody,
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    });
    final Uri origin = Uri.parse('http://127.0.0.1:1');
    ai = agentPlatform
        ? FirebaseAI.agentPlatform(
            app: app,
            httpClient: client,
            serverOrigin: origin,
          )
        : FirebaseAI.googleAI(
            app: app,
            httpClient: client,
            serverOrigin: origin,
          );
    this.app = app;
  }

  late final FirebaseApp app;
  late final FirebaseAI ai;
  final List<http.Request> requests = <http.Request>[];

  GenerativeModel model({
    GenerationConfig? generationConfig,
    List<SafetySetting>? safetySettings,
  }) => ai.generativeModel(
    model: 'gemini-test',
    generationConfig: generationConfig,
    safetySettings: safetySettings,
  );

  Future<void> close() async {
    await ai.close();
    await app.delete();
  }
}

/// An object `jsonEncode` cannot write; its text holds [_marker] so a leak shows.
final class _Unencodable {
  @override
  String toString() => _marker;
}

final class _ThrowingToJson {
  Object toJson() => throw StateError(_marker);

  @override
  String toString() => _marker;
}

Matcher _argumentErrorAt(Object path, {bool noMarker = true}) =>
    isA<ArgumentError>()
        .having((ArgumentError e) => e.name, 'name', path)
        .having(
          (ArgumentError e) => '${e.message} $e',
          'message and text',
          noMarker ? isNot(contains(_marker)) : anything,
        );

List<Content> _text([String text = 'Hello']) => <Content>[Content.text(text)];

List<Content> _withArgs(Map<String, Object?> args) => <Content>[
  Content('user', <Part>[FunctionCall('f', args)]),
];

void main() {
  late _Rig rig;

  setUp(() => rig = _Rig());
  tearDown(() => rig.close());

  /// Runs [prompt] through the three prompt methods and expects [matcher] from each; the stream method
  /// throws before it returns, and nothing is sent.
  void refusesPrompt(
    String name,
    List<Content> Function() prompt,
    Matcher matcher,
  ) {
    test(name, () async {
      final GenerativeModel model = rig.model();
      await expectLater(model.generateContent(prompt()), throwsA(matcher));
      expect(() => model.generateContentStream(prompt()), throwsA(matcher));
      await expectLater(model.countTokens(prompt()), throwsA(matcher));
      expect(rig.requests, isEmpty);
    });
  }

  group('prompt', () {
    refusesPrompt('an empty prompt', () => <Content>[], isA<ArgumentError>());
    refusesPrompt(
      'a content without parts',
      () => <Content>[const Content('user', <Part>[])],
      isA<ArgumentError>(),
    );
    refusesPrompt(
      'the second content without parts',
      () => <Content>[Content.text('a'), const Content('model', <Part>[])],
      isA<ArgumentError>(),
    );
    refusesPrompt(
      'a system content names systemInstruction',
      () => <Content>[Content.system('Be brief.')],
      isA<ArgumentError>().having(
        (ArgumentError e) => '${e.message}',
        'message',
        contains('systemInstruction'),
      ),
    );
    for (final String role in <String>['assistant', 'USER', '', 'tool']) {
      refusesPrompt(
        'the role "$role" is outside the set',
        () => <Content>[
          Content(role, const <Part>[TextPart('x')]),
        ],
        isA<ArgumentError>(),
      );
    }

    for (final String? role in <String?>['user', 'model', 'function', null]) {
      test('the role $role is accepted', () async {
        await rig.model().generateContent(<Content>[
          Content(role, const <Part>[TextPart('x')]),
        ]);
        expect(rig.requests, hasLength(1));
        final Map<String, Object?> body =
            jsonDecode(rig.requests.single.body) as Map<String, Object?>;
        final Map<String, Object?> content =
            (body['contents'] as List<Object?>).single as Map<String, Object?>;
        expect(content['role'], role);
      });
    }

    test(
      'a negative timeout of one call is refused, a stream throws at once',
      () async {
        final GenerativeModel model = rig.model();
        const Duration negative = Duration(milliseconds: -1);
        await expectLater(
          model.generateContent(_text(), timeout: negative),
          throwsArgumentError,
        );
        expect(
          () => model.generateContentStream(_text(), timeout: negative),
          throwsArgumentError,
        );
        await expectLater(
          model.countTokens(_text(), timeout: negative),
          throwsArgumentError,
        );
        expect(
          () => model.startChat().sendMessageStream(
            Content.text('x'),
            timeout: negative,
          ),
          throwsArgumentError,
        );
        await expectLater(
          model.startChat().sendMessage(Content.text('x'), timeout: negative),
          throwsArgumentError,
        );
        expect(rig.requests, isEmpty);
      },
    );

    group(
      'a refused call with an abort trigger that fails leaves no unhandled error',
      () {
        // Each call gets its own trigger: a shared one is marked handled by the first call.
        Future<void> trigger() => Future<void>.error(StateError('trigger'));
        const Content empty = Content('user', <Part>[]);

        test('generateContent', () async {
          await expectLater(
            rig.model().generateContent(<Content>[], abortTrigger: trigger()),
            throwsArgumentError,
          );
          await pumpEventQueue();
        });

        test('generateContentStream', () async {
          expect(
            () => rig.model().generateContentStream(
              <Content>[],
              abortTrigger: trigger(),
            ),
            throwsArgumentError,
          );
          await pumpEventQueue();
        });

        test('countTokens', () async {
          await expectLater(
            rig.model().countTokens(<Content>[], abortTrigger: trigger()),
            throwsArgumentError,
          );
          await pumpEventQueue();
        });

        test('sendMessage', () async {
          await expectLater(
            rig.model().startChat().sendMessage(empty, abortTrigger: trigger()),
            throwsArgumentError,
          );
          await pumpEventQueue();
        });

        test('sendMessageStream', () async {
          expect(
            () => rig.model().startChat().sendMessageStream(
              empty,
              abortTrigger: trigger(),
            ),
            throwsArgumentError,
          );
          await pumpEventQueue();
        });

        test('a call on a closed instance', () async {
          final GenerativeModel model = rig.model();
          await rig.ai.close();
          await expectLater(
            model.generateContent(_text(), abortTrigger: trigger()),
            throwsA(
              isA<FirebaseAIException>().having(
                (FirebaseAIException e) => e.code,
                'code',
                'ai-closed',
              ),
            ),
          );
          await pumpEventQueue();
          expect(rig.requests, isEmpty);
        });
      },
    );
  });

  group('nothing more than §5.3 is checked', () {
    final Map<String, Future<void> Function(GenerativeModel)>
    accepted = <String, Future<void> Function(GenerativeModel)>{
      'an out-of-range temperature': (GenerativeModel m) => m.generateContent(
        _text(),
        generationConfig: const GenerationConfig(temperature: 100.0),
      ),
      'a negative topP and topK': (GenerativeModel m) => m.generateContent(
        _text(),
        generationConfig: const GenerationConfig(topP: -1.0, topK: -5),
      ),
      'a zero candidate count and a negative output limit':
          (GenerativeModel m) => m.generateContent(
            _text(),
            generationConfig: const GenerationConfig(
              candidateCount: 0,
              maxOutputTokens: -1,
            ),
          ),
      'an empty list of stop sequences': (GenerativeModel m) =>
          m.generateContent(
            _text(),
            generationConfig: const GenerationConfig(stopSequences: <String>[]),
          ),
      'an empty text part': (GenerativeModel m) =>
          m.generateContent(<Content>[Content.text('')]),
      'inline data with no bytes and no MIME type': (GenerativeModel m) =>
          m.generateContent(<Content>[
            Content.multi(<Part>[InlineDataPart('', Uint8List(0))]),
          ]),
      'a long text': (GenerativeModel m) =>
          m.generateContent(_text('x' * 200000)),
      'an empty list of safety settings': (GenerativeModel m) =>
          m.generateContent(_text(), safetySettings: <SafetySetting>[]),
      'an empty list of tools': (GenerativeModel m) =>
          m.generateContent(_text(), tools: <Tool>[]),
      'a function declaration without parameters': (GenerativeModel m) =>
          m.generateContent(
            _text(),
            tools: <Tool>[
              Tool.functionDeclarations(<FunctionDeclaration>[
                const FunctionDeclaration('f', ''),
              ]),
            ],
          ),
      'an out-of-range latitude': (GenerativeModel m) => m.generateContent(
        _text(),
        toolConfig: const ToolConfig(
          retrievalConfig: RetrievalConfig(
            latLng: LatLng(latitude: 1000, longitude: -1000),
          ),
        ),
      ),
      'a zero timeout is not negative': (GenerativeModel m) async {
        try {
          await m.generateContent(_text(), timeout: Duration.zero);
        } on FirebaseAIException {
          // The deadline passes at once; only the argument check is under test.
        }
      },
    };
    accepted.forEach((
      String name,
      Future<void> Function(GenerativeModel) call,
    ) {
      test(name, () async {
        await call(rig.model());
      });
    });

    test(
      'a model-level value is checked at the call, not at generativeModel',
      () async {
        final GenerativeModel model = rig.model(
          generationConfig: const GenerationConfig(temperature: double.nan),
        );
        await expectLater(
          model.generateContent(_text()),
          throwsA(
            _argumentErrorAt('generationConfig.temperature', noMarker: false),
          ),
        );
        expect(rig.requests, isEmpty);
      },
    );
  });

  group('non-finite numbers', () {
    const Map<String, GenerationConfig> configs = <String, GenerationConfig>{
      'temperature NaN': GenerationConfig(temperature: double.nan),
      'temperature infinity': GenerationConfig(temperature: double.infinity),
      'topP negative infinity': GenerationConfig(topP: double.negativeInfinity),
      'presencePenalty NaN': GenerationConfig(presencePenalty: double.nan),
      'frequencyPenalty infinity': GenerationConfig(
        frequencyPenalty: double.infinity,
      ),
    };
    const Map<String, String> names = <String, String>{
      'temperature NaN': 'generationConfig.temperature',
      'temperature infinity': 'generationConfig.temperature',
      'topP negative infinity': 'generationConfig.topP',
      'presencePenalty NaN': 'generationConfig.presencePenalty',
      'frequencyPenalty infinity': 'generationConfig.frequencyPenalty',
    };
    configs.forEach((String name, GenerationConfig config) {
      test('$name in the generation configuration', () async {
        final Matcher matcher = _argumentErrorAt(names[name]!, noMarker: false);
        final GenerativeModel model = rig.model();
        await expectLater(
          model.generateContent(_text(), generationConfig: config),
          throwsA(matcher),
        );
        expect(
          () => model.generateContentStream(_text(), generationConfig: config),
          throwsA(matcher),
        );
        expect(
          () => model.startChat(generationConfig: config),
          throwsA(matcher),
        );
        expect(rig.requests, isEmpty);
      });
    });

    final Map<String, (GenerationConfig, String)> schemas =
        <String, (GenerationConfig, String)>{
          'a schema minimum': (
            GenerationConfig(
              responseSchema: Schema.number(minimum: double.nan),
            ),
            'generationConfig.responseSchema.minimum',
          ),
          'a schema maximum': (
            GenerationConfig(
              responseSchema: Schema.number(maximum: double.infinity),
            ),
            'generationConfig.responseSchema.maximum',
          ),
          'a property of an object schema': (
            GenerationConfig(
              responseSchema: Schema.object(
                properties: <String, Schema>{
                  'n': Schema.number(maximum: double.infinity),
                },
              ),
            ),
            'generationConfig.responseSchema.properties[n].maximum',
          ),
          'the items of an array schema': (
            GenerationConfig(
              responseSchema: Schema.array(
                items: Schema.number(minimum: double.nan),
              ),
            ),
            'generationConfig.responseSchema.items.minimum',
          ),
          'an anyOf schema': (
            GenerationConfig(
              responseSchema: Schema.anyOf(
                schemas: <Schema>[Schema.number(minimum: double.nan)],
              ),
            ),
            'generationConfig.responseSchema.anyOf[0].minimum',
          ),
          'a JSON schema': (
            const GenerationConfig(
              responseJsonSchema: JsonSchema(<String, Object?>{
                'minimum': double.nan,
              }),
            ),
            'generationConfig.responseJsonSchema.minimum',
          ),
        };
    schemas.forEach((String name, (GenerationConfig, String) entry) {
      test('NaN or infinity in $name', () async {
        final (GenerationConfig config, String path) = entry;
        await expectLater(
          rig.model().generateContent(_text(), generationConfig: config),
          throwsA(_argumentErrorAt(path, noMarker: false)),
        );
        expect(rig.requests, isEmpty);
      });
    });

    test('a latitude in the tool configuration', () async {
      const ToolConfig config = ToolConfig(
        retrievalConfig: RetrievalConfig(
          latLng: LatLng(latitude: double.nan, longitude: 0),
        ),
      );
      await expectLater(
        rig.model().generateContent(_text(), toolConfig: config),
        throwsA(
          _argumentErrorAt(
            'toolConfig.retrievalConfig.latLng.latitude',
            noMarker: false,
          ),
        ),
      );
    });

    test('a schema of a function declaration', () async {
      final List<Tool> tools = <Tool>[
        Tool.functionDeclarations(<FunctionDeclaration>[
          FunctionDeclaration(
            'f',
            'd',
            parameters: Schema.number(minimum: double.nan),
          ),
        ]),
      ];
      await expectLater(
        rig.model().generateContent(_text(), tools: tools),
        throwsA(
          _argumentErrorAt(
            'tools[0].functionDeclarations[0].parameters.minimum',
            noMarker: false,
          ),
        ),
      );
    });

    test('a number in function arguments, at any depth', () async {
      await expectLater(
        rig.model().generateContent(
          _withArgs(<String, Object?>{'a': double.nan}),
        ),
        throwsA(_argumentErrorAt('prompt[0].parts[0].functionCall.args.a')),
      );
      await expectLater(
        rig.model().generateContent(
          _withArgs(<String, Object?>{
            'a': <Object?>[
              1,
              <String, Object?>{'b': double.infinity},
            ],
          }),
        ),
        throwsA(
          _argumentErrorAt('prompt[0].parts[0].functionCall.args.a[1].b'),
        ),
      );
      expect(rig.requests, isEmpty);
    });
  });

  group('values that cannot be encoded', () {
    final Map<String, Map<String, Object?> Function()> args =
        <String, Map<String, Object?> Function()>{
          'an object without toJson': () => <String, Object?>{
            'k': _Unencodable(),
            'text': _marker,
          },
          'an object whose toJson throws': () => <String, Object?>{
            'k': _ThrowingToJson(),
          },
        };
    args.forEach((String name, Map<String, Object?> Function() make) {
      test('$name names the field and not the value', () async {
        final GenerativeModel model = rig.model();
        final Matcher matcher = _argumentErrorAt(
          'prompt[0].parts[0].functionCall.args.k',
        );
        await expectLater(
          model.generateContent(_withArgs(make())),
          throwsA(matcher),
        );
        expect(
          () => model.generateContentStream(_withArgs(make())),
          throwsA(matcher),
        );
        await expectLater(
          model.countTokens(_withArgs(make())),
          throwsA(_argumentErrorAt('contents[0].parts[0].functionCall.args.k')),
        );
        expect(rig.requests, isEmpty);
      });
    });

    test('a map key that is not text names the map that holds it', () async {
      await expectLater(
        rig.model().generateContent(
          _withArgs(<String, Object?>{
            'a': <Object?, Object?>{1: _marker},
          }),
        ),
        throwsA(_argumentErrorAt('prompt[0].parts[0].functionCall.args.a')),
      );
    });

    test('a cycle is refused and names where it starts', () async {
      final Map<String, Object?> cycle = <String, Object?>{'text': _marker};
      cycle['self'] = cycle;
      await expectLater(
        rig.model().generateContent(_withArgs(cycle)),
        throwsA(
          _argumentErrorAt(
            startsWith('prompt[0].parts[0].functionCall.args.self'),
          ),
        ),
      );
      expect(rig.requests, isEmpty);
    });

    test('a function response, an unknown part and a later content', () async {
      final GenerativeModel model = rig.model();
      await expectLater(
        model.generateContent(<Content>[
          Content.text('a'),
          Content.functionResponse('f', <String, Object?>{'k': _Unencodable()}),
        ]),
        throwsA(
          _argumentErrorAt('prompt[1].parts[0].functionResponse.response.k'),
        ),
      );
      await expectLater(
        model.generateContent(<Content>[
          Content('user', <Part>[
            UnknownPart(<String, Object?>{'k': _Unencodable()}),
          ]),
        ]),
        throwsA(_argumentErrorAt('prompt[0].parts[0].k')),
      );
    });

    test('a chat message and a chat stream', () async {
      final ChatSession chat = rig.model().startChat();
      final Content message = Content.functionResponse('f', <String, Object?>{
        'k': _Unencodable(),
      });
      final Matcher matcher = _argumentErrorAt(
        'message.parts[0].functionResponse.response.k',
      );
      await expectLater(chat.sendMessage(message), throwsA(matcher));
      expect(() => chat.sendMessageStream(message), throwsA(matcher));
      expect(chat.history, isEmpty);
      expect(rig.requests, isEmpty);
    });

    test('a system instruction is refused when the model is made', () {
      expect(
        () => rig.ai.generativeModel(
          model: 'gemini-test',
          systemInstruction: const Content('system', <Part>[
            FunctionCall('f', <String, Object?>{'a': double.nan}),
          ]),
        ),
        throwsA(
          _argumentErrorAt('systemInstruction.parts[0].functionCall.args.a'),
        ),
      );
    });

    test('a history entry is refused when the chat starts', () {
      expect(
        () => rig.model().startChat(
          history: <Content>[
            Content('user', <Part>[
              FunctionCall('f', <String, Object?>{'k': _Unencodable()}),
            ]),
          ],
        ),
        throwsA(_argumentErrorAt('history[0].parts[0].functionCall.args.k')),
      );
    });
  });

  group('safety settings', () {
    test('HarmCategory.unknown cannot be sent', () async {
      final List<SafetySetting> settings = <SafetySetting>[
        const SafetySetting(HarmCategory.unknown, HarmBlockThreshold.low),
      ];
      await expectLater(
        rig.model().generateContent(_text(), safetySettings: settings),
        throwsArgumentError,
      );
      expect(
        () => rig.model().generateContentStream(
          _text(),
          safetySettings: settings,
        ),
        throwsArgumentError,
      );
    });

    test(
      'a method is unsupported on the Gemini Developer API, before anything is sent',
      () async {
        final List<SafetySetting> settings = <SafetySetting>[
          const SafetySetting(
            HarmCategory.harassment,
            HarmBlockThreshold.low,
            HarmBlockMethod.severity,
          ),
        ];
        final Matcher unsupported = isA<FirebaseAIException>().having(
          (FirebaseAIException e) => e.code,
          'code',
          'unsupported',
        );
        final GenerativeModel model = rig.model();
        await expectLater(
          model.generateContent(_text(), safetySettings: settings),
          throwsA(unsupported),
        );
        expect(
          () => model.generateContentStream(_text(), safetySettings: settings),
          throwsA(unsupported),
        );
        await expectLater(
          rig.model(safetySettings: settings).generateContent(_text()),
          throwsA(unsupported),
        );
        await expectLater(
          rig.model(safetySettings: settings).countTokens(_text()),
          throwsA(unsupported),
          reason: 'countTokens checks the model settings it sends',
        );
        expect(rig.requests, isEmpty);
      },
    );

    test('a method is sent on Agent Platform', () async {
      final _Rig agent = _Rig(agentPlatform: true);
      addTearDown(agent.close);
      await agent.model().generateContent(
        _text(),
        safetySettings: <SafetySetting>[
          const SafetySetting(
            HarmCategory.harassment,
            HarmBlockThreshold.low,
            HarmBlockMethod.severity,
          ),
        ],
      );
      final Map<String, Object?> body =
          jsonDecode(agent.requests.single.body) as Map<String, Object?>;
      expect(
        (body['safetySettings'] as List<Object?>).single,
        <String, Object?>{
          'category': 'HARM_CATEGORY_HARASSMENT',
          'threshold': 'BLOCK_LOW_AND_ABOVE',
          'method': 'SEVERITY',
        },
      );
    });
  });
}
