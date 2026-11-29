// The typed values of the request and response model: roles, code languages and outcomes, tools,
// schemas, the list a content copies, value equality, and the lazy chat stream.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

Part _decoded(String key, Map<String, Object?> value) =>
    Content.fromJson(<String, Object?>{
      'role': 'model',
      'parts': <Object?>[
        <String, Object?>{key: value},
      ],
    }).parts.single;

void main() {
  group('ContentRole', () {
    test('every role is written as its wire string, null as no role', () {
      for (final ContentRole role in ContentRole.values) {
        expect(
          Content(role, const <Part>[TextPart('x')]).toJson()['role'],
          role.name,
        );
      }
      expect(
        Content(null, const <Part>[TextPart('x')]).toJson().containsKey('role'),
        isFalse,
      );
    });

    test('a role read from a response is a ContentRole; unknown is model', () {
      for (final ContentRole role in ContentRole.values) {
        expect(
          Content.fromJson(<String, Object?>{'role': role.name}).role,
          role,
        );
      }
      expect(
        Content.fromJson(const <String, Object?>{'role': 'assistant'}).role,
        ContentRole.model,
      );
    });

    test('the factories give the roles their names say', () {
      expect(Content.text('a').role, ContentRole.user);
      expect(Content.multi(const <Part>[]).role, ContentRole.user);
      expect(Content.model(const <Part>[]).role, ContentRole.model);
      expect(Content.system('a').role, ContentRole.system);
      expect(Content.functionResponse('f', const {}).role, ContentRole.user);
    });
  });

  group('Content copies its parts', () {
    test('the constructor does not alias the list it is given', () {
      final List<Part> parts = <Part>[const TextPart('a')];
      final Content content = Content(ContentRole.user, parts);
      parts.add(const TextPart('b'));
      expect(content.parts, hasLength(1));
      expect(
        () => content.parts.add(const TextPart('c')),
        throwsUnsupportedError,
      );
    });

    test('it takes any Iterable', () {
      final Content content = Content(
        ContentRole.user,
        Iterable<Part>.generate(2, (int i) => TextPart('$i')),
      );
      expect(content.parts, hasLength(2));
    });
  });

  group('code execution parts', () {
    test('a known language and outcome are enums and are written back', () {
      final ExecutableCodePart code =
          _decoded('executableCode', <String, Object?>{
                'language': 'PYTHON',
                'code': 'print(1)',
              })
              as ExecutableCodePart;
      expect(code.language, CodeLanguage.python);
      expect(code.toJson(), <String, Object?>{
        'executableCode': <String, Object?>{
          'language': 'PYTHON',
          'code': 'print(1)',
        },
      });
      final Map<String, CodeOutcome> outcomes = <String, CodeOutcome>{
        'OUTCOME_UNSPECIFIED': CodeOutcome.unspecified,
        'OUTCOME_OK': CodeOutcome.ok,
        'OUTCOME_FAILED': CodeOutcome.failed,
        'OUTCOME_DEADLINE_EXCEEDED': CodeOutcome.deadlineExceeded,
      };
      for (final MapEntry<String, CodeOutcome> entry in outcomes.entries) {
        final CodeExecutionResultPart result =
            _decoded('codeExecutionResult', <String, Object?>{
                  'outcome': entry.key,
                  'output': 'o',
                })
                as CodeExecutionResultPart;
        expect(result.outcome, entry.value);
        expect(
          (result.toJson()['codeExecutionResult']!
              as Map<String, Object?>)['outcome'],
          entry.key,
        );
      }
    });

    test(
      'a language or outcome this version does not know stays an UnknownPart',
      () {
        final Part language = _decoded('executableCode', <String, Object?>{
          'language': 'JAVASCRIPT',
          'code': 'x',
        });
        expect(language, isA<UnknownPart>());
        expect(language.toJson(), <String, Object?>{
          'executableCode': <String, Object?>{
            'language': 'JAVASCRIPT',
            'code': 'x',
          },
        });
        expect(
          _decoded('codeExecutionResult', <String, Object?>{
            'outcome': 'OUTCOME_FROM_THE_FUTURE',
          }),
          isA<UnknownPart>(),
        );
      },
    );

    test('no language and no outcome stay null', () {
      final ExecutableCodePart code =
          _decoded('executableCode', <String, Object?>{'code': 'x'})
              as ExecutableCodePart;
      expect(code.language, isNull);
    });
  });

  group('Tool', () {
    test('the built-in tools are const and switchable', () {
      const Tool search = Tool.googleSearch();
      expect(identical(search, const Tool.googleSearch()), isTrue);
      final Map<Tool, String> names = <Tool, String>{
        const Tool.googleSearch(): 'googleSearch',
        const Tool.codeExecution(): 'codeExecution',
        const Tool.urlContext(): 'urlContext',
        const Tool.googleMaps(): 'googleMaps',
      };
      for (final MapEntry<Tool, String> entry in names.entries) {
        expect(entry.key.toJson(), <String, Object?>{
          entry.value: <String, Object?>{},
        });
        expect(switch (entry.key) {
          GoogleSearchTool() => 'googleSearch',
          CodeExecutionTool() => 'codeExecution',
          UrlContextTool() => 'urlContext',
          GoogleMapsTool() => 'googleMaps',
          FunctionDeclarationsTool() => 'functionDeclarations',
        }, entry.value);
      }
    });

    test('function declarations are copied and written', () {
      final List<FunctionDeclaration> declarations = <FunctionDeclaration>[
        const FunctionDeclaration('f', 'does f'),
      ];
      final Tool tool = Tool.functionDeclarations(declarations);
      declarations.add(const FunctionDeclaration('g', 'does g'));
      expect(tool, isA<FunctionDeclarationsTool>());
      expect((tool as FunctionDeclarationsTool).declarations, hasLength(1));
      expect(tool.toJson(), <String, Object?>{
        'functionDeclarations': <Object?>[
          <String, Object?>{'name': 'f', 'description': 'does f'},
        ],
      });
    });
  });

  group('Schema', () {
    test(
      'each constructor gives its own subclass, and a switch is exhaustive',
      () {
        final Map<Schema, String> kinds = <Schema, String>{
          Schema.string(): 'string',
          Schema.enumString(enumValues: const <String>['a']): 'enum',
          Schema.integer(minimum: 1): 'integer',
          Schema.number(maximum: 2.5): 'number',
          Schema.boolean(): 'boolean',
          Schema.array(items: Schema.string()): 'array',
          Schema.object(properties: const <String, Schema>{}): 'object',
          Schema.anyOf(schemas: const <Schema>[Schema.string()]): 'anyOf',
        };
        for (final MapEntry<Schema, String> entry in kinds.entries) {
          expect(switch (entry.key) {
            StringSchema() => 'string',
            EnumSchema() => 'enum',
            IntegerSchema() => 'integer',
            NumberSchema() => 'number',
            BooleanSchema() => 'boolean',
            ArraySchema() => 'array',
            ObjectSchema() => 'object',
            AnyOfSchema() => 'anyOf',
          }, entry.value);
        }
      },
    );

    test('the fields of one shape are on its subclass only', () {
      final Schema array = Schema.array(
        items: Schema.integer(minimum: 0, maximum: 9),
        minItems: 1,
        description: 'd',
      );
      expect(array.toJson(), <String, Object?>{
        'type': 'ARRAY',
        'description': 'd',
        'items': <String, Object?>{
          'type': 'INTEGER',
          'minimum': 0,
          'maximum': 9,
        },
        'minItems': 1,
      });
      expect((array as ArraySchema).items, isA<IntegerSchema>());
      expect(
        Schema.enumString(
          enumValues: const <String>['a', 'b'],
          nullable: true,
        ).toJson(),
        <String, Object?>{
          'type': 'STRING',
          'nullable': true,
          'format': 'enum',
          'enum': <String>['a', 'b'],
        },
      );
    });

    test('the lists and maps it is given are copied', () {
      final List<String> values = <String>['a'];
      final EnumSchema schema =
          Schema.enumString(enumValues: values) as EnumSchema;
      values.add('b');
      expect(schema.enumValues, <String>['a']);
      final Map<String, Schema> properties = <String, Schema>{
        'a': Schema.string(),
      };
      final ObjectSchema object =
          Schema.object(properties: properties) as ObjectSchema;
      properties['b'] = Schema.string();
      expect(object.properties.keys, <String>['a']);
      expect(
        () => object.properties['c'] = Schema.string(),
        throwsUnsupportedError,
      );
    });
  });

  group('value equality', () {
    void expectEqual(Object a, Object b) {
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    }

    test('Tool: same tool and same declarations are equal', () {
      // Not const: two instances.
      expectEqual(Tool.googleSearch(), Tool.googleSearch());
      expect(Tool.googleSearch(), isNot(Tool.codeExecution()));
      FunctionDeclaration declaration(String description) =>
          FunctionDeclaration(
            'lookup',
            description,
            parameters: Schema.object(
              properties: const <String, Schema>{'city': Schema.string()},
            ),
          );
      expectEqual(
        Tool.functionDeclarations(<FunctionDeclaration>[declaration('a')]),
        Tool.functionDeclarations(<FunctionDeclaration>[declaration('a')]),
      );
      expect(
        Tool.functionDeclarations(<FunctionDeclaration>[declaration('a')]),
        isNot(
          Tool.functionDeclarations(<FunctionDeclaration>[declaration('b')]),
        ),
      );
      expectEqual(declaration('a'), declaration('a'));
      expect(<Tool>{Tool.urlContext(), Tool.urlContext()}, hasLength(1));
    });

    test('Schema: nested values compare by content', () {
      Schema schema({int max = 3, String order = 'a'}) => Schema.object(
        properties: <String, Schema>{
          'a': Schema.array(items: Schema.integer(maximum: max)),
          'b': Schema.enumString(enumValues: const <String>['x', 'y']),
        },
        optionalProperties: const <String>['b'],
        propertyOrdering: <String>[order, 'b'],
      );
      expectEqual(schema(), schema());
      expect(schema(), isNot(schema(max: 4)));
      expect(schema(), isNot(schema(order: 'c')));
      expect(Schema.string(), isNot(Schema.boolean()));
      expect(
        Schema.string(format: 'enum'),
        isNot(Schema.enumString(enumValues: const <String>[])),
      );
    });

    test('Content and Part: role and parts compare by content', () {
      Content content({ContentRole role = ContentRole.user, int byte = 1}) =>
          Content(role, <Part>[
            TextPart('hi'),
            InlineDataPart('image/png', Uint8List.fromList(<int>[0, byte])),
            FunctionCall('f', const <String, Object?>{
              'n': <Object?>[1, 2],
            }),
          ]);
      expectEqual(content(), content());
      expect(content(), isNot(content(role: ContentRole.model)));
      expect(content(), isNot(content(byte: 2)));
      expect(TextPart('hi'), isNot(TextPart('hi', isThought: true)));
      expect(
        Content.text('a'),
        isNot(
          Content(ContentRole.user, const <Part>[TextPart('a'), TextPart('b')]),
        ),
      );
      // A part this version does not know is not equal to a known part with the same JSON.
      final Part unknown = _decoded('somethingNew', <String, Object?>{});
      expect(unknown, isNot(TextPart('hi')));
      expectEqual(unknown, _decoded('somethingNew', <String, Object?>{}));
    });
  });

  group('the chat stream is lazy', () {
    test('an unlistened stream starts no timer and sends nothing', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        final ChatSession chat = env
            .googleAI()
            .generativeModel(model: 'ok')
            .startChat();
        async.flushMicrotasks();
        final int before = async.pendingTimers.length;

        chat.sendMessageStream(Content.text('hi'));

        expect(async.pendingTimers.length, before);
        expect(env.server.requests, isEmpty);
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test(
      'a second listen throws StateError: it would send the message again',
      () {
        final AiTestEnv env = AiTestEnv();
        final Stream<GenerateContentResponse> stream = env
            .googleAI()
            .generativeModel(model: 'ok')
            .startChat()
            .sendMessageStream(Content.text('hi'));
        final StreamSubscription<GenerateContentResponse> first = stream.listen(
          (_) {},
          onError: (Object _) {},
        );
        addTearDown(first.cancel);
        expect(() => stream.listen((_) {}), throwsStateError);
      },
    );
  });
}
