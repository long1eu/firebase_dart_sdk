// Automatic function calling in ChatSession: the rounds, the parallel calls, the cap, failures
// that never reach the model (decisions P3), the history and the stream.
library;

import 'dart:async';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

/// A reply whose first candidate calls [calls] (name to args), each with id `id-<name>`.
Map<String, Object?> _callReply(Map<String, Map<String, Object?>> calls) =>
    <String, Object?>{
      'candidates': <Object?>[
        <String, Object?>{
          'content': <String, Object?>{
            'role': 'model',
            'parts': <Object?>[
              for (final MapEntry<String, Map<String, Object?>> call
                  in calls.entries)
                <String, Object?>{
                  'functionCall': <String, Object?>{
                    'id': 'id-${call.key}',
                    'name': call.key,
                    'args': call.value,
                  },
                },
            ],
          },
        },
      ],
    };

List<Object?> _contents(RecordedRequest request) =>
    (request.json! as Map<String, Object?>)['contents']! as List<Object?>;

String _describe(Content content) =>
    '${content.role?.name}:${content.parts.map((Part part) => switch (part) {
      TextPart(:final String text) => text,
      FunctionCall(:final String name) => 'call $name',
      FunctionResponse(:final String name) => 'response $name',
      _ => '<${part.runtimeType}>',
    }).join('|')}';

TypeMatcher<FirebaseAIException> _code(String code) =>
    isA<FirebaseAIException>().having(
      (FirebaseAIException e) => e.code,
      'code',
      code,
    );

ChatSession _chat(
  AiTestEnv env,
  List<FunctionDeclaration> declarations, {
  int? maxTurns,
}) {
  final GenerativeModel model = env.googleAI().generativeModel(
    model: 'ok',
    tools: <Tool>[Tool.functionDeclarations(declarations)],
  );
  return maxTurns == null
      ? model.startChat()
      : model.startChat(maxTurns: maxTurns);
}

AutoFunctionDeclaration _auto(String name, AutoFunction callable) =>
    AutoFunctionDeclaration(name, 'The $name function.', callable: callable);

void main() {
  group('sendMessage', () {
    test('runs the function and sends its result back', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer.answering(<ScriptedAnswer>[
          ScriptedAnswer.json(
            _callReply(<String, Map<String, Object?>>{
              'weather': <String, Object?>{'city': 'Cluj'},
            }),
          ),
          ScriptedAnswer.json(generateResponseJson(text: 'Clear in Cluj.')),
        ]),
      );
      final List<Map<String, Object?>> received = <Map<String, Object?>>[];
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        _auto('weather', (Map<String, Object?> args) {
          received.add(args);
          return <String, Object?>{'sky': 'clear'};
        }),
      ]);
      final GenerateContentResponse response = await chat.sendMessage(
        Content.text('Weather?'),
      );
      expect(response.text, 'Clear in Cluj.');
      expect(received, <Object?>[
        <String, Object?>{'city': 'Cluj'},
      ]);
      expect(env.server.requests, hasLength(2));
      expect(_contents(env.server.requests[1]), <Object?>[
        <String, Object?>{
          'role': 'user',
          'parts': <Object?>[
            <String, Object?>{'text': 'Weather?'},
          ],
        },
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
      expect(chat.history.map(_describe), <String>[
        'user:Weather?',
        'model:call weather',
        'user:response weather',
        'model:Clear in Cluj.',
      ]);
    });

    test('the declaration is sent as a plain function declaration', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(answer: ScriptedAnswer.json(generateResponseJson())),
      );
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        AutoFunctionDeclaration(
          'f',
          'Does f.',
          parameters: Schema.object(
            properties: const <String, Schema>{'x': Schema.integer()},
          ),
          callable: (_) => const <String, Object?>{},
        ),
      ]);
      await chat.sendMessage(Content.text('hi'));
      final Map<String, Object?> body =
          env.server.requests.single.json! as Map<String, Object?>;
      expect(body['tools'], <Object?>[
        <String, Object?>{
          'functionDeclarations': <Object?>[
            FunctionDeclaration(
              'f',
              'Does f.',
              parameters: Schema.object(
                properties: const <String, Schema>{'x': Schema.integer()},
              ),
            ).toJson(),
          ],
        },
      ]);
    });

    test('several calls of one reply run at the same time', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer.answering(<ScriptedAnswer>[
          ScriptedAnswer.json(
            _callReply(<String, Map<String, Object?>>{
              'a': <String, Object?>{},
              'b': <String, Object?>{},
            }),
          ),
          ScriptedAnswer.json(generateResponseJson(text: 'done')),
        ]),
      );
      final Completer<Map<String, Object?>> a =
          Completer<Map<String, Object?>>();
      final Completer<Map<String, Object?>> b =
          Completer<Map<String, Object?>>();
      final List<String> started = <String>[];
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        _auto('a', (_) {
          started.add('a');
          return a.future;
        }),
        _auto('b', (_) {
          started.add('b');
          return b.future;
        }),
      ]);
      final Future<GenerateContentResponse> pending = chat.sendMessage(
        Content.text('go'),
      );
      while (started.length < 2) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(started, <String>['a', 'b']);
      b.complete(<String, Object?>{'v': 'b'});
      a.complete(<String, Object?>{'v': 'a'});
      expect((await pending).text, 'done');
      final List<Object?> results =
          (_contents(env.server.requests[1])[2]!
                  as Map<String, Object?>)['parts']!
              as List<Object?>;
      expect(
        results.map(
          (Object? part) =>
              ((part! as Map<String, Object?>)['functionResponse']!
                  as Map<String, Object?>)['name'],
        ),
        <String>['a', 'b'],
      );
    });

    test('a reply that also calls a manual function is returned', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.json(
            _callReply(<String, Map<String, Object?>>{
              'auto': <String, Object?>{},
              'manual': <String, Object?>{},
            }),
          ),
        ),
      );
      int runs = 0;
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        _auto('auto', (_) {
          runs++;
          return const <String, Object?>{};
        }),
        const FunctionDeclaration('manual', 'By hand.'),
      ]);
      final GenerateContentResponse response = await chat.sendMessage(
        Content.text('go'),
      );
      expect(response.functionCalls.map((FunctionCall c) => c.name), <String>[
        'auto',
        'manual',
      ]);
      expect(runs, 0);
      expect(env.server.requests, hasLength(1));
      expect(chat.history.map(_describe), <String>[
        'user:go',
        'model:call auto|call manual',
      ]);
    });

    test('generateContent never runs functions', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.json(
            _callReply(<String, Map<String, Object?>>{
              'f': <String, Object?>{},
            }),
          ),
        ),
      );
      int runs = 0;
      final GenerativeModel model = env.googleAI().generativeModel(
        model: 'ok',
        tools: <Tool>[
          Tool.functionDeclarations(<FunctionDeclaration>[
            _auto('f', (_) {
              runs++;
              return const <String, Object?>{};
            }),
          ]),
        ],
      );
      final GenerateContentResponse response = await model.generateContent(
        <Content>[Content.text('go')],
      );
      expect(response.functionCalls.single.name, 'f');
      expect(runs, 0);
      expect(env.server.requests, hasLength(1));
    });

    test('a blocked last reply leaves the history unchanged', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer.answering(<ScriptedAnswer>[
          ScriptedAnswer.json(
            _callReply(<String, Map<String, Object?>>{
              'f': <String, Object?>{},
            }),
          ),
          ScriptedAnswer.json(
            generateResponseJson(text: 'no', finishReason: 'SAFETY'),
          ),
        ]),
      );
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        _auto('f', (_) => const <String, Object?>{}),
      ]);
      await chat.sendMessage(Content.text('go'));
      expect(chat.history, isEmpty);
    });
  });

  group('failures fail the send and never reach the model (P3)', () {
    test('a function that throws', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.json(
            _callReply(<String, Map<String, Object?>>{
              'f': <String, Object?>{},
            }),
          ),
        ),
      );
      final StateError thrown = StateError('secret local path /home/me');
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        _auto('f', (_) => throw thrown),
      ]);
      await expectLater(
        chat.sendMessage(Content.text('go')),
        throwsA(
          _code('function-failed')
              .having((FirebaseAIException e) => e.cause, 'cause', same(thrown))
              .having(
                (FirebaseAIException e) => e.toString(),
                'toString',
                allOf(contains('"f"'), isNot(contains('secret'))),
              ),
        ),
      );
      expect(env.server.requests, hasLength(1));
      expect(chat.history, isEmpty);
    });

    test('an async function that fails', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.json(
            _callReply(<String, Map<String, Object?>>{
              'ok': <String, Object?>{},
              'bad': <String, Object?>{},
            }),
          ),
        ),
      );
      bool okFinished = false;
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        _auto('ok', (_) async {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          okFinished = true;
          return const <String, Object?>{};
        }),
        _auto('bad', (_) async => throw const FormatException('local')),
      ]);
      await expectLater(
        chat.sendMessage(Content.text('go')),
        throwsA(
          _code('function-failed').having(
            (FirebaseAIException e) => e.cause,
            'cause',
            isA<FormatException>(),
          ),
        ),
      );
      expect(okFinished, isTrue, reason: 'the send waits for every function');
      expect(env.server.requests, hasLength(1));
      expect(chat.history, isEmpty);
    });

    test('a result JSON cannot encode', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.json(
            _callReply(<String, Map<String, Object?>>{
              'f': <String, Object?>{},
            }),
          ),
        ),
      );
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        _auto('f', (_) => <String, Object?>{'when': DateTime(2026)}),
      ]);
      await expectLater(
        chat.sendMessage(Content.text('go')),
        throwsA(
          _code('function-failed').having(
            (FirebaseAIException e) => e.cause,
            'cause',
            isA<ArgumentError>().having(
              (ArgumentError e) => e.toString(),
              'toString',
              contains('result.when'),
            ),
          ),
        ),
      );
      expect(env.server.requests, hasLength(1));
      expect(chat.history, isEmpty);
    });
  });

  group('the cap', () {
    test('10 runs by default, then function-call-limit', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          handler: (_) => ScriptedAnswer.json(
            _callReply(<String, Map<String, Object?>>{
              'f': <String, Object?>{},
            }),
          ),
        ),
      );
      int runs = 0;
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        _auto('f', (_) {
          runs++;
          return const <String, Object?>{};
        }),
      ]);
      await expectLater(
        chat.sendMessage(Content.text('go')),
        throwsA(
          _code('function-call-limit').having(
            (FirebaseAIException e) => e.response?.functionCalls.single.name,
            'response',
            'f',
          ),
        ),
      );
      expect(runs, 10);
      expect(env.server.requests, hasLength(11));
      expect(chat.history, isEmpty);
    });

    test('maxTurns sets it', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer.answering(<ScriptedAnswer>[
          for (int i = 0; i < 2; i++)
            ScriptedAnswer.json(
              _callReply(<String, Map<String, Object?>>{
                'f': <String, Object?>{},
              }),
            ),
          ScriptedAnswer.json(generateResponseJson(text: 'done')),
        ]),
      );
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        _auto('f', (_) => const <String, Object?>{}),
      ], maxTurns: 2);
      expect((await chat.sendMessage(Content.text('go'))).text, 'done');
      expect(chat.history, hasLength(6));

      env.server.handler = (_) => ScriptedAnswer.json(
        _callReply(<String, Map<String, Object?>>{'f': <String, Object?>{}}),
      );
      await expectLater(
        chat.sendMessage(Content.text('again')),
        throwsA(_code('function-call-limit')),
      );
      expect(chat.history, hasLength(6));
    });

    test('maxTurns below 1 is refused', () {
      final AiTestEnv env = AiTestEnv();
      expect(
        () =>
            env.googleAI().generativeModel(model: 'ok').startChat(maxTurns: 0),
        throwsArgumentError,
      );
    });
  });

  group('cancel', () {
    test('the abort trigger during a function stops the send', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          handler: (_) => ScriptedAnswer.json(
            _callReply(<String, Map<String, Object?>>{
              'f': <String, Object?>{},
            }),
          ),
        ),
      );
      final Completer<void> stop = Completer<void>();
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        _auto('f', (_) {
          stop.complete();
          return const <String, Object?>{};
        }),
      ]);
      await expectLater(
        chat.sendMessage(Content.text('go'), abortTrigger: stop.future),
        throwsA(_code('cancelled')),
      );
      expect(env.server.requests, hasLength(1));
      expect(chat.history, isEmpty);
    });
  });

  group('sendMessageStream', () {
    test('emits the chunks of every reply and appends the exchange', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer.answering(<ScriptedAnswer>[
          sseBody(<Object?>[
            _callReply(<String, Map<String, Object?>>{
              'f': <String, Object?>{'n': 1},
            }),
          ]),
          sseBody(<Object?>[
            generateResponseJson(text: 'one '),
            generateResponseJson(text: 'two', finishReason: 'STOP'),
          ]),
        ]),
      );
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        _auto(
          'f',
          (Map<String, Object?> args) => <String, Object?>{'got': args['n']},
        ),
      ]);
      final List<GenerateContentResponse> chunks = await chat
          .sendMessageStream(Content.text('go'))
          .toList();
      expect(chunks, hasLength(3));
      expect(chunks.first.functionCalls.single.name, 'f');
      expect(
        chunks.skip(1).map((GenerateContentResponse c) => c.text),
        <String>['one ', 'two'],
      );
      expect(env.server.requests, hasLength(2));
      expect(env.server.requests[1].url.queryParameters['alt'], 'sse');
      final Map<String, Object?> results =
          _contents(env.server.requests[1])[2]! as Map<String, Object?>;
      expect(results['parts'], <Object?>[
        <String, Object?>{
          'functionResponse': <String, Object?>{
            'id': 'id-f',
            'name': 'f',
            'response': <String, Object?>{'got': 1},
          },
        },
      ]);
      expect(chat.history.map(_describe), <String>[
        'user:go',
        'model:call f',
        'user:response f',
        'model:one |two',
      ]);
    });

    test(
      'a function that throws ends the stream with function-failed',
      () async {
        final AiTestEnv env = AiTestEnv(
          server: FakeServer(
            answer: sseBody(<Object?>[
              _callReply(<String, Map<String, Object?>>{
                'f': <String, Object?>{},
              }),
            ]),
          ),
        );
        final ChatSession chat = _chat(env, <FunctionDeclaration>[
          _auto('f', (_) => throw StateError('no')),
        ]);
        await expectLater(
          chat.sendMessageStream(Content.text('go')).toList(),
          throwsA(_code('function-failed')),
        );
        expect(env.server.requests, hasLength(1));
        expect(chat.history, isEmpty);
        // The queue moved on.
        env.server.answer = sseBody(<Object?>[
          generateResponseJson(text: 'ok', finishReason: 'STOP'),
        ]);
        await chat.sendMessageStream(Content.text('next')).toList();
        expect(chat.history, hasLength(2));
      },
    );

    test('the cap ends the stream with function-call-limit', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          handler: (_) => sseBody(<Object?>[
            _callReply(<String, Map<String, Object?>>{
              'f': <String, Object?>{},
            }),
          ]),
        ),
      );
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        _auto('f', (_) => const <String, Object?>{}),
      ], maxTurns: 1);
      await expectLater(
        chat.sendMessageStream(Content.text('go')).toList(),
        throwsA(_code('function-call-limit')),
      );
      expect(env.server.requests, hasLength(2));
      expect(chat.history, isEmpty);
    });

    test('a cancel while a function runs sends nothing more', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          handler: (_) => sseBody(<Object?>[
            _callReply(<String, Map<String, Object?>>{
              'f': <String, Object?>{},
            }),
          ]),
        ),
      );
      final Completer<Map<String, Object?>> result =
          Completer<Map<String, Object?>>();
      final Completer<void> running = Completer<void>();
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        _auto('f', (_) {
          running.complete();
          return result.future;
        }),
      ]);
      final StreamSubscription<GenerateContentResponse> subscription = chat
          .sendMessageStream(Content.text('go'))
          .listen((_) {});
      await running.future;
      await subscription.cancel();
      result.complete(const <String, Object?>{});
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(env.server.requests, hasLength(1));
      expect(chat.history, isEmpty);
    });
  });

  group('AutoFunctionDeclaration', () {
    Map<String, Object?> f(Map<String, Object?> _) => const <String, Object?>{};
    Map<String, Object?> g(Map<String, Object?> _) => const <String, Object?>{};

    test('equality includes the callable and the class', () {
      expect(
        AutoFunctionDeclaration('a', 'b', callable: f),
        AutoFunctionDeclaration('a', 'b', callable: f),
      );
      expect(
        AutoFunctionDeclaration('a', 'b', callable: f),
        isNot(AutoFunctionDeclaration('a', 'b', callable: g)),
      );
      expect(
        const FunctionDeclaration('a', 'b'),
        isNot(AutoFunctionDeclaration('a', 'b', callable: f)),
      );
      expect(
        AutoFunctionDeclaration('a', 'b', callable: f),
        isNot(const FunctionDeclaration('a', 'b')),
      );
    });

    test('toJson is that of a FunctionDeclaration', () {
      expect(
        AutoFunctionDeclaration('a', 'b', callable: f).toJson(),
        const FunctionDeclaration('a', 'b').toJson(),
      );
    });
  });
}
