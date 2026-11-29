// close() of 5.5.6: waiting calls end, late results are dropped, the request is aborted, an owned
// client is closed after it, no provider runs afterwards and no timer is left.
import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_check_dart/src/token_record.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

/// What a call ended with, once it ended.
final class _Ended<T> {
  bool done = false;
  T? value;
  Object? error;
}

/// Watches [call] without awaiting it.
_Ended<T> _watch<T>(Future<T> call) {
  final _Ended<T> ended = _Ended<T>();
  unawaited(
    call.then<void>(
      (T v) {
        ended.value = v;
        ended.done = true;
      },
      onError: (Object e) {
        ended.error = e;
        ended.done = true;
      },
    ),
  );
  return ended;
}

/// Ends [call] in fake time and returns its value.
T _valueOf<T>(FakeAsync async, Future<T> call) {
  final _Ended<T> ended = _watch(call);
  async.flushMicrotasks();
  expect(ended.done, isTrue, reason: 'the call did not end');
  expect(ended.error, isNull);
  return ended.value as T;
}

/// A call made after `close()` throws a [StateError].
void _expectUseAfterClose(_Ended<Object?> ended) {
  expect(ended.done, isTrue, reason: 'the call did not end');
  expect(ended.error, isA<StateError>());
}

void _expectClosed(_Ended<Object?> ended) {
  expect(ended.done, isTrue, reason: 'the call did not end at close()');
  expect(
    ended.error,
    isA<FirebaseAppCheckException>().having(
      (FirebaseAppCheckException e) => e.code,
      'code',
      'app-check-closed',
    ),
  );
}

void _expectUnbound(_Ended<AppCheckTokenResult> ended) {
  expect(ended.done, isTrue, reason: 'the seam call did not end at close()');
  expect(ended.value!.token, isEmpty);
  expect(ended.value!.error, isA<StateError>());
}

/// An HTTP client that never looks at the abort trigger: its answer comes when the test says.
final class _DeafClient extends http.BaseClient {
  final List<http.BaseRequest> requests = <http.BaseRequest>[];
  final List<Completer<http.StreamedResponse>> answers =
      <Completer<http.StreamedResponse>>[];
  int closeCount = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request);
    final Completer<http.StreamedResponse> answer =
        Completer<http.StreamedResponse>();
    answers.add(answer);
    return answer.future;
  }

  /// Answers request [index] with a 200 that carries [token].
  void answerWithToken(int index, String token) {
    answers[index].complete(
      ScriptedResponse(
        Stream<List<int>>.value(
          utf8.encode('{"token":"$token","ttl":"3600s"}'),
        ),
        200,
        url: requests[index].url,
        request: requests[index],
      ),
    );
  }

  @override
  void close() => closeCount++;
}

FirebaseApp _newApp() =>
    FirebaseApp.withOptions(fakeOptions(), name: uniqueAppName());

void main() {
  group('a waiting call completes at close()', () {
    test('with a debug provider', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          script: <ScriptStep>[
            ScriptStep.pending(),
            ScriptStep.pending(),
            ScriptStep.pending(),
          ],
        );
        final _Ended<AppCheckToken> session = _watch(rig.appCheck.getToken());
        final _Ended<AppCheckToken> limited = _watch(
          rig.appCheck.getLimitedUseToken(),
        );
        final _Ended<AppCheckTokenResult> seam = _watch(
          rig.appCheck.tokenProvider.getToken(forceRefresh: false),
        );
        final _Ended<AppCheckTokenResult> seamLimited = _watch(
          (rig.appCheck.tokenProvider as LimitedUseAppCheckTokenProvider)
              .getLimitedUseToken(),
        );
        async.flushMicrotasks();
        // The seam's session call joins the exchange in flight; each limited-use call sends.
        expect(rig.client.requests, hasLength(3));
        expect(
          session.done || limited.done || seam.done || seamLimited.done,
          isFalse,
        );

        unawaited(rig.appCheck.close());
        async.flushMicrotasks();

        _expectClosed(session);
        _expectClosed(limited);
        _expectUnbound(seam);
        _expectUnbound(seamLimited);
        rig.tearDownInFake(async);
      });
    });

    test('with a custom provider whose callback is still running', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.custom(
          fakeTime: async,
          useStore: false,
          getToken: (AppCheckTokenRequest request) =>
              Completer<AppCheckToken>().future,
        );
        final _Ended<AppCheckToken> session = _watch(rig.appCheck.getToken());
        final _Ended<AppCheckToken> limited = _watch(
          rig.appCheck.getLimitedUseToken(),
        );
        async.flushMicrotasks();

        unawaited(rig.appCheck.close());
        async.flushMicrotasks();

        _expectClosed(session);
        _expectClosed(limited);
        rig.tearDownInFake(async);
        expect(async.pendingTimers, isEmpty, reason: 'the 7 s deadline too');
      });
    });
  });

  group(
    'the late response sets no token, announces nothing and logs nothing',
    () {
      test('from a client that ignores the abort', () {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = _newApp();
          final _DeafClient client = _DeafClient();
          final ScriptedStore store = ScriptedStore();
          final RecordingLogger logger = RecordingLogger();
          final FakeClocks clocks = FakeClocks.following(async);
          final FirebaseAppCheck appCheck = FirebaseAppCheck.test(
            app,
            provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
            store: store,
            httpClient: client,
            logger: logger.log,
            clock: clocks.wallNow,
            elapsed: clocks.elapsedNow,
            random: fixedRandom(0.5),
          );
          final List<AppCheckToken> announced = <AppCheckToken>[];
          final List<AppCheckTokenResult> seamAnnounced =
              <AppCheckTokenResult>[];
          appCheck.onTokenChanged.listen(announced.add);
          appCheck.tokenProvider.onTokenChanged.listen(seamAnnounced.add);

          final _Ended<AppCheckToken> call = _watch(appCheck.getToken());
          async.flushMicrotasks();
          expect(client.requests, hasLength(1));
          final int linesAtClose = logger.lines.length;

          unawaited(appCheck.close());
          async.flushMicrotasks();
          _expectClosed(call);

          client.answerWithToken(0, 'fake-app-check-token-late');
          async.elapse(const Duration(seconds: 10));

          expect(announced, isEmpty);
          expect(seamAnnounced, isEmpty);
          expect(logger.lines, hasLength(linesAtClose));
          expect(store.callsOf(StoreOp.write), isEmpty);
          expect(store.values, isEmpty);
          expect(async.pendingTimers, isEmpty);
          unawaited(app.delete());
          async.flushMicrotasks();
        });
      });

      test('from a custom callback, session and limited-use', () {
        fakeAsync((FakeAsync async) {
          final List<Completer<AppCheckToken>> answers =
              <Completer<AppCheckToken>>[];
          final AppCheckRig rig = AppCheckRig.custom(
            fakeTime: async,
            getToken: (AppCheckTokenRequest request) {
              final Completer<AppCheckToken> answer =
                  Completer<AppCheckToken>();
              answers.add(answer);
              return answer.future;
            },
          );
          final List<AppCheckToken> announced = <AppCheckToken>[];
          final List<AppCheckTokenResult> seamAnnounced =
              <AppCheckTokenResult>[];
          rig.appCheck.onTokenChanged.listen(announced.add);
          rig.appCheck.tokenProvider.onTokenChanged.listen(seamAnnounced.add);

          final _Ended<AppCheckToken> session = _watch(rig.appCheck.getToken());
          final _Ended<AppCheckToken> limited = _watch(
            rig.appCheck.getLimitedUseToken(),
          );
          async.flushMicrotasks();
          expect(answers, hasLength(2));
          final int linesAtClose = rig.logger.lines.length;

          unawaited(rig.appCheck.close());
          async.flushMicrotasks();
          _expectClosed(session);
          _expectClosed(limited);

          final DateTime expiry = rig.clocks.wallNow().add(
            const Duration(hours: 1),
          );
          answers[0].complete(
            AppCheckToken(token: 'fake-custom-token-late', expireTime: expiry),
          );
          answers[1].complete(
            AppCheckToken(
              token: 'fake-custom-limited-late',
              expireTime: expiry,
            ),
          );
          async.elapse(const Duration(seconds: 10));

          expect(announced, isEmpty);
          expect(seamAnnounced, isEmpty);
          expect(rig.logger.lines, hasLength(linesAtClose));
          expect(rig.scriptedStore.callsOf(StoreOp.write), isEmpty);
          expect(async.pendingTimers, isEmpty);
          rig.tearDownInFake(async);
        });
      });
    },
  );

  group('the request is aborted', () {
    test('the client sees the abort trigger complete', () {
      fakeAsync((FakeAsync async) {
        final PendingStep pending = PendingStep();
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          script: <ScriptStep>[pending],
        );
        final _Ended<AppCheckToken> call = _watch(rig.appCheck.getToken());
        async.flushMicrotasks();
        expect(rig.client.abortTriggers.single, isNotNull);
        expect(rig.client.aborted.single, isFalse);

        unawaited(rig.appCheck.close());
        async.flushMicrotasks();

        expect(rig.client.aborted.single, isTrue);
        expect(pending.aborted, isTrue);
        _expectClosed(call);
        expect(async.pendingTimers, isEmpty);
        rig.tearDownInFake(async);
      });
    });

    test('a client that ignores the abort gives the same visible outcome', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = _newApp();
        final _DeafClient client = _DeafClient();
        final FakeClocks clocks = FakeClocks.following(async);
        final FirebaseAppCheck appCheck = FirebaseAppCheck.test(
          app,
          provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
          httpClient: client,
          clock: clocks.wallNow,
          elapsed: clocks.elapsedNow,
          random: fixedRandom(0.5),
        );
        final _Ended<AppCheckToken> session = _watch(appCheck.getToken());
        final _Ended<AppCheckToken> limited = _watch(
          appCheck.getLimitedUseToken(),
        );
        final _Ended<AppCheckTokenResult> seam = _watch(
          appCheck.tokenProvider.getToken(forceRefresh: true),
        );
        async.flushMicrotasks();
        expect(client.requests, hasLength(2));

        unawaited(appCheck.close());
        async.flushMicrotasks();

        _expectClosed(session);
        _expectClosed(limited);
        _expectUnbound(seam);
        expect(async.pendingTimers, isEmpty);
        unawaited(app.delete());
        async.flushMicrotasks();
      });
    });
  });

  group('the http.Client', () {
    test('a client created by the instance is closed, and its request '
        'aborted', () {
      fakeAsync((FakeAsync async) {
        final PendingStep pending = PendingStep();
        final ScriptedClient scripted = ScriptedClient(<ScriptStep>[pending]);
        final _ClosingWatch client = _ClosingWatch(scripted);
        final FirebaseApp app = _newApp();
        final FakeClocks clocks = FakeClocks.following(async);
        // http.Client() inside the instance returns the test's client.
        final FirebaseAppCheck appCheck = http.runWithClient(
          () => FirebaseAppCheck.test(
            app,
            provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
            clock: clocks.wallNow,
            elapsed: clocks.elapsedNow,
          ),
          () => client,
        );
        final _Ended<AppCheckToken> call = _watch(appCheck.getToken());
        async.flushMicrotasks();
        expect(scripted.requests, hasLength(1), reason: 'the instance used it');
        expect(client.abortedAtClose, isEmpty);

        unawaited(appCheck.close());
        async.flushMicrotasks();
        // The owned client is closed after a zero timer, once the abort has been delivered.
        async.elapse(Duration.zero);

        _expectClosed(call);
        expect(pending.aborted, isTrue);
        expect(client.abortedAtClose, hasLength(1), reason: 'closed once');
        expect(
          client.abortedAtClose.single,
          <bool>[true],
          reason: 'the request was aborted before the client was closed',
        );
        unawaited(app.delete());
        async.flushMicrotasks();
      });
    });

    test('the owned client is closed only after its request saw the abort', () {
      fakeAsync((FakeAsync async) {
        final PendingStep pending = PendingStep();
        final ScriptedClient client = ScriptedClient(<ScriptStep>[pending]);
        final FirebaseApp app = _newApp();
        final FakeClocks clocks = FakeClocks.following(async);
        final FirebaseAppCheck appCheck = http.runWithClient(
          () => FirebaseAppCheck.test(
            app,
            provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
            clock: clocks.wallNow,
            elapsed: clocks.elapsedNow,
          ),
          () => client,
        );
        _watch(appCheck.getToken());
        async.flushMicrotasks();
        int? closeCountAtAbort;
        unawaited(
          client.abortTriggers.single!.then<void>(
            (_) => closeCountAtAbort = client.closeCount,
          ),
        );

        unawaited(appCheck.close());
        async.elapse(Duration.zero);

        expect(closeCountAtAbort, 0, reason: 'the abort came first');
        expect(client.closeCount, 1);
        unawaited(app.delete());
        async.flushMicrotasks();
      });
    });

    test('a client passed in is never closed', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        _valueOf(async, rig.appCheck.getToken());

        rig.tearDownInFake(async);
        async.elapse(const Duration(seconds: 1));
        expect(rig.client.closeCount, 0);
      });
    });

    test('a custom provider sends nothing on the client and closes none', () {
      fakeAsync((FakeAsync async) {
        late final AppCheckRig rig;
        rig = AppCheckRig.custom(
          fakeTime: async,
          useStore: false,
          getToken: (AppCheckTokenRequest request) =>
              Future<AppCheckToken>.value(
                AppCheckToken(
                  token: 'fake-custom-token',
                  expireTime: rig.clocks.wallNow().add(
                    const Duration(hours: 1),
                  ),
                ),
              ),
        );
        _valueOf(async, rig.appCheck.getToken());

        rig.tearDownInFake(async);
        expect(rig.client.requests, isEmpty);
        expect(rig.client.closeCount, 0);
      });
    });
  });

  test('close() twice', () {
    fakeAsync((FakeAsync async) {
      final ScriptedClient client = ScriptedClient(<ScriptStep>[
        ScriptStep.token(fakeAppCheckToken),
      ]);
      final FirebaseApp app = _newApp();
      final FakeClocks clocks = FakeClocks.following(async);
      final FirebaseAppCheck appCheck = http.runWithClient(
        () => FirebaseAppCheck.test(
          app,
          provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
          clock: clocks.wallNow,
          elapsed: clocks.elapsedNow,
          random: fixedRandom(0.5),
        ),
        () => client,
      );
      expect(_valueOf(async, appCheck.getToken()).token, fakeAppCheckToken);

      final _Ended<void> first = _watch(appCheck.close());
      final _Ended<void> second = _watch(appCheck.close());
      async.elapse(Duration.zero);

      expect(first.done && second.done, isTrue);
      expect(first.error, isNull);
      expect(second.error, isNull);
      expect(client.closeCount, 1);
      final _Ended<AppCheckToken> after = _watch(appCheck.getToken());
      async.flushMicrotasks();
      _expectUseAfterClose(after);
      expect(appCheck.isClosed, isTrue);
      final AppCheckTokenResult seam = _valueOf(
        async,
        appCheck.tokenProvider.getToken(forceRefresh: false),
      );
      expect(seam.token, isEmpty);
      expect(seam.error, isA<StateError>());
      expect(client.requests, hasLength(1));
      expect(async.pendingTimers, isEmpty);
      unawaited(app.delete());
      async.flushMicrotasks();
    });
  });

  test('onTokenChanged ends at close()', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
      );
      final List<String> tokens = <String>[];
      bool ended = false;
      rig.appCheck.onTokenChanged.listen(
        (AppCheckToken token) => tokens.add(token.token),
        onDone: () => ended = true,
      );
      bool seamEnded = false;
      rig.appCheck.tokenProvider.onTokenChanged.listen(
        (AppCheckTokenResult _) {},
        onDone: () => seamEnded = true,
      );
      _valueOf(async, rig.appCheck.getToken());
      expect(tokens, <String>[fakeAppCheckToken]);
      expect(ended, isFalse);

      unawaited(rig.appCheck.close());
      async.flushMicrotasks();

      expect(ended, isTrue);
      // The seam's stream lives as long as the app: it ends only when the app is deleted.
      expect(seamEnded, isFalse);
      rig.tearDownInFake(async);
      expect(seamEnded, isTrue);
    });
  });

  group('no provider run after close()', () {
    test('calls after close() reach no provider', () {
      fakeAsync((FakeAsync async) {
        int calls = 0;
        final AppCheckRig rig = AppCheckRig.custom(
          fakeTime: async,
          useStore: false,
          getToken: (AppCheckTokenRequest request) {
            calls++;
            return Completer<AppCheckToken>().future;
          },
        );
        unawaited(rig.appCheck.close());
        async.flushMicrotasks();

        final _Ended<AppCheckToken> session = _watch(rig.appCheck.getToken());
        final _Ended<AppCheckToken> forced = _watch(
          rig.appCheck.getToken(forceRefresh: true),
        );
        final _Ended<AppCheckToken> limited = _watch(
          rig.appCheck.getLimitedUseToken(),
        );
        async.flushMicrotasks();

        _expectUseAfterClose(session);
        _expectUseAfterClose(forced);
        _expectUseAfterClose(limited);
        expect(calls, 0);
        rig.tearDownInFake(async);
      });
    });

    test('a call waiting on the stored record when close() runs', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        final Completer<void> held = rig.scriptedStore.hold(StoreOp.read);
        final _Ended<AppCheckToken> call = _watch(rig.appCheck.getToken());
        async.flushMicrotasks();
        expect(call.done, isFalse);

        unawaited(rig.appCheck.close());
        async.flushMicrotasks();
        _expectClosed(call);

        held.complete();
        async.elapse(const Duration(seconds: 1));
        expect(rig.client.requests, isEmpty);
        rig.tearDownInFake(async);
      });
    });
  });

  group('close() cancels the 500 ms adoption timer', () {
    test('of the first load', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        rig.scriptedStore.hold(StoreOp.read);
        _watch(rig.appCheck.getToken());
        async.flushMicrotasks();
        expect(
          async.pendingTimers.map((FakeTimer t) => t.duration),
          contains(const Duration(milliseconds: 500)),
        );

        unawaited(rig.appCheck.close());
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty);
        rig.tearDownInFake(async);
      });
    });

    test('of the read on a change event', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        _valueOf(async, rig.appCheck.getToken());
        rig.scriptedStore.hold(StoreOp.read);
        rig.scriptedStore.emitChange(recordKey(rig.app));
        async.flushMicrotasks();
        expect(
          async.pendingTimers.map((FakeTimer t) => t.duration),
          contains(const Duration(milliseconds: 500)),
        );

        unawaited(rig.appCheck.close());
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty);
        rig.tearDownInFake(async);
      });
    });

    test('of the read before a proactive refresh', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        _valueOf(async, rig.appCheck.getToken());
        rig.scriptedStore.hold(StoreOp.read);
        async.elapse(const Duration(minutes: 34));
        expect(
          async.pendingTimers.map((FakeTimer t) => t.duration),
          contains(const Duration(milliseconds: 500)),
        );

        unawaited(rig.appCheck.close());
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty);
        expect(rig.client.requests, hasLength(1));
        rig.tearDownInFake(async);
      });
    });
  });

  group('an abort that close() did not cause is fetch-network-error', () {
    /// The ways a client can report an abort by itself: from `send`, or from the body stream
    /// after the headers.
    final Map<String, ScriptStep Function()> aborts =
        <String, ScriptStep Function()>{
          'from send': () => ScriptStep.fail(
            http.RequestAbortedException(Uri.https('elsewhere.invalid')),
          ),
          // Answered in the test body, once the request is known.
          'from the body stream': PendingStep.new,
        };

    for (final MapEntry<String, ScriptStep Function()> abort
        in aborts.entries) {
      test(abort.key, () {
        fakeAsync((FakeAsync async) {
          final ScriptStep step = abort.value();
          final AppCheckRig rig = AppCheckRig.debug(
            fakeTime: async,
            autoRefresh: false,
            script: <ScriptStep>[step, ScriptStep.token(fakeAppCheckToken)],
          );
          final List<String> announced = <String>[];
          rig.appCheck.onTokenChanged.listen(
            (AppCheckToken token) => announced.add(token.token),
          );

          final _Ended<AppCheckToken> call = _watch(rig.appCheck.getToken());
          async.flushMicrotasks();
          if (step is PendingStep) {
            final http.BaseRequest request = step.request!;
            step.completer.complete(
              ScriptedResponse(
                Stream<List<int>>.error(
                  http.RequestAbortedException(request.url),
                ),
                200,
                url: request.url,
                request: request,
              ),
            );
            async.flushMicrotasks();
          }

          expect(call.done, isTrue);
          expect(
            call.error,
            isA<FirebaseAppCheckException>()
                .having(
                  (FirebaseAppCheckException e) => e.code,
                  'code',
                  'fetch-network-error',
                )
                .having(
                  (FirebaseAppCheckException e) => e.message,
                  'message',
                  'The App Check token request could not reach the server.',
                )
                .having(
                  (FirebaseAppCheckException e) => e.cause,
                  'cause',
                  isNull,
                )
                .having(
                  (FirebaseAppCheckException e) => e.retryAfter,
                  'retryAfter',
                  rig.clocks.wallNow().add(const Duration(seconds: 1)),
                ),
          );

          // No token is left behind: nothing stored, announced or handed to a service.
          expect(rig.scriptedStore.callsOf(StoreOp.write), isEmpty);
          expect(announced, isEmpty);
          final AppCheckTokenResult seam = _valueOf(
            async,
            rig.appCheck.tokenProvider.getToken(forceRefresh: false),
          );
          expect(seam.token, AppCheckTokenResult.placeholderToken);
          expect(seam.error, isA<FirebaseAppCheckException>());

          // The instance is open, and the failure counted in the gate: one window of 1 s.
          async.elapse(const Duration(seconds: 1));
          expect(
            _valueOf(async, rig.appCheck.getToken()).token,
            fakeAppCheckToken,
          );
          expect(rig.client.requests, hasLength(2));
          rig.tearDownInFake(async);
        });
      });
    }

    test('from send, for a limited-use token', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          autoRefresh: false,
          script: <ScriptStep>[
            ScriptStep.fail(
              http.RequestAbortedException(Uri.https('elsewhere.invalid')),
            ),
          ],
        );

        final _Ended<AppCheckToken> call = _watch(
          rig.appCheck.getLimitedUseToken(),
        );
        async.flushMicrotasks();

        expect(
          call.error,
          isA<FirebaseAppCheckException>().having(
            (FirebaseAppCheckException e) => e.code,
            'code',
            'fetch-network-error',
          ),
        );
        expect(rig.scriptedStore.callsOf(StoreOp.write), isEmpty);
        rig.tearDownInFake(async);
      });
    });
  });

  group('a callback that calls close() synchronously', () {
    /// A custom rig whose callback closes the instance before it returns, and never answers.
    AppCheckRig closingRig(FakeAsync async) {
      late final AppCheckRig rig;
      rig = AppCheckRig.custom(
        fakeTime: async,
        useStore: false,
        getToken: (AppCheckTokenRequest request) {
          unawaited(rig.appCheck.close());
          return Completer<AppCheckToken>().future;
        },
      );
      return rig;
    }

    test('getToken gets app-check-closed at once; no 7 s timer is left', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = closingRig(async);
        final _Ended<AppCheckToken> call = _watch(rig.appCheck.getToken());
        async.flushMicrotasks();

        _expectClosed(call);
        expect(async.pendingTimers, isEmpty);
        rig.tearDownInFake(async);
      });
    });

    test('getLimitedUseToken gets app-check-closed at once', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = closingRig(async);
        final _Ended<AppCheckToken> call = _watch(
          rig.appCheck.getLimitedUseToken(),
        );
        async.flushMicrotasks();

        _expectClosed(call);
        expect(async.pendingTimers, isEmpty);
        rig.tearDownInFake(async);
      });
    });

    test('a seam call gets the closed answer at once; no 7.75 s timer is '
        'left', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = closingRig(async);
        final _Ended<AppCheckTokenResult> call = _watch(
          rig.appCheck.tokenProvider.getToken(forceRefresh: false),
        );
        async.flushMicrotasks();

        _expectUnbound(call);
        expect(async.pendingTimers, isEmpty);
        rig.tearDownInFake(async);
      });
    });
  });

  group('a close() between the end of an exchange and the call resuming', () {
    test('getToken throws app-check-closed (closed while the token is '
        'stored)', () {
      fakeAsync((FakeAsync async) {
        late final AppCheckRig rig;
        final _ClosingStore store = _ClosingStore(() => rig.appCheck.close());
        rig = AppCheckRig.debug(
          fakeTime: async,
          store: store,
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        final _Ended<AppCheckToken> call = _watch(rig.appCheck.getToken());
        async.flushMicrotasks();

        expect(store.writes, 1, reason: 'the exchange ended and was stored');
        expect(rig.client.requests, hasLength(1));
        _expectClosed(call);
        rig.tearDownInFake(async);
      });
    });

    for (final bool limitedUse in <bool>[false, true]) {
      final String name = limitedUse ? 'getLimitedUseToken' : 'getToken';
      test('$name throws app-check-closed (closed while the answer is '
          'checked)', () {
        fakeAsync((FakeAsync async) {
          final FakeClocks clocks = FakeClocks.following(async);
          bool closeOnRead = false;
          late final FirebaseAppCheck appCheck;
          final FirebaseApp app = _newApp();
          appCheck = FirebaseAppCheck.test(
            app,
            provider: CustomAppCheckProvider(
              getToken: (AppCheckTokenRequest request) {
                // The answer is checked against the clocks once it arrives.
                closeOnRead = true;
                return Future<AppCheckToken>.value(
                  AppCheckToken(
                    token: 'fake-custom-token',
                    expireTime: clocks.wallNow().add(const Duration(hours: 1)),
                  ),
                );
              },
            ),
            clock: () {
              if (closeOnRead) {
                closeOnRead = false;
                unawaited(appCheck.close());
              }
              return clocks.wallNow();
            },
            elapsed: clocks.elapsedNow,
            random: fixedRandom(0.5),
          );
          final _Ended<AppCheckToken> call = _watch(
            limitedUse ? appCheck.getLimitedUseToken() : appCheck.getToken(),
          );
          async.flushMicrotasks();

          _expectClosed(call);
          expect(async.pendingTimers, isEmpty);
          unawaited(app.delete());
          async.flushMicrotasks();
        });
      });
    }
  });
}

/// A store whose first write runs [onWrite] before it is stored: the moment an exchange has
/// ended and its token is being kept, before the waiting call resumes.
final class _ClosingStore implements KeyValueStore {
  _ClosingStore(this.onWrite);

  final Future<void> Function() onWrite;
  final MemoryKeyValueStore _inner = MemoryKeyValueStore();
  int writes = 0;

  @override
  Stream<String> get changes => _inner.changes;

  @override
  Future<void> close() => _inner.close();

  @override
  Future<String?> read(String key) => _inner.read(key);

  @override
  Future<String?> update(
    String key,
    String? Function(String? current) transform,
  ) => _inner.update(key, transform);

  @override
  Future<void> write(String key, String value) {
    if (writes++ == 0) {
      unawaited(onWrite());
    }
    return _inner.write(key, value);
  }

  @override
  Future<void> remove(String key) => _inner.remove(key);
}

/// Forwards to a [ScriptedClient] and records, at each [close], which of its requests had been
/// aborted by then.
final class _ClosingWatch extends http.BaseClient {
  _ClosingWatch(this.inner);

  final ScriptedClient inner;

  /// One entry per [close] call: a copy of [ScriptedClient.aborted] at that moment.
  final List<List<bool>> abortedAtClose = <List<bool>>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      inner.send(request);

  @override
  void close() {
    abortedAtClose.add(List<bool>.of(inner.aborted));
    inner.close();
  }
}
