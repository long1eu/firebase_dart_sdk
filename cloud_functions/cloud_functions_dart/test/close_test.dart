/// `FirebaseFunctions.close()` and the deletion of the app (§5.2, §5.9, V1-M15): calls and streams
/// in flight fail with `cancelled`, the instance refuses new work, and only an owned HTTP client
/// is closed.
@TestOn('vm')
library;

import 'dart:async';

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support/fakes.dart';

const String _closedMessage = 'This FirebaseFunctions was closed.';

final Matcher _closed = isA<FirebaseFunctionsException>()
    .having((FirebaseFunctionsException e) => e.code, 'code', 'cancelled')
    .having(
      (FirebaseFunctionsException e) => e.message,
      'message',
      _closedMessage,
    )
    .having(
      (FirebaseFunctionsException e) => e.httpStatus,
      'httpStatus',
      isNull,
    );

final Matcher _closedStateError = isA<StateError>().having(
  (StateError e) => e.message,
  'message',
  _closedMessage,
);

/// An instance on [client] whose clock is the fake one.
FirebaseFunctions _functions(
  FakeAsync async,
  FirebaseApp app,
  http.Client client,
) => FirebaseFunctions.test(
  app,
  httpClient: client,
  elapsed: () => async.elapsed,
);

/// An instance that creates its own client, which is [owned].
FirebaseFunctions _owning(FakeAsync async, FirebaseApp app, FakeServer owned) =>
    http.runWithClient(
      () => FirebaseFunctions.test(app, elapsed: () => async.elapsed),
      () => owned,
    );

/// Deletes [app] (which closes its instances) inside the fake zone, without awaiting.
void _end(FakeAsync async, FirebaseApp app) {
  unawaited(app.delete());
  async.flushMicrotasks();
}

/// The error [body] throws synchronously. Fails the test when it returns instead; a returned
/// future is ignored so its error is not unhandled.
Object _syncError(Object? Function() body) {
  final Object? returned;
  try {
    returned = body();
  } on Object catch (error) {
    return error;
  }
  if (returned is Future<Object?>) {
    returned.ignore();
  }
  fail('returned $returned instead of throwing synchronously');
}

void main() {
  group('close() and work in flight', () {
    test('close aborts a stream', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
          ScriptedAnswer.live(holdHeaders: true),
          ScriptedAnswer.live(headers: sseHeaders),
        ]);
        final FirebaseFunctions functions = _functions(async, app, server);
        final HttpsCallable callable = functions.httpsCallable('f');
        final List<String> order = <String>[];

        final Future<HttpsCallableResult> callFuture = callable.call();
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          callFuture,
        );
        unawaited(
          callFuture.then<void>(
            (HttpsCallableResult _) => order.add('call'),
            onError: (Object _) => order.add('call'),
          ),
        );
        final List<CallableStreamEvent> events = <CallableStreamEvent>[];
        final List<Object> errors = <Object>[];
        bool done = false;
        callable.stream().listen(
          events.add,
          onError: (Object error) {
            errors.add(error);
            order.add('stream');
          },
          onDone: () => done = true,
        );
        async.flushMicrotasks();
        expect(server.requests, hasLength(2));
        server.exchanges[1].body.addText(sseMessage(1));
        async.flushMicrotasks();
        expect(events, hasLength(1));

        final Future<void> closeFuture = functions.close();
        final Probe<void> closing = Probe<void>(closeFuture);
        unawaited(closeFuture.then<void>((void _) => order.add('close')));
        async.flushMicrotasks();

        expect(closing.isDone, isTrue);
        expect(call.error, _closed);
        expect(errors, <Matcher>[_closed]);
        expect(done, isTrue);
        expect(events, hasLength(1));
        expect(order, hasLength(3));
        expect(order.last, 'close');
        expect(server.requests.every((RecordedRequest r) => r.aborted), isTrue);
        expect(server.closed, isFalse);
        _end(async, app);
      });
    });

    test('close does not wait for a server that ignores the abort', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
          ScriptedAnswer.live(holdHeaders: true),
          ScriptedAnswer.live(headers: sseHeaders),
        ], honourAbort: false);
        final FirebaseFunctions functions = _functions(async, app, server);
        final HttpsCallable callable = functions.httpsCallable('f');
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          callable.call(),
        );
        final StreamRecorder<CallableStreamEvent> stream =
            StreamRecorder<CallableStreamEvent>(callable.stream());
        async.flushMicrotasks();
        expect(server.exchanges[1].body.listened, isTrue);

        final Probe<void> closing = Probe<void>(functions.close());
        async.flushMicrotasks();
        expect(closing.isDone, isTrue);
        expect(call.error, _closed);
        expect(stream.errors, <Matcher>[_closed]);
        expect(stream.done, isTrue);
        expect(server.requests.every((RecordedRequest r) => r.aborted), isTrue);
        expect(server.exchanges[0].headersSent, isFalse);
        expect(server.exchanges[1].body.cancelled, isTrue);
        _end(async, app);
      });
    });

    test('close does not wait for a paused stream listener', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.live(headers: sseHeaders),
        );
        final FirebaseFunctions functions = _functions(async, app, server);
        final StreamRecorder<CallableStreamEvent> stream =
            StreamRecorder<CallableStreamEvent>(
              functions.httpsCallable('f').stream(),
            );
        async.flushMicrotasks();
        stream.subscription.pause();
        async.flushMicrotasks();

        final Probe<void> closing = Probe<void>(functions.close());
        async.flushMicrotasks();
        expect(closing.isDone, isTrue);
        expect(stream.errors, isEmpty);

        stream.subscription.resume();
        async.flushMicrotasks();
        expect(stream.errors, <Matcher>[_closed]);
        expect(stream.done, isTrue);
        _end(async, app);
      });
    });

    test('close with nothing in flight completes', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer();
        final FirebaseFunctions functions = _functions(async, app, server);
        final Probe<void> closing = Probe<void>(functions.close());
        async.flushMicrotasks();
        expect(closing.isDone, isTrue);
        expect(server.requests, isEmpty);
        _end(async, app);
      });
    });

    test('a call that already finished is not affected by close', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.result('done'),
        );
        final FirebaseFunctions functions = _functions(async, app, server);
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          functions.httpsCallable('f').call(),
        );
        async.flushMicrotasks();
        expect(call.value.data, 'done');

        final Probe<void> closing = Probe<void>(functions.close());
        async.flushMicrotasks();
        expect(closing.isDone, isTrue);
        expect(call.value.data, 'done');
        _end(async, app);
      });
    });

    test('second close() returns the same future', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FirebaseFunctions functions = _functions(
          async,
          app,
          FakeServer(),
        );
        final Future<void> first = functions.close();
        final Future<void> second = functions.close();
        expect(identical(first, second), isTrue);

        final Probe<void> closing = Probe<void>(first);
        async.flushMicrotasks();
        expect(closing.isDone, isTrue);
        expect(identical(functions.close(), first), isTrue);
        _end(async, app);
      });
    });
  });

  group('after close()', () {
    test('httpsCallable and httpsCallableFromUrl throw StateError '
        'synchronously, also while close() is pending', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FirebaseFunctions functions = _functions(
          async,
          app,
          FakeServer(),
        );
        unawaited(functions.close());
        expect(
          _syncError(() => functions.httpsCallable('f')),
          _closedStateError,
        );
        expect(
          _syncError(() => functions.httpsCallableFromUrl(productionUrlOfF)),
          _closedStateError,
        );

        async.flushMicrotasks();
        expect(
          _syncError(() => functions.httpsCallable('f')),
          _closedStateError,
        );
        expect(
          _syncError(() => functions.httpsCallableFromUrl(productionUrlOfF)),
          _closedStateError,
        );
        _end(async, app);
      });
    });

    test('call and stream of a callable made before close throw StateError '
        'synchronously, before encoding', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.result('unused'),
        );
        final FirebaseFunctions functions = _functions(async, app, server);
        final HttpsCallable byName = functions.httpsCallable('f');
        final HttpsCallable byUrl = functions.httpsCallableFromUrl(
          productionUrlOfF,
        );
        unawaited(functions.close());
        async.flushMicrotasks();

        for (final HttpsCallable callable in <HttpsCallable>[byName, byUrl]) {
          expect(_syncError(callable.call), _closedStateError);
          expect(_syncError(callable.stream), _closedStateError);
          // Data that cannot be encoded: the closed check comes first.
          expect(
            _syncError(() => callable.call(data: DateTime.utc(2026))),
            _closedStateError,
          );
          expect(
            _syncError(() => callable.stream(data: <Object?>{1})),
            _closedStateError,
          );
        }
        async.elapse(const Duration(seconds: 1));
        expect(server.requests, isEmpty);
        _end(async, app);
      });
    });

    test('a stream made before close and listened to after it emits a '
        'StateError and sends nothing', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.sse(sseResult('unused')),
        );
        final FirebaseFunctions functions = _functions(async, app, server);
        final Stream<CallableStreamEvent> unlistened = functions
            .httpsCallable('f')
            .stream();
        unawaited(functions.close());
        async.flushMicrotasks();
        expect(functions.isClosed, isTrue);

        final StreamRecorder<CallableStreamEvent> stream =
            StreamRecorder<CallableStreamEvent>(unlistened);
        async.elapse(const Duration(seconds: 1));
        expect(stream.events, isEmpty);
        expect(stream.errors, <Matcher>[_closedStateError]);
        expect(stream.done, isTrue);
        expect(server.requests, isEmpty);
        _end(async, app);
      });
    });
  });

  group('app deletion', () {
    test('onDeleteApp closes', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer owned = FakeServer();
        final FirebaseFunctions functions = _owning(async, app, owned);
        final HttpsCallable callable = functions.httpsCallable('f');

        unawaited(app.delete());
        async.flushMicrotasks();
        expect(
          _syncError(() => functions.httpsCallable('f')),
          _closedStateError,
        );
        expect(owned.closeCalls, 1);
        expect(identical(functions.close(), functions.close()), isTrue);
        async.flushMicrotasks();
        expect(owned.closeCalls, 1);
        expect(_syncError(callable.call), _closedStateError);
      });
    });

    test('an app deleted during the token wait → cancelled "This '
        'FirebaseFunctions was closed." and nothing sent', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider()..holdCalls();
        installAuth(app, auth);
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.result('unused'),
        );
        final FirebaseFunctions functions = _functions(async, app, server);
        final HttpsCallable callable = functions.httpsCallable('f');
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          callable.call(),
        );
        final StreamRecorder<CallableStreamEvent> stream =
            StreamRecorder<CallableStreamEvent>(callable.stream());
        async.flushMicrotasks();
        expect(auth.waiting, hasLength(2));

        unawaited(app.delete());
        async.flushMicrotasks();
        expect(call.error, _closed);
        expect(stream.errors, <Matcher>[_closed]);
        expect(stream.done, isTrue);

        for (final Completer<GetTokenResult> waiting in auth.waiting) {
          waiting.complete(GetTokenResult(fakeAuthToken));
        }
        async.elapse(const Duration(seconds: 1));
        expect(server.requests, isEmpty);
      });
    });

    test('an app deleted while the request is in flight → cancelled "This '
        'FirebaseFunctions was closed." and the request aborted', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
          ScriptedAnswer.live(holdHeaders: true),
          ScriptedAnswer.live(headers: sseHeaders),
        ]);
        final FirebaseFunctions functions = _functions(async, app, server);
        final HttpsCallable callable = functions.httpsCallable('f');
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          callable.call(),
        );
        final StreamRecorder<CallableStreamEvent> stream =
            StreamRecorder<CallableStreamEvent>(callable.stream());
        async.flushMicrotasks();
        expect(server.requests, hasLength(2));

        unawaited(app.delete());
        async.flushMicrotasks();
        expect(call.error, _closed);
        expect(stream.errors, <Matcher>[_closed]);
        expect(stream.done, isTrue);
        expect(server.requests.every((RecordedRequest r) => r.aborted), isTrue);
      });
    });

    test('a call started after deletion → StateError', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.result('unused'),
        );
        final FirebaseFunctions functions = _functions(async, app, server);
        final HttpsCallable callable = functions.httpsCallable('f');

        unawaited(app.delete());
        async.flushMicrotasks();
        expect(_syncError(callable.call), _closedStateError);
        expect(_syncError(callable.stream), _closedStateError);
        expect(
          _syncError(() => functions.httpsCallableFromUrl(productionUrlOfF)),
          _closedStateError,
        );
        async.elapse(const Duration(seconds: 1));
        expect(server.requests, isEmpty);
      });
    });
  });

  group('HTTP client', () {
    test('owned client closed by close()', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer owned = FakeServer(
          answer: ScriptedAnswer.result('owned'),
        );
        final FirebaseFunctions functions = _owning(async, app, owned);
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          functions.httpsCallable('f').call(),
        );
        async.flushMicrotasks();
        expect(call.value.data, 'owned', reason: 'the owned client is used');
        expect(owned.closeCalls, 0);

        unawaited(functions.close());
        unawaited(functions.close());
        async.flushMicrotasks();
        expect(owned.closeCalls, 1);
        _end(async, app);
      });
    });

    test('owned client closed only after the calls in flight settled', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer owned = FakeServer(
          answer: ScriptedAnswer.live(holdHeaders: true),
        );
        final FirebaseFunctions functions = _owning(async, app, owned);
        final Future<HttpsCallableResult> future = functions
            .httpsCallable('f')
            .call();
        // Read when the call settles: the client must still be open then.
        int? closeCallsWhenSettled;
        future.then<void>(
          (HttpsCallableResult _) {},
          onError: (Object _) => closeCallsWhenSettled = owned.closeCalls,
        );
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          future,
        );
        async.flushMicrotasks();

        final Probe<void> closing = Probe<void>(functions.close());
        expect(owned.closeCalls, 0);
        async.flushMicrotasks();
        expect(call.error, _closed);
        expect(closeCallsWhenSettled, 0);
        expect(closing.isDone, isTrue);
        expect(owned.closeCalls, 1);
        expect(owned.requests.single.aborted, isTrue);
        _end(async, app);
      });
    });

    test('given client not closed', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeServer given = FakeServer(
          answer: ScriptedAnswer.live(holdHeaders: true),
        );
        final FirebaseFunctions functions = _functions(async, app, given);
        final Probe<HttpsCallableResult> call = Probe<HttpsCallableResult>(
          functions.httpsCallable('f').call(),
        );
        async.flushMicrotasks();

        final Probe<void> closing = Probe<void>(functions.close());
        async.flushMicrotasks();
        expect(call.error, _closed);
        expect(closing.isDone, isTrue);
        expect(given.closeCalls, 0);

        unawaited(app.delete());
        async.flushMicrotasks();
        expect(given.closeCalls, 0);
      });
    });
  });
}
