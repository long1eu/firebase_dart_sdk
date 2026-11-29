// ChatSession (spec §5.6): history rules, message rules, the send queue and the history update rule.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' show GetTokenResult;
import 'package:test/test.dart';

import 'support/fakes.dart';

/// The `contents` of a recorded request.
List<Map<String, Object?>> _contents(
  RecordedRequest request,
) => <Map<String, Object?>>[
  for (final Object? content
      in (request.json! as Map<String, Object?>)['contents']! as List<Object?>)
    content! as Map<String, Object?>,
];

/// The roles of the `contents` of a recorded request.
List<Object?> _roles(RecordedRequest request) => <Object?>[
  for (final Map<String, Object?> content in _contents(request))
    content['role'],
];

/// The text of each part of each content of [history], one list per content.
List<String> _describe(List<Content> history) => <String>[
  for (final Content content in history)
    '${content.role?.name}:${content.parts.map(_part).join('|')}',
];

String _part(Part part) => switch (part) {
  TextPart(:final String text) => text,
  InlineDataPart(:final String mimeType) => '<$mimeType>',
  FunctionCall(:final String name) => 'call $name',
  FunctionResponse(:final String name) => 'response $name',
  _ => '<${part.runtimeType}>',
};

Matcher _argumentNaming(String name) => isA<ArgumentError>().having(
  (ArgumentError error) => error.toString(),
  'toString',
  contains(name),
);

/// A reply with one candidate of [parts] and [finishReason].
Map<String, Object?> _reply(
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

/// A reply with no candidate and a blocked prompt.
final Map<String, Object?> _blockedPrompt = <String, Object?>{
  'promptFeedback': <String, Object?>{'blockReason': 'SAFETY'},
};

GenerativeModel _model(AiTestEnv env, {Duration? streamIdleTimeout}) =>
    env.googleAI().generativeModel(
      model: 'ok',
      streamIdleTimeout: streamIdleTimeout ?? const Duration(seconds: 180),
    );

void main() {
  group('the initial history rules', () {
    late GenerativeModel model;
    setUp(() => model = _model(AiTestEnv()));

    test('the first content has role user', () {
      expect(
        () => model.startChat(
          history: <Content>[
            Content.model(const <Part>[TextPart('x')]),
          ],
        ),
        throwsA(_argumentNaming('history[0].role')),
      );
      expect(
        () => model.startChat(
          history: <Content>[
            Content.functionResponse('f', const <String, Object?>{}),
            Content.model(const <Part>[TextPart('x')]),
          ].map((Content c) => Content(ContentRole.function, c.parts)).toList(),
        ),
        throwsA(_argumentNaming('history[0].role')),
      );
    });

    test('every role is user, model or function, named by index', () {
      for (final ContentRole? role in <ContentRole?>[
        ContentRole.system,
        null,
      ]) {
        expect(
          () => model.startChat(
            history: <Content>[
              Content.text('hi'),
              Content(role, const <Part>[TextPart('x')]),
            ],
          ),
          throwsA(_argumentNaming('history[1].role')),
          reason: 'role $role',
        );
      }
    });

    test('every content has a part, named by index', () {
      expect(
        () => model.startChat(
          history: <Content>[
            Content.text('hi'),
            Content.model(const <Part>[TextPart('a')]),
            Content(ContentRole.user, const <Part>[]),
          ],
        ),
        throwsA(_argumentNaming('history[2].parts')),
      );
    });

    test('user-side and model contents alternate', () {
      expect(
        () => model.startChat(
          history: <Content>[Content.text('a'), Content.text('b')],
        ),
        throwsA(_argumentNaming('history[1].role')),
      );
      expect(
        () => model.startChat(
          history: <Content>[
            Content.text('a'),
            Content.model(const <Part>[TextPart('b')]),
            Content.model(const <Part>[TextPart('c')]),
          ],
        ),
        throwsA(_argumentNaming('history[2].role')),
      );
      expect(
        () => model.startChat(
          history: <Content>[
            Content.text('a'),
            Content.model(const <Part>[FunctionCall('f', <String, Object?>{})]),
            Content(ContentRole.function, const <Part>[
              FunctionResponse('f', <String, Object?>{}),
            ]),
            Content.text('b'),
          ],
        ),
        throwsA(_argumentNaming('history[3].role')),
        reason: 'function counts as a user-side turn',
      );
    });

    test(
      'an empty or missing history is allowed, and the history is a copy',
      () {
        expect(model.startChat().history, isEmpty);
        expect(model.startChat(history: <Content>[]).history, isEmpty);

        final List<Content> initial = <Content>[
          Content.text('a'),
          Content.model(const <Part>[TextPart('b')]),
        ];
        final ChatSession chat = model.startChat(history: initial);
        initial.add(Content.text('c'));
        expect(chat.history, hasLength(2));
        expect(
          () => chat.history.add(Content.text('d')),
          throwsUnsupportedError,
        );
      },
    );
  });

  group('the message rules', () {
    late AiTestEnv env;
    late ChatSession chat;
    setUp(() {
      env = AiTestEnv();
      chat = _model(env).startChat();
    });

    final Map<String, (Content, String)> refused = <String, (Content, String)>{
      'role model': (
        Content.model(const <Part>[TextPart('x')]),
        'message.role',
      ),
      'role function': (
        Content(ContentRole.function, const <Part>[
          FunctionResponse('f', <String, Object?>{}),
        ]),
        'message.role',
      ),
      'role system (names systemInstruction)': (
        Content.system('x'),
        'systemInstruction',
      ),
      'no part': (Content(ContentRole.user, const <Part>[]), 'message.parts'),
      'a function response mixed with text': (
        Content.multi(const <Part>[
          TextPart('x'),
          FunctionResponse('f', <String, Object?>{}),
        ]),
        'message.parts',
      ),
    };

    for (final MapEntry<String, (Content, String)> entry in refused.entries) {
      test(
        '${entry.key}: sendMessage fails, sendMessageStream throws synchronously',
        () async {
          await expectLater(
            chat.sendMessage(entry.value.$1),
            throwsA(_argumentNaming(entry.value.$2)),
          );
          expect(
            () => chat.sendMessageStream(entry.value.$1),
            throwsA(_argumentNaming(entry.value.$2)),
          );
          expect(env.server.requests, isEmpty);
          expect(chat.history, isEmpty);
        },
      );
    }

    test('a negative timeout is refused', () async {
      await expectLater(
        chat.sendMessage(
          Content.text('x'),
          timeout: const Duration(seconds: -1),
        ),
        throwsArgumentError,
      );
      expect(
        () => chat.sendMessageStream(
          Content.text('x'),
          timeout: const Duration(seconds: -1),
        ),
        throwsArgumentError,
      );
      expect(env.server.requests, isEmpty);
    });

    test('a null role is sent and kept as user', () async {
      env.server.enqueue(ScriptedAnswer.json(generateResponseJson(text: 'ok')));
      await chat.sendMessage(Content(null, const <Part>[TextPart('hi')]));

      expect(_roles(env.server.requests.single), <String>['user']);
      expect(_describe(chat.history), <String>['user:hi', 'model:ok']);
    });

    test('only function responses are accepted', () async {
      env.server.enqueue(ScriptedAnswer.json(generateResponseJson(text: 'ok')));
      final ChatSession chat = _model(env).startChat(
        history: <Content>[
          Content.text('weather?'),
          Content.model(const <Part>[
            FunctionCall('weather', <String, Object?>{}),
          ]),
        ],
      );
      await chat.sendMessage(
        Content.functionResponses(const <FunctionResponse>[
          FunctionResponse('weather', <String, Object?>{'t': 20}),
          FunctionResponse('time', <String, Object?>{'h': 9}),
        ]),
      );

      expect(_roles(env.server.requests.single), <String>[
        'user',
        'model',
        'user',
      ]);
      expect(chat.history, hasLength(4));
    });
  });

  test('serialized sends: the next send waits for the previous one', () {
    fakeAsync((FakeAsync async) {
      final AiTestEnv env = AiTestEnv(autoTearDown: false);
      env.server
        ..enqueue(ScriptedAnswer.live(headers: jsonHeaders))
        ..enqueue(ScriptedAnswer.json(generateResponseJson(text: 'two')));
      final ChatSession chat = _model(env).startChat();

      final Probe<GenerateContentResponse> first = Probe(
        chat.sendMessage(Content.text('1')),
      );
      final Probe<GenerateContentResponse> second = Probe(
        chat.sendMessage(Content.text('2')),
      );
      async.elapse(const Duration(seconds: 5));
      expect(env.server.requests, hasLength(1), reason: 'the second waits');

      env.server.exchanges.first.body
        ..addText(
          '{"candidates": [{"content": {"role": "model", "parts": [{"text": "one"}]}}]}',
        )
        ..close();
      async.flushMicrotasks();

      expect(first.value.text, 'one');
      expect(second.value.text, 'two');
      expect(env.server.requests, hasLength(2));
      expect(
        _contents(
          env.server.requests[1],
        ).map((Map<String, Object?> c) => c['role']),
        <String>['user', 'model', 'user'],
        reason: 'the second send carries the first turn',
      );
      expect(_describe(chat.history), <String>[
        'user:1',
        'model:one',
        'user:2',
        'model:two',
      ]);
      env.dispose();
      async.flushMicrotasks();
    });
  });

  test('serialized sends: a failed send lets the next one go', () {
    fakeAsync((FakeAsync async) {
      final AiTestEnv env = AiTestEnv(autoTearDown: false);
      env.server
        ..enqueue(ScriptedAnswer.envelope(500, errorStatus: 'INTERNAL'))
        ..enqueue(ScriptedAnswer.json(generateResponseJson(text: 'two')));
      final ChatSession chat = _model(env).startChat();

      final Probe<GenerateContentResponse> first = Probe(
        chat.sendMessage(Content.text('1')),
      );
      final Probe<GenerateContentResponse> second = Probe(
        chat.sendMessage(Content.text('2')),
      );
      async.flushMicrotasks();

      expect((first.error as FirebaseAIException).code, 'internal');
      expect(second.value.text, 'two');
      expect(_roles(env.server.requests[1]), <String>[
        'user',
      ], reason: 'no failed turn');
      env.dispose();
      async.flushMicrotasks();
    });
  });

  test(
    'a finished stream delivers done before the next send asks for a token',
    () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        final List<String> log = <String>[];
        int authCalls = 0;
        env.installAuth(
          FakeAuthProvider.answering((bool _) async {
            log.add('auth${++authCalls}');
            return GetTokenResult(fakeAuthToken);
          }),
        );
        env.server
          ..enqueue(ScriptedAnswer.live(headers: sseHeaders))
          ..enqueue(ScriptedAnswer.json(generateResponseJson(text: 'two')));
        final ChatSession chat = _model(env).startChat();

        chat
            .sendMessageStream(Content.text('1'))
            .listen(
              (GenerateContentResponse _) {},
              onDone: () => log.add('done1'),
            );
        async.flushMicrotasks();
        final Probe<GenerateContentResponse> second = Probe(
          chat.sendMessage(Content.text('2')),
        );
        env.server.exchanges.single.body
          ..addText(
            sseEvent(generateResponseJson(text: 'one', finishReason: 'STOP')),
          )
          ..close();
        async.flushMicrotasks();

        expect(log, <String>['auth1', 'done1', 'auth2']);
        expect(second.value.text, 'two');
        env.dispose();
        async.flushMicrotasks();
      });
    },
  );

  test('serialized sends: a stream holds its slot until it ends', () {
    fakeAsync((FakeAsync async) {
      final AiTestEnv env = AiTestEnv(autoTearDown: false);
      env.server
        ..enqueue(ScriptedAnswer.live(headers: sseHeaders))
        ..enqueue(ScriptedAnswer.json(generateResponseJson(text: 'two')));
      final ChatSession chat = _model(env).startChat();

      final StreamRecorder<GenerateContentResponse> stream = StreamRecorder(
        chat.sendMessageStream(Content.text('1')),
      );
      async.flushMicrotasks();
      final Probe<GenerateContentResponse> second = Probe(
        chat.sendMessage(Content.text('2')),
      );
      final FakeExchange exchange = env.server.exchanges.single;
      exchange.body.addText(sseEvent(generateResponseJson(text: 'o')));
      async.elapse(const Duration(seconds: 1));
      expect(env.server.requests, hasLength(1));

      exchange.body
        ..addText(
          sseEvent(generateResponseJson(text: 'ne', finishReason: 'STOP')),
        )
        ..close();
      async.flushMicrotasks();

      expect(stream.done, isTrue);
      expect(second.value.text, 'two');
      expect(_describe(chat.history), <String>[
        'user:1',
        'model:o|ne',
        'user:2',
        'model:two',
      ]);
      env.dispose();
      async.flushMicrotasks();
    });
  });

  test('unlistened stream does not block the next send', () {
    fakeAsync((FakeAsync async) {
      final AiTestEnv env = AiTestEnv(autoTearDown: false);
      env.server.enqueue(
        ScriptedAnswer.json(generateResponseJson(text: 'two')),
      );
      final ChatSession chat = _model(env).startChat();

      final Stream<GenerateContentResponse> neverListened = chat
          .sendMessageStream(Content.text('1'));
      final Probe<GenerateContentResponse> second = Probe(
        chat.sendMessage(Content.text('2')),
      );
      async.flushMicrotasks();

      expect(second.value.text, 'two');
      expect(env.server.requests, hasLength(1));
      expect(_roles(env.server.requests.single), <String>['user']);
      expect(_describe(chat.history), <String>['user:2', 'model:two']);
      expect(neverListened, isNotNull);
      env.dispose();
      async.flushMicrotasks();
    });
  });

  test('paused stream keeps its slot', () {
    fakeAsync((FakeAsync async) {
      final AiTestEnv env = AiTestEnv(autoTearDown: false);
      env.server
        ..enqueue(ScriptedAnswer.live(headers: sseHeaders))
        ..enqueue(ScriptedAnswer.json(generateResponseJson(text: 'two')));
      final ChatSession chat = _model(
        env,
        streamIdleTimeout: const Duration(seconds: 5),
      ).startChat();

      final StreamRecorder<GenerateContentResponse> stream = StreamRecorder(
        chat.sendMessageStream(Content.text('1')),
      );
      async.flushMicrotasks();
      final FakeExchange exchange = env.server.exchanges.single;
      exchange.body.addText(sseEvent(generateResponseJson(text: 'o')));
      async.flushMicrotasks();
      expect(stream.events, hasLength(1));

      stream.subscription.pause();
      final Probe<GenerateContentResponse> second = Probe(
        chat.sendMessage(Content.text('2')),
      );
      async.elapse(const Duration(minutes: 1));

      expect(
        env.server.requests,
        hasLength(1),
        reason: 'the paused stream keeps the slot',
      );
      // A paused subscription buffers errors, so the stream's errors cannot show an idle timeout
      // here; the request can: an idle bound that fired would have aborted it.
      expect(
        exchange.request.aborted,
        isFalse,
        reason: 'the idle bounds stop while paused',
      );
      expect(second.isDone, isFalse);

      stream.subscription.resume();
      async.flushMicrotasks();
      expect(
        stream.errors,
        isEmpty,
        reason: 'no error was buffered during the pause',
      );
      exchange.body
        ..addText(
          sseEvent(generateResponseJson(text: 'ne', finishReason: 'STOP')),
        )
        ..close();
      async.flushMicrotasks();

      expect(stream.done, isTrue);
      expect(stream.errors, isEmpty);
      expect(second.value.text, 'two');
      expect(env.server.requests, hasLength(2));
      env.dispose();
      async.flushMicrotasks();
    });
  });

  group('timeout counted from the call while queued', () {
    test('a queued sendMessage ends at its deadline without being sent', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        env.server.enqueue(ScriptedAnswer.live(headers: jsonHeaders));
        final ChatSession chat = _model(env).startChat();

        final Probe<GenerateContentResponse> first = Probe(
          chat.sendMessage(Content.text('1')),
        );
        final Probe<GenerateContentResponse> second = Probe(
          chat.sendMessage(
            Content.text('2'),
            timeout: const Duration(seconds: 3),
          ),
        );

        async.elapse(const Duration(milliseconds: 2900));
        expect(second.isDone, isFalse);
        async.elapse(const Duration(milliseconds: 100));

        final FirebaseAIException error = second.error as FirebaseAIException;
        expect(error.code, 'deadline-exceeded');
        expect(error.httpStatus, isNull);
        expect(first.isDone, isFalse);
        expect(env.server.requests, hasLength(1));

        env.server.exchanges.single.body
          ..addText(
            '{"candidates": [{"content": {"parts": [{"text": "one"}]}}]}',
          )
          ..close();
        async.flushMicrotasks();
        expect(first.value.text, 'one');
        expect(
          env.server.requests,
          hasLength(1),
          reason: 'the timed-out send is never sent',
        );
        expect(_describe(chat.history), <String>['user:1', 'model:one']);
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test('a queued sendMessage aborted while it waits is never sent', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        env.server
          ..enqueue(ScriptedAnswer.live(headers: jsonHeaders))
          ..enqueue(ScriptedAnswer.json(generateResponseJson(text: 'three')));
        final ChatSession chat = _model(env).startChat();
        final Completer<void> trigger = Completer<void>();

        Probe(chat.sendMessage(Content.text('1')));
        final Probe<GenerateContentResponse> second = Probe(
          chat.sendMessage(Content.text('2'), abortTrigger: trigger.future),
        );
        final Probe<GenerateContentResponse> third = Probe(
          chat.sendMessage(Content.text('3')),
        );
        async.elapse(const Duration(seconds: 1));
        trigger.complete();
        async.flushMicrotasks();

        expect((second.error as FirebaseAIException).code, 'cancelled');
        expect(
          third.isDone,
          isFalse,
          reason: 'the first send still holds the slot',
        );

        env.server.exchanges.single.body
          ..addText(
            '{"candidates": [{"content": {"parts": [{"text": "one"}]}}]}',
          )
          ..close();
        async.flushMicrotasks();
        expect(third.value.text, 'three');
        expect(env.server.requests, hasLength(2));
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test(
      'a stream timeout counts from the listen, not from sendMessageStream',
      () {
        fakeAsync((FakeAsync async) {
          final AiTestEnv env = AiTestEnv(autoTearDown: false);
          env.server.enqueue(
            ScriptedAnswer.live(headers: sseHeaders, holdHeaders: true),
          );
          final ChatSession chat = _model(env).startChat();

          final Stream<GenerateContentResponse> stream = chat.sendMessageStream(
            Content.text('1'),
            timeout: const Duration(seconds: 3),
          );
          async.elapse(const Duration(seconds: 2));
          final StreamRecorder<GenerateContentResponse> recorder =
              StreamRecorder(stream);
          async.elapse(const Duration(milliseconds: 2900));
          expect(recorder.errors, isEmpty);
          async.elapse(const Duration(milliseconds: 100));

          expect(
            (recorder.errors.single as FirebaseAIException).code,
            'deadline-exceeded',
          );
          expect(chat.history, isEmpty);
          env.dispose();
          async.flushMicrotasks();
        });
      },
    );

    test('a queued stream ends at its deadline without being sent', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        env.server.enqueue(ScriptedAnswer.live(headers: jsonHeaders));
        final ChatSession chat = _model(env).startChat();

        Probe(chat.sendMessage(Content.text('1')));
        final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
          chat.sendMessageStream(
            Content.text('2'),
            timeout: const Duration(seconds: 3),
          ),
        );
        async.elapse(const Duration(seconds: 3));

        expect(
          (recorder.errors.single as FirebaseAIException).code,
          'deadline-exceeded',
        );
        expect(recorder.done, isTrue);
        expect(env.server.requests, hasLength(1));
        env.dispose();
        async.flushMicrotasks();
      });
    });
  });

  test(
    'a chat stream cancelled while queued disposes its call and lets the next send go',
    () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        env.server
          ..enqueue(ScriptedAnswer.live(headers: jsonHeaders))
          ..enqueue(ScriptedAnswer.json(generateResponseJson(text: 'three')));
        final ChatSession chat = _model(env).startChat();
        // A timeout no other timer of the test has, to find the call's deadline timer.
        const Duration marker = Duration(seconds: 77);

        Probe(chat.sendMessage(Content.text('1')));
        final StreamRecorder<GenerateContentResponse> queued = StreamRecorder(
          chat.sendMessageStream(Content.text('2'), timeout: marker),
        );
        async.flushMicrotasks();
        expect(
          async.pendingTimers.where(
            (FakeTimer timer) => timer.duration == marker,
          ),
          hasLength(1),
        );

        unawaited(queued.subscription.cancel());
        async.flushMicrotasks();
        expect(
          async.pendingTimers.where(
            (FakeTimer timer) => timer.duration == marker,
          ),
          isEmpty,
          reason: 'the call was disposed: its deadline timer is gone',
        );

        final Probe<GenerateContentResponse> third = Probe(
          chat.sendMessage(Content.text('3')),
        );
        env.server.exchanges.single.body
          ..addText(
            '{"candidates": [{"content": {"parts": [{"text": "one"}]}}]}',
          )
          ..close();
        async.elapse(const Duration(seconds: 100));

        expect(third.value.text, 'three');
        expect(
          env.server.requests,
          hasLength(2),
          reason: 'the cancelled stream is never sent',
        );
        expect(queued.errors, isEmpty);
        expect(queued.events, isEmpty);
        expect(_describe(chat.history), <String>[
          'user:1',
          'model:one',
          'user:3',
          'model:three',
        ]);
        env.dispose();
        async.flushMicrotasks();
      });
    },
  );

  group('history after success, error, cancel and timeout', () {
    test('success appends the message and the reply', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        ScriptedAnswer.json(
          generateResponseJson(text: 'hello', finishReason: 'STOP'),
        ),
      );
      final ChatSession chat = _model(env).startChat();

      await chat.sendMessage(Content.text('hi'));
      expect(_describe(chat.history), <String>['user:hi', 'model:hello']);
    });

    test('a stream appends the aggregate once it ended', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        sseBody(<Object?>[
          generateResponseJson(text: 'hel'),
          generateResponseJson(text: ''),
          generateResponseJson(text: 'lo', finishReason: 'STOP'),
        ]),
      );
      final ChatSession chat = _model(env).startChat();

      final List<GenerateContentResponse> chunks = await chat
          .sendMessageStream(Content.text('hi'))
          .toList();
      expect(chunks, hasLength(3));
      expect(_describe(chat.history), <String>['user:hi', 'model:hel|lo']);
    });

    test('an error leaves the history unchanged', () async {
      final AiTestEnv env = AiTestEnv();
      final ChatSession chat = _model(env).startChat();
      env.server.enqueue(
        ScriptedAnswer.envelope(400, errorStatus: 'INVALID_ARGUMENT'),
      );
      await expectLater(
        chat.sendMessage(Content.text('hi')),
        throwsA(isA<FirebaseAIException>()),
      );
      expect(chat.history, isEmpty);

      env.server.enqueue(
        sseBody(<Object?>[
          generateResponseJson(text: 'partial'),
        ], bodyError: StateError('FAKE-BODY-ERROR')),
      );
      await expectLater(
        chat.sendMessageStream(Content.text('hi')).toList(),
        throwsA(isA<FirebaseAIException>()),
      );
      expect(chat.history, isEmpty, reason: 'a failed stream appends nothing');
    });

    test('a cancel leaves the history unchanged', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        env.server
          ..enqueue(ScriptedAnswer.live(headers: jsonHeaders))
          ..enqueue(ScriptedAnswer.live(headers: sseHeaders))
          ..enqueue(ScriptedAnswer.live(headers: sseHeaders));
        final ChatSession chat = _model(env).startChat();

        final Completer<void> trigger = Completer<void>();
        final Probe<GenerateContentResponse> unary = Probe(
          chat.sendMessage(Content.text('a'), abortTrigger: trigger.future),
        );
        async.flushMicrotasks();
        trigger.complete();
        async.flushMicrotasks();
        expect((unary.error as FirebaseAIException).code, 'cancelled');
        expect(chat.history, isEmpty);

        final Completer<void> streamTrigger = Completer<void>();
        final StreamRecorder<GenerateContentResponse> aborted = StreamRecorder(
          chat.sendMessageStream(
            Content.text('b'),
            abortTrigger: streamTrigger.future,
          ),
        );
        async.flushMicrotasks();
        env.server.exchanges[1].body.addText(
          sseEvent(generateResponseJson(text: 'x')),
        );
        async.flushMicrotasks();
        streamTrigger.complete();
        async.flushMicrotasks();
        expect(
          (aborted.errors.single as FirebaseAIException).code,
          'cancelled',
        );
        expect(chat.history, isEmpty);

        final StreamRecorder<GenerateContentResponse> cancelled =
            StreamRecorder(chat.sendMessageStream(Content.text('c')));
        async.flushMicrotasks();
        env.server.exchanges[2].body.addText(
          sseEvent(generateResponseJson(text: 'y')),
        );
        async.flushMicrotasks();
        expect(cancelled.events, hasLength(1));
        unawaited(cancelled.subscription.cancel());
        async.flushMicrotasks();
        expect(env.server.exchanges[2].request.aborted, isTrue);
        expect(
          chat.history,
          isEmpty,
          reason: 'a cancelled subscription appends nothing',
        );
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test('a timeout leaves the history unchanged', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        env.server
          ..enqueue(ScriptedAnswer.live(headers: jsonHeaders))
          ..enqueue(ScriptedAnswer.live(headers: sseHeaders));
        final ChatSession chat = _model(
          env,
          streamIdleTimeout: const Duration(seconds: 5),
        ).startChat();

        final Probe<GenerateContentResponse> unary = Probe(
          chat.sendMessage(
            Content.text('a'),
            timeout: const Duration(seconds: 2),
          ),
        );
        async.elapse(const Duration(seconds: 2));
        expect((unary.error as FirebaseAIException).code, 'deadline-exceeded');
        expect(chat.history, isEmpty);

        final StreamRecorder<GenerateContentResponse> stream = StreamRecorder(
          chat.sendMessageStream(Content.text('b')),
        );
        async.flushMicrotasks();
        env.server.exchanges[1].body.addText(
          sseEvent(generateResponseJson(text: 'x')),
        );
        async.elapse(const Duration(seconds: 6));
        expect(
          (stream.errors.single as FirebaseAIException).code,
          'deadline-exceeded',
        );
        expect(chat.history, isEmpty);
        env.dispose();
        async.flushMicrotasks();
      });
    });
  });

  group('§6 row 4', () {
    test('blocked prompt leaves history unchanged', () async {
      final AiTestEnv env = AiTestEnv();
      env.server
        ..enqueue(ScriptedAnswer.json(_blockedPrompt))
        ..enqueue(sseBody(<Object?>[_blockedPrompt]));
      final ChatSession chat = _model(env).startChat();

      final GenerateContentResponse response = await chat.sendMessage(
        Content.text('bad'),
      );
      expect(response.candidates, isEmpty, reason: 'the response is returned');
      expect(
        () => response.text,
        throwsA(
          isA<FirebaseAIException>().having(
            (e) => e.code,
            'code',
            'response-error',
          ),
        ),
      );
      expect(chat.history, isEmpty);

      final List<GenerateContentResponse> chunks = await chat
          .sendMessageStream(Content.text('bad'))
          .toList();
      expect(chunks.single.promptFeedback?.blockReason, BlockReason.safety);
      expect(chat.history, isEmpty);
    });

    test('SAFETY reply is not appended', () async {
      final AiTestEnv env = AiTestEnv();
      final Map<String, Object?> unsafe = _reply(<Map<String, Object?>>[
        <String, Object?>{'text': 'unsafe text'},
      ], finishReason: 'SAFETY');
      env.server
        ..enqueue(ScriptedAnswer.json(unsafe))
        ..enqueue(
          sseBody(<Object?>[
            generateResponseJson(text: 'start'),
            _reply(<Map<String, Object?>>[
              <String, Object?>{'text': 'unsafe'},
            ], finishReason: 'SAFETY'),
          ]),
        );
      final ChatSession chat = _model(env).startChat();

      final GenerateContentResponse response = await chat.sendMessage(
        Content.text('x'),
      );
      expect(response.candidates.single.finishReason, FinishReason.safety);
      expect(chat.history, isEmpty);

      await chat.sendMessageStream(Content.text('x')).toList();
      expect(chat.history, isEmpty, reason: 'the aggregate ends in SAFETY');
    });

    test('a candidate without parts is not appended', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        ScriptedAnswer.json(
          _reply(<Map<String, Object?>>[], finishReason: 'STOP'),
        ),
      );
      final ChatSession chat = _model(env).startChat();

      await chat.sendMessage(Content.text('x'));
      expect(chat.history, isEmpty);
    });
  });

  test('a MAX_TOKENS reply is appended, and so is OTHER', () async {
    final AiTestEnv env = AiTestEnv();
    env.server
      ..enqueue(
        ScriptedAnswer.json(
          generateResponseJson(text: 'cut', finishReason: 'MAX_TOKENS'),
        ),
      )
      ..enqueue(
        ScriptedAnswer.json(
          generateResponseJson(text: 'odd', finishReason: 'OTHER'),
        ),
      );
    final ChatSession chat = _model(env).startChat();

    await chat.sendMessage(Content.text('a'));
    await chat.sendMessage(Content.text('b'));
    expect(_describe(chat.history), <String>[
      'user:a',
      'model:cut',
      'user:b',
      'model:odd',
    ]);
  });

  group('the empty-text-part skip, unary replies too', () {
    test(
      'an empty text part without a signature is dropped from the appended reply',
      () async {
        final AiTestEnv env = AiTestEnv();
        env.server.enqueue(
          ScriptedAnswer.json(
            _reply(<Map<String, Object?>>[
              <String, Object?>{'text': ''},
              <String, Object?>{'text': 'kept'},
              <String, Object?>{
                'text': '',
                'thoughtSignature': 'FAKE-SIGNATURE',
              },
            ], finishReason: 'STOP'),
          ),
        );
        final ChatSession chat = _model(env).startChat();

        final GenerateContentResponse response = await chat.sendMessage(
          Content.text('a'),
        );
        expect(
          response.candidates.single.content.parts,
          hasLength(3),
          reason: 'the response is whole',
        );
        final List<Part> reply = chat.history.last.parts;
        expect(reply, hasLength(2));
        expect((reply[0] as TextPart).text, 'kept');
        expect(reply[1].thoughtSignature, 'FAKE-SIGNATURE');
      },
    );

    test('a reply of only empty text parts is not appended', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        ScriptedAnswer.json(
          _reply(<Map<String, Object?>>[
            <String, Object?>{'text': ''},
          ], finishReason: 'STOP'),
        ),
      );
      final ChatSession chat = _model(env).startChat();

      await chat.sendMessage(Content.text('a'));
      expect(chat.history, isEmpty);
    });

    test('a reply without a role is appended with role model', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        ScriptedAnswer.json(<String, Object?>{
          'candidates': <Object?>[
            <String, Object?>{
              'content': <String, Object?>{
                'parts': <Object?>[
                  <String, Object?>{'text': 'no role'},
                ],
              },
            },
          ],
        }),
      );
      final ChatSession chat = _model(env).startChat();

      await chat.sendMessage(Content.text('a'));
      expect(_describe(chat.history), <String>['user:a', 'model:no role']);
    });
  });

  test('restored history with an image reply', () async {
    // §6 row 5: no per-role part table; a model reply holding inline data loads and is sent.
    final AiTestEnv env = AiTestEnv();
    env.server.enqueue(ScriptedAnswer.json(generateResponseJson(text: 'nice')));
    final ChatSession chat = _model(env).startChat(
      history: <Content>[
        Content.text('draw a cat'),
        Content.model(<Part>[
          const TextPart('here'),
          InlineDataPart('image/png', Uint8List.fromList(<int>[1, 2, 3])),
        ]),
      ],
    );

    await chat.sendMessage(Content.text('thanks'));

    final List<Map<String, Object?>> sent = _contents(
      env.server.requests.single,
    );
    expect(sent.map((Map<String, Object?> c) => c['role']), <String>[
      'user',
      'model',
      'user',
    ]);
    final List<Object?> modelParts = sent[1]['parts']! as List<Object?>;
    expect(modelParts[1], <String, Object?>{
      'inlineData': <String, Object?>{'mimeType': 'image/png', 'data': 'AQID'},
    });
    expect(_describe(chat.history), <String>[
      'user:draw a cat',
      'model:here|<image/png>',
      'user:thanks',
      'model:nice',
    ]);
  });

  test('a function-role history loads and is sent as it is', () async {
    final AiTestEnv env = AiTestEnv();
    env.server.enqueue(ScriptedAnswer.json(generateResponseJson(text: 'done')));
    final ChatSession chat = _model(env).startChat(
      history: <Content>[
        Content.text('weather?'),
        Content.model(const <Part>[
          FunctionCall('weather', <String, Object?>{'city': 'Cluj'}),
        ]),
        Content(ContentRole.function, const <Part>[
          FunctionResponse('weather', <String, Object?>{'t': 20}),
        ]),
        Content.model(const <Part>[TextPart('20 degrees')]),
      ],
    );

    await chat.sendMessage(Content.text('thanks'));

    expect(_roles(env.server.requests.single), <String>[
      'user',
      'model',
      'function',
      'model',
      'user',
    ]);
    expect(chat.history, hasLength(6));
  });

  test(
    'each send carries the chat settings and the model tools and system instruction',
    () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(ScriptedAnswer.json(generateResponseJson(text: 'ok')));
      final GenerativeModel model = env.googleAI().generativeModel(
        model: 'ok',
        systemInstruction: Content.system('be brief'),
        generationConfig: GenerationConfig(temperature: 0.1),
      );
      final ChatSession chat = model.startChat(
        generationConfig: GenerationConfig(temperature: 0.9),
      );

      await chat.sendMessage(Content.text('hi'));

      final Map<String, Object?> body =
          env.server.requests.single.json! as Map<String, Object?>;
      expect(body['systemInstruction'], isNotNull);
      expect(
        (body['generationConfig']! as Map<String, Object?>)['temperature'],
        0.9,
      );
    },
  );
}
