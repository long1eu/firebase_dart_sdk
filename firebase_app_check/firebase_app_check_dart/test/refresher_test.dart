// The refresher of 5.6: when it runs, how instances on one store share a refresh, how it retries,
// and that nothing (a call, a switch, an expired token, a throwing logger, close) leaves it in
// the wrong state.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

const Duration _ms = Duration(milliseconds: 1);

/// Ends [call] in fake time and returns its value.
T _valueOf<T>(FakeAsync async, Future<T> call) {
  T? value;
  Object? error;
  bool done = false;
  unawaited(
    call.then<void>(
      (T v) {
        value = v;
        done = true;
      },
      onError: (Object e) {
        error = e;
        done = true;
      },
    ),
  );
  async.flushMicrotasks();
  expect(done, isTrue, reason: 'the call did not end');
  expect(error, isNull);
  return value as T;
}

/// A debug rig with tokens of lifetime [ttl] (the server's form, e.g. `"3600s"`) and [random];
/// gets the first token, then checks that the refresher's exchange is sent exactly [due] later.
void _expectDueAfter(String ttl, Duration due, {required double random}) {
  fakeAsync((FakeAsync async) {
    final AppCheckRig rig = AppCheckRig.debug(
      fakeTime: async,
      useStore: false,
      random: fixedRandom(random),
      script: <ScriptStep>[
        ScriptStep.token(fakeAppCheckToken, ttl: ttl),
        ScriptStep.token('fake-app-check-token-2', ttl: ttl),
      ],
    );
    _valueOf(async, rig.appCheck.getToken());
    expect(rig.client.requests, hasLength(1));

    async.elapse(due - _ms);
    expect(rig.client.requests, hasLength(1), reason: 'not before $due');
    async.elapse(_ms);
    expect(rig.client.requests, hasLength(2), reason: 'at $due');
    rig.tearDownInFake(async);
  });
}

/// A custom token that expires [ttl] after the wall clock's now.
AppCheckToken _customToken(String token, FakeClocks clocks, Duration ttl) =>
    AppCheckToken(token: token, expireTime: clocks.wallNow().add(ttl));

void main() {
  group('the due time with the lead at zero', () {
    test('1 h → 35 min', () {
      _expectDueAfter('3600s', const Duration(minutes: 35), random: 0);
    });

    test('30 min → 20 min', () {
      _expectDueAfter('1800s', const Duration(minutes: 20), random: 0);
    });

    test('10 min → 5 min', () {
      _expectDueAfter('600s', const Duration(minutes: 5), random: 0);
    });

    test('2 min → 1 min', () {
      _expectDueAfter('120s', const Duration(minutes: 1), random: 0);
    });

    test('60 s → 30 s', () {
      _expectDueAfter('60s', const Duration(seconds: 30), random: 0);
    });
  });

  group('the due time with random 0.5', () {
    test('1 h → 34 min', () {
      _expectDueAfter('3600s', const Duration(minutes: 34), random: 0.5);
    });

    test('2 min → 54 s', () {
      _expectDueAfter('120s', const Duration(seconds: 54), random: 0.5);
    });
  });

  test('two instances with different leads make one exchange', () {
    fakeAsync((FakeAsync async) {
      final MemoryKeyValueStore store = MemoryKeyValueStore();
      // Lead 0.9 × 2 min = 108 s: due at 35 min − 108 s = 1992 s.
      final AppCheckRig first = AppCheckRig.debug(
        fakeTime: async,
        store: store,
        random: fixedRandom(0.9),
        script: <ScriptStep>[
          ScriptStep.token(fakeAppCheckToken),
          ScriptStep.token('fake-app-check-token-2'),
        ],
      );
      // Lead 0.1 × 2 min = 12 s: due at 35 min − 12 s = 2088 s.
      final ScriptedClient secondClient = ScriptedClient();
      final FirebaseAppCheck second = FirebaseAppCheck(
        first.app,
        provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
        store: store,
        install: false,
        httpClient: secondClient,
        clock: first.clocks.wallNow,
        elapsed: first.clocks.elapsedNow,
        random: fixedRandom(0.1),
      );
      final List<String> secondSaw = <String>[];
      second.onTokenChanged.listen(
        (AppCheckToken token) => secondSaw.add(token.token),
      );

      expect(
        _valueOf(async, first.appCheck.getToken()).token,
        fakeAppCheckToken,
      );
      expect(_valueOf(async, second.getToken()).token, fakeAppCheckToken);
      expect(secondClient.requests, isEmpty);

      async.elapse(const Duration(seconds: 1992) - _ms);
      expect(first.client.requests, hasLength(1));
      async.elapse(_ms);
      expect(first.client.requests, hasLength(2));

      // The second instance adopts at its own due time, not before it.
      async.elapse(const Duration(seconds: 2088 - 1992) - _ms);
      expect(secondSaw, <String>[fakeAppCheckToken]);
      async.elapse(_ms);
      expect(secondSaw, <String>[fakeAppCheckToken, 'fake-app-check-token-2']);
      expect(
        _valueOf(async, second.getToken()).token,
        'fake-app-check-token-2',
      );
      expect(secondClient.requests, isEmpty);
      expect(first.client.requests, hasLength(2));

      unawaited(second.close());
      first.tearDownInFake(async);
    });
  });

  group('retries when the gate opens', () {
    test('not sooner than 30 s, and when a longer window ends', () {
      fakeAsync((FakeAsync async) {
        // With random 0.5 the windows of failures 1 to 6 are 1, 2, 4, 8, 16 and 32 s.
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          script: <ScriptStep>[
            ScriptStep.token(fakeAppCheckToken),
            for (int i = 0; i < 6; i++) ScriptStep.respond(503),
            ScriptStep.token('fake-app-check-token-2'),
          ],
        );
        _valueOf(async, rig.appCheck.getToken());

        async.elapse(const Duration(minutes: 34));
        expect(rig.client.requests, hasLength(2), reason: 'failure 1');

        // Failures 1 to 5 set windows under 30 s: each retry comes 30 s later.
        for (int failure = 2; failure <= 6; failure++) {
          async.elapse(const Duration(seconds: 30) - _ms);
          expect(rig.client.requests, hasLength(failure));
          async.elapse(_ms);
          expect(
            rig.client.requests,
            hasLength(failure + 1),
            reason: 'failure $failure',
          );
        }

        // Failure 6 set a window of 32 s: the retry comes when it ends, plus the 2 ms slack that
        // keeps a timer firing a moment early from finding the gate still closed.
        async.elapse(const Duration(seconds: 32) + _ms);
        expect(rig.client.requests, hasLength(7));
        async.elapse(_ms);
        expect(rig.client.requests, hasLength(8));
        expect(
          _valueOf(async, rig.appCheck.getToken()).token,
          'fake-app-check-token-2',
        );
        expect(rig.client.requests, hasLength(8));
        rig.tearDownInFake(async);
      });
    });
  });

  test('a success from an ordinary call reschedules', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        random: fixedRandom(0),
        script: <ScriptStep>[
          ScriptStep.token(fakeAppCheckToken),
          ScriptStep.token('fake-app-check-token-2'),
          ScriptStep.token('fake-app-check-token-3'),
        ],
      );
      _valueOf(async, rig.appCheck.getToken());

      async.elapse(const Duration(minutes: 10));
      expect(
        _valueOf(async, rig.appCheck.getToken(forceRefresh: true)).token,
        'fake-app-check-token-2',
      );
      expect(rig.client.requests, hasLength(2));

      // The first token's due time (35 min) passes without an exchange; the second's is 45 min.
      async.elapse(const Duration(minutes: 35) - _ms);
      expect(rig.client.requests, hasLength(2));
      async.elapse(_ms);
      expect(rig.client.requests, hasLength(3));
      rig.tearDownInFake(async);
    });
  });

  test('setTokenAutoRefreshEnabled off and on', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        random: fixedRandom(0),
        script: <ScriptStep>[
          ScriptStep.token(fakeAppCheckToken),
          ScriptStep.token('fake-app-check-token-2'),
        ],
      );
      expect(rig.appCheck.isTokenAutoRefreshEnabled, isTrue);
      _valueOf(async, rig.appCheck.getToken());

      async.elapse(const Duration(minutes: 1));
      rig.appCheck.setTokenAutoRefreshEnabled(false);
      expect(rig.appCheck.isTokenAutoRefreshEnabled, isFalse);
      async.elapse(const Duration(minutes: 39));
      expect(rig.client.requests, hasLength(1));

      // On again at 40 min: the due time (35 min) has passed, so it runs at once.
      rig.appCheck.setTokenAutoRefreshEnabled(true);
      expect(rig.appCheck.isTokenAutoRefreshEnabled, isTrue);
      async.elapse(_ms);
      expect(rig.client.requests, hasLength(2));
      rig.tearDownInFake(async);
    });
  });

  test('auto-refresh off from the constructor never refreshes', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
      );
      expect(rig.appCheck.isTokenAutoRefreshEnabled, isFalse);
      _valueOf(async, rig.appCheck.getToken());

      async.elapse(const Duration(hours: 2));
      expect(rig.client.requests, hasLength(1));
      expect(rig.client.unscripted, isEmpty);
      rig.tearDownInFake(async);
    });
  });

  test('it continues after expiry', () {
    fakeAsync((FakeAsync async) {
      int calls = 0;
      bool failing = false;
      late final AppCheckRig rig;
      rig = AppCheckRig.custom(
        fakeTime: async,
        useStore: false,
        getToken: ({required bool limitedUse, required bool forceRefresh}) {
          calls++;
          if (failing) {
            return Future<AppCheckToken>.error(
              Exception('fake provider failure'),
            );
          }
          return Future<AppCheckToken>.value(
            _customToken(
              'fake-custom-token-$calls',
              rig.clocks,
              const Duration(hours: 1),
            ),
          );
        },
      );
      final String first = _valueOf(async, rig.appCheck.getToken()).token;
      failing = true;

      // Past the token's expiry, every attempt failing.
      async.elapse(const Duration(minutes: 61));
      final int atExpiry = calls;
      expect(atExpiry, greaterThan(1));

      // The callback recovers; within the 5 min cap of its failures the refresher tries again.
      failing = false;
      async.elapse(const Duration(minutes: 6));
      expect(calls, atExpiry + 1);
      final String renewed = _valueOf(async, rig.appCheck.getToken()).token;
      expect(renewed, isNot(first));
      expect(calls, atExpiry + 1);
      rig.tearDownInFake(async);
    });
  });

  group('a throwing logger never leaves it dead', () {
    for (final Object thrown in <Object>[
      Exception('fake logger failure'),
      StateError('fake logger failure'),
    ]) {
      test('a logger that throws ${thrown.runtimeType}', () {
        fakeAsync((FakeAsync async) {
          final AppCheckRig rig = AppCheckRig.debug(
            fakeTime: async,
            useStore: false,
            random: fixedRandom(0),
            script: <ScriptStep>[
              ScriptStep.token(fakeAppCheckToken),
              ScriptStep.token('fake-app-check-token-2'),
              ScriptStep.respond(503),
              ScriptStep.token('fake-app-check-token-3'),
            ],
          );
          rig.logger.throwing = thrown;
          _valueOf(async, rig.appCheck.getToken());

          // Each success logs L2, which throws: the next refresh is still scheduled.
          async.elapse(const Duration(minutes: 35));
          expect(rig.client.requests, hasLength(2));
          async.elapse(const Duration(minutes: 35));
          expect(rig.client.requests, hasLength(3), reason: 'the 503');

          // The failure logs L3, which throws: the retry comes 30 s later.
          async.elapse(const Duration(seconds: 30));
          expect(rig.client.requests, hasLength(4));
          expect(
            _valueOf(async, rig.appCheck.getToken()).token,
            'fake-app-check-token-3',
          );
          expect(
            rig.logger.at(AppCheckLogLevel.debug),
            hasLength(3),
            reason: 'L2 was attempted for each success',
          );
          rig.tearDownInFake(async);
        });
      });
    }
  });

  group('a run that throws still re-arms', () {
    test('a random source that throws: the 30 s retry', () {
      final List<Object> uncaught = <Object>[];
      runZonedGuarded(() {
        fakeAsync((FakeAsync async) {
          int draws = 0;
          final AppCheckRig rig = AppCheckRig.debug(
            fakeTime: async,
            useStore: false,
            // Draw 1 is the first token's lead; draw 2 is the gate's jitter after the 503.
            random: () {
              draws++;
              if (draws == 2) {
                throw Exception('fake random failure');
              }
              return 0;
            },
            script: <ScriptStep>[
              ScriptStep.token(fakeAppCheckToken),
              ScriptStep.respond(503),
              ScriptStep.token('fake-app-check-token-2'),
            ],
          );
          _valueOf(async, rig.appCheck.getToken());

          async.elapse(const Duration(minutes: 35));
          expect(rig.client.requests, hasLength(2));
          expect(uncaught, hasLength(1), reason: 'the error is not hidden');

          async.elapse(const Duration(seconds: 30) - _ms);
          expect(rig.client.requests, hasLength(2));
          async.elapse(_ms);
          expect(rig.client.requests, hasLength(3));
          expect(
            _valueOf(async, rig.appCheck.getToken()).token,
            'fake-app-check-token-2',
          );
          rig.tearDownInFake(async);
        });
      }, (Object error, StackTrace _) => uncaught.add(error));
      expect(uncaught, hasLength(1));
      expect(uncaught.single, isA<Exception>());
    });

    for (final String source in <String>['clock', 'elapsed']) {
      test('an injected $source that throws during the run', () {
        final List<Object> uncaught = <Object>[];
        runZonedGuarded(() {
          fakeAsync((FakeAsync async) {
            final FakeClocks clocks = FakeClocks.following(async);
            bool failing = false;
            final ScriptedClient client = ScriptedClient(<ScriptStep>[
              ScriptStep.token(fakeAppCheckToken),
              ScriptStep.token('fake-app-check-token-2'),
            ]);
            final FirebaseApp app = FirebaseApp.withOptions(
              fakeOptions(),
              name: uniqueAppName(),
            );
            final FirebaseAppCheck appCheck = FirebaseAppCheck(
              app,
              provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
              httpClient: client,
              clock: () {
                if (failing && source == 'clock') {
                  throw Exception('fake clock failure');
                }
                return clocks.wallNow();
              },
              elapsed: () {
                if (failing && source == 'elapsed') {
                  throw Exception('fake clock failure');
                }
                return clocks.elapsedNow();
              },
              random: fixedRandom(0),
            );
            _valueOf(async, appCheck.getToken());

            // The run at 35 min reads the throwing source before it sends anything.
            async.elapse(const Duration(minutes: 35) - _ms);
            failing = true;
            async.elapse(_ms);
            failing = false;
            expect(client.requests, hasLength(1));
            expect(uncaught, hasLength(1), reason: 'the error is not hidden');

            async.elapse(const Duration(seconds: 30) - _ms);
            expect(client.requests, hasLength(1));
            async.elapse(_ms);
            expect(client.requests, hasLength(2));
            expect(
              _valueOf(async, appCheck.getToken()).token,
              'fake-app-check-token-2',
            );
            unawaited(appCheck.close());
            unawaited(app.delete());
            async.flushMicrotasks();
          });
        }, (Object error, StackTrace _) => uncaught.add(error));
        expect(uncaught, hasLength(1));
      });
    }
  });

  group('no timer is pending after close()', () {
    test('with a refresh scheduled', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        _valueOf(async, rig.appCheck.getToken());
        expect(async.pendingTimers, isNotEmpty);

        unawaited(rig.appCheck.close());
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty, reason: 'close() alone');
        rig.tearDownInFake(async);
        async.elapse(const Duration(hours: 2));
        expect(rig.client.requests, hasLength(1));
      });
    });

    test('while waiting to retry after a failure', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          script: <ScriptStep>[
            ScriptStep.token(fakeAppCheckToken),
            ScriptStep.respond(503),
          ],
        );
        _valueOf(async, rig.appCheck.getToken());
        async.elapse(const Duration(minutes: 34));
        expect(rig.client.requests, hasLength(2));
        expect(async.pendingTimers, isNotEmpty);

        unawaited(rig.appCheck.close());
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty, reason: 'close() alone');
        rig.tearDownInFake(async);
      });
    });

    test('while the refresher waits for its exchange', () {
      fakeAsync((FakeAsync async) {
        final PendingStep pending = PendingStep();
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken), pending],
        );
        _valueOf(async, rig.appCheck.getToken());
        async.elapse(const Duration(minutes: 34));
        expect(pending.request, isNotNull);

        unawaited(rig.appCheck.close());
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty, reason: 'close() alone');
        rig.tearDownInFake(async);
        expect(pending.aborted, isTrue);
      });
    });
  });
}
