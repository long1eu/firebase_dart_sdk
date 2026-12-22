// Streaming (spec §5.5): what the stream emits, how it ends, and what a failure carries.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support/fakes.dart';

final List<Content> _prompt = <Content>[Content.text('Say hi')];

/// The events and the first error of a stream, once it ended.
final class _Drained {
  final List<GenerateContentResponse> events = <GenerateContentResponse>[];
  final List<Object> errors = <Object>[];

  FirebaseAIException get exception {
    expect(errors, hasLength(1), reason: 'exactly one error: $errors');
    expect(errors.single, isA<FirebaseAIException>());
    return errors.single as FirebaseAIException;
  }
}

Future<_Drained> _drain(Stream<GenerateContentResponse> stream) async {
  final _Drained drained = _Drained();
  final Completer<void> done = Completer<void>();
  stream.listen(
    drained.events.add,
    onError: (Object error) => drained.errors.add(error),
    onDone: done.complete,
  );
  await done.future;
  return drained;
}

FirebaseAIException _single(StreamRecorder<GenerateContentResponse> recorder) {
  expect(recorder.errors, hasLength(1), reason: '${recorder.errors}');
  expect(recorder.errors.single, isA<FirebaseAIException>());
  return recorder.errors.single as FirebaseAIException;
}

Map<String, Object?> _usageOnly(int prompt, int candidates) =>
    <String, Object?>{
      'usageMetadata': <String, Object?>{
        'promptTokenCount': prompt,
        'candidatesTokenCount': candidates,
        'totalTokenCount': prompt + candidates,
      },
    };

void main() {
  test(
    'every event emitted, in order, also usage-only and promptFeedback-only events',
    () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        sseBody(<Object?>[
          generateResponseJson(text: 'a'),
          generateResponseJson(text: 'b'),
          <String, Object?>{
            'promptFeedback': <String, Object?>{'safetyRatings': <Object?>[]},
          },
          _usageOnly(2, 3),
        ]),
      );
      final GenerativeModel model = env.googleAI().generativeModel(model: 'ok');

      final List<GenerateContentResponse> events = await model
          .generateContentStream(_prompt)
          .toList();

      expect(
        env.server.requests.single.url,
        modelUrl('ok', 'streamGenerateContent'),
      );
      expect(events, hasLength(4));
      expect(events[0].text, 'a');
      expect(events[1].text, 'b');
      expect(events[2].candidates, isEmpty);
      expect(events[2].promptFeedback, isNotNull);
      expect(
        events[2].text,
        isNull,
        reason: 'no blockReason: the accessor does not throw',
      );
      expect(events[3].candidates, isEmpty);
      expect(events[3].usageMetadata?.totalTokenCount, 5);
    },
  );

  test('usage of the last event', () async {
    // §6 row 3: the usage-only last event is emitted, and the aggregate keeps its usageMetadata.
    final AiTestEnv env = AiTestEnv();
    final GenerativeModel model = env.googleAI().generativeModel(model: 'ok');

    env.server.enqueue(
      sseBody(<Object?>[
        generateResponseJson(text: 'a', promptTokens: 1),
        _usageOnly(4, 6),
      ]),
    );
    final List<GenerateContentResponse> events = await model
        .generateContentStream(_prompt)
        .toList();
    expect(events, hasLength(2));
    expect(events.last.candidates, isEmpty);
    expect(events.last.usageMetadata?.promptTokenCount, 4);
    expect(events.last.usageMetadata?.candidatesTokenCount, 6);
    expect(events.last.usageMetadata?.totalTokenCount, 10);

    env.server.enqueue(
      sseBody(<Object?>[
        generateResponseJson(text: 'a', promptTokens: 1),
        _usageOnly(4, 6),
        errorEnvelopeJson(500, status: 'INTERNAL', message: 'late failure'),
      ]),
    );
    final _Drained failed = await _drain(model.generateContentStream(_prompt));
    expect(failed.events, hasLength(2));
    final GenerateContentResponse? partial = failed.exception.response;
    expect(partial, isNotNull);
    expect(partial!.text, 'a');
    expect(partial.usageMetadata?.totalTokenCount, 10);
  });

  // firebase-js-sdk #10399.
  test('usage counts of earlier events are kept', () async {
    final AiTestEnv env = AiTestEnv();
    env.server.enqueue(
      sseBody(<Object?>[
        <String, Object?>{
          'usageMetadata': <String, Object?>{
            'promptTokenCount': 4,
            'thoughtsTokenCount': 7,
          },
        },
        <String, Object?>{
          'usageMetadata': <String, Object?>{
            'promptTokenCount': 5,
            'totalTokenCount': 12,
          },
        },
        generateResponseJson(text: 'a')..remove('usageMetadata'),
        errorEnvelopeJson(500, status: 'INTERNAL', message: 'late failure'),
      ]),
    );
    final GenerativeModel model = env.googleAI().generativeModel(model: 'ok');
    final _Drained failed = await _drain(model.generateContentStream(_prompt));
    final UsageMetadata? usage = failed.exception.response?.usageMetadata;
    expect(usage?.promptTokenCount, 5);
    expect(usage?.thoughtsTokenCount, 7);
    expect(usage?.totalTokenCount, 12);
  });

  test(
    'an error event ends the stream with its envelope and aborts the request',
    () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        env.server.enqueue(ScriptedAnswer.live(headers: sseHeaders));
        final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
          env
              .googleAI()
              .generativeModel(model: 'ok')
              .generateContentStream(_prompt),
        );
        async.flushMicrotasks();
        final FakeExchange exchange = env.server.exchanges.single;

        exchange.body
          ..addText(sseEvent(generateResponseJson(text: 'a')))
          ..addText(
            sseEvent(
              errorEnvelopeJson(
                429,
                status: 'RESOURCE_EXHAUSTED',
                message: 'slow down',
                details: <Object?>[retryInfoDetail('3s')],
              ),
            ),
          );
        async.flushMicrotasks();

        expect(recorder.events, hasLength(1));
        final FirebaseAIException error = _single(recorder);
        expect(error.code, 'resource-exhausted');
        expect(error.httpStatus, 429);
        expect(error.serverStatus, 'RESOURCE_EXHAUSTED');
        expect(error.serverMessage, 'slow down');
        expect(error.retryAfter, const Duration(seconds: 3));
        expect(error.message, contains('error event'));
        expect(error.response?.text, 'a');
        expect(recorder.done, isTrue);
        expect(exchange.request.aborted, isTrue, reason: 'cancel completed');
        expect(exchange.body.cancelled, isTrue);

        exchange.body.addText(sseEvent(generateResponseJson(text: 'b')));
        async.flushMicrotasks();
        expect(recorder.events, hasLength(1));
        env.dispose();
        async.flushMicrotasks();
      });
    },
  );

  test('stream 400 is an exception', () async {
    // §6 row 1: the error body is never yielded as a chunk.
    final AiTestEnv env = AiTestEnv();
    env.server.enqueue(
      ScriptedAnswer.envelope(
        400,
        errorStatus: 'INVALID_ARGUMENT',
        message: 'bad prompt',
      ),
    );
    final _Drained drained = await _drain(
      env
          .googleAI()
          .generativeModel(model: 'ok')
          .generateContentStream(_prompt),
    );

    expect(drained.events, isEmpty);
    final FirebaseAIException error = drained.exception;
    expect(error.code, 'invalid-argument');
    expect(error.httpStatus, 400);
    expect(error.serverStatus, 'INVALID_ARGUMENT');
    expect(error.serverMessage, 'bad prompt');
    expect(error.response, isNull);
  });

  test(
    'a non-JSON 500 on a stream is an exception with the status code',
    () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        ScriptedAnswer.text(
          '<html>oops</html>',
          status: 500,
          headers: htmlHeaders,
        ),
      );
      final _Drained drained = await _drain(
        env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContentStream(_prompt),
      );

      expect(drained.events, isEmpty);
      expect(drained.exception.code, 'internal');
      expect(drained.exception.httpStatus, 500);
      expect(drained.exception.serverMessage, isNull);
    },
  );

  test('subscription cancel aborts silently', () {
    fakeAsync((FakeAsync async) {
      final AiTestEnv env = AiTestEnv(autoTearDown: false);
      env.server.enqueue(ScriptedAnswer.live(headers: sseHeaders));
      final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
        env
            .googleAI()
            .generativeModel(
              model: 'ok',
              streamIdleTimeout: const Duration(seconds: 5),
            )
            .generateContentStream(_prompt),
      );
      async.flushMicrotasks();
      final FakeExchange exchange = env.server.exchanges.single;
      exchange.body.addText(sseEvent(generateResponseJson(text: 'a')));
      async.flushMicrotasks();
      expect(recorder.events, hasLength(1));

      unawaited(recorder.subscription.cancel());
      async.flushMicrotasks();

      expect(exchange.request.aborted, isTrue);
      expect(exchange.body.cancelled, isTrue);
      exchange.body.addText(sseEvent(generateResponseJson(text: 'b')));
      async.elapse(const Duration(minutes: 5));
      expect(recorder.events, hasLength(1));
      expect(recorder.errors, isEmpty, reason: 'a cancel is not an error');
      env.dispose();
      async.flushMicrotasks();
    });
  });

  test('subscription cancel before the headers aborts silently', () {
    fakeAsync((FakeAsync async) {
      final AiTestEnv env = AiTestEnv(autoTearDown: false);
      env.server.enqueue(
        ScriptedAnswer.live(headers: sseHeaders, holdHeaders: true),
      );
      final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
        env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContentStream(_prompt),
      );
      async.flushMicrotasks();
      final FakeExchange exchange = env.server.exchanges.single;

      unawaited(recorder.subscription.cancel());
      async.flushMicrotasks();

      expect(exchange.request.aborted, isTrue);
      async.elapse(const Duration(minutes: 5));
      expect(recorder.events, isEmpty);
      expect(recorder.errors, isEmpty);
      env.dispose();
      async.flushMicrotasks();
    });
  });

  // A stream has no abortTrigger (it is cancelled by its subscription); a call returning a
  // future has one.
  group('abortTrigger → cancelled (calls returning a future)', () {
    void abortInFlight(void Function(Completer<void> trigger) fire) {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        env.server.enqueue(ScriptedAnswer.live(holdHeaders: true));
        final Completer<void> trigger = Completer<void>();
        final Probe<GenerateContentResponse> call = Probe(
          env
              .googleAI()
              .generativeModel(model: 'ok')
              .generateContent(_prompt, abortTrigger: trigger.future),
        );
        async.flushMicrotasks();
        final FakeExchange exchange = env.server.exchanges.single;

        fire(trigger);
        async.flushMicrotasks();

        final FirebaseAIException error = call.error as FirebaseAIException;
        expect(error.code, 'cancelled');
        expect(error.httpStatus, isNull);
        expect(error.message, isNot(contains('FAKE-TRIGGER-ERROR')));
        expect(error.toString(), isNot(contains('FAKE-TRIGGER-ERROR')));
        expect(exchange.request.aborted, isTrue);
        env.dispose();
        async.flushMicrotasks();
      });
    }

    test('the trigger completes with a value', () {
      abortInFlight((Completer<void> trigger) => trigger.complete());
    });

    test('the trigger completes with an error', () {
      abortInFlight(
        (Completer<void> trigger) =>
            trigger.completeError(StateError('FAKE-TRIGGER-ERROR')),
      );
    });

    test('a trigger completed before the call sends nothing', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
        );
        final Future<void> trigger = Future<void>.value();
        async.flushMicrotasks();

        final Map<String, Probe<Object?>> calls = <String, Probe<Object?>>{
          'generateContent': Probe(
            model.generateContent(_prompt, abortTrigger: trigger),
          ),
          'countTokens': Probe(
            model.countTokens(_prompt, abortTrigger: trigger),
          ),
          'sendMessage': Probe(
            model.startChat().sendMessage(
              Content.text('hi'),
              abortTrigger: trigger,
            ),
          ),
        };
        async.flushMicrotasks();

        for (final MapEntry<String, Probe<Object?>> call in calls.entries) {
          expect(
            (call.value.error as FirebaseAIException).code,
            'cancelled',
            reason: call.key,
          );
        }
        expect(env.server.requests, isEmpty);
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test('a unary call with a completed trigger asks no token provider', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        final LimitedUseAppCheck appCheck = LimitedUseAppCheck();
        env.appCheck = appCheck;
        final Probe<GenerateContentResponse> call = Probe(
          env
              .googleAI(useLimitedUseAppCheckTokens: true)
              .generativeModel(model: 'ok')
              .generateContent(_prompt, abortTrigger: Future<void>.value()),
        );
        async.flushMicrotasks();

        expect(call.error, isA<FirebaseAIException>());
        expect((call.error as FirebaseAIException).code, 'cancelled');
        expect(appCheck.limitedCalls, 0);
        expect(appCheck.calls, isEmpty);
        expect(env.server.requests, isEmpty);
        env.dispose();
        async.flushMicrotasks();
      });
    });
  });

  group('close() during a stream → ai-closed', () {
    test('after a chunk', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        env.server.enqueue(ScriptedAnswer.live(headers: sseHeaders));
        final FirebaseAI ai = env.googleAI();
        final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
          ai.generativeModel(model: 'ok').generateContentStream(_prompt),
        );
        async.flushMicrotasks();
        final FakeExchange exchange = env.server.exchanges.single;
        exchange.body.addText(sseEvent(generateResponseJson(text: 'a')));
        async.flushMicrotasks();

        unawaited(ai.close());
        async.flushMicrotasks();

        final FirebaseAIException error = _single(recorder);
        expect(error.code, 'ai-closed');
        expect(error.httpStatus, isNull);
        expect(error.response?.text, 'a');
        expect(recorder.done, isTrue);
        expect(exchange.request.aborted, isTrue);
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test('before the headers', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        env.server.enqueue(
          ScriptedAnswer.live(headers: sseHeaders, holdHeaders: true),
        );
        final FirebaseAI ai = env.googleAI();
        final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
          ai.generativeModel(model: 'ok').generateContentStream(_prompt),
        );
        async.flushMicrotasks();

        unawaited(ai.close());
        async.flushMicrotasks();

        expect(_single(recorder).code, 'ai-closed');
        expect(env.server.exchanges.single.request.aborted, isTrue);
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test('never listened to: no deadline timer, no call, nothing sent', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        final FirebaseAI ai = env.googleAI();
        final GenerativeModel model = ai.generativeModel(model: 'ok');
        async.flushMicrotasks();
        final int before = async.pendingTimers.length;

        model.generateContentStream(_prompt);
        expect(
          async.pendingTimers.length,
          before,
          reason: 'the call deadline starts at the listen',
        );

        unawaited(ai.close());
        async.flushMicrotasks();

        expect(async.pendingTimers.length, before);
        expect(env.server.requests, isEmpty);
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test('built before close(), listened to after: ai-closed', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        final FirebaseAI ai = env.googleAI();
        final Stream<GenerateContentResponse> stream = ai
            .generativeModel(model: 'ok')
            .generateContentStream(_prompt);
        unawaited(ai.close());
        async.flushMicrotasks();

        final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
          stream,
        );
        async.flushMicrotasks();

        expect(
          (recorder.errors.single as FirebaseAIException).code,
          'ai-closed',
        );
        expect(recorder.done, isTrue);
        expect(env.server.requests, isEmpty);
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test('every listen sends its own request, with its own deadline', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        env.server
          ..enqueue(sseBody(<Object?>[generateResponseJson(text: 'one')]))
          ..enqueue(sseBody(<Object?>[generateResponseJson(text: 'two')]));
        final Stream<GenerateContentResponse> stream = env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContentStream(_prompt);

        final StreamRecorder<GenerateContentResponse> first = StreamRecorder(
          stream,
        );
        async.flushMicrotasks();
        final StreamRecorder<GenerateContentResponse> second = StreamRecorder(
          stream,
        );
        async.flushMicrotasks();

        expect(env.server.requests, hasLength(2));
        expect(first.events.single.text, 'one');
        expect(second.events.single.text, 'two');
        expect(first.done && second.done, isTrue);
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test('cancelling one of two listeners aborts only its request', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        env.server
          ..enqueue(ScriptedAnswer.live(headers: sseHeaders))
          ..enqueue(ScriptedAnswer.live(headers: sseHeaders));
        final Stream<GenerateContentResponse> stream = env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContentStream(_prompt);
        final StreamRecorder<GenerateContentResponse> first = StreamRecorder(
          stream,
        );
        final StreamRecorder<GenerateContentResponse> second = StreamRecorder(
          stream,
        );
        async.flushMicrotasks();
        final FakeExchange firstExchange = env.server.exchanges[0];
        final FakeExchange secondExchange = env.server.exchanges[1];
        firstExchange.body.addText(sseEvent(generateResponseJson(text: 'a1')));
        secondExchange.body.addText(sseEvent(generateResponseJson(text: 'b1')));
        async.flushMicrotasks();

        unawaited(first.subscription.cancel());
        async.flushMicrotasks();
        expect(firstExchange.request.aborted, isTrue);
        expect(secondExchange.request.aborted, isFalse);

        secondExchange.body
          ..addText(sseEvent(generateResponseJson(text: 'b2')))
          ..close();
        async.flushMicrotasks();

        expect(
          first.events.map((GenerateContentResponse r) => r.text),
          <String?>['a1'],
        );
        expect(first.errors, isEmpty);
        expect(
          second.events.map((GenerateContentResponse r) => r.text),
          <String?>['b1', 'b2'],
        );
        expect(second.errors, isEmpty);
        expect(second.done, isTrue);
        env.dispose();
        async.flushMicrotasks();
      });
    });
  });

  group('the partial aggregate on the exception', () {
    test('a failure after two chunks carries their aggregate', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        sseBody(<Object?>[
          generateResponseJson(text: 'Hel'),
          generateResponseJson(text: 'lo', finishReason: 'STOP'),
        ], bodyError: http.ClientException('FAKE-NETWORK-DOWN')),
      );
      final _Drained drained = await _drain(
        env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContentStream(_prompt),
      );

      expect(
        drained.events.map((GenerateContentResponse e) => e.text),
        <String>['Hel', 'lo'],
      );
      final FirebaseAIException error = drained.exception;
      expect(error.code, 'unavailable');
      expect(error.httpStatus, isNull);
      expect(error.cause, isNull);
      final GenerateContentResponse? partial = error.response;
      expect(partial, isNotNull);
      expect(partial!.text, 'Hello');
      expect(partial.candidates.single.content.parts, hasLength(2));
      expect(partial.candidates.single.finishReason, FinishReason.stop);
      expect(error.toString(), isNot(contains('Hel')));
      expect(error.message, isNot(contains('FAKE-NETWORK-DOWN')));
    });

    test('a failure before any chunk carries none', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        sseBody(
          <Object?>[],
          bodyError: http.ClientException('FAKE-NETWORK-DOWN'),
        ),
      );
      final _Drained drained = await _drain(
        env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContentStream(_prompt),
      );

      expect(drained.events, isEmpty);
      expect(drained.exception.code, 'unavailable');
      expect(drained.exception.response, isNull);
    });
  });

  test('nothing is sent until the stream is listened to', () async {
    final AiTestEnv env = AiTestEnv();
    env.server.enqueue(sseBody(<Object?>[generateResponseJson(text: 'a')]));
    final Stream<GenerateContentResponse> stream = env
        .googleAI()
        .generativeModel(model: 'ok')
        .generateContentStream(_prompt);
    await pumpEventQueue();
    expect(env.server.requests, isEmpty);

    final List<GenerateContentResponse> events = await stream.toList();
    expect(events.single.text, 'a');
    expect(env.server.requests, hasLength(1));
  });

  group('an error event with no error.code (decision row 27, E-N1)', () {
    /// Streams one chunk and then [event]; returns what the stream emitted and how it failed.
    Future<_Drained> failWith(Map<String, Object?> event) async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        sseBody(<Object?>[generateResponseJson(text: 'a'), event]),
      );
      return _drain(
        env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContentStream(_prompt),
      );
    }

    test('the status name gives the code and httpStatus is null', () async {
      final _Drained drained = await failWith(<String, Object?>{
        'error': <String, Object?>{
          'status': 'UNAVAILABLE',
          'message': 'try again',
        },
      });
      expect(drained.events, hasLength(1));
      final FirebaseAIException error = drained.exception;
      expect(error.code, 'unavailable');
      expect(error.httpStatus, isNull);
      expect(error.serverStatus, 'UNAVAILABLE');
      expect(error.serverMessage, 'try again');
      expect(error.message, contains('error event'));
      expect(error.response?.text, 'a');
    });

    test(
      'no status either: the code is unknown and httpStatus is null',
      () async {
        final _Drained drained = await failWith(<String, Object?>{
          'error': <String, Object?>{'message': 'something broke'},
        });
        final FirebaseAIException error = drained.exception;
        expect(error.code, 'unknown');
        expect(error.httpStatus, isNull);
        expect(error.serverStatus, isNull);
        expect(error.serverMessage, 'something broke');
      },
    );

    test('an empty error object, and one that is not an object', () async {
      for (final Object? error in <Object?>[
        <String, Object?>{},
        'boom',
        5,
        null,
      ]) {
        final _Drained drained = await failWith(<String, Object?>{
          'error': error,
        });
        expect(drained.events, hasLength(1), reason: '$error');
        expect(drained.exception.code, 'unknown', reason: '$error');
        expect(drained.exception.httpStatus, isNull, reason: '$error');
      }
    });

    test('a code that is not an HTTP status counts as no code', () async {
      for (final Object code in <Object>[
        42,
        99,
        600,
        0,
        -1,
        'fifty',
        '429',
        429.5,
      ]) {
        final _Drained drained = await failWith(<String, Object?>{
          'error': <String, Object?>{'code': code, 'status': 'ABORTED'},
        });
        expect(drained.exception.httpStatus, isNull, reason: '$code');
        expect(drained.exception.code, 'aborted', reason: '$code');
      }
    });

    test(
      'a code alone still gives the status and the code of that status',
      () async {
        final _Drained drained = await failWith(<String, Object?>{
          'error': <String, Object?>{'code': 429},
        });
        expect(drained.exception.httpStatus, 429);
        expect(drained.exception.code, 'resource-exhausted');
        expect(drained.exception.serverStatus, isNull);
      },
    );

    test('the stream still closes after the error', () async {
      final _Drained drained = await failWith(<String, Object?>{
        'error': <String, Object?>{'status': 'INTERNAL'},
      });
      expect(drained.errors, hasLength(1));
      expect(drained.exception.code, 'internal');
    });
  });
}
