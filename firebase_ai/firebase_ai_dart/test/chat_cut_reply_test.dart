// A stream that ends without error and without a finish reason (docs/ai_logic_decisions.md, row
// 36): no error, the chunks are emitted, and a chat stores nothing of the turn, unless the reply
// calls a function. The controls are replies with a finish reason, a usage-only last event,
// blocked replies and a unary send.
library;

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

/// An event with one candidate of [parts].
Map<String, Object?> _event(
  List<Map<String, Object?>> parts, {
  String? finishReason,
}) => <String, Object?>{
  'candidates': <Object?>[
    <String, Object?>{
      'content': <String, Object?>{'role': 'model', 'parts': parts},
      'finishReason': ?finishReason,
    },
  ],
};

Map<String, Object?> _text(String text, {String? finishReason}) =>
    _event(<Map<String, Object?>>[
      <String, Object?>{'text': text},
    ], finishReason: finishReason);

Map<String, Object?> _call(String name, {String? finishReason}) =>
    _event(<Map<String, Object?>>[
      <String, Object?>{
        'functionCall': <String, Object?>{
          'id': 'id-$name',
          'name': name,
          'args': <String, Object?>{},
        },
      },
    ], finishReason: finishReason);

const Map<String, Object?> _usage = <String, Object?>{
  'usageMetadata': <String, Object?>{
    'promptTokenCount': 2,
    'candidatesTokenCount': 3,
    'totalTokenCount': 5,
  },
};

List<String> _describe(List<Content> history) => <String>[
  for (final Content content in history)
    '${content.role?.name}:${content.parts.map((Part part) => switch (part) {
      TextPart(:final String text) => text,
      FunctionCall(:final String name) => 'call $name',
      FunctionResponse(:final String name) => 'response $name',
      _ => '<${part.runtimeType}>',
    }).join('|')}',
];

/// The `contents` of [request], described like a history.
List<String> _sent(RecordedRequest request) => _describe(<Content>[
  for (final Object? content
      in (request.json! as Map<String, Object?>)['contents']! as List<Object?>)
    Content.fromJson(content! as Map<String, Object?>),
]);

ChatSession _chat(AiTestEnv env, [List<FunctionDeclaration>? declarations]) =>
    env
        .googleAI()
        .generativeModel(
          model: 'ok',
          tools: declarations == null
              ? null
              : <Tool>[Tool.functionDeclarations(declarations)],
        )
        .startChat();

/// The chunks of a stream send of [message], which must end without error.
Future<List<GenerateContentResponse>> _send(ChatSession chat, String message) =>
    chat.sendMessageStream(Content.text(message)).toList();

void main() {
  group('a text reply whose stream ends without a finish reason', () {
    test('ends without error, and neither the message nor the reply is '
        'stored', () async {
      final AiTestEnv env = AiTestEnv();
      env.server
        ..enqueue(sseBody(<Object?>[_text('The transfer '), _text('was not')]))
        ..enqueue(
          sseBody(<Object?>[_text('It failed.', finishReason: 'STOP')]),
        );
      final ChatSession chat = _chat(env);

      final List<GenerateContentResponse> chunks = await _send(chat, 'hi');
      expect(chunks.map((GenerateContentResponse c) => c.text), <String>[
        'The transfer ',
        'was not',
      ]);
      expect(chunks.last.candidates.single.finishReason, isNull);
      expect(chat.history, isEmpty);

      // The next send does not repeat the cut reply, and is stored.
      await _send(chat, 'again');
      expect(_sent(env.server.requests[1]), <String>['user:again']);
      expect(_describe(chat.history), <String>[
        'user:again',
        'model:It failed.',
      ]);
    });

    test('an earlier turn stays, and the cut one is not added', () async {
      final AiTestEnv env = AiTestEnv();
      env.server
        ..enqueue(sseBody(<Object?>[_text('one', finishReason: 'STOP')]))
        ..enqueue(sseBody(<Object?>[_text('tw')]))
        ..enqueue(sseBody(<Object?>[_text('three', finishReason: 'STOP')]));
      final ChatSession chat = _chat(env);

      await _send(chat, '1');
      await _send(chat, '2');
      expect(_describe(chat.history), <String>['user:1', 'model:one']);
      await _send(chat, '3');
      expect(_sent(env.server.requests[2]), <String>[
        'user:1',
        'model:one',
        'user:3',
      ]);
    });

    test('a usage-only last event does not make it finished', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(sseBody(<Object?>[_text('The transfer'), _usage]));
      final ChatSession chat = _chat(env);

      expect(await _send(chat, 'hi'), hasLength(2));
      expect(chat.history, isEmpty);
    });

    test('after rounds of automatic functions, nothing of the exchange is '
        'stored', () async {
      final AiTestEnv env = AiTestEnv();
      env.server
        ..enqueue(sseBody(<Object?>[_call('f', finishReason: 'STOP')]))
        ..enqueue(sseBody(<Object?>[_text('The result')]));
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        AutoFunctionDeclaration(
          'f',
          'The f function.',
          callable: (_) => <String, Object?>{'ok': true},
        ),
      ]);

      expect(await _send(chat, 'go'), hasLength(2));
      expect(env.server.requests, hasLength(2));
      expect(chat.history, isEmpty);
    });

    test('generateContentStream ends without error; no chunk has a finish '
        'reason', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(sseBody(<Object?>[_text('The transfer')]));
      final List<GenerateContentResponse> chunks = await env
          .googleAI()
          .generativeModel(model: 'ok')
          .generateContentStream(<Content>[Content.text('hi')])
          .toList();
      expect(chunks.single.text, 'The transfer');
      expect(chunks.single.candidates.single.finishReason, isNull);
    });
  });

  group('controls: replies that are stored', () {
    for (final String reason in <String>['STOP', 'MAX_TOKENS', 'OTHER']) {
      test('a finish reason of $reason on the last event', () async {
        final AiTestEnv env = AiTestEnv();
        env.server.enqueue(
          sseBody(<Object?>[_text('a'), _text('b', finishReason: reason)]),
        );
        final ChatSession chat = _chat(env);

        await _send(chat, 'hi');
        expect(_describe(chat.history), <String>['user:hi', 'model:a|b']);
      });
    }

    test('a usage-only event after the finish reason', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        sseBody(<Object?>[
          _text('a'),
          _text('b', finishReason: 'STOP'),
          _usage,
        ]),
      );
      final ChatSession chat = _chat(env);

      final List<GenerateContentResponse> chunks = await _send(chat, 'hi');
      expect(chunks.last.candidates, isEmpty);
      expect(_describe(chat.history), <String>['user:hi', 'model:a|b']);
    });

    test('a finish reason on an event with no parts, after the text', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        sseBody(<Object?>[
          _text('a'),
          _event(<Map<String, Object?>>[], finishReason: 'STOP'),
        ]),
      );
      final ChatSession chat = _chat(env);

      await _send(chat, 'hi');
      expect(_describe(chat.history), <String>['user:hi', 'model:a']);
    });

    test('a function call for the app without a finish reason: the call can '
        'be answered', () async {
      final AiTestEnv env = AiTestEnv();
      env.server
        ..enqueue(sseBody(<Object?>[_call('byHand')]))
        ..enqueue(sseBody(<Object?>[_text('done', finishReason: 'STOP')]));
      final ChatSession chat = _chat(env);

      final List<GenerateContentResponse> chunks = await _send(chat, 'go');
      expect(chunks.single.functionCalls.single.name, 'byHand');
      expect(chunks.single.candidates.single.finishReason, isNull);
      expect(_describe(chat.history), <String>['user:go', 'model:call byHand']);

      await chat
          .sendMessageStream(
            Content.functionResponses(const <FunctionResponse>[
              FunctionResponse('byHand', <String, Object?>{
                'ok': true,
              }, id: 'id-byHand'),
            ]),
          )
          .toList();
      expect(_sent(env.server.requests[1]), <String>[
        'user:go',
        'model:call byHand',
        'user:response byHand',
      ]);
      expect(chat.history, hasLength(4));
    });

    test('automatic function calls without a finish reason still run, and '
        'the exchange is stored', () async {
      final AiTestEnv env = AiTestEnv();
      env.server
        ..enqueue(sseBody(<Object?>[_call('f')]))
        ..enqueue(sseBody(<Object?>[_text('done', finishReason: 'STOP')]));
      int runs = 0;
      final ChatSession chat = _chat(env, <FunctionDeclaration>[
        AutoFunctionDeclaration(
          'f',
          'The f function.',
          callable: (_) {
            runs++;
            return <String, Object?>{'ok': true};
          },
        ),
      ]);

      await _send(chat, 'go');
      expect(runs, 1);
      expect(_describe(chat.history), <String>[
        'user:go',
        'model:call f',
        'user:response f',
        'model:done',
      ]);
    });

    test('a unary reply without a finish reason: it arrived whole', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(ScriptedAnswer.json(_text('hello')));
      final ChatSession chat = _chat(env);

      final GenerateContentResponse response = await chat.sendMessage(
        Content.text('hi'),
      );
      expect(response.candidates.single.finishReason, isNull);
      expect(_describe(chat.history), <String>['user:hi', 'model:hello']);
    });
  });

  group('controls: replies that were never stored', () {
    test('a blocked prompt in a stream', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        sseBody(<Object?>[
          <String, Object?>{
            'promptFeedback': <String, Object?>{'blockReason': 'SAFETY'},
          },
        ]),
      );
      final ChatSession chat = _chat(env);

      final List<GenerateContentResponse> chunks = await _send(chat, 'hi');
      expect(chunks.single.promptFeedback?.blockReason, BlockReason.safety);
      expect(chat.history, isEmpty);
    });

    test('a blocking finish reason in a stream', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        sseBody(<Object?>[_text('a'), _text('b', finishReason: 'SAFETY')]),
      );
      final ChatSession chat = _chat(env);

      await _send(chat, 'hi');
      expect(chat.history, isEmpty);
    });

    test('a stream with no event at all', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(sseBody(<Object?>[]));
      final ChatSession chat = _chat(env);

      expect(await _send(chat, 'hi'), isEmpty);
      expect(chat.history, isEmpty);
    });
  });
}
