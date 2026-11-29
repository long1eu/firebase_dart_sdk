/// Timeouts and cancellation of calls and streams (§5.9): the default and the per-callable
/// timeout, the deadline that covers the token wait, `abortTrigger`, and a cancel or a `close()`
/// that lands during the token wait or as the tokens arrive.
@TestOn('vm')
library;

import 'dart:async';

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

const Duration _ms = Duration(milliseconds: 1);
const String _cancelledMessage = 'The call was cancelled.';
const String _closedMessage = 'This FirebaseFunctions was closed.';

Matcher _functionsError(String code, String message) =>
    isA<FirebaseFunctionsException>()
        .having((FirebaseFunctionsException e) => e.code, 'code', code)
        .having((FirebaseFunctionsException e) => e.message, 'message', message)
        .having(
          (FirebaseFunctionsException e) => e.httpStatus,
          'httpStatus',
          isNull,
        );

Matcher _deadline(String message) =>
    _functionsError('deadline-exceeded', message);

final Matcher _cancelled = _functionsError('cancelled', _cancelledMessage);

final Matcher _closed = _functionsError('cancelled', _closedMessage);

Matcher _resultOf(Object? data) =>
    isA<CallableResult>().having((CallableResult e) => e.data, 'data', data);

/// An instance on [server] whose clock is the fake one.
FirebaseFunctions _functions(
  FakeAsync async,
  FirebaseApp app,
  FakeServer server, {
  required Duration timeout,
}) => FirebaseFunctions.test(
  app,
  httpClient: server,
  timeout: timeout,
  elapsed: () => async.elapsed,
);

/// An Auth provider installed on [app] whose calls wait for the test.
FakeAuthProvider _heldAuth(FirebaseApp app) {
  final FakeAuthProvider auth = FakeAuthProvider()..holdCalls();
  installAuth(app, auth);
  return auth;
}

/// Deletes [app] (which closes its instances) inside the fake zone, without awaiting.
void _end(FakeAsync async, FirebaseApp app) {
  unawaited(app.delete());
  async.flushMicrotasks();
}

/// The largest number of microtask hops the sweeps try between the provider's answer and the
/// cancel; far more than the token path takes to reach the send.
const int _maxHops = 80;

void main() {
  group('timeout values', () {
    test('default 70 s', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.live(holdHeaders: true),
        );
        final FirebaseFunctions functions = FirebaseFunctions.test(
          app,
          httpClient: server,
          elapsed: () => async.elapsed,
        );
        final HttpsCallable callable = functions.httpsCallable('f');
        expect(functions.timeout, const Duration(seconds: 70));
        expect(callable.timeout, const Duration(seconds: 70));

        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          callable.call(),
        );
        async.elapse(const Duration(seconds: 70) - _ms);
        expect(call.isDone, isFalse);
        expect(server.requests, hasLength(1));

        async.elapse(_ms);
        expect(call.error, _deadline('The call did not finish within 70 s.'));
        _end(async, app);
      });
    });

    test('option overrides instance', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.live(holdHeaders: true),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 30),
        );
        final HttpsCallable shorter = functions.httpsCallable(
          'f',
          options: const HttpsCallableOptions(timeout: Duration(seconds: 5)),
        );
        final HttpsCallable longer = functions.httpsCallable(
          'f',
          options: const HttpsCallableOptions(timeout: Duration(seconds: 45)),
        );
        expect(shorter.timeout, const Duration(seconds: 5));
        expect(longer.timeout, const Duration(seconds: 45));

        final Probe<HttpsCallableResult> short = Probe<HttpsCallableResult>(
          shorter.call(),
        );
        final Probe<HttpsCallableResult> long = Probe<HttpsCallableResult>(
          longer.call(),
        );
        async.elapse(const Duration(seconds: 5));
        expect(short.error, _deadline('The call did not finish within 5 s.'));
        expect(long.isDone, isFalse);

        async.elapse(const Duration(seconds: 25));
        expect(long.isDone, isFalse, reason: 'the instance timeout of 30 s');

        async.elapse(const Duration(seconds: 15));
        expect(long.error, _deadline('The call did not finish within 45 s.'));
        _end(async, app);
      });
    });
  });

  group('deadline', () {
    test('deadline aborts the request', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.live(holdHeaders: true),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 3),
        );
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          functions.httpsCallable('f').call(data: <String, Object?>{'a': 1}),
        );
        async.flushMicrotasks();
        expect(server.requests.single.aborted, isFalse);

        async.elapse(const Duration(seconds: 3));
        expect(call.error, _deadline('The call did not finish within 3 s.'));
        expect(server.requests.single.aborted, isTrue);
        expect(server.aborts, 1);
        _end(async, app);
      });
    });

    test('deadline aborts the request while its body is being read', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.live(headers: jsonHeaders),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 3),
        );
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          functions.httpsCallable('f').call(),
        );
        async.flushMicrotasks();
        server.exchanges.single.body.addText('{"result":');
        async.elapse(const Duration(seconds: 3) - _ms);
        expect(call.isDone, isFalse);

        async.elapse(_ms);
        expect(call.error, _deadline('The call did not finish within 3 s.'));
        expect(server.requests.single.aborted, isTrue);
        _end(async, app);
      });
    });

    test('deadline fails the call when the server ignores the abort', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.live(holdHeaders: true),
          honourAbort: false,
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 3),
        );
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          functions.httpsCallable('f').call(),
        );
        async.elapse(const Duration(seconds: 3));
        expect(call.error, _deadline('The call did not finish within 3 s.'));
        expect(server.requests.single.aborted, isTrue);
        expect(server.exchanges.single.headersSent, isFalse);
        _end(async, app);
      });
    });

    test('slow auth provider counts against the deadline', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = _heldAuth(app);
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.live(holdHeaders: true),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 5),
        );
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          functions.httpsCallable('f').call(),
        );
        async.elapse(const Duration(seconds: 3));
        expect(server.requests, isEmpty);

        auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
        async.flushMicrotasks();
        expect(
          server.requests.single.header('authorization'),
          'Bearer $fakeAuthToken',
        );

        async.elapse(const Duration(seconds: 2) - _ms);
        expect(call.isDone, isFalse);

        async.elapse(_ms);
        expect(call.error, _deadline('The call did not finish within 5 s.'));
        expect(server.requests.single.aborted, isTrue);
        _end(async, app);
      });
    });

    test('an auth provider that never answers fails the call at its timeout, '
        'before the provider wait, and nothing is sent', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        _heldAuth(app);
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.result('unused'),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 4),
        );
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          functions.httpsCallable('f').call(),
        );
        async.elapse(const Duration(seconds: 4) - _ms);
        expect(call.isDone, isFalse);

        async.elapse(_ms);
        expect(call.error, _deadline('The call did not finish within 4 s.'));
        async.elapse(const Duration(seconds: 20));
        expect(server.requests, isEmpty);
        _end(async, app);
      });
    });

    test('stream headers deadline is the time left', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = _heldAuth(app);
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.live(headers: sseHeaders, holdHeaders: true),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 10),
        );
        final StreamRecorder<CallableStreamEvent> stream =
            StreamRecorder<CallableStreamEvent>(
              functions.httpsCallable('f').stream(),
            );
        async.elapse(const Duration(seconds: 8));
        expect(server.requests, isEmpty);

        auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
        async.flushMicrotasks();
        expect(server.requests, hasLength(1));

        async.elapse(const Duration(seconds: 2) - _ms);
        expect(stream.errors, isEmpty);
        expect(stream.done, isFalse);

        async.elapse(_ms);
        expect(stream.events, isEmpty);
        expect(stream.errors, <Matcher>[
          _deadline('No response arrived within 10 s.'),
        ]);
        expect(stream.done, isTrue);
        expect(server.requests.single.aborted, isTrue);
        _end(async, app);
      });
    });

    test('a stream whose auth provider never answers fails at its timeout '
        'with the headers message, and nothing is sent', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        _heldAuth(app);
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.sse(sseResult('unused')),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 4),
        );
        final StreamRecorder<CallableStreamEvent> stream =
            StreamRecorder<CallableStreamEvent>(
              functions.httpsCallable('f').stream(),
            );
        async.elapse(const Duration(seconds: 4) - _ms);
        expect(stream.errors, isEmpty);

        async.elapse(_ms);
        expect(stream.errors, <Matcher>[
          _deadline('No response arrived within 4 s.'),
        ]);
        expect(stream.done, isTrue);
        async.elapse(const Duration(seconds: 20));
        expect(server.requests, isEmpty);
        _end(async, app);
      });
    });

    test('late token completion ignored without unhandled errors', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = _heldAuth(app);
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.result('unused'),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 2),
        );
        final HttpsCallable callable = functions.httpsCallable('f');
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          callable.call(),
        );
        final StreamRecorder<CallableStreamEvent> stream =
            StreamRecorder<CallableStreamEvent>(callable.stream());
        async.elapse(const Duration(seconds: 2));
        expect(call.error, _deadline('The call did not finish within 2 s.'));
        expect(stream.errors, <Matcher>[
          _deadline('No response arrived within 2 s.'),
        ]);
        expect(auth.waiting, hasLength(2));

        for (final Completer<GetTokenResult> waiting in auth.waiting) {
          waiting.complete(GetTokenResult(fakeAuthToken));
        }
        async.elapse(const Duration(seconds: 10));
        expect(server.requests, isEmpty);
        expect(stream.errors, hasLength(1));
        expect(stream.events, isEmpty);
        _end(async, app);
      });
    });

    test('late provider failure ignored without unhandled errors', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = _heldAuth(app);
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.result('unused'),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 2),
        );
        final HttpsCallable callable = functions.httpsCallable('f');
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          callable.call(),
        );
        final StreamRecorder<CallableStreamEvent> stream =
            StreamRecorder<CallableStreamEvent>(callable.stream());
        async.elapse(const Duration(seconds: 2));
        expect(call.error, _deadline('The call did not finish within 2 s.'));
        expect(stream.errors, hasLength(1));

        for (final Completer<GetTokenResult> waiting in auth.waiting) {
          waiting.completeError(StateError('FAKE-LATE-PROVIDER-FAILURE'));
        }
        async.elapse(const Duration(seconds: 10));
        expect(server.requests, isEmpty);
        expect(stream.errors, hasLength(1));
        _end(async, app);
      });
    });
  });

  group('abortTrigger', () {
    test('abortTrigger → cancelled (call)', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.live(holdHeaders: true),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 70),
        );
        final Completer<void> trigger = Completer<void>();
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          functions
              .httpsCallable('f')
              .call(data: null, abortTrigger: trigger.future),
        );
        async.flushMicrotasks();
        expect(server.requests, hasLength(1));
        expect(call.isDone, isFalse);

        trigger.complete();
        async.flushMicrotasks();
        expect(call.error, _cancelled);
        expect(server.requests.single.aborted, isTrue);
        _end(async, app);
      });
    });

    test('abortTrigger → cancelled (stream)', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.live(headers: sseHeaders),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 70),
        );
        final Completer<void> trigger = Completer<void>();
        final StreamRecorder<CallableStreamEvent> stream =
            StreamRecorder<CallableStreamEvent>(
              functions
                  .httpsCallable('f')
                  .stream(data: null, abortTrigger: trigger.future),
            );
        async.flushMicrotasks();
        server.exchanges.single.body.addText(sseMessage(1));
        async.flushMicrotasks();
        expect(stream.events, hasLength(1));

        trigger.complete();
        async.flushMicrotasks();
        expect(stream.errors, <Matcher>[_cancelled]);
        expect(stream.done, isTrue);
        expect(stream.events, hasLength(1));
        expect(server.requests.single.aborted, isTrue);
        _end(async, app);
      });
    });

    for (final bool withError in <bool>[false, true]) {
      final String how = withError ? 'with an error' : 'with a value';

      test('trigger after completion no effect (call, $how)', () {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = newTestApp();
          final FakeServer server = FakeServer(
            answer: ScriptedAnswer.result('done'),
          );
          final FirebaseFunctions functions = _functions(
            async,
            app,
            server,
            timeout: const Duration(seconds: 70),
          );
          final Completer<void> trigger = Completer<void>();
          final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
            functions
                .httpsCallable('f')
                .call(data: null, abortTrigger: trigger.future),
          );
          async.flushMicrotasks();
          expect(call.value.data, 'done');
          final int abortsBefore = server.aborts;

          if (withError) {
            trigger.completeError(StateError('FAKE-TRIGGER-ERROR'));
          } else {
            trigger.complete();
          }
          async.elapse(const Duration(seconds: 1));
          expect(call.value.data, 'done');
          expect(server.aborts, abortsBefore);
          _end(async, app);
        });
      });

      test('trigger after completion no effect (stream, $how)', () {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = newTestApp();
          final FakeServer server = FakeServer(
            answer: ScriptedAnswer.sse(sseResult('done')),
          );
          final FirebaseFunctions functions = _functions(
            async,
            app,
            server,
            timeout: const Duration(seconds: 70),
          );
          final Completer<void> trigger = Completer<void>();
          final StreamRecorder<CallableStreamEvent> stream =
              StreamRecorder<CallableStreamEvent>(
                functions
                    .httpsCallable('f')
                    .stream(data: null, abortTrigger: trigger.future),
              );
          async.flushMicrotasks();
          expect(stream.events, <Matcher>[_resultOf('done')]);
          expect(stream.done, isTrue);

          if (withError) {
            trigger.completeError(StateError('FAKE-TRIGGER-ERROR'));
          } else {
            trigger.complete();
          }
          async.elapse(const Duration(seconds: 1));
          expect(stream.events, hasLength(1));
          expect(stream.errors, isEmpty);
          _end(async, app);
        });
      });
    }

    test('trigger completing with an error → cancelled and no unhandled error '
        '(call)', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.live(holdHeaders: true),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 70),
        );
        final Completer<void> trigger = Completer<void>();
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          functions
              .httpsCallable('f')
              .call(data: null, abortTrigger: trigger.future),
        );
        async.flushMicrotasks();

        trigger.completeError(StateError('FAKE-TRIGGER-ERROR'));
        async.flushMicrotasks();
        expect(call.error, _cancelled);
        expect(server.requests.single.aborted, isTrue);
        _end(async, app);
      });
    });

    test('trigger completing with an error → cancelled and no unhandled error '
        '(stream)', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.live(headers: sseHeaders, holdHeaders: true),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 70),
        );
        final Completer<void> trigger = Completer<void>();
        final StreamRecorder<CallableStreamEvent> stream =
            StreamRecorder<CallableStreamEvent>(
              functions
                  .httpsCallable('f')
                  .stream(data: null, abortTrigger: trigger.future),
            );
        async.flushMicrotasks();

        trigger.completeError(StateError('FAKE-TRIGGER-ERROR'));
        async.flushMicrotasks();
        expect(stream.errors, <Matcher>[_cancelled]);
        expect(stream.done, isTrue);
        expect(server.requests.single.aborted, isTrue);
        _end(async, app);
      });
    });
  });

  group('cancel during the token wait', () {
    test('abortTrigger completed during the token wait → cancelled and the '
        'fake records no request (call)', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = _heldAuth(app);
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.result('unused'),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 70),
        );
        final Completer<void> trigger = Completer<void>();
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          functions
              .httpsCallable('f')
              .call(data: null, abortTrigger: trigger.future),
        );
        async.flushMicrotasks();
        expect(auth.waiting, hasLength(1));

        trigger.complete();
        async.flushMicrotasks();
        expect(call.error, _cancelled);

        auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
        async.elapse(const Duration(seconds: 1));
        expect(server.requests, isEmpty);
        _end(async, app);
      });
    });

    test('abortTrigger completed during the token wait → cancelled and the '
        'fake records no request (stream)', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = _heldAuth(app);
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.sse(sseResult('unused')),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 70),
        );
        final Completer<void> trigger = Completer<void>();
        final StreamRecorder<CallableStreamEvent> stream =
            StreamRecorder<CallableStreamEvent>(
              functions
                  .httpsCallable('f')
                  .stream(data: null, abortTrigger: trigger.future),
            );
        async.flushMicrotasks();
        expect(auth.waiting, hasLength(1));

        trigger.complete();
        async.flushMicrotasks();
        expect(stream.errors, <Matcher>[_cancelled]);
        expect(stream.done, isTrue);

        auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
        async.elapse(const Duration(seconds: 1));
        expect(server.requests, isEmpty);
        expect(stream.events, isEmpty);
        _end(async, app);
      });
    });

    test(
      'abortTrigger completed just before the token, in one step → nothing sent '
      '(call)',
      () {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = newTestApp();
          final FakeAuthProvider auth = _heldAuth(app);
          final FakeServer server = FakeServer(
            answer: ScriptedAnswer.result('unused'),
          );
          final FirebaseFunctions functions = _functions(
            async,
            app,
            server,
            timeout: const Duration(seconds: 70),
          );
          final Completer<void> trigger = Completer<void>();
          final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
            functions
                .httpsCallable('f')
                .call(data: null, abortTrigger: trigger.future),
          );
          async.flushMicrotasks();

          trigger.complete();
          auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
          async.elapse(const Duration(seconds: 1));
          expect(call.error, _cancelled);
          expect(server.requests, isEmpty);
          _end(async, app);
        });
      },
    );

    test(
      'abortTrigger completed just before the token, in one step → nothing sent '
      '(stream)',
      () {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = newTestApp();
          final FakeAuthProvider auth = _heldAuth(app);
          final FakeServer server = FakeServer(
            answer: ScriptedAnswer.sse(sseResult('unused')),
          );
          final FirebaseFunctions functions = _functions(
            async,
            app,
            server,
            timeout: const Duration(seconds: 70),
          );
          final Completer<void> trigger = Completer<void>();
          final StreamRecorder<CallableStreamEvent> stream =
              StreamRecorder<CallableStreamEvent>(
                functions
                    .httpsCallable('f')
                    .stream(data: null, abortTrigger: trigger.future),
              );
          async.flushMicrotasks();

          trigger.complete();
          auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
          async.elapse(const Duration(seconds: 1));
          expect(stream.errors, <Matcher>[_cancelled]);
          expect(stream.events, isEmpty);
          expect(server.requests, isEmpty);
          _end(async, app);
        });
      },
    );

    for (final bool stream in <bool>[false, true]) {
      final String kind = stream ? 'stream' : 'call';

      // The trigger completes after the token arrived, on the last two hops before the request
      // would reach the server: only the checks made after the token wait can stop the send.
      test(
        'abortTrigger completed after the token, on the last hops before the send → '
        'nothing sent ($kind)',
        () {
          final int sendHop = TokenArrival.sendHop(stream: stream);
          expect(sendHop, greaterThanOrEqualTo(2));
          for (final int hop in <int>[sendHop - 1, sendHop - 2]) {
            fakeAsync((FakeAsync async) {
              final TokenArrival arrival = TokenArrival(async, stream: stream);
              bool landed = false;
              arrival.answerToken();
              afterHops(hop, () {
                expect(arrival.server.requests, isEmpty, reason: 'hop: $hop');
                arrival.trigger.complete();
                landed = true;
              });
              async.elapse(const Duration(seconds: 1));
              expect(landed, isTrue, reason: 'hop: $hop');
              expect(arrival.error, _cancelled, reason: 'hop: $hop');
              expect(arrival.server.requests, isEmpty, reason: 'hop: $hop');
              if (stream) {
                expect(arrival.recorder!.events, isEmpty, reason: 'hop: $hop');
                expect(arrival.recorder!.done, isTrue, reason: 'hop: $hop');
              }
              arrival.dispose();
            });
          }
        },
      );
    }

    test('close() during the token wait → cancelled, no request, and close() '
        'completes without waiting for the provider (call)', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = _heldAuth(app);
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.result('unused'),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 70),
        );
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          functions.httpsCallable('f').call(),
        );
        async.flushMicrotasks();
        expect(auth.waiting, hasLength(1));

        final Probe<void> closing = Probe<void>(functions.close());
        async.flushMicrotasks();
        expect(auth.waiting.single.isCompleted, isFalse);
        expect(closing.isDone, isTrue);
        expect(call.error, _closed);

        auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
        async.elapse(const Duration(seconds: 1));
        expect(server.requests, isEmpty);
        _end(async, app);
      });
    });

    test('close() during the token wait → cancelled, no request, and close() '
        'completes without waiting for the provider (stream)', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = _heldAuth(app);
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.sse(sseResult('unused')),
        );
        final FirebaseFunctions functions = _functions(
          async,
          app,
          server,
          timeout: const Duration(seconds: 70),
        );
        final StreamRecorder<CallableStreamEvent> stream =
            StreamRecorder<CallableStreamEvent>(
              functions.httpsCallable('f').stream(),
            );
        async.flushMicrotasks();
        expect(auth.waiting, hasLength(1));

        final Probe<void> closing = Probe<void>(functions.close());
        async.flushMicrotasks();
        expect(auth.waiting.single.isCompleted, isFalse);
        expect(closing.isDone, isTrue);
        expect(stream.errors, <Matcher>[_closed]);
        expect(stream.done, isTrue);

        auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
        async.elapse(const Duration(seconds: 1));
        expect(server.requests, isEmpty);
        expect(stream.events, isEmpty);
        _end(async, app);
      });
    });
  });

  group('a cancel or close() that lands as the tokens arrive sends nothing', () {
    // Each sweep lands the cancel 0 to _maxHops microtasks after the provider answered. A request
    // the fake recorded after the cancel landed would be a send after a cancel. The sweep must
    // also reach past the send, so both outcomes occur.

    test('close() (call)', () {
      final Set<int> sentAtClose = <int>{};
      for (int hops = 0; hops <= _maxHops; hops++) {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = newTestApp();
          final FakeAuthProvider auth = _heldAuth(app);
          final FakeServer server = FakeServer(
            answer: ScriptedAnswer.live(holdHeaders: true),
          );
          final FirebaseFunctions functions = _functions(
            async,
            app,
            server,
            timeout: const Duration(seconds: 70),
          );
          final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
            functions.httpsCallable('f').call(),
          );
          async.flushMicrotasks();

          int? sent;
          Probe<void>? closing;
          auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
          afterHops(hops, () {
            sent = server.requests.length;
            closing = Probe<void>(functions.close());
          });
          async.elapse(const Duration(seconds: 1));
          expect(server.requests, hasLength(sent!), reason: 'hops: $hops');
          expect(call.error, _closed, reason: 'hops: $hops');
          expect(closing!.isDone, isTrue, reason: 'hops: $hops');
          if (sent == 1) {
            expect(server.requests.single.aborted, isTrue);
          }
          sentAtClose.add(sent!);
          _end(async, app);
        });
      }
      expect(sentAtClose, <int>{0, 1});
    });

    test('close() (stream)', () {
      final Set<int> sentAtClose = <int>{};
      for (int hops = 0; hops <= _maxHops; hops++) {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = newTestApp();
          final FakeAuthProvider auth = _heldAuth(app);
          final FakeServer server = FakeServer(
            answer: ScriptedAnswer.live(headers: sseHeaders, holdHeaders: true),
          );
          final FirebaseFunctions functions = _functions(
            async,
            app,
            server,
            timeout: const Duration(seconds: 70),
          );
          final StreamRecorder<CallableStreamEvent> stream =
              StreamRecorder<CallableStreamEvent>(
                functions.httpsCallable('f').stream(),
              );
          async.flushMicrotasks();

          int? sent;
          Probe<void>? closing;
          auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
          afterHops(hops, () {
            sent = server.requests.length;
            closing = Probe<void>(functions.close());
          });
          async.elapse(const Duration(seconds: 1));
          expect(server.requests, hasLength(sent!), reason: 'hops: $hops');
          expect(stream.errors, <Matcher>[_closed], reason: 'hops: $hops');
          expect(stream.done, isTrue, reason: 'hops: $hops');
          expect(closing!.isDone, isTrue, reason: 'hops: $hops');
          if (sent == 1) {
            expect(
              server.requests.single.aborted,
              isTrue,
              reason: 'hops: $hops',
            );
          }
          sentAtClose.add(sent!);
          _end(async, app);
        });
      }
      expect(sentAtClose, <int>{0, 1});
    });

    // The app is deleted at every hop from the token's answer to the hop before the send. The
    // deletion reaches close() one hop later, so on the last hop only the check made in the step
    // of the send (abortedBeforeSend) can see it.
    for (final bool stream in <bool>[false, true]) {
      test('app deleted (${stream ? 'stream' : 'call'})', () {
        final int sendHop = TokenArrival.sendHop(stream: stream);
        expect(sendHop, greaterThanOrEqualTo(2));
        for (int hop = 0; hop < sendHop; hop++) {
          fakeAsync((FakeAsync async) {
            final TokenArrival arrival = TokenArrival(async, stream: stream);
            bool landed = false;
            arrival.answerToken();
            afterHops(hop, () {
              expect(arrival.server.requests, isEmpty, reason: 'hop: $hop');
              unawaited(arrival.app.delete());
              landed = true;
            });
            async.elapse(const Duration(seconds: 1));
            expect(landed, isTrue, reason: 'hop: $hop');
            expect(arrival.server.requests, isEmpty, reason: 'hop: $hop');
            expect(arrival.error, _closed, reason: 'hop: $hop');
            if (stream) {
              expect(arrival.recorder!.events, isEmpty, reason: 'hop: $hop');
              expect(arrival.recorder!.done, isTrue, reason: 'hop: $hop');
            }
            expect(arrival.functions.isClosed, isTrue, reason: 'hop: $hop');
            arrival.dispose();
          });
        }
      });
    }

    test('subscription cancel (stream)', () {
      final Set<int> sentAtCancel = <int>{};
      for (int hops = 0; hops <= _maxHops; hops++) {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = newTestApp();
          final FakeAuthProvider auth = _heldAuth(app);
          final FakeServer server = FakeServer(
            answer: ScriptedAnswer.live(headers: sseHeaders, holdHeaders: true),
          );
          final FirebaseFunctions functions = _functions(
            async,
            app,
            server,
            timeout: const Duration(seconds: 70),
          );
          final StreamRecorder<CallableStreamEvent> stream =
              StreamRecorder<CallableStreamEvent>(
                functions.httpsCallable('f').stream(),
              );
          async.flushMicrotasks();

          int? sent;
          auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
          afterHops(hops, () {
            sent = server.requests.length;
            unawaited(stream.subscription.cancel());
          });
          async.elapse(const Duration(seconds: 1));
          expect(server.requests, hasLength(sent!), reason: 'hops: $hops');
          expect(stream.events, isEmpty, reason: 'hops: $hops');
          expect(stream.errors, isEmpty, reason: 'hops: $hops');
          if (sent == 1) {
            expect(server.requests.single.aborted, isTrue);
          }
          sentAtCancel.add(sent!);
          _end(async, app);
        });
      }
      expect(sentAtCancel, <int>{0, 1});
    });
  });
}
