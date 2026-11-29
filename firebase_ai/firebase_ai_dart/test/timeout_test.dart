// Deadlines and idle bounds (spec §5.3, §5.5, §5.9 rule 4), on fake time.
//
// The request layer measures what remains of a deadline with a real Stopwatch, so under fake time
// the values handed to the transport are close to the whole timeout. These tests assert when a
// call ends and with which code, never those values. A check just before a deadline that the
// transport also bounds keeps a 1 s margin, so real time spent before the send cannot end the
// call early.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

final List<Content> _prompt = <Content>[Content.text('Say hi')];

/// Runs [body] in fake time with an environment that is disposed before the zone ends.
void _fake(void Function(FakeAsync async, AiTestEnv env) body) {
  fakeAsync((FakeAsync async) {
    final AiTestEnv env = AiTestEnv(autoTearDown: false);
    body(async, env);
    env.dispose();
    async.flushMicrotasks();
  });
}

void _expectDeadline(Object error) {
  expect(error, isA<FirebaseAIException>());
  final FirebaseAIException exception = error as FirebaseAIException;
  expect(exception.code, 'deadline-exceeded');
  expect(exception.httpStatus, isNull, reason: 'a local deadline');
  expect(exception.message, isNot(contains('streamIdleTimeout')));
}

FirebaseAIException _streamError(
  StreamRecorder<GenerateContentResponse> recorder,
) {
  expect(recorder.errors, hasLength(1), reason: '${recorder.errors}');
  return recorder.errors.single as FirebaseAIException;
}

void main() {
  test('headers stalled: a unary call ends at its deadline', () {
    _fake((FakeAsync async, AiTestEnv env) {
      env.server.enqueue(
        ScriptedAnswer.live(headers: jsonHeaders, holdHeaders: true),
      );
      final GenerativeModel model = env.googleAI().generativeModel(
        model: 'ok',
        requestTimeout: const Duration(seconds: 10),
      );
      final Probe<GenerateContentResponse> call = Probe(
        model.generateContent(_prompt),
      );

      async.elapse(const Duration(seconds: 9));
      expect(call.isDone, isFalse);
      async.elapse(const Duration(seconds: 1));

      _expectDeadline(call.error);
      expect(env.server.exchanges.single.request.aborted, isTrue);
    });
  });

  test('stalled unary body times out', () {
    // §6 row 2: the deadline lasts until the whole body is read, not only until the headers.
    _fake((FakeAsync async, AiTestEnv env) {
      env.server.enqueue(ScriptedAnswer.live(headers: jsonHeaders));
      final GenerativeModel model = env.googleAI().generativeModel(
        model: 'ok',
        requestTimeout: const Duration(seconds: 10),
      );
      final Probe<GenerateContentResponse> call = Probe(
        model.generateContent(_prompt),
      );
      async.flushMicrotasks();
      final FakeExchange exchange = env.server.exchanges.single;
      expect(exchange.headersSent, isTrue);
      exchange.body.addText('{"candidates": [');

      async.elapse(const Duration(seconds: 9));
      expect(call.isDone, isFalse);
      async.elapse(const Duration(seconds: 1));

      _expectDeadline(call.error);
      expect(exchange.request.aborted, isTrue);
    });
  });

  test('a stream stalled before its headers ends at its deadline', () {
    _fake((FakeAsync async, AiTestEnv env) {
      env.server.enqueue(
        ScriptedAnswer.live(headers: sseHeaders, holdHeaders: true),
      );
      final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
        env
            .googleAI()
            .generativeModel(
              model: 'ok',
              requestTimeout: const Duration(seconds: 10),
              streamIdleTimeout: const Duration(seconds: 100),
            )
            .generateContentStream(_prompt),
      );

      async.elapse(const Duration(seconds: 9));
      expect(recorder.errors, isEmpty);
      async.elapse(const Duration(seconds: 1));

      _expectDeadline(_streamError(recorder));
      expect(recorder.done, isTrue);
      expect(env.server.exchanges.single.request.aborted, isTrue);
    });
  });

  test('stream idle timeout', () {
    // §6 row 13, first bound: no bytes at all after the headers. The event timer has the same
    // duration and starts at the same time, and every event is also bytes, so from outside the
    // library this row cannot tell the two apart: in effect it pins the event timer. The no-bytes
    // bound itself is the transport's `idleTimeout`, tested in _firebase_transport_dart.
    _fake((FakeAsync async, AiTestEnv env) {
      env.server.enqueue(ScriptedAnswer.live(headers: sseHeaders));
      final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
        env
            .googleAI()
            .generativeModel(
              model: 'ok',
              requestTimeout: const Duration(seconds: 100),
              streamIdleTimeout: const Duration(seconds: 5),
            )
            .generateContentStream(_prompt),
      );
      async.flushMicrotasks();
      expect(env.server.exchanges.single.headersSent, isTrue);

      async.elapse(const Duration(milliseconds: 4900));
      expect(recorder.errors, isEmpty);
      async.elapse(const Duration(milliseconds: 100));

      _expectDeadline(_streamError(recorder));
      expect(recorder.done, isTrue);
      expect(env.server.exchanges.single.request.aborted, isTrue);
    });
  });

  group('keep-alive comment does not restart the timer', () {
    // §6 row 13, second bound: only a decoded event restarts the event timer.
    test('comments after one event', () {
      _fake((FakeAsync async, AiTestEnv env) {
        env.server.enqueue(ScriptedAnswer.live(headers: sseHeaders));
        final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
          env
              .googleAI()
              .generativeModel(
                model: 'ok',
                requestTimeout: const Duration(seconds: 100),
                streamIdleTimeout: const Duration(seconds: 5),
              )
              .generateContentStream(_prompt),
        );
        async.flushMicrotasks();
        final FakeExchange exchange = env.server.exchanges.single;
        exchange.body.addText(sseEvent(generateResponseJson(text: 'first')));
        async.flushMicrotasks();
        expect(recorder.events, hasLength(1));

        for (int second = 1; second <= 4; second++) {
          async.elapse(const Duration(seconds: 1));
          exchange.body.addText(sseComment());
          async.flushMicrotasks();
          expect(recorder.errors, isEmpty, reason: 'at ${second}s');
        }
        async.elapse(const Duration(milliseconds: 900));
        exchange.body.addText(sseComment());
        async.flushMicrotasks();
        expect(recorder.errors, isEmpty);
        async.elapse(const Duration(milliseconds: 100));

        _expectDeadline(_streamError(recorder));
        expect(recorder.events, hasLength(1));
        expect(exchange.request.aborted, isTrue);
      });
    });

    test('comments and no event at all', () {
      _fake((FakeAsync async, AiTestEnv env) {
        env.server.enqueue(ScriptedAnswer.live(headers: sseHeaders));
        final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
          env
              .googleAI()
              .generativeModel(
                model: 'ok',
                requestTimeout: const Duration(seconds: 100),
                streamIdleTimeout: const Duration(seconds: 5),
              )
              .generateContentStream(_prompt),
        );
        async.flushMicrotasks();
        final FakeExchange exchange = env.server.exchanges.single;

        for (int second = 1; second <= 4; second++) {
          async.elapse(const Duration(seconds: 1));
          exchange.body.addText(sseComment());
        }
        async.elapse(const Duration(milliseconds: 900));
        expect(recorder.errors, isEmpty);
        async.elapse(const Duration(milliseconds: 100));

        _expectDeadline(_streamError(recorder));
        expect(recorder.events, isEmpty);
      });
    });

    test('events keep the stream open past the idle timeout', () {
      _fake((FakeAsync async, AiTestEnv env) {
        env.server.enqueue(ScriptedAnswer.live(headers: sseHeaders));
        final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
          env
              .googleAI()
              .generativeModel(
                model: 'ok',
                requestTimeout: const Duration(seconds: 100),
                streamIdleTimeout: const Duration(seconds: 5),
              )
              .generateContentStream(_prompt),
        );
        async.flushMicrotasks();
        final FakeExchange exchange = env.server.exchanges.single;

        for (int i = 0; i < 6; i++) {
          async.elapse(const Duration(seconds: 4));
          exchange.body.addText(sseEvent(generateResponseJson(text: '$i')));
        }
        exchange.body.close();
        async.flushMicrotasks();

        expect(recorder.errors, isEmpty);
        expect(recorder.events, hasLength(6));
        expect(recorder.done, isTrue);
      });
    });
  });

  test('streamIdleTimeout: null disables both idle bounds', () {
    _fake((FakeAsync async, AiTestEnv env) {
      env.server.enqueue(ScriptedAnswer.live(headers: sseHeaders));
      final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
        env
            .googleAI()
            .generativeModel(
              model: 'ok',
              requestTimeout: const Duration(seconds: 10),
              streamIdleTimeout: null,
            )
            .generateContentStream(_prompt),
      );
      async.flushMicrotasks();
      final FakeExchange exchange = env.server.exchanges.single;

      async.elapse(const Duration(hours: 1));
      exchange.body.addText(sseComment());
      async.elapse(const Duration(hours: 1));
      expect(
        recorder.errors,
        isEmpty,
        reason: 'neither no bytes nor no events end it',
      );

      exchange.body
        ..addText(
          sseEvent(generateResponseJson(text: 'late', finishReason: 'STOP')),
        )
        ..close();
      async.flushMicrotasks();
      expect(recorder.errors, isEmpty);
      expect(recorder.events.single.text, 'late');
      expect(recorder.done, isTrue);
    });
  });

  group('per-model and per-call values', () {
    test('the model requestTimeout bounds a call that gives none', () {
      _fake((FakeAsync async, AiTestEnv env) {
        env.server.enqueue(ScriptedAnswer.live(holdHeaders: true));
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
          requestTimeout: const Duration(seconds: 7),
        );
        final Probe<CountTokensResponse> call = Probe(
          model.countTokens(_prompt),
        );

        async.elapse(const Duration(seconds: 6));
        expect(call.isDone, isFalse);
        async.elapse(const Duration(seconds: 1));
        _expectDeadline(call.error);
      });
    });

    test(
      'a call timeout replaces the model requestTimeout, shorter or longer',
      () {
        _fake((FakeAsync async, AiTestEnv env) {
          env.server
            ..enqueue(ScriptedAnswer.live(holdHeaders: true))
            ..enqueue(ScriptedAnswer.live(holdHeaders: true));
          final GenerativeModel model = env.googleAI().generativeModel(
            model: 'ok',
            requestTimeout: const Duration(seconds: 10),
          );
          final Probe<GenerateContentResponse> shorter = Probe(
            model.generateContent(_prompt, timeout: const Duration(seconds: 3)),
          );
          final Probe<GenerateContentResponse> longer = Probe(
            model.generateContent(
              _prompt,
              timeout: const Duration(seconds: 20),
            ),
          );

          async.elapse(const Duration(seconds: 2));
          expect(shorter.isDone, isFalse);
          async.elapse(const Duration(seconds: 1));
          _expectDeadline(shorter.error);

          async.elapse(const Duration(seconds: 10));
          expect(longer.isDone, isFalse, reason: 'past the model value');
          async.elapse(const Duration(seconds: 7));
          _expectDeadline(longer.error);
        });
      },
    );

    test('a zero call timeout ends the call at once and sends nothing', () {
      _fake((FakeAsync async, AiTestEnv env) {
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
        );
        final Probe<GenerateContentResponse> call = Probe(
          model.generateContent(_prompt, timeout: Duration.zero),
        );
        async.flushMicrotasks();
        async.elapse(Duration.zero);

        _expectDeadline(call.error);
        expect(env.server.requests, isEmpty);
      });
    });

    test(
      'a stream call timeout replaces requestTimeout and streamIdleTimeout',
      () {
        _fake((FakeAsync async, AiTestEnv env) {
          env.server.enqueue(ScriptedAnswer.live(headers: sseHeaders));
          final StreamRecorder<GenerateContentResponse> recorder =
              StreamRecorder(
                env
                    .googleAI()
                    .generativeModel(
                      model: 'ok',
                      requestTimeout: const Duration(seconds: 100),
                      streamIdleTimeout: const Duration(seconds: 100),
                    )
                    .generateContentStream(
                      _prompt,
                      timeout: const Duration(seconds: 4),
                    ),
              );
          async.flushMicrotasks();
          final FakeExchange exchange = env.server.exchanges.single;
          async.elapse(const Duration(seconds: 3));
          exchange.body.addText(sseEvent(generateResponseJson(text: 'a')));
          async.flushMicrotasks();
          expect(recorder.events, hasLength(1));

          async.elapse(const Duration(milliseconds: 3900));
          expect(
            recorder.errors,
            isEmpty,
            reason: 'the event restarted the 4 s bound',
          );
          async.elapse(const Duration(milliseconds: 100));
          _expectDeadline(_streamError(recorder));
        });
      },
    );

    test('a stream call timeout bounds the wait for the headers', () {
      _fake((FakeAsync async, AiTestEnv env) {
        env.server.enqueue(
          ScriptedAnswer.live(headers: sseHeaders, holdHeaders: true),
        );
        final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
          env
              .googleAI()
              .generativeModel(
                model: 'ok',
                requestTimeout: const Duration(seconds: 100),
              )
              .generateContentStream(
                _prompt,
                timeout: const Duration(seconds: 2),
              ),
        );

        async.elapse(const Duration(seconds: 1));
        expect(recorder.errors, isEmpty);
        async.elapse(const Duration(seconds: 1));
        _expectDeadline(_streamError(recorder));
      });
    });
  });

  group('the token wait inside the call deadline', () {
    test('a unary call whose Auth provider does not answer', () {
      _fake((FakeAsync async, AiTestEnv env) {
        final SilentAuth auth = SilentAuth();
        env.installAuth(auth);
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
        );
        final Probe<GenerateContentResponse> call = Probe(
          model.generateContent(_prompt, timeout: const Duration(seconds: 3)),
        );

        async.elapse(const Duration(milliseconds: 2500));
        expect(call.isDone, isFalse);
        expect(
          auth.callCount,
          greaterThan(0),
          reason: 'the call waits on the provider',
        );
        async.elapse(const Duration(milliseconds: 500));

        _expectDeadline(call.error);
        expect(env.server.requests, isEmpty, reason: 'nothing is sent');

        async.elapse(const Duration(seconds: 30));
        for (final Completer<GetTokenResult> waiting in auth.waiting) {
          waiting.complete(GetTokenResult(fakeAuthToken));
        }
        async.flushMicrotasks();
        expect(
          env.server.requests,
          isEmpty,
          reason: 'a late token sends nothing',
        );
      });
    });

    test('a stream whose App Check provider does not answer', () {
      _fake((FakeAsync async, AiTestEnv env) {
        env.appCheck = FakeAppCheckProvider.silent();
        final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
          env
              .googleAI()
              .generativeModel(model: 'ok')
              .generateContentStream(
                _prompt,
                timeout: const Duration(seconds: 3),
              ),
        );

        async.elapse(const Duration(milliseconds: 2500));
        expect(recorder.errors, isEmpty);
        async.elapse(const Duration(milliseconds: 500));

        _expectDeadline(_streamError(recorder));
        expect(env.server.requests, isEmpty);
      });
    });

    test('the deadline counts from the listen, not from the call', () {
      _fake((FakeAsync async, AiTestEnv env) {
        env.server.enqueue(
          ScriptedAnswer.live(headers: sseHeaders, holdHeaders: true),
        );
        final Stream<GenerateContentResponse> stream = env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContentStream(
              _prompt,
              timeout: const Duration(seconds: 3),
            );
        async.elapse(const Duration(seconds: 2));
        final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
          stream,
        );

        async.elapse(const Duration(milliseconds: 2900));
        expect(recorder.errors, isEmpty);
        async.elapse(const Duration(milliseconds: 100));
        _expectDeadline(_streamError(recorder));
      });
    });
  });

  group('abort against deadline, first wins', () {
    test('unary: the abort first', () {
      _fake((FakeAsync async, AiTestEnv env) {
        env.server.enqueue(ScriptedAnswer.live(holdHeaders: true));
        final Completer<void> trigger = Completer<void>();
        final Probe<GenerateContentResponse> call = Probe(
          env
              .googleAI()
              .generativeModel(model: 'ok')
              .generateContent(
                _prompt,
                timeout: const Duration(seconds: 5),
                abortTrigger: trigger.future,
              ),
        );

        async.elapse(const Duration(seconds: 1));
        trigger.complete();
        async.flushMicrotasks();
        expect((call.error as FirebaseAIException).code, 'cancelled');
        // The future has its outcome; what the later deadline could still do is fire a timer.
        // The abort released the call, so no timer of the 5 s deadline is left.
        expect(
          async.pendingTimers.where(
            (FakeTimer timer) => timer.duration >= const Duration(seconds: 3),
          ),
          isEmpty,
        );
      });
    });

    test('unary: the deadline first', () {
      _fake((FakeAsync async, AiTestEnv env) {
        env.server.enqueue(ScriptedAnswer.live(holdHeaders: true));
        final Completer<void> trigger = Completer<void>();
        final Probe<GenerateContentResponse> call = Probe(
          env
              .googleAI()
              .generativeModel(model: 'ok')
              .generateContent(
                _prompt,
                timeout: const Duration(seconds: 2),
                abortTrigger: trigger.future,
              ),
        );

        // The trigger completes 1 ms after the deadline, inside the same elapse and before the
        // test reads the outcome: the caller still gets the deadline's error. (The transport's
        // deadline timer gets what remains on a real Stopwatch, so it fires a few real
        // milliseconds before 2 s; a trigger closer than that cannot be ordered under fake time.)
        Timer(const Duration(milliseconds: 2001), trigger.complete);
        async.elapse(const Duration(seconds: 3));
        expect(trigger.isCompleted, isTrue);
        _expectDeadline(call.error);
      });
    });

    test('stream: the abort first, then the idle bound passes', () {
      _fake((FakeAsync async, AiTestEnv env) {
        env.server.enqueue(ScriptedAnswer.live(headers: sseHeaders));
        final Completer<void> trigger = Completer<void>();
        final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
          env
              .googleAI()
              .generativeModel(
                model: 'ok',
                streamIdleTimeout: const Duration(seconds: 5),
              )
              .generateContentStream(_prompt, abortTrigger: trigger.future),
        );
        async.flushMicrotasks();

        async.elapse(const Duration(seconds: 4));
        trigger.complete();
        async.elapse(const Duration(seconds: 10));

        expect(_streamError(recorder).code, 'cancelled');
      });
    });

    test('stream: the idle bound first, then the abort', () {
      _fake((FakeAsync async, AiTestEnv env) {
        env.server.enqueue(ScriptedAnswer.live(headers: sseHeaders));
        final Completer<void> trigger = Completer<void>();
        final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
          env
              .googleAI()
              .generativeModel(
                model: 'ok',
                streamIdleTimeout: const Duration(seconds: 5),
              )
              .generateContentStream(_prompt, abortTrigger: trigger.future),
        );
        async.flushMicrotasks();

        async.elapse(const Duration(seconds: 5));
        trigger.complete();
        async.elapse(const Duration(seconds: 1));

        _expectDeadline(_streamError(recorder));
      });
    });
  });
}
