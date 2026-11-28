// The seam object (spec 5.5.5): it never throws, maps the three outcomes, answers within 7.75 s,
// implements the limited-use interface, installs and binds, re-binds after close(), and ends its
// stream when the app is deleted.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

const String _tokenA = 'fake-app-check-token-a';
const String _tokenB = 'fake-app-check-token-b';
const Duration _hour = Duration(hours: 1);

/// The outcome of a future, readable synchronously once fake time has run it.
final class _Call<T> {
  _Call(Future<T> future) {
    future.then<void>(
      (T value) {
        _value = value;
        done = true;
      },
      onError: (Object error) {
        this.error = error;
        done = true;
      },
    );
  }

  bool done = false;
  T? _value;
  Object? error;

  T get value {
    if (!done || error != null) {
      throw StateError('Not a value: done $done, error $error');
    }
    return _value as T;
  }
}

_Call<T> _run<T>(FakeAsync async, Future<T> future) {
  final _Call<T> call = _Call<T>(future);
  async.flushMicrotasks();
  return call;
}

ScriptStep _unavailable() => ScriptStep.respond(
  503,
  body: '{"error":{"code":503,"status":"UNAVAILABLE"}}',
);

Matcher _appCheckError(String code) => isA<FirebaseAppCheckException>().having(
  (FirebaseAppCheckException e) => e.code,
  'code',
  code,
);

LimitedUseAppCheckTokenProvider _limited(AppCheckRig rig) =>
    _limitedOf(rig.appCheck.tokenProvider);

LimitedUseAppCheckTokenProvider _limitedOf(AppCheckTokenProvider seam) =>
    seam as LimitedUseAppCheckTokenProvider;

/// The closed answer: an empty token and the fixed `StateError`.
void _expectClosed(AppCheckTokenResult result) {
  expect(result.token, isEmpty);
  expect(
    result.error,
    isA<StateError>().having(
      (StateError e) => e.message,
      'message',
      'This FirebaseAppCheck was closed.',
    ),
  );
}

String _closedLine(String app) =>
    'FirebaseAppCheck for app $app was closed; services that were created '
    'before this close now send no App Check token.';

/// A provider of another package, already on the app.
final class _ForeignProvider extends AppCheckTokenProvider {
  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) =>
      Future<AppCheckTokenResult>.value(
        const AppCheckTokenResult('fake-foreign-token'),
      );

  @override
  Stream<AppCheckTokenResult> get onTokenChanged =>
      const Stream<AppCheckTokenResult>.empty();
}

/// One call of a custom provider's callback, answered by the test.
typedef _CustomCall = ({bool forceRefresh, Completer<AppCheckToken> answer});

/// A rig whose custom callback records each call; the test answers through the returned list.
(AppCheckRig, List<_CustomCall>) _customRig(FakeAsync async) {
  final List<_CustomCall> calls = <_CustomCall>[];
  final AppCheckRig rig = AppCheckRig.custom(
    getToken: ({required bool limitedUse, required bool forceRefresh}) {
      final Completer<AppCheckToken> answer = Completer<AppCheckToken>();
      calls.add((forceRefresh: forceRefresh, answer: answer));
      return answer.future;
    },
    fakeTime: async,
    useStore: false,
    autoRefresh: false,
  );
  return (rig, calls);
}

AppCheckToken _customToken(FakeClocks clocks, String token) =>
    AppCheckToken(token: token, expireTime: clocks.wallNow().add(_hour));

/// The answer time of a seam call: 250 ms under the 8 s response deadline.
const Duration _seamDeadline = Duration(milliseconds: 7750);

/// An instance with no store and no auto-refresh whose clocks a test can make fail or stall:
/// what the rig cannot do. A custom provider records its calls in [calls]; a debug provider
/// answers from [client].
final class _Harness {
  _Harness(
    this.async, {
    bool custom = true,
    List<ScriptStep> script = const <ScriptStep>[],
  }) : clocks = FakeClocks.following(async),
       client = ScriptedClient(script) {
    app = FirebaseApp.withOptions(fakeOptions(), name: uniqueAppName());
    appCheck = FirebaseAppCheck(
      app,
      provider: custom
          ? CustomAppCheckProvider(getToken: _callback)
          : DebugAppCheckProvider(debugToken: fakeDebugToken),
      autoRefresh: false,
      httpClient: client,
      logger: logger.log,
      clock: _wall,
      elapsed: _elapsed,
      random: fixedRandom(0.5),
    );
  }

  final FakeAsync async;
  final FakeClocks clocks;
  final ScriptedClient client;
  final RecordingLogger logger = RecordingLogger();
  final List<_CustomCall> calls = <_CustomCall>[];
  late final FirebaseApp app;
  late final FirebaseAppCheck appCheck;

  /// When set, every clock reading throws it.
  Object? clockFailure;

  /// When set, runs once inside the next wall-clock reading: a synchronous stall.
  void Function()? onNextWallRead;

  AppCheckTokenProvider get seam => appCheck.tokenProvider;

  Future<AppCheckToken> _callback({
    required bool limitedUse,
    required bool forceRefresh,
  }) {
    final Completer<AppCheckToken> answer = Completer<AppCheckToken>();
    calls.add((forceRefresh: forceRefresh, answer: answer));
    return answer.future;
  }

  DateTime _wall() {
    final void Function()? stall = onNextWallRead;
    if (stall != null) {
      onNextWallRead = null;
      stall();
    }
    final Object? failure = clockFailure;
    if (failure != null) {
      Error.throwWithStackTrace(failure, StackTrace.current);
    }
    return clocks.wallNow();
  }

  Duration _elapsed() {
    final Object? failure = clockFailure;
    if (failure != null) {
      Error.throwWithStackTrace(failure, StackTrace.current);
    }
    return clocks.elapsedNow();
  }

  void tearDown() {
    clockFailure = null;
    unawaited(appCheck.close());
    unawaited(app.delete());
    async.flushMicrotasks();
  }
}

/// A forced seam call that joined an unforced exchange which returned the rejected token A at
/// 6.9 s, and whose own forced exchange (`calls[2]`) is still running when the call answers.
/// [duringOwnExchange] runs at 7 s. The caller tears the harness down.
(AppCheckTokenResult, _Harness) _forcedJoinPastDeadline(
  FakeAsync async, {
  void Function(_Harness harness)? duringOwnExchange,
}) {
  final _Harness harness = _Harness(async);
  final List<_CustomCall> calls = harness.calls;
  final _Call<AppCheckToken> first = _run(async, harness.appCheck.getToken());
  calls[0].answer.complete(_customToken(harness.clocks, _tokenA));
  async.flushMicrotasks();
  expect(first.value.token, _tokenA);

  async.elapse(const Duration(minutes: 56));
  final _Call<AppCheckTokenResult> unforced = _run(
    async,
    harness.seam.getToken(forceRefresh: false),
  );
  final _Call<AppCheckTokenResult> forced = _run(
    async,
    harness.seam.getToken(forceRefresh: true),
  );
  expect(calls, hasLength(2), reason: 'the forced call joined');

  async.elapse(const Duration(milliseconds: 6900));
  calls[1].answer.complete(_customToken(harness.clocks, _tokenA));
  async.flushMicrotasks();
  expect(unforced.value.token, _tokenA);
  expect(calls, hasLength(3), reason: 'the forced call runs its own exchange');
  expect(calls[2].forceRefresh, isTrue);

  async.elapse(const Duration(milliseconds: 100));
  duringOwnExchange?.call(harness);
  async.elapse(
    _seamDeadline -
        const Duration(milliseconds: 7000) -
        const Duration(milliseconds: 1),
  );
  expect(forced.done, isFalse, reason: 'not before 7.75 s');
  async.elapse(const Duration(milliseconds: 1));
  expect(forced.done, isTrue, reason: 'at 7.75 s');
  expect(forced.error, isNull, reason: 'the seam never throws');
  return (forced.value, harness);
}

void main() {
  test('the seam never throws', () {
    fakeAsync((FakeAsync async) {
      final Map<String, AppCheckRig Function()> cases =
          <String, AppCheckRig Function()>{
            'a missing projectId': () => AppCheckRig.debug(
              fakeTime: async,
              options: FirebaseOptions(apiKey: fakeApiKey, appId: fakeAppId),
            ),
            'a 503': () => AppCheckRig.debug(
              fakeTime: async,
              script: <ScriptStep>[for (int i = 0; i < 4; i++) _unavailable()],
            ),
            'a client that throws': () => AppCheckRig.debug(
              fakeTime: async,
              script: <ScriptStep>[
                for (int i = 0; i < 2; i++) ...<ScriptStep>[
                  ScriptStep.fail(http.ClientException('fake failure')),
                  ScriptStep.fail(StateError('fake failure')),
                ],
              ],
            ),
            'a callback that throws synchronously': () => AppCheckRig.custom(
              getToken:
                  ({required bool limitedUse, required bool forceRefresh}) =>
                      throw StateError('fake callback failure'),
              fakeTime: async,
            ),
            'a store that throws an Error': () => AppCheckRig.debug(
              fakeTime: async,
              store: ScriptedStore()
                ..failures[StoreOp.read] = StateError('fake store failure')
                ..failures[StoreOp.write] = StateError('fake store failure'),
              script: <ScriptStep>[for (int i = 0; i < 4; i++) _unavailable()],
            ),
          };

      for (final MapEntry<String, AppCheckRig Function()> entry
          in cases.entries) {
        final AppCheckRig rig = entry.value();
        for (final bool throwingLogger in <bool>[false, true]) {
          rig.logger.throwing = throwingLogger
              ? StateError('fake logger failure')
              : null;
          final String reason =
              '${entry.key}, throwing logger: $throwingLogger';
          final _Call<AppCheckTokenResult> session = _Call<AppCheckTokenResult>(
            rig.appCheck.tokenProvider.getToken(forceRefresh: throwingLogger),
          );
          final _Call<AppCheckTokenResult> limited = _Call<AppCheckTokenResult>(
            _limited(rig).getLimitedUseToken(),
          );
          async.elapse(const Duration(seconds: 8));
          expect(session.error, isNull, reason: reason);
          expect(session.done, isTrue, reason: reason);
          expect(session.value.error, isNotNull, reason: reason);
          expect(limited.error, isNull, reason: reason);
          expect(limited.done, isTrue, reason: reason);
          expect(limited.value.error, isNotNull, reason: reason);
        }

        unawaited(rig.appCheck.close());
        async.flushMicrotasks();
        _expectClosed(
          _run(
            async,
            rig.appCheck.tokenProvider.getToken(forceRefresh: true),
          ).value,
        );
        _expectClosed(_run(async, _limited(rig).getLimitedUseToken()).value);
        rig.tearDownInFake(async);
      }
    });
  });

  test('a usable token comes without an error', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        script: <ScriptStep>[ScriptStep.token(_tokenA)],
      );

      final AppCheckTokenResult result = _run(
        async,
        rig.appCheck.tokenProvider.getToken(forceRefresh: false),
      ).value;

      expect(result.token, _tokenA);
      expect(result.error, isNull);
      rig.tearDownInFake(async);
    });
  });

  test('a token in its last five minutes comes with the error', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        autoRefresh: false,
        script: <ScriptStep>[ScriptStep.token(_tokenA), _unavailable()],
      );
      expect(
        _run(
          async,
          rig.appCheck.tokenProvider.getToken(forceRefresh: false),
        ).value.token,
        _tokenA,
      );

      async.elapse(const Duration(minutes: 56));
      final AppCheckTokenResult result = _run(
        async,
        rig.appCheck.tokenProvider.getToken(forceRefresh: false),
      ).value;

      expect(result.token, _tokenA);
      expect(result.error, _appCheckError('fetch-status-error'));
      rig.tearDownInFake(async);
    });
  });

  test('a failure with no unexpired token is the placeholder', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig none = AppCheckRig.debug(
        fakeTime: async,
        script: <ScriptStep>[_unavailable()],
      );
      final AppCheckTokenResult first = _run(
        async,
        none.appCheck.tokenProvider.getToken(forceRefresh: false),
      ).value;
      expect(first.token, AppCheckTokenResult.placeholderToken);
      expect(first.error, _appCheckError('fetch-status-error'));
      none.tearDownInFake(async);

      final AppCheckRig expired = AppCheckRig.debug(
        fakeTime: async,
        autoRefresh: false,
        script: <ScriptStep>[ScriptStep.token(_tokenA), _unavailable()],
      );
      expect(
        _run(
          async,
          expired.appCheck.tokenProvider.getToken(forceRefresh: false),
        ).value.token,
        _tokenA,
      );
      async.elapse(_hour);
      final AppCheckTokenResult late = _run(
        async,
        expired.appCheck.tokenProvider.getToken(forceRefresh: false),
      ).value;
      expect(late.token, AppCheckTokenResult.placeholderToken);
      expect(late.error, _appCheckError('fetch-status-error'));
      expired.tearDownInFake(async);
    });
  });

  test('limited-use failure', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        script: <ScriptStep>[_unavailable()],
      );

      final AppCheckTokenResult result = _run(
        async,
        _limited(rig).getLimitedUseToken(),
      ).value;

      expect(result.token, AppCheckTokenResult.placeholderToken);
      expect(result.error, _appCheckError('fetch-status-error'));
      rig.tearDownInFake(async);
    });
  });

  test('the seam implements LimitedUseAppCheckTokenProvider', () {
    fakeAsync((FakeAsync async) {
      const String limited = 'fake-limited-use-token';
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        script: <ScriptStep>[ScriptStep.token(limited)],
      );

      expect(
        rig.appCheck.tokenProvider,
        isA<LimitedUseAppCheckTokenProvider>(),
      );
      expect(rig.app.appCheckProvider, isA<LimitedUseAppCheckTokenProvider>());
      final AppCheckTokenResult result = _run(
        async,
        (rig.app.appCheckProvider! as LimitedUseAppCheckTokenProvider)
            .getLimitedUseToken(),
      ).value;
      expect(result.token, limited);
      expect(result.error, isNull);
      expect(rig.client.jsonOf(0)['limited_use'], isTrue);
      rig.tearDownInFake(async);
    });
  });

  group('every seam call answers within 7.75 s', () {
    test('a forced call that joined an exchange gets the usable token', () {
      fakeAsync((FakeAsync async) {
        final (AppCheckTokenResult result, _Harness harness) =
            _forcedJoinPastDeadline(async);
        expect(result.token, _tokenA);
        expect(result.error, isNull);
        harness.tearDown();
      });
    });

    test('a forced call gets the unexpired token with fetch-timeout', () {
      fakeAsync((FakeAsync async) {
        final (
          AppCheckTokenResult result,
          _Harness harness,
        ) = _forcedJoinPastDeadline(
          async,
          // The wall clock jumps: the token is unexpired but no longer usable.
          duringOwnExchange: (_Harness harness) =>
              harness.clocks.advanceWall(const Duration(minutes: 57)),
        );
        expect(result.token, _tokenA);
        expect(result.error, _appCheckError('fetch-timeout'));
        harness.tearDown();
      });
    });

    test('a forced call gets the placeholder with fetch-timeout', () {
      fakeAsync((FakeAsync async) {
        final (
          AppCheckTokenResult result,
          _Harness harness,
        ) = _forcedJoinPastDeadline(
          async,
          duringOwnExchange: (_Harness harness) =>
              harness.clocks.advanceWall(const Duration(hours: 2)),
        );
        expect(result.token, AppCheckTokenResult.placeholderToken);
        expect(result.error, _appCheckError('fetch-timeout'));
        harness.tearDown();
      });
    });

    test('getLimitedUseToken answers at 7.75 s when the work stalled first', () {
      fakeAsync((FakeAsync async) {
        final _Harness harness = _Harness(
          async,
          custom: false,
          script: <ScriptStep>[PendingStep()],
        );
        // The exchange reads the wall clock before its request starts its own 7 s deadline. A
        // 1 s stall there moves that deadline to 8 s: only the seam's timer answers in time.
        harness.onNextWallRead = () => async.elapse(const Duration(seconds: 1));

        final _Call<AppCheckTokenResult> call = _Call<AppCheckTokenResult>(
          _limitedOf(harness.seam).getLimitedUseToken(),
        );
        expect(harness.onNextWallRead, isNull, reason: 'the stall ran');
        async.flushMicrotasks();
        async.elapse(
          _seamDeadline -
              const Duration(seconds: 1) -
              const Duration(milliseconds: 1),
        );
        expect(call.done, isFalse, reason: 'not before 7.75 s');
        async.elapse(const Duration(milliseconds: 1));

        expect(call.done, isTrue, reason: 'at 7.75 s');
        expect(call.value.token, AppCheckTokenResult.placeholderToken);
        expect(call.value.error, _appCheckError('fetch-timeout'));
        harness.tearDown();
      });
    });

    test('getLimitedUseToken answers in time with a provider that hangs', () {
      fakeAsync((FakeAsync async) {
        final (AppCheckRig custom, _) = _customRig(async);
        final AppCheckRig debug = AppCheckRig.debug(
          fakeTime: async,
          script: <ScriptStep>[PendingStep()],
        );

        for (final AppCheckRig rig in <AppCheckRig>[custom, debug]) {
          final _Call<AppCheckTokenResult> call = _Call<AppCheckTokenResult>(
            _limited(rig).getLimitedUseToken(),
          );
          async.elapse(_seamDeadline);
          expect(call.done, isTrue);
          expect(call.value.token, AppCheckTokenResult.placeholderToken);
          expect(
            call.value.error,
            _appCheckError(
              rig == custom ? 'provider-timeout' : 'fetch-timeout',
            ),
          );
        }
        custom.tearDownInFake(async);
        debug.tearDownInFake(async);
      });
    });

    test('a late session token after the timer is cached and announced', () {
      fakeAsync((FakeAsync async) {
        final (AppCheckTokenResult result, _Harness harness) =
            _forcedJoinPastDeadline(async);
        expect(result.token, _tokenA);
        final List<String> events = <String>[];
        harness.seam.onTokenChanged.listen(
          (AppCheckTokenResult event) => events.add(event.token),
        );

        // The forced exchange the call started answers after the call was answered.
        async.elapse(const Duration(milliseconds: 250));
        harness.calls[2].answer.complete(_customToken(harness.clocks, _tokenB));
        async.flushMicrotasks();

        expect(events, <String>[_tokenB]);
        final AppCheckTokenResult next = _run(
          async,
          harness.seam.getToken(forceRefresh: false),
        ).value;
        expect(next.token, _tokenB);
        expect(next.error, isNull);
        expect(harness.calls, hasLength(3));
        harness.tearDown();
      });
    });

    test('ST-2: a throw when the timer fires still answers the call', () {
      fakeAsync((FakeAsync async) {
        final StateError failure = StateError('fake clock failure');
        final (
          AppCheckTokenResult result,
          _Harness harness,
        ) = _forcedJoinPastDeadline(
          async,
          // The timer reads the clock to judge the cached token; it throws now.
          duringOwnExchange: (_Harness harness) =>
              harness.clockFailure = failure,
        );
        harness.clockFailure = null;

        expect(result.token, AppCheckTokenResult.placeholderToken);
        expect(result.error, same(failure));
        harness.tearDown();
      });
    });
  });

  group("the seam's timer is cancelled", () {
    test('when the call answers in time', () {
      fakeAsync((FakeAsync async) {
        final _Harness harness = _Harness(
          async,
          custom: false,
          script: <ScriptStep>[
            ScriptStep.token(_tokenA),
            ScriptStep.token('fake-limited-use-token'),
          ],
        );

        expect(
          _run(async, harness.seam.getToken(forceRefresh: false)).value.token,
          _tokenA,
        );
        expect(
          _run(
            async,
            _limitedOf(harness.seam).getLimitedUseToken(),
          ).value.token,
          'fake-limited-use-token',
        );

        expect(async.pendingTimers, isEmpty);
        harness.tearDown();
      });
    });

    test('when the call fails in time', () {
      fakeAsync((FakeAsync async) {
        final _Harness harness = _Harness(async);
        final _Call<AppCheckTokenResult> session = _run(
          async,
          harness.seam.getToken(forceRefresh: false),
        );
        harness.calls.single.answer.completeError(
          StateError('fake callback failure'),
        );
        async.flushMicrotasks();

        expect(session.value.error, _appCheckError('provider-error'));
        expect(async.pendingTimers, isEmpty);
        harness.tearDown();
      });
    });

    for (final String end in <String>['close()', 'deleting the app']) {
      test('at $end', () {
        fakeAsync((FakeAsync async) {
          final _Harness harness = _Harness(async);
          final _Call<AppCheckTokenResult> session = _run(
            async,
            harness.seam.getToken(forceRefresh: false),
          );
          final _Call<AppCheckTokenResult> limited = _run(
            async,
            _limitedOf(harness.seam).getLimitedUseToken(),
          );
          expect(async.pendingTimers, isNotEmpty);

          if (end == 'close()') {
            unawaited(harness.appCheck.close());
          } else {
            unawaited(harness.app.delete());
          }
          async.flushMicrotasks();

          _expectClosed(session.value);
          _expectClosed(limited.value);
          expect(async.pendingTimers, isEmpty);
          harness.tearDown();
        });
      });
    }
  });

  test(
    'SEAM-N4: a call that was waiting at close() logs nothing through the next instance',
    () {
      fakeAsync((FakeAsync async) {
        final _Harness harness = _Harness(async);
        final String name = harness.app.name;
        final _Call<AppCheckTokenResult> waiting = _run(
          async,
          harness.seam.getToken(forceRefresh: false),
        );
        expect(waiting.done, isFalse);

        // No seam call between the close and the next instance: the L5 flag is still unused.
        unawaited(harness.appCheck.close());
        final RecordingLogger logger = RecordingLogger();
        final FirebaseAppCheck next = FirebaseAppCheck(
          harness.app,
          provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
          httpClient: ScriptedClient(<ScriptStep>[ScriptStep.token(_tokenB)]),
          logger: logger.log,
          clock: harness.clocks.wallNow,
          elapsed: harness.clocks.elapsedNow,
        );
        expect(identical(next.tokenProvider, harness.seam), isTrue);
        async.flushMicrotasks();

        _expectClosed(waiting.value);
        expect(logger.messages, isNot(contains(_closedLine(name))));
        expect(
          _run(async, harness.seam.getToken(forceRefresh: false)).value.token,
          _tokenB,
        );
        expect(logger.messages, isNot(contains(_closedLine(name))));
        unawaited(next.close());
        harness.tearDown();
      });
    },
  );

  test('onTokenChanged drops a repeated string', () {
    fakeAsync((FakeAsync async) {
      final _Harness harness = _Harness(async);
      final List<String> events = <String>[];
      final List<String> seamEvents = <String>[];
      harness.appCheck.onTokenChanged.listen(
        (AppCheckToken token) => events.add(token.token),
      );
      harness.seam.onTokenChanged.listen(
        (AppCheckTokenResult result) => seamEvents.add(result.token),
      );

      for (final String token in <String>[_tokenA, _tokenA, _tokenB]) {
        final _Call<AppCheckToken> call = _run(
          async,
          harness.appCheck.getToken(),
        );
        harness.calls.last.answer.complete(_customToken(harness.clocks, token));
        async.flushMicrotasks();
        expect(call.value.token, token);
        // Each token is replaced by the next call once it is no longer usable.
        async.elapse(const Duration(minutes: 56));
      }

      expect(harness.calls, hasLength(3));
      expect(events, <String>[_tokenA, _tokenB]);
      expect(seamEvents, <String>[_tokenA, _tokenB]);
      harness.tearDown();
    });
  });

  test(
    'the public onTokenChanged ends at close(); the seam stream does not',
    () {
      fakeAsync((FakeAsync async) {
        final _Harness harness = _Harness(async);
        bool publicDone = false;
        bool seamDone = false;
        harness.appCheck.onTokenChanged.listen(
          null,
          onDone: () => publicDone = true,
        );
        harness.seam.onTokenChanged.listen(null, onDone: () => seamDone = true);

        unawaited(harness.appCheck.close());
        async.flushMicrotasks();

        expect(publicDone, isTrue);
        expect(seamDone, isFalse);
        expect(harness.app.name, isNotEmpty, reason: 'the app is alive');
        harness.tearDown();
        expect(seamDone, isTrue);
      });
    },
  );

  test("a failing logger never breaks the seam's never-throws contract", () {
    fakeAsync((FakeAsync async) {
      for (final Object failure in <Object>[
        Exception('fake logger failure'),
        StateError('fake logger failure'),
      ]) {
        final RecordingLogger logger = RecordingLogger()..throwing = failure;
        final FirebaseApp app = FirebaseApp.withOptions(
          fakeOptions(),
          name: uniqueAppName(),
        );
        final String name = app.name;
        final ScriptedClient client = ScriptedClient(<ScriptStep>[
          _unavailable(),
        ]);
        final ScriptedStore store = ScriptedStore()
          ..failures[StoreOp.read] = Exception('fake store failure');

        final FakeClocks clocks = FakeClocks.following(async);
        // L1 throws inside the constructor.
        final FirebaseAppCheck appCheck = FirebaseAppCheck(
          app,
          provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
          store: store,
          httpClient: client,
          logger: logger.log,
          clock: clocks.wallNow,
          elapsed: clocks.elapsedNow,
          random: fixedRandom(0.5),
        );
        expect(identical(app.appCheckProvider, appCheck.tokenProvider), isTrue);
        final AppCheckTokenProvider seam = appCheck.tokenProvider;

        // L6 and L3 throw.
        final AppCheckTokenResult failed = _run(
          async,
          seam.getToken(forceRefresh: false),
        ).value;
        expect(failed.error, _appCheckError('fetch-status-error'));
        // L4 throws.
        final AppCheckTokenResult paused = _run(
          async,
          seam.getToken(forceRefresh: true),
        ).value;
        expect(paused.error, _appCheckError('throttled'));
        // L5 throws.
        unawaited(appCheck.close());
        async.flushMicrotasks();
        _expectClosed(_run(async, seam.getToken(forceRefresh: false)).value);

        expect(logger.messages, <String>[
          'App Check debug provider in use for app $name. A debug token is a '
              'secret: do not ship it in a distributed build.',
          'App Check token store failed for app $name (read); continuing in '
              'memory.',
          'App Check token request failed for app $name: fetch-status-error '
              '(HTTP 503, UNAVAILABLE); next attempt in 1 s.',
          'App Check token requests for app $name are paused for 1 s.',
          _closedLine(name),
        ]);
        unawaited(app.delete());
        async.flushMicrotasks();
      }
    });
  });

  group('installation', () {
    test('install: true sets the seam on the app', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(fakeTime: async);
        expect(
          identical(rig.app.appCheckProvider, rig.appCheck.tokenProvider),
          isTrue,
        );
        rig.tearDownInFake(async);
      });
    });

    test(
      'install: false leaves the app alone, next to an installed instance',
      () {
        fakeAsync((FakeAsync async) {
          final AppCheckRig alone = AppCheckRig.debug(
            fakeTime: async,
            install: false,
            script: <ScriptStep>[ScriptStep.token(_tokenA)],
          );
          expect(alone.app.appCheckProvider, isNull);
          expect(
            _run(
              async,
              alone.appCheck.tokenProvider.getToken(forceRefresh: false),
            ).value.token,
            _tokenA,
          );
          alone.tearDownInFake(async);

          final AppCheckRig installed = AppCheckRig.debug(fakeTime: async);
          final ScriptedClient client = ScriptedClient(<ScriptStep>[
            ScriptStep.token(_tokenB),
          ]);
          final FirebaseAppCheck second = FirebaseAppCheck(
            installed.app,
            provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
            install: false,
            httpClient: client,
            clock: installed.clocks.wallNow,
            elapsed: installed.clocks.elapsedNow,
          );
          expect(
            identical(
              installed.app.appCheckProvider,
              installed.appCheck.tokenProvider,
            ),
            isTrue,
          );
          expect(
            identical(second.tokenProvider, installed.appCheck.tokenProvider),
            isFalse,
          );
          expect(
            _run(
              async,
              second.tokenProvider.getToken(forceRefresh: false),
            ).value.token,
            _tokenB,
          );
          unawaited(second.close());
          installed.tearDownInFake(async);
        });
      },
    );

    test(
      'a second open instance throws StateError and leaves nothing behind',
      () {
        fakeAsync((FakeAsync async) {
          final AppCheckRig rig = AppCheckRig.debug(
            fakeTime: async,
            script: <ScriptStep>[ScriptStep.token(_tokenA)],
          );
          final AppCheckTokenProvider seam = rig.appCheck.tokenProvider;
          final RecordingLogger logger = RecordingLogger();
          final ScriptedClient client = ScriptedClient(<ScriptStep>[
            ScriptStep.token(_tokenB),
          ]);
          final ScriptedStore store = ScriptedStore();

          expect(
            () => FirebaseAppCheck(
              rig.app,
              provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
              store: store,
              httpClient: client,
              logger: logger.log,
            ),
            throwsStateError,
          );

          expect(identical(rig.app.appCheckProvider, seam), isTrue);
          expect(logger.lines, isEmpty);
          expect(store.calls, isEmpty);
          expect(store.hasChangeListener, isFalse);
          async.elapse(const Duration(minutes: 1));
          expect(client.requests, isEmpty);
          expect(
            _run(async, seam.getToken(forceRefresh: false)).value.token,
            _tokenA,
            reason: 'the first instance is still the bound one',
          );

          // The failed constructor bound nothing: after a close, a new instance takes the seam.
          unawaited(rig.appCheck.close());
          async.flushMicrotasks();
          final FirebaseAppCheck next = FirebaseAppCheck(
            rig.app,
            provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
            httpClient: client,
            clock: rig.clocks.wallNow,
            elapsed: rig.clocks.elapsedNow,
          );
          expect(identical(next.tokenProvider, seam), isTrue);
          expect(
            _run(async, seam.getToken(forceRefresh: false)).value.token,
            _tokenB,
          );
          unawaited(next.close());
          rig.tearDownInFake(async);
        });
      },
    );

    test('a foreign provider throws StateError and leaves nothing behind', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = FirebaseApp.withOptions(
          fakeOptions(),
          name: uniqueAppName(),
        );
        final _ForeignProvider foreign = _ForeignProvider();
        app.appCheckProvider = foreign;
        final RecordingLogger logger = RecordingLogger();
        final ScriptedClient client = ScriptedClient(<ScriptStep>[
          ScriptStep.token(_tokenA),
        ]);

        expect(
          () => FirebaseAppCheck(
            app,
            provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
            httpClient: client,
            logger: logger.log,
          ),
          throwsStateError,
        );

        expect(identical(app.appCheckProvider, foreign), isTrue);
        expect(logger.lines, isEmpty);
        async.elapse(const Duration(minutes: 1));
        expect(client.requests, isEmpty);
        unawaited(app.delete());
        async.flushMicrotasks();
      });
    });
  });

  test('re-bound after close', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        script: <ScriptStep>[ScriptStep.token(_tokenA)],
      );
      final String name = rig.app.name;
      final AppCheckTokenProvider seam = rig.appCheck.tokenProvider;
      final List<AppCheckTokenResult> events = <AppCheckTokenResult>[];
      seam.onTokenChanged.listen(events.add);
      expect(
        _run(async, seam.getToken(forceRefresh: false)).value.token,
        _tokenA,
      );

      unawaited(rig.appCheck.close());
      async.flushMicrotasks();
      _expectClosed(_run(async, seam.getToken(forceRefresh: false)).value);
      _expectClosed(_run(async, seam.getToken(forceRefresh: true)).value);
      expect(rig.logger.at(AppCheckLogLevel.warning), <String>[
        'App Check debug provider in use for app $name. A debug token is a '
            'secret: do not ship it in a distributed build.',
        _closedLine(name),
      ]);

      final RecordingLogger logger = RecordingLogger();
      final FirebaseAppCheck next = FirebaseAppCheck(
        rig.app,
        provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
        httpClient: ScriptedClient(<ScriptStep>[ScriptStep.token(_tokenB)]),
        logger: logger.log,
        clock: rig.clocks.wallNow,
        elapsed: rig.clocks.elapsedNow,
      );
      expect(identical(next.tokenProvider, seam), isTrue);
      expect(identical(rig.app.appCheckProvider, seam), isTrue);

      final AppCheckTokenResult result = _run(
        async,
        seam.getToken(forceRefresh: false),
      ).value;
      expect(result.token, _tokenB);
      expect(result.error, isNull);
      async.flushMicrotasks();
      expect(
        <String>[for (final AppCheckTokenResult e in events) e.token],
        <String>[_tokenA, _tokenB],
      );
      expect(logger.messages, isNot(contains(_closedLine(name))));

      unawaited(next.close());
      rig.tearDownInFake(async);
    });
  });

  group("the seam's stream ends when the app is deleted", () {
    for (final String state in <String>[
      'bound',
      'unbound after close()',
      'private',
    ]) {
      test(state, () {
        fakeAsync((FakeAsync async) {
          final AppCheckRig rig = AppCheckRig.debug(
            fakeTime: async,
            install: state != 'private',
          );
          bool done = false;
          rig.appCheck.tokenProvider.onTokenChanged.listen(
            null,
            onDone: () => done = true,
          );
          if (state == 'unbound after close()') {
            unawaited(rig.appCheck.close());
            async.flushMicrotasks();
            expect(done, isFalse, reason: 'close() alone keeps the stream');
          }

          unawaited(rig.app.delete());
          async.flushMicrotasks();

          expect(done, isTrue);
          rig.tearDownInFake(async);
        });
      });
    }
  });
}
